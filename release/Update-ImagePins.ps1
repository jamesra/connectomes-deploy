#Requires -Version 7.2
<#
.SYNOPSIS
  Pin third-party image tags in this host's run envs to their current registry digest, then pull, recreate and
  check the stacks whose pin changed. A weekly systemd timer (host/example.image-pins.timer) runs it.

.DESCRIPTION
  Each -Pin names a stack, the tag variable its compose file reads, and the image reference to follow, e.g.
  `viking-proxy:PROXY_NGINX_TAG=nginx:stable`. The script resolves the reference's current digest with
  `docker buildx imagetools inspect` (as release/Update-ImageLock.ps1 does) and sets the variable in
  Run/<stack>/<stack>.run.env to `<tag>@<digest>` (compose then runs `nginx:stable@sha256:...`).

  For every stack whose pins changed: `stack <stack> pull`, `stack <stack> up`, then wait until each of its
  containers runs, is healthy (when it has a healthcheck) and every new digest is running. If any step fails,
  the old run env is restored and `stack <stack> up` runs again.

  Every run is logged to Logs/image-pins/image-pins.log under NORNIR_DOCKER_USER_ROOT. Any failure exits 1.
  With -Notify, a failure (and with -CheckOnly, the moved tags) is also sent to that Claude session through
  nornir's notify_session.sh (NORNIR_REPO_ROOT_HOST in host.env, else notify_session.sh on PATH). The notice is
  best-effort: a missing notifier or claude is logged and never changes the exit code.

  release/images.psd1 stays the release record; this job only keeps a live host on a known digest between
  releases. Stacks without a pin variable in their run env are untouched.

.PARAMETER Pin
  <stack>:<VARIABLE>=<repository>:<tag>, one or more (comma-separated when run with pwsh -File).

.PARAMETER Notify
  Claude session name to alert on failure (the host's own session).

.PARAMETER DryRun
  Resolve the digests and print what would change; write and restart nothing.

.PARAMETER CheckOnly
  Like -DryRun, and also send one line per moved tag (stack VARIABLE tag: old -> new digest) to -Notify.
  Exits 0 unless a digest cannot be resolved.

.PARAMETER HealthTimeoutSec
  How long to wait for the recreated containers to become healthy. Default 180.

.EXAMPLE
  pwsh release/Update-ImagePins.ps1 -DryRun -Pin viking-proxy:PROXY_NGINX_TAG=nginx:stable
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string[]]$Pin,
    [string]$Notify = '',
    [switch]$DryRun,
    [switch]$CheckOnly,
    # PROVISIONAL: 180 s covers the observed recreate-and-healthy time (first production run: 53 s in total); a
    # measured worst case over several runs would settle it.
    [int]$HealthTimeoutSec = 180
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..' 'lib' 'StackLib.ps1')

$root = Get-DockerHostRoot
$logDir = Join-DockerHostPath $root 'Logs' 'image-pins'
$null = New-Item -ItemType Directory -Force -Path $logDir
$logFile = Join-DockerHostPath $logDir 'image-pins.log'
$stackPs1 = Join-Path $PSScriptRoot '..' 'stack.ps1'
$failures = [System.Collections.Generic.List[string]]::new()
# stack -> list of @{ Variable; Value; Digest }
$changes = [ordered]@{}
# One line per moved tag: "<stack> <VAR> <tag>: <old value> -> <new digest>"
$moved = [System.Collections.Generic.List[string]]::new()

function Write-PinLog {
    param([string]$Text)
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Text"
    Write-Host $line
    Add-Content -LiteralPath $logFile -Value $line
}

function Invoke-Stack {
    <# Run stack.ps1 in a child pwsh (it calls exit); return its exit code. #>
    param([string]$Stack, [string]$Action)
    & pwsh -NoLogo -NoProfile -File $stackPs1 $Stack $Action 2>&1 | ForEach-Object { Write-Host "    $_" }
    return $LASTEXITCODE
}

