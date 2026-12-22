#Requires -Version 7.2
<#
.SYNOPSIS
  One command for every Nornir/Viking container stack, on this machine or a remote target.

.DESCRIPTION
  Solves "every service starts differently, and remote deploys are manual": stack.ps1 reads
  the stack registries (this repo's stacks.psd1, plus the source-repo registries named by
  STACK_EXTRA_REGISTRIES in host.env, by default <Viking>/deploy/stacks.psd1 and
  <nornir>/nornir-docker/dev-stacks.psd1 and <Sam2Trainer>/deploy/stacks.psd1), merges the machine-local env files from the host
  layout, and runs the right engine:

    compose stacks  docker compose -p <stack> --env-file host.env ... --env-file <stack>.run.env -f ...
    script stacks   the existing launcher (start-nornir-build.ps1, start-dashboard.ps1, ...)
    iis stacks      the Viking IIS deploy wrapper (Windows target)

  With -Target <name> (from Run/_host/targets.psd1) the same arguments are run on that host over
  SSH (pwsh <root>/stack.ps1 ...). -Sync first fast-forwards the target's git checkouts to what
  you pushed. Remote and local commands are therefore identical apart from -Target.

  Host layout root: NORNIR_DOCKER_USER_ROOT (default D:\Docker on Windows, /srv/docker on Linux).
  Create it with Initialize-DockerHost.ps1. Full docs: https://connectomes.pitt.edu/reference/stack-commands.html

.PARAMETER Stack
  Stack key (see `stack.ps1 list`), `all` (stacks in NORNIR_DOCKER_HOST_STACKS of the host), or a
  tool verb: list, doctor, certs, tunnel, prune, secrets, targets.

.PARAMETER Action
  For stacks: up, down, restart, rebuild, build, pull, push, logs, ps, status, exec, shell, config (-Render prints it),
  env (each variable's name with set/empty, from the rendered config and from the running container; never values),
  and model for stacks with a models table (viking-segmentation): `model <prefix> <file>` adds or
  changes a server, `model <prefix>` recreates it, `model -Remove <prefix>` deletes it.
  For `certs`: status, manual, letsencrypt, acme-eab, reissue (new key now, then revoke the old certificate; after a
  key leak), push, reload, install-iis.
  For `secrets`: new (generate a stack's empty secrets; shared VIKING_*_CLIENT_SECRET keys go in the host
  secrets.env, which every stack reads), copy (`secrets copy <KEY> -From <target> -To <target>`: move one
  shared client secret to the host that runs its consumer; `local` names this machine), list (`secrets list
  [<stack>]`: key names in the host secrets.env and the stack's env files with set, empty or placeholder; never values).

.PARAMETER Target
  Remote target key from Run/_host/targets.psd1, or `all` for every target. Omit for this machine.

.PARAMETER Sync
  With -Target: verify local branches are pushed, then `git pull --ff-only` + submodule update on the target.
  Only submodules already initialized on the target are updated (no --init): a host inits the ones it needs
  at setup (Viking: gRPC_Protos only), and a submodule added to a repo later needs one manual init there.

.PARAMETER Images
  With -Target: build (default; images are built on the target), ghcr (pull from GHCR on the
  target), or load (docker save here | ssh target docker load).

.PARAMETER Profile
  Extra compose profiles. Segmentation models are not profiles; add them with `viking-segmentation model`.

.PARAMETER Service
  Compose service for exec/shell/logs. exec and shell default to the stack's DefaultService, or to its only service
  when it has one; with several services and no DefaultService they name the choices. logs defaults to every service.
  With up, restart or rebuild, only that service is built/recreated (--no-deps); the rest of the stack is untouched.
  With down, only that service's container is stopped and removed (its named volumes stay); `up -Service` brings it back.
  Use it after a single-file bind mount (a sidecar's script) changed on disk: git replaces the file, and the running
  container keeps the old inode until it restarts (a `docker restart` or a recreate both pick up the new file; checked
  on Linux, 2026-12-07). `restart -Service` also logs the old console first and applies any compose change.

.PARAMETER Follow
  logs -f.

.PARAMETER Tail
  Lines for logs (default 200). logs always prints timestamps.

.PARAMETER Since
  logs: only lines from this time on (compose --since: 2026-12-07T14:20:00Z, or relative such as 30m or 2h). With
  -Until, saves an incident's window: `stack viking-identity logs -Since 2026-12-07T14:15Z -Until 2026-12-07T15:00Z -Tail 100000`.

.PARAMETER Until
  logs: only lines before this time (compose --until; same formats as -Since).

.PARAMETER Render
  config: print the rendered compose configuration (JSON) instead of only validating it. Values of variables whose
  names look secret (SECRET, TOKEN, PASSWORD, KEY, PWD) and passwords inside connection strings are replaced by
  <set> or <empty>.

.PARAMETER WhatIf
  `up` on compose stacks only: show what `up` would create, recreate or start (`docker compose up -d --dry-run` with
  the stack's own environment) and change nothing: no folders, no network, no containers, no health check. Not
  allowed with -Sync (it would pull on the target); other actions and script or IIS stacks refuse it.

.PARAMETER Force
  prune: actually delete. certs manual: overwrite even if the existing cert is newer. model: passed on to the
  stack's model script (viking-segmentation: allow a change that re-issues the certificate).

.PARAMETER Days
  prune: age threshold in days for Work/ session folders (default 14).

.PARAMETER From
  certs push: fetch the certificate from this target first (lets you run the push from the dev box:
  `stack.ps1 certs push -From web`, which pushes to every target with CertPush = $true).
  secrets copy: the target that holds the secret (`local` for this machine).

.PARAMETER To
  secrets copy: the target that receives the secret (`local` for this machine).

.PARAMETER Root
  Override the host layout root.

.PARAMETER Rest
  Remaining arguments: command for exec, files for certs manual (or use the named options), etc.

.EXAMPLE
  stack.ps1 list

.EXAMPLE
  stack.ps1 viking-identity up
  stack.ps1 viking-identity logs -Follow

.EXAMPLE
  stack.ps1 viking-segmentation rebuild -Target compute -Sync

.EXAMPLE
  stack.ps1 all up -Target web

.EXAMPLE
  stack.ps1 doctor -Target all

.EXAMPLE
  stack.ps1 certs manual -Cert .\connectomes.crt -Key .\connectomes.key -Chain .\incommon-chain.pem

.EXAMPLE
  stack.ps1 tunnel -Target compute
#>
[CmdletBinding(PositionalBinding = $false)]
param(
    [Parameter(Position = 0)][string]$Stack = 'list',
    [Parameter(Position = 1)][string]$Action = '',
    [string]$Target = '',
    [switch]$Sync,
    [ValidateSet('build', 'ghcr', 'load')][string]$Images = 'build',
    [string[]]$Profile = @(),
    [string]$Service = '',
    [switch]$Follow,
    [int]$Tail = 200,    # PROVISIONAL: default log lines shown; -Tail overrides it
    [switch]$Force,
    [int]$Days = 14,     # PROVISIONAL: prune age; the work folders it clears are rebuilt from sources, -Days overrides it
    [string]$Root = '',
    [string]$Cert = '',
    [string]$Key = '',
    [string]$Chain = '',
    [string]$PfxPassword = '',
    [string]$From = '',
    [string]$To = '',
    [string]$Since = '',
    [string]$Until = '',
    [switch]$Render,
    [switch]$WhatIf,
    [Parameter(Position = 2, ValueFromRemainingArguments = $true)][string[]]$Rest = @()
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib' 'StackLib.ps1')
. (Join-Path $PSScriptRoot 'lib' 'DockerHostCerts.ps1')

$script:Layout = Get-DockerHostLayout -Root $Root
$script:HostEnv = Read-HostEnv -Root $Root
$script:Registry = Import-StackRegistry -HostEnv $script:HostEnv

$ToolVerbs = @('list', 'doctor', 'certs', 'tunnel', 'prune', 'secrets', 'targets')
$StackActions = @('up', 'down', 'restart', 'rebuild', 'build', 'pull', 'push', 'logs', 'ps', 'status', 'exec', 'shell', 'config', 'env', 'deploy', 'model')

#region remote

function Get-ForwardedArgs {
    <# Rebuild this invocation's arguments without -Target/-Sync/-Images (for the remote side). #>
    $out = [System.Collections.Generic.List[string]]::new()
    $out.Add($Stack)
    if ($Action) { $out.Add($Action) }
    $named = [ordered]@{
        Profile = $Profile; Service = $Service; Tail = $Tail; Days = $Days
        Cert = $Cert; Key = $Key; Chain = $Chain; PfxPassword = $PfxPassword
        Since = $Since; Until = $Until
    }
    foreach ($k in $named.Keys) {
        if (-not $script:Bound.ContainsKey($k)) { continue }
        $v = $named[$k]
        if ($v -is [array]) { if ($v.Count) { $out.Add("-$k"); $out.Add(($v -join ',')) } }
        elseif ("$v" -ne '') { $out.Add("-$k"); $out.Add("$v") }
    }
    if ($Follow) { $out.Add('-Follow') }
    if ($Force) { $out.Add('-Force') }
    if ($Render) { $out.Add('-Render') }
    if ($WhatIf) { $out.Add('-WhatIf') }
    if ($Rest.Count) { $out.Add('--'); foreach ($r in $Rest) { $out.Add($r) } }
    return , $out.ToArray()
}

function Sync-TargetRepos {
    param([Parameter(Mandatory)][hashtable]$T, [string]$Name)
    # A target without Repos has nothing to sync (@($null.Keys) would yield one $null key).
    foreach ($var in @(if ($T.Repos) { $T.Repos.Keys })) {
        $remote = $T.Repos[$var]
        $local = Get-RepoRootFromEnv -VarName $var -HostEnv $script:HostEnv
        if ($local -and (Test-Path -LiteralPath $local)) {
            $branch = (& git -C $local rev-parse --abbrev-ref HEAD).Trim()
            $head = (& git -C $local rev-parse HEAD).Trim()
            $upstreamHead = (& git -C $local rev-parse '@{u}' 2>$null)
            if ($LASTEXITCODE -ne 0 -or -not $upstreamHead -or $upstreamHead.Trim() -ne $head) {
                throw "$var ($local) branch '$branch' is not pushed (HEAD != upstream). Push before -Sync."
            }
            $dirty = & git -C $local status --porcelain --ignore-submodules=none
            if ($dirty) { Write-Warning "$var ($local) has uncommitted changes; they will NOT reach $Name." }
            Write-Host "[$Name] $var -> $remote (local $branch @ $($head.Substring(0, 9)))"
        }
        $q = ConvertTo-RemoteArg $remote
        # No --init: Viking's NetTopologySuite submodules are not needed on hosts and may not resolve.
        $cmd = "git -C $q pull --ff-only && git -C $q submodule update --recursive && git -C $q log -1 --oneline"
        if ($T.Os -eq 'windows') {
            $cmd = "git -C $q pull --ff-only; if (`$LASTEXITCODE -eq 0) { git -C $q submodule update --recursive; git -C $q log -1 --oneline }"
        }
        Invoke-Ssh -Target $T -Command $cmd; $code = $script:Rc
        if ($code -ne 0) { throw "[$Name] git sync of $remote failed (exit $code)" }
    }
}

function Send-ImagesToTarget {
    param([Parameter(Mandatory)][hashtable]$T, [string]$Name, [string[]]$StackKeys)
    $imgs = [System.Collections.Generic.List[string]]::new()
    foreach ($k in $StackKeys) {
        $e = $script:Registry[$k]
        if (-not $e) { continue }
        if ($e.Engine -eq 'compose') {
            $envMap = Get-StackEnvironment -Entry $e -Root $Root
            $base = Get-StackComposeBaseArgs -Entry $e -ExtraProfiles $Profile -Root $Root -EnvMap $envMap
            $list = Invoke-WithProcessEnv -Env $envMap -Script { & docker @base config --images }
            foreach ($i in $list) { if ($i) { $imgs.Add($i.Trim()) } }
        }
        foreach ($i in @($e.Images)) { if ($i) { $imgs.Add($i) } }
    }
    foreach ($img in ($imgs | Select-Object -Unique)) {
        & docker image inspect $img 1>$null 2>$null
        if ($LASTEXITCODE -ne 0) { Write-Warning "Image $img not present locally; skipping"; continue }
        Write-Host "[$Name] docker save $img | ssh $($T.Ssh) docker load"
        & docker save $img | & ssh @($T.SshOptions | Where-Object { $_ }) $T.Ssh 'docker load'
        if ($LASTEXITCODE -ne 0) { throw "Transfer of $img to $Name failed" }
    }
}

function Invoke-OnTargets {
    $targets = Import-DockerTargets -Root $Root
    if (-not $targets.Count) {
        throw "No targets defined. Copy host/example.targets.psd1 to $($script:Layout.Targets)."
    }
    $names = if ($Target -eq 'all') { @($targets.Keys | Sort-Object) } else { @($Target -split ',') }
    $worst = 0
    foreach ($n in $names) {
        $t = $targets[$n]
        if (-not $t) { throw "Unknown target '$n'. Known: $(($targets.Keys | Sort-Object) -join ', ')" }
        Write-Host "==== $n ($($t.Ssh)) ====" -ForegroundColor Cyan
        if ($Sync) {
            # A failed sync skips this host only, like a failed command; the others still run (-Target all).
            try { Sync-TargetRepos -T $t -Name $n }
            catch { Write-Warning "[$n] -Sync failed, host skipped: $($_.Exception.Message)"; $worst = 1; continue }
        }
        $stackKeys = if ($Stack -eq 'all') { @($t.Stacks) } elseif ($ToolVerbs -contains $Stack) { @() } else { @($Stack) }
        if ($Images -ne 'build' -and $Stack -eq 'all' -and -not $stackKeys.Count) {
            Write-Warning "-Images ${Images}: target '$n' has no Stacks in targets.psd1, so no images are pulled or sent there."
        }
        if ($Images -eq 'load' -and $stackKeys.Count) { Send-ImagesToTarget -T $t -Name $n -StackKeys $stackKeys }
        $fwd = Get-ForwardedArgs
        if ($Images -eq 'ghcr' -and $stackKeys.Count -and @('up', 'rebuild', 'restart') -contains $Action) {
            $pullArgs = @($fwd)
            $pullArgs[1] = 'pull'
            Invoke-Ssh -Target $t -Command (Get-RemotePwshCommand -Target $t -StackArgs $pullArgs)
        }
        if ($Stack -eq 'tunnel') { continue }
        $tty = @('shell', 'exec') -contains $Action -or ($Action -eq 'logs' -and $Follow)
        Invoke-Ssh -Target $t -Command (Get-RemotePwshCommand -Target $t -StackArgs $fwd) -Tty:$tty; $code = $script:Rc
        if ($code -ne 0) {
            $worst = $code
            $hint = switch ($code) {
                255 { ' (ssh failed: check the name, port, host key and your key; try: ssh ' + $t.Ssh + ' true)' }
                127 { ' (pwsh not found on the target: install PowerShell 7 there)' }
                64 { ' (the target could not run stack.ps1 as called: check Os and Root in targets.psd1)' }
                default { '' }
            }
            Write-Warning "[$n] exit $code$hint"
        }
    }
    $script:Rc = $worst
}

function Start-Tunnel {
    $targets = Import-DockerTargets -Root $Root
    $t = $targets[$Target]
    if (-not $t) { throw "tunnel needs -Target <name> from $($script:Layout.Targets)" }
    $a = [System.Collections.Generic.List[string]]::new()
    $a.Add('-N')
    foreach ($o in @($t.SshOptions)) { if ($o) { $a.Add($o) } }
    foreach ($f in @($t.Tunnels)) {
        if (-not $f) { continue }
        $a.Add('-L'); $a.Add($f)
        $parts = $f -split ':'
        Write-Host "  localhost:$($parts[0])  ->  $($t.Ssh) $($parts[1..($parts.Count-1)] -join ':')"
    }
    $a.Add($t.Ssh)
    Write-Host "Tunnel open; Ctrl+C to close." -ForegroundColor Cyan
    & ssh @a
    $script:Rc = $LASTEXITCODE
}

#endregion

#region local stacks

function Get-HostStackKeys {
    $raw = $script:HostEnv['NORNIR_DOCKER_HOST_STACKS']
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "NORNIR_DOCKER_HOST_STACKS is empty in $($script:Layout.HostEnv); list the stacks this host runs (comma separated)."
    }
    # `none`: an operator machine (Initialize-DockerHost -Role operator) that runs no stacks and deploys to targets.
    if ($raw.Trim() -eq 'none') { return @() }
    return @($raw -split '[,\s]+' | Where-Object { $_ })
}

function Test-OperatorHost { return "$($script:HostEnv['NORNIR_DOCKER_HOST_STACKS'])".Trim() -eq 'none' }

function Get-Entry {
    param([string]$Key)
    $e = $script:Registry[$Key]
    if (-not $e) {
        Write-Host (Get-StackRegistryHelp -Key $Key) -ForegroundColor Yellow
        throw "Unknown stack '$Key'. Known: $(($script:Registry.Keys) -join ', ')."
    }
    if (-not $e.RepoRoot) { throw "Stack '$Key' runs from the $($e.RepoRootVar) checkout; set $($e.RepoRootVar) in host.env." }
    return $e
}

function Assert-StackReady {
    param([hashtable]$Entry, [hashtable]$EnvMap)
    $problems = Test-StackRequired -Entry $Entry -Env $EnvMap -Root $Root
    if ($problems.Count) {
        foreach ($p in $problems) { Write-Host "  [$($Entry.Key)] $p" -ForegroundColor Red }
        throw "Stack $($Entry.Key) is not configured. Fix the items above (stack.ps1 doctor lists everything)."
    }
}

function Initialize-StackDirs {
    param([hashtable]$Entry)
    $d = Get-StackDirs -Stack $Entry.Key -Root $Root
    # Certs/<name>/ is bind-mounted by the TLS stacks: made here so Docker does not create it as root.
    $certName = if ($script:HostEnv['TLS_CERT_NAME']) { $script:HostEnv['TLS_CERT_NAME'] } else { $script:HostEnv['VIKING_DOMAIN'] }
    $certDir = if ($certName) { Join-DockerHostPath $script:Layout.Certs $certName } else { $null }
    # DataDirs: drop-in folders other stacks write into (viking-proxy models.d, viking-certs names.d).
    $dropIns = @($Entry.DataDirs | Where-Object { $_ } | ForEach-Object { Join-DockerHostPath $d.Data $_ })
    foreach ($p in (@($d.Data, $d.Logs, $d.Secrets, $script:Layout.Certs, $certDir) + $dropIns)) {
        if ($p -and -not (Test-Path -LiteralPath $p)) { $null = New-Item -ItemType Directory -Force -Path $p }
    }
}

function Test-StackHealth {
    param([hashtable]$Entry, [hashtable]$EnvMap)
    if (-not $Entry.HealthUrl) { return $true }
    $url = Expand-StackTemplate -Text $Entry.HealthUrl -Env $EnvMap
    # Same token form Expand-StackTemplate fills (upper case), so a set variable is never reported unset.
    $unset = @([regex]::Matches($url, '\{([A-Z0-9_]+)\}') | ForEach-Object { $_.Groups[1].Value })
    if ($unset.Count) {
        $runEnv = (Get-StackDirs -Stack $Entry.Key -Root $Root).RunEnv
        Write-Host "  [WARN] health check skipped: $($unset -join ', ') unset (set in $runEnv)" -ForegroundColor Yellow
        return $true
    }
    # A bind-all address (0.0.0.0, [::]) is where a port listens, not an address to call: check it on localhost.
    $url = $url -replace '^(\w+://)(0\.0\.0\.0|\[::\])(?=[:/]|$)', '${1}127.0.0.1'
    # STACK_HEALTH_EXEC_SERVICE (run env, optional): check the URL from inside that compose service's container, for
    # stacks whose ports the host cannot reach (a macvlan overlay moves the gateway endpoint, and Docker then drops
    # the host port publish).
    $svc = $EnvMap['STACK_HEALTH_EXEC_SERVICE']
    if ($svc) {
        # Both labels: a service name alone can match another project's container.
        $project = if ($Entry.ComposeProject) { $Entry.ComposeProject } else { $Entry.Key }
        $c = & docker ps --filter "label=com.docker.compose.project=$project" --filter "label=com.docker.compose.service=$svc" --format '{{.Names}}' 2>$null | Select-Object -First 1
        if (-not $c) { Write-Host "  [FAIL] health: no running container for service $svc" -ForegroundColor Red; return $false }
        # PROVISIONAL: 8 s health timeout (here and in Invoke-WebRequest below); a healthy service answers well inside it.
        $code = (& docker exec $c curl -ksS -o /dev/null -m 8 -w '%{http_code}' $url 2>$null)
        $ok = $LASTEXITCODE -eq 0 -and [int]"0$code" -gt 0 -and [int]$code -lt 500
        Write-Host ("  {3} health {0} (in {1}) -> {2}" -f $url, $c, $code, $(if ($ok) { '[OK  ]' } else { '[FAIL]' })) -ForegroundColor ($(if ($ok) { 'Green' } else { 'Red' }))
        return $ok
    }
    # Name the address the URL's host resolved to: on a host taking over a stack, a public name still reaches the old
    # host until the switch, so a green check may describe the other machine.
    $via = ''
    try {
        $h = ([Uri]$url).Host
        if ($h -notmatch '^[\d.]+$|^\[') { $via = " via $(@([System.Net.Dns]::GetHostAddresses($h) | Select-Object -First 1).IPAddressToString)" }
    }
    catch { }
    # -MaximumRedirection 0 reports a 3xx as an error ("Operation is not valid ...") under -ErrorAction Stop and returns
    # no response; non-terminating, it returns the 3xx response. A real failure (DNS, refused, timeout) returns none.
    $hv = $null
    $r = $null
    $why = 'no response'
    try {
        $r = Invoke-WebRequest -Uri $url -SkipCertificateCheck -TimeoutSec 8 -MaximumRedirection 0 -SkipHttpErrorCheck `
            -ErrorAction SilentlyContinue -ErrorVariable hv
        if ($hv) { $why = $hv[0].Exception.Message }
    }
    catch { $why = $_.Exception.Message }   # refused, DNS, timeout: terminating whatever -ErrorAction says
    if (-not $r) {
        Write-Host "  [FAIL] health $url -> $why" -ForegroundColor Red
        return $false
    }
    $ok = $r.StatusCode -lt 500
    $loc = if ($r.StatusCode -ge 300 -and $r.StatusCode -lt 400 -and $r.Headers.Location) { " ($($r.Headers.Location))" } else { '' }
    Write-Host ("  {4} health {0}{1} -> {2}{3}" -f $url, $via, $r.StatusCode, $loc, $(if ($ok) { '[OK  ]' } else { '[FAIL]' })) -ForegroundColor ($(if ($ok) { 'Green' } else { 'Red' }))
    return $ok
}

function Get-RegistryBuildServices {
    <#
      Services with a build: section whose image is a registry ref (e.g. VIKING_SEGMENTATION_IMAGE=ghcr.io/...).
      `pull --ignore-buildable` skips them, so `pull` names them explicitly. Local-only names stay skipped,
      so a buildable service is never replaced by an unrelated Docker Hub image. Call with the stack env set.
    #>
    param([string[]]$Base)
    $json = & docker @Base config --format json 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $json) { return @() }
    $cfg = ($json | Out-String) | ConvertFrom-Json
    $names = foreach ($p in $cfg.services.PSObject.Properties) {
        if ($p.Value.build -and "$($p.Value.image)" -match '^([^/]*[.:][^/]*|localhost)/') { $p.Name }
    }
    return @($names)
}

function Confirm-BackendNetwork {
    <# Create the Docker network named by VIKING_BACKEND_NETWORK (shared by viking-proxy and the segmentation servers) when it is missing. #>
    param([hashtable]$EnvMap)
    $net = $EnvMap['VIKING_BACKEND_NETWORK']
    if ([string]::IsNullOrWhiteSpace($net)) { return }
    & docker network inspect $net *> $null
    if ($LASTEXITCODE -eq 0) { return }
    Invoke-Docker -Arguments @('network', 'create', $net)
}

function Write-StaleServiceWarning {
    <#
      After `model` starts some services, warn about the stack's other running containers whose image id differs
      from the current id of the image they are configured with (a newer build of the same tag exists), and give the
      command that moves them. Read-only: never recreates anything. Must run with the stack's environment set.
    #>
    param([string[]]$Base, [string]$Stack)
    $stale = foreach ($id in @(& docker @Base ps -q 2>$null)) {
        $c = (& docker inspect $id 2>$null | ConvertFrom-Json)
        if (-not $c) { continue }
        $current = (& docker image inspect $c.Config.Image --format '{{.Id}}' 2>$null)
        if ($current -and "$current".Trim() -ne $c.Image) { $c.Config.Labels.'com.docker.compose.service' }
    }
    $stale = @($stale | Where-Object { $_ } | Sort-Object -Unique)
    if ($stale.Count) {
        Write-Warning ("{0}: {1} still run an older build of their image. 'stack.ps1 {0} restart -Service <name>' moves one to the current build; without -Service, all of them." -f $Stack, ($stale -join ', '))
    }
}

function Invoke-ModelAction {
    <#
      `model <prefix> [file]`: the stack's ModelScript updates the models table and writes
      Run/<stack>/compose.generated.yaml, then the servers it selected (or, after -Remove, the
      remaining ones) are started. The script reports its selection in STACK_ACTION_RESULT.
    #>
    param([hashtable]$Entry, [hashtable]$EnvMap)
    if (-not $Entry.ModelScript) { throw "Stack $($Entry.Key) has no models table (its registry entry has no ModelScript)." }
    Assert-StackReady -Entry $Entry -EnvMap $EnvMap
    $scriptPath = Join-DockerHostPath $Entry.RepoRoot $Entry.ModelScript
    $resultFile = [System.IO.Path]::GetTempFileName()
    $EnvMap['STACK_ACTION_RESULT'] = $resultFile
    try {
        # stack.ps1 binds -Force itself, so the model script never saw it; pass it on.
        Invoke-PwshScript -Path $scriptPath -Arguments (@($Rest) + $(if ($Force) { @('-Force') } else { @() })) -EnvMap $EnvMap
        if ($script:Rc -ne 0) { return }
        $raw = Get-Content -LiteralPath $resultFile -Raw
        if ([string]::IsNullOrWhiteSpace($raw)) { return }   # help or dry run: nothing to start
        $result = $raw | ConvertFrom-Json
        # Only now: -DryRun and help create nothing, the backend network included.
        Confirm-BackendNetwork -EnvMap $EnvMap
        # Recomputed after the script ran: the generated overlay is part of the compose arguments.
        $base = Get-StackComposeBaseArgs -Entry $Entry -ExtraProfiles $Profile -Root $Root -EnvMap $EnvMap
        $services = @($result.services | Where-Object { $_ })
        # Recreate the selected rows even when their compose config is unchanged: a weights file replaced in place
        # under the same path changes nothing compose can see, and the old weights would stay in memory. Not after
        # -Remove, where the selection is every remaining row and recreating them would interrupt unrelated models.
        $recreate = if (@($result.removed | Where-Object { $_ }).Count) { @() } else { @('--force-recreate') }
        $up = @('up', '-d', '--remove-orphans') + $recreate + $services
        Push-Location $Entry.RepoRoot
        try {
            Invoke-WithProcessEnv -Env $EnvMap -Script {
                # Keep the console log of the containers about to be replaced, as restart and rebuild do.
                if ($recreate.Count) { Save-StackConsoleLog -Base $base -Dir $EnvMap.STACK_LOGS_DIR -Stack $Entry.Key -Act 'model' }
                Invoke-Docker -Arguments (@($base) + $up); $script:lastCode = $script:Rc
                if ($script:lastCode -eq 0) { Write-StaleServiceWarning -Base $base -Stack $Entry.Key }
            }
        }
        finally { Pop-Location }
        $script:Rc = $script:lastCode
        $modelCode = $script:Rc
        # Stacks the script asked to restart (viking-certs, after a new certificate name). Only when that stack runs
        # here; a failed restart is reported but never turns the model change into a failure.
        if ($modelCode -eq 0) {
            foreach ($name in @($result.restartStacks | Where-Object { $_ })) {
                $other = $script:Registry[$name]
                $running = if ($other) { & docker ps -q --filter "label=com.docker.compose.project=$name" 2>$null } else { $null }
                if (-not $running) { Write-Host "$name is not running on this host; restart it where it runs to pick up the new name." -ForegroundColor Yellow; continue }
                Write-Host "Restarting $name ..." -ForegroundColor Cyan
                Invoke-ComposeStack -Entry (Get-Entry -Key $name) -Act 'restart'
                if ($script:Rc -ne 0) { Write-Warning "Restarting $name failed (exit $($script:Rc)); run: stack.ps1 $name restart" }
            }
            $script:Rc = $modelCode
        }
    }
    finally { Remove-Item -LiteralPath $resultFile -Force -ErrorAction SilentlyContinue }
}

function Get-LogsOptions {
    <# logs options shared by compose and plain-container stacks: tail, timestamps, an optional time window, follow. #>
    $o = @('--tail', "$Tail", '--timestamps')
    if ($Since) { $o += @('--since', $Since) }
    if ($Until) { $o += @('--until', $Until) }
    if ($Follow) { $o += '-f' }
    return , $o
}

$script:SecretNamePattern = '(?i)(SECRET|TOKEN|PASSWORD|PASSWD|PWD|APIKEY|API_KEY|PRIVATE|(^|_)KEY$)'

function Get-PresenceLabel {
    param($Value)
    if ($null -eq $Value -or "$Value" -eq '') { return '<empty>' }
    if (Test-PlaceholderValue "$Value") { return '<placeholder>' }
    return '<set>'
}

function Hide-ComposeSecrets {
    <# Replace secret-looking environment values in a parsed `compose config --format json`; returns the object. #>
    param($Config)
    foreach ($svc in @($Config.services.PSObject.Properties)) {
        $env = $svc.Value.environment
        if (-not $env) { continue }
        foreach ($p in @($env.PSObject.Properties)) {
            if ($p.Name -match $script:SecretNamePattern) { $p.Value = Get-PresenceLabel $p.Value }
            elseif ("$($p.Value)" -match '(?i)(password|pwd)\s*=') { $p.Value = "$($p.Value)" -replace '(?i)((?:password|pwd)\s*=)[^;]*', '$1<hidden>' }
        }
    }
    return $Config
}

function Show-ComposeRendered {
    <# config -Render and env: the stack's compose config as compose renders it with stack.ps1's environment. #>
    param([hashtable]$Entry, [hashtable]$EnvMap, [string[]]$Base, [string]$Act)
    Push-Location $Entry.RepoRoot
    try { $json = Invoke-WithProcessEnv -Env $EnvMap -Script { & docker @Base config --format json 2>&1 } }
    finally { Pop-Location }
    if ($LASTEXITCODE -ne 0) { Write-Host ($json | Out-String) -ForegroundColor Red; $script:Rc = 1; return }
    $cfg = Hide-ComposeSecrets (($json | Out-String) | ConvertFrom-Json)
    if ($Act -eq 'config') { $cfg | ConvertTo-Json -Depth 30 | Write-Output; $script:Rc = 0; return }

    # env: one row per variable and service, configured vs running, never values.
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($svc in @($cfg.services.PSObject.Properties)) {
        if ($Service -and $svc.Name -ne $Service) { continue }
        $configured = @{}
        if ($svc.Value.environment) { foreach ($p in $svc.Value.environment.PSObject.Properties) { $configured[$p.Name] = $p.Value } }
        $running = $null
        Push-Location $Entry.RepoRoot
        try { $cid = Invoke-WithProcessEnv -Env $EnvMap -Script { & docker @Base ps -q $svc.Name 2>$null | Select-Object -First 1 } }
        finally { Pop-Location }
        if ($cid) {
            $running = @{}
            foreach ($line in @((& docker inspect $cid | ConvertFrom-Json)[0].Config.Env)) {
                $i = "$line".IndexOf('='); if ($i -gt 0) { $running["$line".Substring(0, $i)] = "$line".Substring($i + 1) }
            }
        }
        $names = @($configured.Keys) + @(if ($running) { $running.Keys | Where-Object { $configured.ContainsKey($_) -or $_ -notmatch '^(PATH|HOME|HOSTNAME|LANG|TERM)$' } })
        foreach ($n in ($names | Sort-Object -Unique)) {
            $cv = if ($configured.ContainsKey($n)) { $configured[$n] } else { $null }
            $rows.Add([pscustomobject]@{
                    Service  = $svc.Name
                    Variable = $n
                    Config   = if ($configured.ContainsKey($n)) { if ("$cv" -match '^<(set|empty|placeholder)>$') { $cv } else { Get-PresenceLabel $cv } } else { '-' }
                    Running  = if (-not $running) { '(not running)' } elseif ($running.ContainsKey($n)) { Get-PresenceLabel $running[$n] } else { '-' }
                })
        }
    }
    $rows | Format-Table -AutoSize | Out-Host
    $script:Rc = 0
}

function Invoke-ComposeStack {
    param([hashtable]$Entry, [string]$Act)
    $envMap = Get-StackEnvironment -Entry $Entry -Root $Root
    if ($Act -eq 'model') { Initialize-StackDirs -Entry $Entry; Invoke-ModelAction -Entry $Entry -EnvMap $envMap; return }
    if ($Act -eq 'env' -or ($Act -eq 'config' -and $Render)) {
        $b = Get-StackComposeBaseArgs -Entry $Entry -ExtraProfiles $Profile -Root $Root -EnvMap $envMap
        Show-ComposeRendered -Entry $Entry -EnvMap $envMap -Base $b -Act $Act; return
    }
    # `build` needs no run-time secrets, so a dev box can build images for publishing without them.
    if (@('up', 'rebuild', 'restart', 'config') -contains $Act) { Assert-StackReady -Entry $Entry -EnvMap $envMap }
    # -WhatIf (up only) changes nothing: no folders, no network.
    if (-not $WhatIf) {
        Initialize-StackDirs -Entry $Entry
        if (@('up', 'rebuild', 'restart') -contains $Act) { Confirm-BackendNetwork -EnvMap $envMap }
    }
    $base =Get-StackComposeBaseArgs -Entry $Entry -ExtraProfiles $Profile -Root $Root -EnvMap $envMap
    $svc = if ($Service) { $Service } elseif ($Entry.DefaultService) { $Entry.DefaultService } else { '' }
    if (-not $svc -and @('exec', 'shell') -contains $Act) {
        # No -Service and no DefaultService: a single-service stack is unambiguous; otherwise name the choices.
        Push-Location $Entry.RepoRoot
        try { $services = @(Invoke-WithProcessEnv -Env $envMap -Script { & docker @base config --services }) }
        finally { Pop-Location }
        if ($services.Count -eq 1) { $svc = $services[0] }
        else { throw "$Act needs -Service: $($Entry.Key) has no DefaultService and $($services.Count) services ($($services -join ', '))." }
    }
    # -Service on up/restart/rebuild acts on that one service only (--no-deps; no --remove-orphans, which would
    # judge the rest of the stack), e.g. recreating a sidecar after its bind-mounted script changed.
    $one = if ($Service) { @('--no-deps', $Service) } else { @('--remove-orphans') }
    $runs = @(switch ($Act) {
        'up' { , (@('up', '-d') + $(if ($WhatIf) { @('--dry-run') } else { @() }) + $one) }
        # down -Service removes only that service's container; plain down takes the whole stack down.
        'down' { if ($Service) { @(@('stop', $Service), @('rm', '-f', $Service)) } else { , @('down') } }
        'restart' { , (@('up', '-d', '--force-recreate') + $one) }
        'rebuild' { @((@('build', '--pull') + $(if ($Service) { @($Service) } else { @() })), (@('up', '-d', '--force-recreate') + $one)) }
        'build' { , @('build') }
        'pull' { , @('pull', '--ignore-buildable') }
        'logs' { , (@('logs') + (Get-LogsOptions) + $(if ($Service) { @($Service) } else { @() })) }
        'ps' { , @('ps') }
        'status' { , @('ps') }
        'config' { , @('config', '--quiet') }
        'exec' {
            if (-not $Rest.Count) { throw 'exec needs a command: stack.ps1 <stack> exec [-Service s] -- <cmd...>' }
            , (@('exec', $svc) + $Rest)
        }
        'shell' {
            , @('exec', $svc, 'sh', '-c', 'command -v bash >/dev/null && exec bash || exec sh')
        }
        default { throw "Action '$Act' is not supported for compose stack $($Entry.Key)" }
    })
    $code = 0
    Push-Location $Entry.RepoRoot
    try {
        Invoke-WithProcessEnv -Env $envMap -Script {
            if ($Act -eq 'pull') {
                $registryServices = Get-RegistryBuildServices -Base $base
                if ($registryServices.Count) { $runs += , (@('pull') + $registryServices) }
            }
            if (@('restart', 'rebuild', 'down') -contains $Act) {
                Save-StackConsoleLog -Base $base -Dir $envMap.STACK_LOGS_DIR -Stack $Entry.Key -Act $Act
            }
            foreach ($r in $runs) {
                Invoke-Docker -Arguments (@($base) + @($r)); $script:lastCode = $script:Rc
                if ($script:lastCode -ne 0) { break }
            }
        }
        $code = $script:lastCode
    }
    finally { Pop-Location }
    if ($WhatIf) { Write-Host "  preview only: nothing was created, recreated or started." -ForegroundColor DarkGray }
    elseif ($code -eq 0 -and @('up', 'restart', 'rebuild', 'status') -contains $Act -and $Entry.HealthUrl) {
        if ($Act -ne 'status') { Start-Sleep -Seconds 3 }   # PROVISIONAL: lets the containers start before the first health probe
        $null = Test-StackHealth -Entry $Entry -EnvMap $envMap
    }
    $script:Rc = $code
}

function Save-StackConsoleLog {
    <#
      Save the stack's container console logs to Logs/<stack>/ before an action that removes the containers
      (restart and rebuild recreate them, down removes them), so the log of the run being replaced survives.
      Keeps the newest 20 such files per stack. Does nothing when the stack has no containers.
      A stack may chown its log folder to a container user (viking-identity's init does), so when Logs/<stack>/ is not
      writable the file goes to Logs/<stack>-console/; if that fails too, it warns and the action goes on.
    #>
    param([string[]]$Base, [string]$Dir, [string]$Stack, [string]$Act)
    if (-not $Dir) { return }
    $ids = @(& docker @Base ps -a -q 2>$null)
    if (-not $ids.Count) { return }
    $name = '{0}-before-{1}-{2:yyyyMMdd-HHmmss}.log' -f $Stack, $Act, (Get-Date)
    foreach ($d in @($Dir, (Join-Path (Split-Path -Parent $Dir) "$Stack-console"))) {
        try {
            New-Item -ItemType Directory -Force -Path $d -ErrorAction Stop | Out-Null
            $file = Join-Path $d $name
            & docker @Base logs --no-color --timestamps 2>&1 | Out-File -LiteralPath $file -Encoding utf8 -ErrorAction Stop
            Write-Host "  saved console logs to $file" -ForegroundColor DarkGray
            Get-ChildItem -LiteralPath $d -Filter "$Stack-before-*.log" | Sort-Object LastWriteTime -Descending |
                Select-Object -Skip 20 | Remove-Item -Force -ErrorAction SilentlyContinue   # PROVISIONAL: keep the newest 20 saved logs per stack
            return
        }
        catch { Write-Host "  [WARN] cannot save console logs in ${d}: $($_.Exception.Message)" -ForegroundColor Yellow }
    }
    Write-Host '  [WARN] console logs not saved; continuing' -ForegroundColor Yellow
}

function Invoke-PwshScript {
    param([string]$Path, [string[]]$Arguments, [hashtable]$EnvMap)
    $pwsh = (Get-Process -Id $PID).Path
    Write-Host ("pwsh -File $Path " + ($Arguments -join ' ')) -ForegroundColor DarkGray
    Invoke-WithProcessEnv -Env $EnvMap -Script { & $pwsh -NoLogo -NoProfile -File $Path @Arguments; $script:lastCode = $LASTEXITCODE }
    $script:Rc = $script:lastCode
}

function Test-ContainerState {
    param([string]$Name)
    $s = & docker inspect -f '{{.State.Status}}' $Name 2>$null
    if ($LASTEXITCODE -ne 0) { return 'absent' }
    return "$s".Trim()
}

function Remove-ScriptContainer {
    # Stop gracefully before removing: 'rm -f' SIGKILLs at once, and a nornir-build container with ~130
    # processes, GPU contexts and CIFS mounts took ~5 s longer to exit than dockerd waits, so the first
    # rm failed with 'did not receive an exit event' on every rebuild (srv, 2026-11).
    param([string]$Name)
    if ((Test-ContainerState $Name) -eq 'absent') { return }
    Invoke-Docker -Arguments @('stop', '-t', '30', $Name)
    Invoke-Docker -Arguments @('rm', '-f', $Name)
}

function Invoke-ScriptStack {
    param([hashtable]$Entry, [string]$Act)
    # A script stack acts on all of its containers: refuse -Service rather than ignore it (down would take everything).
    if ($Service -and @('up', 'down', 'restart', 'rebuild') -contains $Act) {
        throw "$($Entry.Key) is a script stack: -Service does not apply to $Act, which acts on the whole stack. Nothing was run."
    }
    $envMap = Get-StackEnvironment -Entry $Entry -Root $Root
    Initialize-StackDirs -Entry $Entry
    $scriptPath = if ($Entry.Script) { Join-DockerHostPath $Entry.RepoRoot $Entry.Script } else { $null }
    $hasArgs = $Entry.ActionArgs -and $Entry.ActionArgs.ContainsKey($Act)
    $name = $Entry.Container

    if ($name -and $Act -eq 'up') {
        $state = Test-ContainerState $name
        if ($state -eq 'running') { Write-Host "$name is already running (use restart or shell)."; $script:Rc = 0; return }
        if ($state -ne 'absent') { Invoke-Docker -Arguments @('start', $name); return }
    }
    if ($name -and $Act -eq 'shell' -and (Test-ContainerState $name) -eq 'running') {
        Invoke-Docker -Arguments @('exec', '-it', $name, 'bash'); return
    }
    if ($name -and $Act -eq 'restart') {
        if ((Test-ContainerState $name) -eq 'absent') { $Act = 'up' } else { Invoke-Docker -Arguments @('restart', $name); return }
        $hasArgs = $Entry.ActionArgs.ContainsKey($Act)
    }
    if ($name -and $Act -eq 'rebuild') {
        Remove-ScriptContainer $name
        $Act = 'up'; $hasArgs = $true
    }
    if ($hasArgs) {
        if (@('up', 'restart', 'rebuild') -contains $Act) { Assert-StackReady -Entry $Entry -EnvMap $envMap }
        Invoke-PwshScript -Path $scriptPath -Arguments (@($Entry.ActionArgs[$Act]) + $Rest) -EnvMap $envMap
        $code = $script:Rc
        if ($code -eq 0 -and $Entry.HealthUrl -and $Act -ne 'down') { $null = Test-StackHealth -Entry $Entry -EnvMap $envMap }
        $script:Rc = $code
        return
    }
    if ($name) {
        switch ($Act) {
            'down' { Remove-ScriptContainer $name; return }
            'logs' { Invoke-Docker -Arguments (@('logs') + (Get-LogsOptions) + @($name)); return }
            { $_ -in 'ps', 'status' } { Invoke-Docker -Arguments @('ps', '-a', '--filter', "name=^/$name$"); return }
            'exec' { Invoke-Docker -Arguments (@('exec', '-it', $name) + $Rest); return }
            'pull' { Invoke-PwshScript -Path (Join-DockerHostPath $Entry.RepoRoot 'nornir-docker/docker-pull.ps1') -Arguments @() -EnvMap $envMap; return }
            'push' { Invoke-PwshScript -Path (Join-DockerHostPath $Entry.RepoRoot 'nornir-docker/docker-push.ps1') -Arguments @() -EnvMap $envMap; return }
        }
    }
    if ($Entry.ComposeProject) {
        $proxy = @{} + $Entry
        $proxy.Engine = 'compose'
        Invoke-ComposeStack -Entry $proxy -Act $Act; return
    }
    throw "Action '$Act' is not supported for script stack $($Entry.Key)"
}

function Invoke-IisStack {
    param([hashtable]$Entry, [string]$Act)
    if (-not (Test-NornirWindowsHost)) { throw "$($Entry.Key) runs on a Windows IIS host; use -Target iis." }
    $envMap = Get-StackEnvironment -Entry $Entry -Root $Root
    if (@('deploy', 'up', 'rebuild') -notcontains $Act) { throw "IIS stack supports: deploy (alias up/rebuild)" }
    Assert-StackReady -Entry $Entry -EnvMap $envMap
    $deploy = Join-DockerHostPath $Entry.RepoRoot $Entry.Deploy
    Invoke-PwshScript -Path $deploy -Arguments $Rest -EnvMap $envMap; return
}

function Invoke-Stack {
    param([string]$Key, [string]$Act)
    $e = Get-Entry $Key
    Write-Host "---- $Key : $Act ----" -ForegroundColor Cyan
    if ($WhatIf -and $e.Engine -ne 'compose') {
        throw "-WhatIf previews compose stacks only; $Key is a $($e.Engine) stack. Nothing was run."
    }
    switch ($e.Engine) {
        'compose' { Invoke-ComposeStack -Entry $e -Act $Act; return }
        'script' { Invoke-ScriptStack -Entry $e -Act $Act; return }
        'iis' { Invoke-IisStack -Entry $e -Act $Act; return }
        default { throw "Stack $Key has unknown Engine '$($e.Engine)'" }
    }
}

#endregion

#region tools

function Show-List {
    $hostStacks = @(($script:HostEnv['NORNIR_DOCKER_HOST_STACKS'] -split '[,\s]+') | Where-Object { $_ })
    $script:Registry.Values | ForEach-Object {
        [pscustomobject]@{
            Stack       = $_.Key
            Engine      = $_.Engine
            ThisHost    = if ($hostStacks -contains $_.Key) { 'yes' } else { '' }
            Description = $_.Description
        }
    } | Format-Table -AutoSize | Out-Host
    Write-Host "Layout root: $($script:Layout.Root)    host.env: $(if (Test-Path $script:Layout.HostEnv) { 'present' } else { 'MISSING' })"
    $script:Rc = 0; return
}

function Show-Targets {
    $t = Import-DockerTargets -Root $Root
    if (-not $t.Count) { Write-Host "No targets file at $($script:Layout.Targets)"; $script:Rc = 0; return }
    $t.GetEnumerator() | Sort-Object Key | ForEach-Object {
        [pscustomobject]@{ Target = $_.Key; Ssh = $_.Value.Ssh; Os = $_.Value.Os; Root = $_.Value.Root; Stacks = (@($_.Value.Stacks) -join ', ') }
    } | Format-Table -AutoSize | Out-Host
    $script:Rc = 0; return
}

function Write-Check {
    param([string]$Status, [string]$Message)
    $color = @{ OK = 'Green'; WARN = 'Yellow'; FAIL = 'Red'; INFO = 'Gray' }[$Status]
    Write-Host ("[{0,-4}] {1}" -f $Status, $Message) -ForegroundColor $color
    if ($Status -eq 'FAIL') { $script:DoctorFailures++ }
}

function Invoke-Doctor {
    $script:DoctorFailures = 0
    Write-Check INFO "host: $([System.Net.Dns]::GetHostName())  os: $([System.Runtime.InteropServices.RuntimeInformation]::OSDescription)  pwsh: $($PSVersionTable.PSVersion)"
    Write-Check INFO "layout root: $($script:Layout.Root)"
    foreach ($d in @('Run', 'Data', 'Certs', 'Work', 'Logs')) {
        $p = $script:Layout[$d]
        if (Test-Path -LiteralPath $p) { Write-Check OK "$d/ exists" } else { Write-Check FAIL "$p missing (run Initialize-DockerHost.ps1)" }
    }
    if (Test-Path -LiteralPath $script:Layout.HostEnv) { Write-Check OK "host.env present" } else { Write-Check FAIL "$($script:Layout.HostEnv) missing (copy host/example.host.env)" }
    # Viking's master branch holds only LICENSE; every viking-* stack is defined on dev.
    $viking = @($script:RegistryReport) | Where-Object { $_.Var -eq 'VIKING_REPO_ROOT_HOST' -and $_.Root -and (Test-Path -LiteralPath $_.Root) } | Select-Object -First 1
    if ($viking -and (Get-Command git -ErrorAction SilentlyContinue)) {
        $branch = "$(& git -C $viking.Root rev-parse --abbrev-ref HEAD 2>$null)".Trim()
        if ($branch -eq 'dev') { Write-Check OK "Viking checkout on dev ($($viking.Root))" }
        else { Write-Check WARN "Viking checkout $($viking.Root) is on '$branch', not dev: git -C '$($viking.Root)' checkout dev" }
    }

    if (Test-OperatorHost) {
        # Operator machine: no stacks here, so no Docker. It needs what deploying to targets needs.
        Write-Check INFO 'operator host (NORNIR_DOCKER_HOST_STACKS=none): checking ssh, git, pwsh and targets only'
        foreach ($tool in 'ssh', 'scp', 'git') {
            if (Get-Command $tool -ErrorAction SilentlyContinue) { Write-Check OK "$tool found" } else { Write-Check FAIL "$tool not found (needed to deploy to targets)" }
        }
        Write-Check OK "pwsh $($PSVersionTable.PSVersion)"   # #Requires -Version 7.2 already refused older ones
        $targets = Import-DockerTargets -Root $Root
        if ($targets.Count) { Write-Check OK "targets: $(($targets.Keys | Sort-Object) -join ', ')" }
        elseif (Test-Path -LiteralPath $script:Layout.Targets) { Write-Check FAIL "$($script:Layout.Targets) has no 'Targets = @{ ... }' table, or it is empty (see host/example.targets.psd1)" }
        else { Write-Check FAIL "no targets file $($script:Layout.Targets) (copy host/example.targets.psd1)" }
        if ($script:DoctorFailures) { Write-Host "$($script:DoctorFailures) problem(s)." -ForegroundColor Red; $script:Rc = 1; return }
        Write-Host 'All checks passed.' -ForegroundColor Green
        $script:Rc = 0; return
    }

    $dv = $null
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
        Write-Check FAIL 'docker CLI not installed (Ubuntu: bootstrap-ubuntu.sh; Windows: Docker Desktop)'
    }
    else {
        $dv = & docker version --format '{{.Server.Version}}' 2>$null
        if ($LASTEXITCODE -eq 0) { Write-Check OK "docker engine $dv" } else { $dv = $null; Write-Check FAIL 'docker engine not reachable (is the service running / are you in the docker group?)' }
        $cv = & docker compose version --short 2>$null
        if ($LASTEXITCODE -eq 0) { Write-Check OK "docker compose $cv" } else { Write-Check FAIL 'docker compose v2 plugin missing' }
    }

    $stacks = @()
    try { $stacks = Get-HostStackKeys } catch { Write-Check FAIL $_.Exception.Message }
    $needsGpu = $false
    $needsTls = $false
    foreach ($k in $stacks) {
        $e = $script:Registry[$k]
        if (-not $e) {
            Write-Check FAIL "stack '$k' in NORNIR_DOCKER_HOST_STACKS is not in any registry"
            Write-Host (Get-StackRegistryHelp -Key $k) -ForegroundColor Yellow
            continue
        }
        if ($e.Gpu -or $k -in 'nornir-build', 'viking-segmentation') { $needsGpu = $true }
        if ($k -like 'viking-*') { $needsTls = $true }
        $envMap = Get-StackEnvironment -Entry $e -Root $Root
        $problems = Test-StackRequired -Entry $e -Env $envMap -Root $Root
        if ($problems.Count) { foreach ($p in $problems) { Write-Check FAIL "[$k] $p" } } else { Write-Check OK "[$k] configuration complete" }
        if ($e.Engine -eq 'compose' -and $dv -and $e.RepoRoot) {
            $base = Get-StackComposeBaseArgs -Entry $e -ExtraProfiles $Profile -Root $Root -EnvMap $envMap
            Push-Location $e.RepoRoot
            try {
                $out = Invoke-WithProcessEnv -Env $envMap -Script { & docker @base config --quiet 2>&1 }
                if ($LASTEXITCODE -eq 0) { Write-Check OK "[$k] compose config valid" } else { Write-Check FAIL "[$k] compose config: $($out | Select-Object -First 3)" }
            }
            finally { Pop-Location }
        }
        if ($e.Script -and $e.RepoRoot) {
            $sp = Join-DockerHostPath $e.RepoRoot $e.Script
            if (Test-Path -LiteralPath $sp) { Write-Check OK "[$k] launcher $($e.Script)" } else { Write-Check FAIL "[$k] launcher missing: $sp" }
        }
    }

    if ($needsGpu) {
        $smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
        if ($smi) {
            $g = & nvidia-smi --query-gpu=name,driver_version --format=csv,noheader 2>$null
            if ($LASTEXITCODE -eq 0) { Write-Check OK "GPU: $($g -join '; ')" } else { Write-Check WARN 'nvidia-smi present but failed' }
        }
        else { Write-Check WARN 'nvidia-smi not on PATH (GPU stacks fall back to CPU or fail)' }
        if ($dv) {
            $rt = (& docker info --format '{{json .Runtimes}}' 2>$null) | Out-String
            if ($rt -match 'nvidia' -or (Test-NornirWindowsHost)) { Write-Check OK 'docker GPU runtime available' }
            else { Write-Check WARN 'nvidia container runtime not registered with docker (install nvidia-container-toolkit; nvidia-ctk runtime configure --runtime=docker)' }
        }
    }

    if ($needsTls) {
        # TLS settings as a Viking stack sees them (a stack's run env may override host.env).
        $envMap = Get-StackEnvironment -Entry $script:Registry[@($stacks | Where-Object { $_ -like 'viking-*' -and $script:Registry.Contains($_) })[0]] -Root $Root
        $names = Get-CertificateHostnames -Env $envMap -Root $Root
        foreach ($c in (Test-DockerHostCertificate -CertsDir $script:Layout.Certs -CertName $envMap['TLS_CERT_NAME'] -Hostnames $names)) {
            Write-Check $c.Status $c.Message
        }
        # A wildcard is a certificate name, not a host: there is nothing to resolve. Public names point at the proxy
        # host, so only a host that runs viking-proxy checks them (a compute host would warn about every name daily).
        if ($stacks -notcontains 'viking-proxy') { Write-Check INFO 'DNS of the public names is checked on the host that runs viking-proxy' }
        foreach ($n in @($names | Where-Object { $stacks -contains 'viking-proxy' -and -not $_.StartsWith('*.') })) {
            try {
                $ips = [System.Net.Dns]::GetHostAddresses($n) | ForEach-Object { $_.IPAddressToString }
                Write-Check OK "DNS $n -> $($ips -join ', ')"
            }
            catch { Write-Check WARN "DNS $n does not resolve yet" }
        }
    }

    if ($stacks -contains 'viking-proxy' -and $script:Registry['viking-proxy']) {
        # Upstreams on other hosts: explicit VIKING_UPSTREAM_*, the compute host's default ports, and models.d maps.
        $envMap = Get-StackEnvironment -Entry $script:Registry['viking-proxy'] -Root $Root
        $upstreams = [System.Collections.Generic.List[string]]::new()
        foreach ($k in $envMap.Keys) { if ($k -like 'VIKING_UPSTREAM_*' -and $envMap[$k]) { $upstreams.Add($envMap[$k]) } }
        if ($envMap['VIKING_COMPUTE_HOST']) {
            foreach ($k in 'SEGMENTATION', 'SEGMENTATIONDEMO') {
                # 40443/40444: the Viking server's published ports (set by its compose files).
                if (-not $envMap["VIKING_UPSTREAM_$k"]) { $upstreams.Add("$($envMap['VIKING_COMPUTE_HOST']):$(if ($k -eq 'SEGMENTATION') { 40443 } else { 40444 })") }
            }
        }
        $mapDir = Join-DockerHostPath (Get-StackDirs -Stack 'viking-proxy' -Root $Root).Data 'models.d'
        foreach ($f in @(Get-ChildItem -LiteralPath $mapDir -Filter '*.map' -File -ErrorAction SilentlyContinue)) {
            foreach ($line in (Get-Content -LiteralPath $f.FullName)) {
                if ($line -match '^\s*[^#\s]\S*\s+(\S+?);') { $upstreams.Add($Matches[1]) }
            }
        }
        # With no IIS host and no explicit upstream, websvc and the default route fall back to host.docker.internal:443,
        # which is the proxy itself: requests loop.
        foreach ($k in 'WEBSVC', 'DEFAULT') {
            if (-not $envMap['VIKING_IIS_HOST'] -and -not $envMap["VIKING_UPSTREAM_$k"]) {
                Write-Check WARN "[viking-proxy] neither VIKING_IIS_HOST nor VIKING_UPSTREAM_$k is set: $($k.ToLower()) falls back to the proxy itself and loops (set VIKING_UPSTREAM_$k, e.g. 127.0.0.1:9 to refuse)"
            }
        }
        # Probe from inside the running proxy whenever there is one: that is what nginx sees (its VLAN on the macvlan
        # overlay, loopback and host.docker.internal as the container resolves them, backend-network names such as
        # segmentation-<prefix>). bash /dev/tcp, because the nginx image has no nc. Without one, from this host.
        $probeIn = if ($dv) {
            # Only this layout's proxy (its run env lies under this -Root): a scratch -Root must not exec into the live one.
            & docker ps --filter 'label=com.docker.compose.service=viking-proxy' --format '{{.Names}}|{{.Label "com.docker.compose.project.environment_file"}}' 2>$null |
                Where-Object { ($_ -split '\|', 2)[1] -like "$($script:Layout.Run)*" } | ForEach-Object { ($_ -split '\|', 2)[0] } | Select-Object -First 1
        }
        if (-not $probeIn -and (($envMap['STACK_COMPOSE_OVERLAYS'] -split ',') -match 'compose\.macvlan\.yaml$')) {
            Write-Check WARN '[viking-proxy] macvlan overlay on, but no running proxy container to probe upstreams from'
        }
        foreach ($u in ($upstreams | Select-Object -Unique)) {
            if ($u -notmatch '^(?<h>[^:]+):(?<p>\d+)$') { continue }
            $h = $Matches.h; $p = [int]$Matches.p
            if ($p -eq 9) { continue }   # port 9 (the discard port, RFC 863), as in 127.0.0.1:9: a deliberate "refuse" upstream
            if (-not $probeIn) {
                if ($h -in 'host.docker.internal', 'localhost') { $h = '127.0.0.1' }
                elseif ($h -notmatch '[.:]' -and $h -ne '127.0.0.1') {
                    # A container name on the backend network resolves only inside Docker.
                    Write-Check WARN "[viking-proxy] upstream $u is a container name; start viking-proxy to probe it"
                    continue
                }
            }
            if ($probeIn) {
                # PROVISIONAL: 3 s upstream probe (also Wait(3000) below and the "within 3 s" messages): a reachable LAN service answers in milliseconds.
                & docker exec $probeIn timeout 3 bash -c "exec 3<>/dev/tcp/$h/$p" 2>$null
                if ($LASTEXITCODE -eq 0) { Write-Check OK "[viking-proxy] upstream $u reachable from $probeIn" }
                else { Write-Check WARN "[viking-proxy] upstream $u did not answer within 3 s from $probeIn (route or ACL on the proxy's network, or the service is down)" }
                continue
            }
            $tcp = [System.Net.Sockets.TcpClient]::new()
            try {
                if ($tcp.ConnectAsync($h, $p).Wait(3000)) { Write-Check OK "[viking-proxy] upstream $u reachable" }
                else { Write-Check WARN "[viking-proxy] upstream $u did not answer within 3 s (route or ACL from this host, or the service is down)" }
            }
            catch { Write-Check WARN "[viking-proxy] upstream $u did not answer ($($_.Exception.GetBaseException().Message)): route or ACL from this host, or the service is down" }
            finally { $tcp.Dispose() }
        }
    }

    if (-not (Test-NornirWindowsHost)) {
        $ufw = Get-Command ufw -ErrorAction SilentlyContinue
        if ($ufw) {
            Write-Check INFO 'ufw present: note Docker-published ports bypass ufw; bind internal ports to 127.0.0.1 or filter in the DOCKER-USER chain.'
        }
        # Segmentation ports published on all host addresses are open to anyone who can route to the host unless
        # DOCKER-USER filters them. Those rules live only in the host's iptables (no backup re-creates them), so check
        # after every rebuild. A macvlan endpoint publishes nothing and is not affected.
        # Every port a segmentation container publishes (model rows take ports from 40445 upward, without a limit).
        $segPorts = @(if ($dv) { & docker ps --format '{{.Names}}|{{.Ports}}' 2>$null | Where-Object { $_ -match '^[^|]*segmentation[^|]*\|' } |
                ForEach-Object { [regex]::Matches("$_", '(?:0\.0\.0\.0|\[::\]|:::):(\d+)->') | ForEach-Object { [int]$_.Groups[1].Value } } |
                Select-Object -Unique })
        if ($segPorts.Count) {
            $chain = & sudo -n iptables -S DOCKER-USER 2>$null
            if ($LASTEXITCODE -ne 0) {
                Write-Check WARN "segmentation ports $($segPorts -join ', ') are published on all addresses; could not read DOCKER-USER (needs sudo): confirm they are filtered"
            }
            else {
                # --dport 40443, --dports 40443,40444 or 40443:40447, and conntrack --ctorigdstport (the form the
                # ports-and-remote-access docs use, matching the port before Docker's DNAT).
                $covered = foreach ($m in [regex]::Matches(($chain -join "`n"), '--(?:dports?|ctorigdstport)\s+(\S+)')) {
                    foreach ($part in ($m.Groups[1].Value -split ',')) {
                        $a, $b = $part -split ':'; if (-not $b) { $b = $a }
                        if ($a -match '^\d+$' -and $b -match '^\d+$') { [int]$a..[int]$b }
                    }
                }
                $open = @($segPorts | Where-Object { $_ -notin @($covered) })
                if ($open.Count) { Write-Check WARN "segmentation ports $($open -join ', ') are published on all addresses and DOCKER-USER has no rule for them" }
                else { Write-Check OK "DOCKER-USER filters segmentation ports $($segPorts -join ', ')" }
            }
        }
        $sshd = if (Get-Command systemctl -ErrorAction SilentlyContinue) { & systemctl is-active ssh 2>$null } else { '' }
        if ("$sshd".Trim() -eq 'active') { Write-Check OK 'sshd active' } else { Write-Check WARN 'sshd not active (remote deploys need it)' }
    }

    $targets = Import-DockerTargets -Root $Root
    if ($targets.Count) { Write-Check INFO "targets: $(($targets.Keys | Sort-Object) -join ', ')" }

    if ($script:DoctorFailures) { Write-Host "$($script:DoctorFailures) problem(s)." -ForegroundColor Red; $script:Rc = 1; return }
    Write-Host 'All checks passed.' -ForegroundColor Green
    $script:Rc = 0; return
}

function Invoke-Prune {
    $work = $script:Layout.Work
    $legacy = Join-DockerHostPath $script:Layout.Root 'mounted-configs'
    $inUse = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $ids = & docker ps -q 2>$null
    foreach ($id in $ids) {
        $src = & docker inspect -f '{{range .Mounts}}{{.Source}}|{{end}}' $id 2>$null
        foreach ($s in ("$src" -split '\|')) { if ($s) { [void]$inUse.Add(($s -replace '\\', '/').TrimEnd('/')) } }
    }
    $cutoff = (Get-Date).AddDays(-$Days)
    $cands = foreach ($parent in @($work, $legacy)) {
        if (-not (Test-Path -LiteralPath $parent)) { continue }
        Get-ChildItem -LiteralPath $parent -Directory | Where-Object { $_.Name -like 'nornir-build-*' -and $_.LastWriteTime -lt $cutoff }
    }
    $n = 0
    foreach ($d in $cands) {
        $norm = ($d.FullName -replace '\\', '/').TrimEnd('/')
        if ($inUse.Contains($norm)) { Write-Host "  keep (mounted): $($d.FullName)"; continue }
        if ($Force) { Remove-Item -LiteralPath $d.FullName -Recurse -Force; Write-Host "  removed $($d.FullName)" }
        else { Write-Host "  would remove $($d.FullName)  ($($d.LastWriteTime.ToString('yyyy-MM-dd')))" }
        $n++
    }
    if (-not $Force -and $n) { Write-Host "$n folder(s) older than $Days days. Re-run with -Force to delete." }
    if (-not $n) { Write-Host "Nothing older than $Days days." }
    $script:Rc = 0; return
}

function Show-StackSecrets {
    <#
    .SYNOPSIS
      secrets list [<stack>]: key names with set / empty / placeholder, never values. Without a stack: the host
      secrets.env and each stack in NORNIR_DOCKER_HOST_STACKS. Keys the stack requires but no file sets are listed
      as missing.
    #>
    $keys = if ($Rest.Count) { @($Rest[0] -split ',') } else { @(try { Get-HostStackKeys } catch { @() }) }
    $rows = [System.Collections.Generic.List[object]]::new()
    $hostFile = (Get-DockerHostLayout -Root $Root).HostSecretsEnv
    foreach ($kv in (Read-NornirDotEnvFile $hostFile).GetEnumerator()) {
        $rows.Add([pscustomobject]@{ Scope = 'host'; Key = $kv.Key; State = (Get-PresenceLabel $kv.Value).Trim('<>'); File = $hostFile })
    }
    foreach ($k in $keys) {
        $e = $script:Registry[$k]
        if (-not $e) { Write-Warning "stack '$k' is not in any registry"; continue }
        $dirs = Get-StackDirs -Stack $k -Root $Root
        $seen = @{}
        foreach ($f in @($dirs.SecretsEnv, $dirs.RunEnv)) {
            foreach ($kv in (Read-NornirDotEnvFile $f).GetEnumerator()) {
                # The run env holds settings too: list only its secret-looking keys.
                if ($f -eq $dirs.RunEnv -and $kv.Key -notmatch $script:SecretNamePattern) { continue }
                if ($seen.ContainsKey($kv.Key)) { continue }
                $seen[$kv.Key] = $true
                $rows.Add([pscustomobject]@{ Scope = $k; Key = $kv.Key; State = (Get-PresenceLabel $kv.Value).Trim('<>'); File = $f })
            }
        }
        $envMap = Get-StackEnvironment -Entry $e -Root $Root
        foreach ($r in @(@($e.Required) + @($e.GeneratedSecrets) | Where-Object { $_ -and $_ -match $script:SecretNamePattern } | Select-Object -Unique)) {
            if (-not $seen.ContainsKey($r) -and -not $envMap.ContainsKey($r)) {
                $rows.Add([pscustomobject]@{ Scope = $k; Key = $r; State = 'missing'; File = '(required, in no file)' })
            }
        }
    }
    if ($rows.Count) { $rows | Format-Table -AutoSize | Out-Host }
    else { Write-Host "No secret keys in $hostFile or the secrets files of: $($keys -join ', ')" }
    $script:Rc = 0
}

function New-StackSecrets {
    $key = if ($Rest.Count) { $Rest[0] } else { throw 'secrets new <stack>' }
    $e = Get-Entry $key
    $envMap = Get-StackEnvironment -Entry $e -Root $Root
    $dirs = Get-StackDirs -Stack $key -Root $Root
    if (-not (Test-Path -LiteralPath $dirs.Secrets)) { $null = New-Item -ItemType Directory -Force -Path $dirs.Secrets }
    # Candidates: Required/GeneratedSecrets keys, keys still holding a REPLACE_WITH_GENERATED placeholder
    # in the stack's env files, and any keys named on the command line (secrets new <stack> KEY ...).
    # Empty optional keys are left alone: for several clients an empty secret means "disabled".
    $placeholders = foreach ($p in @($dirs.RunEnv, $dirs.SecretsEnv)) {
        (Read-NornirDotEnvFile $p).GetEnumerator() | Where-Object { $_.Value -match 'REPLACE_WITH_GENERATED' } | ForEach-Object { $_.Key }
    }
    $explicit = @($Rest | Select-Object -Skip 1)
    $want = @(@($e.Required) + @($e.GeneratedSecrets) | Where-Object { $_ -and $_ -match '(SECRET|TOKEN|PASSWORD)$' }) + @($placeholders) + $explicit | Where-Object { $_ } | Select-Object -Unique
    # Shared client secrets (issued by viking-identity, read by another stack under the same name) go in the
    # machine-wide Run/_host/secrets/secrets.env, which every stack's environment already merges; each
    # consumer's compose names only its own under environment:. Other secrets stay with the stack.
    $hostSecrets = (Get-DockerHostLayout -Root $Root).HostSecretsEnv
    $pending = [ordered]@{ $dirs.SecretsEnv = [System.Collections.Generic.List[string]]::new(); $hostSecrets = [System.Collections.Generic.List[string]]::new() }
    foreach ($k in $want) {
        if (-not (Test-PlaceholderValue $envMap[$k])) { Write-Host "  $k already set; keeping"; continue }
        if ($k -match '^SQL_SERVER_PASSWORD$|ConnectionStrings') { Write-Host "  $k is an existing account's password: set it by hand" -ForegroundColor Yellow; continue }
        $bytes = [byte[]]::new(32)
        [System.Security.Cryptography.RandomNumberGenerator]::Fill($bytes)
        $v = [Convert]::ToBase64String($bytes).TrimEnd('=') -replace '\+', '-' -replace '/', '_'
        if ($k -match 'PASSWORD$') { $v = "Aa1!$v" }  # satisfy SQL Server complexity rules
        if (Test-SharedClientSecretName $k) {
            if (Set-EnvFileValue -Path $hostSecrets -Key $k -Value $v) { Write-Host "  generated $k (host secrets.env)" }
            else { $pending[$hostSecrets].Add("$k=$v"); Write-Host "  generated $k (host secrets.env)" }
            continue
        }
        # Replace the placeholder where it lives; otherwise add it to the stack's secrets.env.
        if (Set-EnvFileValue -Path $dirs.SecretsEnv -Key $k -Value $v) { Write-Host "  generated $k (secrets.env)" }
        elseif (Set-EnvFileValue -Path $dirs.RunEnv -Key $k -Value $v) { Write-Host "  generated $k ($($key).run.env)" }
        else { $pending[$dirs.SecretsEnv].Add("$k=$v"); Write-Host "  generated $k (secrets.env)" }
    }
    $wrote = $false
    foreach ($path in $pending.Keys) {
        if (-not $pending[$path].Count) { continue }
        Add-SecretLines -Path $path -Lines $pending[$path] -Origin "stack.ps1 secrets new $key"
        Write-Host "Wrote $path."
        $wrote = $true
    }
    if (-not $wrote) { Write-Host 'No empty *_SECRET / *_TOKEN / *_PASSWORD keys to generate.' }
    Write-Host '  Shared client secrets (VIKING_*_CLIENT_SECRET) are in this host''s Run/_host/secrets/secrets.env. A consumer on another host: stack.ps1 secrets copy <KEY> -From <target> -To <target>.'
    $script:Rc = 0; return
}

function Test-SharedClientSecretName {
    <#
    .SYNOPSIS
      True for a client secret shared between viking-identity and its consumer (VIKING_<CLIENT>_CLIENT_SECRET).
    #>
    param([Parameter(Mandatory)][string]$Key)
    return $Key -cmatch '^VIKING_[A-Z0-9_]+_CLIENT_SECRET$'
}

function Add-SecretLines {
    <#
    .SYNOPSIS
      Append KEY=value lines to a secrets env file, creating it (with a header and its folder) if needed;
      mode 600 on Linux.
    #>
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string[]]$Lines, [string]$Origin = 'stack.ps1')
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Force -Path $dir }
    $header = if (Test-Path -LiteralPath $Path) { @() } else { @("# Generated by $Origin on $(Get-Date -Format s). Not in git.") }
    Add-Content -LiteralPath $Path -Value (@($header) + $Lines) -Encoding utf8
    if (-not (Test-NornirWindowsHost)) { & chmod 600 $Path }
}