function Get-RegistryDigest {
    param([string]$Reference)
    $out = (& docker buildx imagetools inspect $Reference --format '{{json .Manifest}}' 2>&1 | Out-String)
    if ($LASTEXITCODE -ne 0) { throw "imagetools inspect $Reference failed: $($out.Trim())" }
    $digest = ($out | ConvertFrom-Json).digest
    if ($digest -notmatch '^sha256:[0-9a-f]{64}$') { throw "imagetools inspect $Reference returned no digest" }
    return $digest
}

function Set-RunEnvValue {
    <# Return $Text with VARIABLE=Value replacing the uncommented line, or appended; keeps the file's line ending. #>
    param([string]$Text, [string]$Variable, [string]$Value)
    $nl = if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $rx = "(?m)^[ \t]*$([regex]::Escape($Variable))[ \t]*=.*?(?=\r?$)"
    if ([regex]::IsMatch($Text, $rx)) { return [regex]::Replace($Text, $rx, "$Variable=$Value", 1) }
    if ($Text.Length -and -not $Text.EndsWith("`n")) { $Text += $nl }
    return "$Text# Pinned by release/Update-ImagePins.ps1$nl$Variable=$Value$nl"
}

function Wait-StackHealthy {
    <# $true when every container of the compose project runs, is healthy if it has a healthcheck, and the
       given digests all appear in its images' RepoDigests. #>
    param([string]$Stack, [string[]]$Digests)
    $deadline = (Get-Date).AddSeconds($HealthTimeoutSec)
    $state = ''
    while ((Get-Date) -lt $deadline) {
        $names = @(& docker ps -a --filter "label=com.docker.compose.project=$Stack" --format '{{.Names}}')
        $ok = $names.Count -gt 0
        $seen = @()
        $state = @()
        foreach ($n in $names) {
            $c = (& docker inspect $n | ConvertFrom-Json)[0]
            $health = if ($c.State.Health) { $c.State.Health.Status } else { 'none' }
            $state += "$n=$($c.State.Status)/$health"
            if ($c.State.Status -ne 'running' -or @('healthy', 'none') -notcontains $health) { $ok = $false }
            $seen += @((& docker image inspect $c.Image | ConvertFrom-Json)[0].RepoDigests)
        }
        foreach ($d in $Digests) { if (-not ($seen | Where-Object { $_.EndsWith("@$d") })) { $ok = $false } }
        if ($ok) { Write-PinLog "  [OK  ] $Stack healthy: $($state -join ', ')"; return $true }
        [Threading.Thread]::Sleep(5000)   # PROVISIONAL: poll interval, small against the 180 s timeout
    }
    Write-PinLog "  [FAIL] $Stack not healthy on the new digests after ${HealthTimeoutSec}s: $($state -join ', ')"
    return $false
}

function Send-PinAlert {
    <# Best-effort: logs the outcome and never throws, so the run's exit code stays the job's own. #>
    param([string]$Text)
    if (-not $Notify) { Write-PinLog 'No -Notify session: no notice sent.'; return }
    try {
        $hostEnv = Read-NornirDotEnvFile -Path (Join-DockerHostPath $root 'Run' '_host' 'host.env')
        $notifier = $null
        if ($hostEnv['NORNIR_REPO_ROOT_HOST']) {
            $p = Join-Path $hostEnv['NORNIR_REPO_ROOT_HOST'] 'nornir-docker' 'agent' 'host-scripts' 'notify_session.sh'
            if (Test-Path -LiteralPath $p) { $notifier = $p }
        }
        if (-not $notifier) { $notifier = (Get-Command 'notify_session.sh' -ErrorAction SilentlyContinue).Source }
        if (-not $notifier) { Write-PinLog 'notify_session.sh not found (nornir checkout or PATH): no notice sent.'; return }
        & bash $notifier $Notify $Text 2>&1 | Out-Null
        Write-PinLog "Notice to '$Notify': $(if ($LASTEXITCODE -eq 0) { 'sent' } else { "not sent (notifier exit $LASTEXITCODE; see its notify.log)" })"
    }
    catch { Write-PinLog "Notice to '$Notify' not sent: $($_.Exception.Message)" }
}