function Copy-SharedSecret {
    <#
    .SYNOPSIS
      secrets copy <KEY> -From <target> -To <target>: copy one shared client secret between hosts' host secrets.env.

    .DESCRIPTION
      Reads KEY from the source host's Run/_host/secrets/secrets.env and writes it to the destination host's
      (replacing an existing value), over the same SSH targets as -Target. 'local' names this machine. Only
      VIKING_*_CLIENT_SECRET keys are accepted, and the value is never printed.
    #>
    $k = if ($Rest.Count) { $Rest[0] } else { throw 'secrets copy <KEY> -From <target> -To <target>' }
    if (-not (Test-SharedClientSecretName $k)) { throw "secrets copy only moves shared client secrets (VIKING_<CLIENT>_CLIENT_SECRET); '$k' is not one." }
    if (-not $From -or -not $To) { throw 'secrets copy needs -From <target> and -To <target> (use local for this machine).' }
    if ($From -eq $To) { throw '-From and -To are the same target.' }
    $v = if ($From -eq 'local') { (Read-HostEnv -Root $Root)[$k] } else { Invoke-TargetSecretRead -Target $From -Key $k }
    if (Test-PlaceholderValue $v) {
        # Only keys viking-identity generates can be made with `secrets new`; others (e.g. the annotation server's
        # copy of Identity's API secret) are set by hand, and a fresh value would break the pairing.
        $idEntry = $script:Registry['viking-identity']
        $generated = $idEntry -and ($k -in @(@($idEntry.Required) + @($idEntry.GeneratedSecrets)))
        $hint = if ($generated) { 'run stack.ps1 secrets new viking-identity there first' } else { "set it by hand in $From's Run/_host/secrets/secrets.env; viking-identity does not generate it" }
        throw "$k is not set on $From ($hint)."
    }
    if ($To -eq 'local') {
        $path = (Get-DockerHostLayout -Root $Root).HostSecretsEnv
        if (-not (Set-EnvFileValue -Path $path -Key $k -Value $v)) { Add-SecretLines -Path $path -Lines @("$k=$v") -Origin "stack.ps1 secrets copy from $From" }
    }
    else { Invoke-TargetSecretWrite -Target $To -Key $k -Value $v -Origin $From }
    Write-Host "Copied $k from $From to $To (host secrets.env). Restart the consuming stack on $To to pick it up."
    $script:Rc = 0; return
}

function Get-SecretTarget {
    param([Parameter(Mandatory)][string]$Name)
    $t = (Import-DockerTargets -Root $Root)[$Name]
    if (-not $t) { throw "Unknown target '$Name' in $($script:Layout.Targets) (use local for this machine)." }
    return $t
}

function Invoke-TargetSecretRead {
    <# Read one shared client secret from a target's host secrets.env over SSH (internal: secrets export-shared). #>
    param([Parameter(Mandatory)][string]$Target, [Parameter(Mandatory)][string]$Key)
    $t = Get-SecretTarget $Target
    $cmd = Get-RemotePwshCommand -Target $t -StackArgs @('secrets', 'export-shared', $Key)
    $out = & ssh @(@($t.SshOptions) | Where-Object { $_ }) $t.Ssh $cmd
    if ($LASTEXITCODE -ne 0) { throw "Reading $Key from $Target failed (exit $LASTEXITCODE)." }
    $line = @($out) | Where-Object { "$_".StartsWith("$Key=") } | Select-Object -Last 1
    if (-not $line) { throw "$Target returned no value for $Key." }
    return $line.Substring($Key.Length + 1).Trim()
}

function Invoke-TargetSecretWrite {
    <# Write one shared client secret into a target's host secrets.env over SSH, the value on stdin (internal: secrets import-shared). #>
    param([Parameter(Mandatory)][string]$Target, [Parameter(Mandatory)][string]$Key, [Parameter(Mandatory)][string]$Value, [string]$Origin = '')
    $t = Get-SecretTarget $Target
    $cmd = Get-RemotePwshCommand -Target $t -StackArgs @('secrets', 'import-shared', $Key, '-From', $Origin)
    $Value | & ssh @(@($t.SshOptions) | Where-Object { $_ }) $t.Ssh $cmd
    if ($LASTEXITCODE -ne 0) { throw "Writing $Key to $Target failed (exit $LASTEXITCODE)." }
}