try {
    # pwsh -File (the systemd unit) passes a list as one comma-separated string.
    $Pin = @($Pin | ForEach-Object { $_ -split '[,\s]+' } | Where-Object { $_ })
    Write-PinLog "Start$(if ($DryRun) { ' (dry run)' } elseif ($CheckOnly) { ' (check only)' }): $($Pin -join ' ')"
    foreach ($p in $Pin) {
        if ($p -notmatch '^(?<stack>[a-z0-9-]+):(?<var>[A-Z0-9_]+)=(?<ref>(?<repo>[^\s@]+):(?<tag>[^\s:@/]+))$') {
            throw "Bad -Pin '$p': expected <stack>:<VARIABLE>=<repository>:<tag>"
        }
        $stack = $Matches.stack; $var = $Matches.var; $ref = $Matches.ref; $tag = $Matches.tag
        $runEnv = (Get-StackDirs -Stack $stack -Root $root).RunEnv
        if (-not (Test-Path -LiteralPath $runEnv)) { $failures.Add("$stack has no run env ($runEnv)"); continue }
        try { $digest = Get-RegistryDigest -Reference $ref }
        catch { $failures.Add("$stack ${var}: $($_.Exception.Message)"); continue }
        $current = (Read-NornirDotEnvFile -Path $runEnv)[$var]
        $value = "$tag@$digest"
        if ($current -eq $value) { Write-PinLog "  $stack $var unchanged ($value)"; continue }
        $line = "$stack $var ${tag}: $(if ($current) { $current } else { '(unset)' }) -> $digest"
        Write-PinLog "  $line"
        $moved.Add($line)
        if (-not $changes.Contains($stack)) { $changes[$stack] = [System.Collections.Generic.List[hashtable]]::new() }
        $changes[$stack].Add(@{ Variable = $var; Value = $value; Digest = $digest })
    }

    if (-not ($DryRun -or $CheckOnly)) {
        foreach ($stack in $changes.Keys) {
            $runEnv = (Get-StackDirs -Stack $stack -Root $root).RunEnv
            $old = [IO.File]::ReadAllText($runEnv)
            $new = $old
            foreach ($c in $changes[$stack]) { $new = Set-RunEnvValue -Text $new -Variable $c.Variable -Value $c.Value }
            [IO.File]::WriteAllText($runEnv, $new)
            $step = 'pull'
            $ok = (Invoke-Stack $stack 'pull') -eq 0
            if ($ok) { $step = 'up'; $ok = (Invoke-Stack $stack 'up') -eq 0 }
            if ($ok) { $step = 'health'; $ok = Wait-StackHealthy -Stack $stack -Digests @($changes[$stack] | ForEach-Object { $_.Digest }) }
            if ($ok) { Write-PinLog "  $stack pinned and running"; continue }
            Write-PinLog "  [FAIL] $stack $step failed; restoring the previous run env"
            [IO.File]::WriteAllText($runEnv, $old)
            $back = if ($step -eq 'pull') { 'not restarted (nothing changed)' }
                    elseif ((Invoke-Stack $stack 'up') -eq 0) { 'previous pins restored with up' }
                    else { 'up on the previous pins FAILED too' }
            $failures.Add("$stack $step failed; $back")
        }
    }
}
catch {
    $failures.Add("unexpected error: $($_.Exception.Message)")
}

$machine = [Environment]::MachineName
if ($CheckOnly -and $moved.Count) {
    Send-PinAlert -Text "Image pins on ${machine}: $($moved.Count) tag(s) moved; apply with release/Update-ImagePins.ps1 (no -CheckOnly). $($moved -join '; ')"
}
if ($failures.Count) {
    foreach ($f in $failures) { Write-PinLog "  [FAIL] $f" }
    if (-not $DryRun) { Send-PinAlert -Text "Image pin job on $machine failed: $($failures -join '; '). Log: $logFile" }
    exit 1
}
$verb = if ($DryRun -or $CheckOnly) { 'would change' } else { 'updated' }
Write-PinLog "Done: $(if ($changes.Count) { "$($changes.Keys -join ', ') $verb" } else { 'no pin changed' })"
exit 0