function Invoke-SharedSecretTransfer {
    <#
    .SYNOPSIS
      Internal ends of secrets copy, run on a target over SSH: export-shared prints one shared client secret from
      this host's secrets.env; import-shared reads one value from stdin and writes it there.
    #>
    $k = if ($Rest.Count) { $Rest[0] } else { throw "secrets $Action <KEY>" }
    if (-not (Test-SharedClientSecretName $k)) { throw "'$k' is not a shared client secret (VIKING_<CLIENT>_CLIENT_SECRET)." }
    $path = $script:Layout.HostSecretsEnv
    if ($Action -eq 'export-shared') {
        $v = (Read-HostEnv -Root $Root)[$k]
        if (Test-PlaceholderValue $v) { throw "$k is not set in $path." }
        # pwsh -File sends warnings to stdout too, so the reader picks out this KEY=value line.
        [Console]::Out.WriteLine("$k=$v")
    }
    else {
        $v = ([Console]::In.ReadToEnd()).Trim()
        if (Test-PlaceholderValue $v) { throw "No value for $k on stdin." }
        if (-not (Set-EnvFileValue -Path $path -Key $k -Value $v)) { Add-SecretLines -Path $path -Lines @("$k=$v") -Origin "stack.ps1 secrets copy from $From" }
        elseif (-not (Test-NornirWindowsHost)) { & chmod 600 $path }
    }
    $script:Rc = 0; return
}

function Invoke-CertsTool {
    $act = if ($Action) { $Action } else { 'status' }
    $envMap = Read-HostEnv -Root $Root
    $hostStacks = @(($envMap['NORNIR_DOCKER_HOST_STACKS'] -split '[,\s]+') | Where-Object { $_ })
    $certsEntry = $script:Registry['viking-certs']
    if ($certsEntry) { $envMap = Get-StackEnvironment -Entry $certsEntry -Root $Root }
    elseif (-not $envMap['TLS_CERT_NAME'] -and $envMap['VIKING_DOMAIN']) { $envMap['TLS_CERT_NAME'] = $envMap['VIKING_DOMAIN'] }
    $certName = $envMap['TLS_CERT_NAME']
    if (-not $certName) { throw 'TLS_CERT_NAME (or VIKING_DOMAIN) must be set in host.env' }
    $names = Get-CertificateHostnames -Env $envMap -Root $Root
    switch ($act) {
        'status' {
            foreach ($c in (Test-DockerHostCertificate -CertsDir $script:Layout.Certs -CertName $certName -Hostnames $names)) { Write-Check $c.Status $c.Message }
            $script:Rc = 0; return
        }
        'manual' {
            $c = if ($Cert) { $Cert } elseif ($Rest.Count -gt 0) { $Rest[0] } else { throw 'certs manual -Cert <cert.pem> -Key <key.pem> [-Chain <chain.pem>]' }
            $k = if ($Key) { $Key } elseif ($Rest.Count -gt 1) { $Rest[1] } else { throw 'certs manual needs -Key' }
            $ch = if ($Chain) { $Chain } elseif ($Rest.Count -gt 2) { $Rest[2] } else { '' }
            Install-DockerHostCertificate -CertsDir $script:Layout.Certs -CertName $certName -CertPath $c -KeyPath $k -ChainPath $ch -Hostnames $names -PfxPassword $PfxPassword -KeyGid "$($envMap['TLS_KEY_GID'])" -Force:$Force
            # On a Windows (dev-box) host the labelled containers include production servers (RC1/RC2 gRPC), so
            # list them and leave the restart to an explicit `certs reload`.
            Restart-TlsReloadContainers -CertDir (Join-Path $script:Layout.Certs $certName) -ListOnly:(Test-NornirWindowsHost); return
        }
        { $_ -in 'letsencrypt', 'acme-eab', 'reissue' } {
            if (-not $certsEntry) { throw 'viking-certs stack not found (set VIKING_REPO_ROOT_HOST in host.env)' }
            # reissue: a new private key and certificate now, from the host's configured issuer; the renewer backs up
            # the published files, publishes the new pair, then revokes the old certificate (Viking 5982a2f84).
            $reissue = $act -eq 'reissue'
            if ($reissue) {
                $act = "$($envMap['TLS_MODE'])".Trim()
                if (-not $act -or $act -eq 'manual') {
                    throw "certs reissue needs TLS_MODE letsencrypt, acme-eab or dns-cloudflare in host.env (it is '$act'). For a manual certificate, get a new key and certificate from the issuer and use certs manual."
                }
            }
            $envMap['TLS_MODE'] = $act
            $base = Get-StackComposeBaseArgs -Entry $certsEntry -Root $Root -EnvMap $envMap
            Push-Location $certsEntry.RepoRoot
            try {
                $svc = if ($certsEntry.DefaultService) { $certsEntry.DefaultService } else {
                    (Invoke-WithProcessEnv -Env $envMap -Script { & docker @base config --services } | Select-Object -First 1)
                }
                $code = 0
                if ($reissue) {
                    # An image older than Viking 5982a2f84 ignores TLS_REISSUE: it would run a normal renewal, revoke
                    # nothing and still exit 0. Refuse before touching the certificate.
                    $null = Invoke-WithProcessEnv -Env $envMap -Script {
                        & docker @base run --rm --no-deps --entrypoint grep $svc -q TLS_REISSUE /opt/identity-certbot/renew-loop.sh 2>&1
                    }
                    if ($LASTEXITCODE -ne 0) {
                        throw "The viking-certs image on this host does not support reissue (no TLS_REISSUE in renew-loop.sh). Rebuild it from Viking dev 5982a2f84 or later (stack.ps1 viking-certs rebuild), then retry."
                    }
                }
                Invoke-WithProcessEnv -Env $envMap -Script {
                    $flags = @('-e', "TLS_MODE=$act") + $(if ($reissue) { @('-e', 'TLS_REISSUE=1') } else { @() })
                    Invoke-Docker -Arguments (@($base) + @('run', '--rm') + $flags + @($svc, '--once')); $script:lastCode = $script:Rc
                    if ($script:lastCode -eq 0) { Invoke-Docker -Arguments (@($base) + @('up', '-d')); $script:lastCode = $script:Rc }
                }
                $code = $script:lastCode
            }
            finally { Pop-Location }
            if ($code -eq 0 -and $reissue) {
                Write-Host "Reissued with a new key ($act); the old certificate was revoked unless the log says the issuer refused. Previous files: Certs/<name>/previous-<stamp>/. Push it to the other hosts: stack.ps1 certs push (from the dev box: stack.ps1 certs push -From <this target>)." -ForegroundColor Yellow
            }
            elseif ($code -eq 0) {
                Write-Host "TLS_MODE=$act issued. Set TLS_MODE=$act in host.env so the renewer keeps using it." -ForegroundColor Yellow
            }
            $script:Rc = $code
            return
        }
        'reload' { Restart-TlsReloadContainers; return }
        'push' {
            $targets = Import-DockerTargets -Root $Root
            $dest = if ($Target) { @($Target -split ',') } else { @($targets.Keys | Where-Object { $targets[$_].CertPush }) }
            if (-not $dest.Count) { throw 'certs push: pass -Target <name> or set CertPush = $true on targets in targets.psd1' }
            $pushDir = $script:Layout.Certs
            $relay = ''
            try {
                if ($From) {
                    # Run from the dev box: fetch the current cert from the issuing host (usually web) first. Unless this
                    # machine already holds that certificate (it serves it), relay it through a private temp folder that
                    # is removed afterwards, so no copy of the private key stays here.
                    $src = $targets[$From]
                    if (-not $src) { throw "certs push -From: unknown target '$From'" }
                    if (-not (Test-Path -LiteralPath (Join-Path (Join-Path $pushDir $certName) 'privkey.pem'))) {
                        $relay = Join-Path ([System.IO.Path]::GetTempPath()) "certs-relay-$([guid]::NewGuid().ToString('N'))"
                        $null = New-Item -ItemType Directory -Path $relay
                        if (-not (Test-NornirWindowsHost)) { & chmod 700 $relay }
                        $pushDir = $relay
                    }
                    Receive-DockerHostCertificate -Target $src -Name $From -CertsDir $pushDir -CertName $certName
                    $dest = @($dest | Where-Object { $_ -ne $From })
                }
                foreach ($n in $dest) {
                    Send-DockerHostCertificate -Target $targets[$n] -Name $n -CertsDir $pushDir -CertName $certName
                }
            }
            finally {
                if ($relay) { Remove-Item -LiteralPath $relay -Recurse -Force -ErrorAction SilentlyContinue }
            }
            $script:Rc = 0; return
        }
        'install-iis' {
            if (-not (Test-NornirWindowsHost)) { throw 'install-iis runs on the IIS host: stack.ps1 certs install-iis -Target iis' }
            $viking = Get-RepoRootFromEnv -VarName 'VIKING_REPO_ROOT_HOST' -HostEnv $envMap
            $installer = Join-DockerHostPath $viking 'deploy/Install-IisCertificate.ps1'
            $pfx = Join-DockerHostPath $script:Layout.Certs $certName 'cert.pfx'
            $hostHeader = $envMap['VIKING_HOSTNAME_WEBSVC']
            Invoke-PwshScript -Path $installer -Arguments @('-PfxPath', $pfx, '-HostHeader', $hostHeader) -EnvMap @{}; return
        }
        default { throw "certs actions: status, manual, letsencrypt, acme-eab, reissue, push, reload, install-iis" }
    }
}

#endregion

$script:Bound = $PSBoundParameters

# Accept both `stack.ps1 <stack> <action>` and `stack.ps1 <action> <stack>`.
if ($StackActions -contains $Stack -and $Action -and ($script:Registry.Contains($Action) -or $Action -eq 'all')) {
    $Stack, $Action = $Action, $Stack
}

# `exec -- <cmd>` (and remote forwarding, which adds `--`): the separator reaches $Rest literally; drop it.
if ($Rest.Count -and $Rest[0] -eq '--') { $Rest = @($Rest | Select-Object -Skip 1) }

# Unknown options land in $Rest (ValueFromRemainingArguments) and used to be forwarded or ignored, so
# `up -Target web -Confirm` ran a real deploy. Refuse before anything runs (-Sync, remote, local).
# -WhatIf is a real switch now (up on compose stacks), so it no longer lands here.
$common = @($Rest | Where-Object { "$_" -match '^-(Confirm|cf)(:.*)?$' })
if ($common.Count) {
    throw "stack.ps1 has no $($common[0]): nothing was run. To see what a stack would change, use '<stack> up -WhatIf'."
}
if ($WhatIf) {
    $whatIfAct = if ($Action) { $Action } else { 'status' }
    if ($ToolVerbs -contains $Stack -or $whatIfAct -ne 'up') {
        throw "-WhatIf previews 'up' only: stack.ps1 <stack> up -WhatIf. Nothing was run."
    }
    if ($Sync) { throw "-WhatIf and -Sync together: -Sync would pull on the target. Drop -Sync (preview what is checked out now), or sync first. Nothing was run." }
}
$restEntry = $script:Registry[$Stack]
$restActs = @('exec', 'model', 'deploy')
if ($Rest.Count -and $restEntry -and $restEntry.Engine -eq 'compose' -and $Action -notin $restActs) {
    throw "Unexpected arguments for '$Stack $(if ($Action) { $Action } else { 'status' })': $($Rest -join ' '). Nothing was run. Only exec, model and deploy take extra arguments; options are -Name value (see Get-Help stack.ps1)."
}

# Remote dispatch (tunnel is local-side ssh; certs push runs here and reaches out itself).
# -Root names a layout on this machine; the remote side uses its own (targets.psd1 Root), so the pair silently checked
# the remote host's live files. Refuse it rather than guess which one was meant.
if ($Target -and $script:Bound.ContainsKey('Root') -and -not ($Stack -eq 'certs' -and $Action -eq 'push')) {
    throw "-Root and -Target together: -Root is a layout on this machine, but -Target runs on the target with its own Root (targets.psd1). Drop one."
}
if ($Target -and -not ($Stack -eq 'certs' -and $Action -eq 'push')) {
    $script:Rc = 0
    if ($Stack -eq 'tunnel') { Start-Tunnel } else { Invoke-OnTargets }
    exit $script:Rc
}

$script:Rc = 0
$exitCode = 0
switch ($Stack) {
    'list' { Show-List; $exitCode = $script:Rc }
    'targets' { Show-Targets; $exitCode = $script:Rc }
    'doctor' { Invoke-Doctor; $exitCode = $script:Rc }
    'prune' { Invoke-Prune; $exitCode = $script:Rc }
    'certs' { Invoke-CertsTool; $exitCode = $script:Rc }
    'secrets' {
        switch ($Action) {
            'new' { New-StackSecrets }
            'copy' { Copy-SharedSecret }
            'list' { Show-StackSecrets }
            { $_ -in 'export-shared', 'import-shared' } { Invoke-SharedSecretTransfer }
            default { throw 'secrets new <stack> | secrets copy <KEY> -From <target> -To <target> | secrets list [<stack>]' }
        }
        $exitCode = $script:Rc
    }
    'tunnel' { throw 'tunnel needs -Target <name>' }
    default {
        $act = if ($Action) { $Action } else { 'status' }
        if ($StackActions -notcontains $act) { throw "Unknown action '$act'. Actions: $($StackActions -join ', ')" }
        $keys = if ($Stack -eq 'all') {
            # Same clean message as doctor, not a raw exception.
            try { Get-HostStackKeys } catch { Write-Host "[FAIL] $($_.Exception.Message)" -ForegroundColor Red; exit 1 }
        }
        else { @($Stack -split ',') }
        # A host that lists its stacks runs only those (James, q001102 "guard"). No list (the workstation) = no guard.
        # Read-only actions stay allowed: they touch no container.
        $hostList = $script:HostEnv['NORNIR_DOCKER_HOST_STACKS']
        if ($Stack -ne 'all' -and -not [string]::IsNullOrWhiteSpace($hostList) -and $act -notin 'logs', 'ps', 'status', 'config', 'env') {
            $listed = Get-HostStackKeys
            $notHere = @($keys | Where-Object { $_ -notin $listed })
            if ($notHere.Count) {
                Write-Host "[FAIL] $($notHere -join ', ') not in this host's NORNIR_DOCKER_HOST_STACKS ($($hostList.Trim())) in $($script:Layout.HostEnv). Nothing was run. Use -Target <name> for another host, or add the stack to the list (Initialize-DockerHost -Stacks <s>)." -ForegroundColor Red
                exit 1
            }
        }
        if ($Stack -eq 'all' -and $act -eq 'down') { [array]::Reverse($keys) }
        foreach ($k in $keys) {
            $script:Rc = 0
            Invoke-Stack -Key $k -Act $act
            $c = $script:Rc
            if ($c -ne 0) {
                $exitCode = $c
                if ($Stack -eq 'all' -and $act -ne 'status') { Write-Warning "$k failed (exit $c); stopping."; break }
            }
        }
    }
}
exit $exitCode
