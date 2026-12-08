#Requires -Version 7.2
<#
.SYNOPSIS
  One-time setup of the machine-local Docker host layout on Windows or Ubuntu.

.DESCRIPTION
  Replaces Initialize-NornirBuildAppliance.ps1 and windows-docker-layout/Initialize-NornirCursorWorkerLayout.ps1
  so the dev box, the compute server and the web server all get the same tree:

    <root>/stack.ps1                       forwarding launcher -> <DEPLOY_REPO_ROOT_HOST>/stack.ps1
    <root>/Run/_host/host.env              machine settings (copied from host/example.host.env)
    <root>/Run/_host/secrets/secrets.env   machine-wide secrets (GITHUB_TOKEN, ...)
    <root>/Run/_host/targets.psd1          remote targets (dev box only; -WithTargets)
    <root>/Run/<stack>/<stack>.run.env     per-stack settings (from each stack's Example)
    <root>/Run/<stack>/secrets/            per-stack secret files
    <root>/Run/nornir-net-mounts/          shared CIFS manifest + credentials (nornir-build)
    <root>/Builds/, Data/<stack>/, Certs/, Work/, Logs/<stack>/

  Existing files are never overwritten. Launchers are small forwarding scripts (never copies of
  the real script), so they keep working after `git pull` on every OS.

.PARAMETER Root
  Layout root. Default: NORNIR_DOCKER_USER_ROOT, else D:\Docker (Windows) or /srv/docker (Linux).

.PARAMETER Role
  Preset for NORNIR_DOCKER_HOST_STACKS: compute, web, iis, dev (default), operator. Ignored when -Stacks is given; then
  the dev role's targets file is copied only when -Role dev is passed explicitly (or -WithTargets).
  operator: a machine that only deploys to targets (a laptop). No stacks and no Docker; host.env gets
  NORNIR_DOCKER_HOST_STACKS=none, a targets file is copied, and doctor checks only ssh, git, pwsh and the targets.

.PARAMETER Stacks
  Explicit stacks this host runs (written to host.env when that key is empty; missing ones are appended to an
  existing list).

.PARAMETER NornirRepoRoot
  nornir monorepo checkout on this host (needed for nornir-* stacks until their images are
  published). Default: NORNIR_REPO_ROOT_HOST from the environment or an existing host.env.
  -RepoRoot is accepted as an alias.

.PARAMETER VikingRepoRoot
  Viking checkout on this host (needed for viking-* stacks until they move into this repo).
  Default: VIKING_REPO_ROOT_HOST from the environment or an existing host.env.

.PARAMETER WithTargets
  Also copy example.targets.psd1 (use on the machine you deploy from).

.PARAMETER SetUserEnv
  Persist NORNIR_DOCKER_USER_ROOT, DEPLOY_REPO_ROOT_HOST, NORNIR_REPO_ROOT_HOST and VIKING_REPO_ROOT_HOST (Windows user env,
  or ~/.profile on Linux).

.PARAMETER SkipDoctor
  Do not run `stack.ps1 doctor` at the end.

.EXAMPLE
  # Ubuntu compute server (after bootstrap-ubuntu.sh)
  pwsh /srv/connectomes-deploy/Initialize-DockerHost.ps1 -Role compute -NornirRepoRoot /srv/src/nornir -VikingRepoRoot /srv/src/Viking -SetUserEnv

.EXAMPLE
  # Windows dev box that deploys to the servers
  D:\src\git\connectomes-deploy\Initialize-DockerHost.ps1 -Role dev -NornirRepoRoot D:\src\git\nornir -VikingRepoRoot D:\src\git\Viking -WithTargets -SetUserEnv
#>
[CmdletBinding()]
param(
    [string]$Root = '',
    [ValidateSet('compute', 'web', 'iis', 'dev', 'operator')][string]$Role = 'dev',
    [string[]]$Stacks = @(),
    [Alias('RepoRoot')][string]$NornirRepoRoot = '',
    [string]$VikingRepoRoot = '',
    [switch]$WithTargets,
    [switch]$SetUserEnv,
    [switch]$SkipDoctor
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib' 'StackLib.ps1')

$RolePresets = @{
    compute = @('nornir-dashboard', 'nornir-build', 'viking-certs', 'viking-segmentation')   # dashboard (MQTT) before the build that reports to it
    web     = @('viking-proxy', 'viking-certs', 'viking-identity', 'viking-annotation', 'viking-corrections', 'viking-docs')
    iis     = @('viking-iis')
    dev     = @('nornir-dashboard')
    operator = @()
}
$operator = $Role -eq 'operator' -and -not $PSBoundParameters.ContainsKey('Stacks')

$layout = Get-DockerHostLayout -Root $Root
$DeployRoot = (Resolve-Path -LiteralPath $PSScriptRoot).ProviderPath
$existingHostEnv = Read-HostEnv -Root $layout.Root
if (-not $NornirRepoRoot) { $NornirRepoRoot = Get-RepoRootFromEnv -VarName 'NORNIR_REPO_ROOT_HOST' -HostEnv $existingHostEnv }
if (-not $VikingRepoRoot) { $VikingRepoRoot = Get-RepoRootFromEnv -VarName 'VIKING_REPO_ROOT_HOST' -HostEnv $existingHostEnv }
if ($NornirRepoRoot) { $NornirRepoRoot = (Resolve-Path -LiteralPath $NornirRepoRoot).ProviderPath }
if ($VikingRepoRoot) { $VikingRepoRoot = (Resolve-Path -LiteralPath $VikingRepoRoot).ProviderPath }
$hostTemplates = Join-Path $DeployRoot 'host'
$isWin = Test-NornirWindowsHost
if (-not $Stacks.Count) { $Stacks = $RolePresets[$Role] }
$Stacks = @($Stacks -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
# Viking stacks (all but viking-segmentation, which comes from Sam2Trainer) are registered in the Viking checkout.
$needViking = @($Stacks | Where-Object { $_ -like 'viking-*' -and $_ -ne 'viking-segmentation' })
if ($needViking.Count -and -not $VikingRepoRoot) {
    throw "$($needViking -join ', ') need a Viking checkout on branch dev: pass -VikingRepoRoot <path> (or set VIKING_REPO_ROOT_HOST in host.env). Nothing was written."
}

Write-Host "Docker host layout: $($layout.Root)   (role: $Role; stacks: $($Stacks -join ', '))" -ForegroundColor Cyan

function New-Dir {
    param([string]$Path, [switch]$Private)
    if (-not (Test-Path -LiteralPath $Path)) {
        $null = New-Item -ItemType Directory -Force -Path $Path
        Write-Host "  created  $Path"
    }
    if ($Private -and -not $isWin) { & chmod 700 $Path }
}

function Copy-IfMissing {
    param([string]$Source, [string]$Destination, [switch]$Private)
    if (-not (Test-Path -LiteralPath $Source)) { Write-Warning "  template missing: $Source"; return }
    if (Test-Path -LiteralPath $Destination) { Write-Host "  exists   $Destination"; return }
    New-Dir (Split-Path -Parent $Destination)
    Copy-Item -LiteralPath $Source -Destination $Destination
    if ($Private -and -not $isWin) { & chmod 600 $Destination }
    Write-Host "  copied   $Destination  (edit it)" -ForegroundColor Yellow
}

function Set-EnvFileDefault {
    <#
      Fill KEY= in an env file only when the key is present with an empty value. With -AppendIfMissing, also
      append KEY=Value when no uncommented KEY= line exists. An existing value is never changed.
    #>
    param([string]$Path, [string]$Key, [string]$Value, [switch]$AppendIfMissing)
    if (-not $Value -or -not (Test-Path -LiteralPath $Path)) { return }
    $lines = Get-Content -LiteralPath $Path
    if ($AppendIfMissing -and -not ($lines -match "^\s*$([regex]::Escape($Key))\s*=")) {
        $raw = Get-Content -LiteralPath $Path -Raw
        $sep = if ($raw -and -not $raw.EndsWith("`n")) { [Environment]::NewLine } else { '' }
        Add-Content -LiteralPath $Path -Value "$sep$Key=$Value" -Encoding utf8
        Write-Host "  added    $Key=$Value to $(Split-Path -Leaf $Path)"
        return
    }
    $changed = $false
    $lines = foreach ($l in $lines) {
        if ($l -match "^\s*$([regex]::Escape($Key))\s*=\s*$") { $changed = $true; "$Key=$Value" } else { $l }
    }
    if ($changed) {
        Set-Content -LiteralPath $Path -Value $lines -Encoding utf8
        Write-Host "  set      $Key=$Value in $(Split-Path -Leaf $Path)"
    }
}

function Set-ShellBlock {
    <#
      Write Lines between '# >>> nornir docker host' / '# <<< nornir docker host' markers in a shell rc file,
      replacing an earlier block (and the old unmarked '# nornir docker host (Initialize-DockerHost.ps1)' block).
    #>
    param([string]$Path, [string[]]$Lines)
    $begin = '# >>> nornir docker host (Initialize-DockerHost.ps1) >>>'
    $end = '# <<< nornir docker host <<<'
    $old = if (Test-Path -LiteralPath $Path) { @(Get-Content -LiteralPath $Path) } else { @() }
    $keep = [System.Collections.Generic.List[string]]::new()
    $skip = $null
    foreach ($l in $old) {
        if ($l -eq $begin) { $skip = 'marked'; continue }
        if ($skip -eq 'marked') { if ($l -eq $end) { $skip = $null }; continue }
        if ($l -eq '# nornir docker host (Initialize-DockerHost.ps1)') { $skip = 'old'; continue }
        if ($skip -eq 'old' -and $l -match '^(export (NORNIR_|DEPLOY_|VIKING_)|alias stack=)') { continue }
        $skip = $null
        $keep.Add($l)
    }
    $keep.Add($begin); foreach ($l in $Lines) { $keep.Add($l) }; $keep.Add($end)
    Set-Content -LiteralPath $Path -Value $keep -Encoding utf8NoBOM
    Write-Host "  wrote nornir docker host block in $Path"
}

function Write-ForwardingLauncher {
    <#
    .SYNOPSIS
      Write a tiny launcher that resolves the repo at run time and forwards all arguments.
    .DESCRIPTION
      Replaces copies of repo scripts (which broke because they dot-source sibling helpers).
      An existing non-generated file is kept as <name>.bak.
    #>
    param([string]$Path, [string]$RepoVar, [string]$RepoFallback, [string]$RepoRelative)
    $marker = '# generated-by: Initialize-DockerHost.ps1'
    if (Test-Path -LiteralPath $Path) {
        $existing = Get-Item -LiteralPath $Path -Force
        if ($existing.LinkType) {
            Remove-Item -LiteralPath $Path -Force
        }
        elseif (-not ((Get-Content -LiteralPath $Path -Raw) -match [regex]::Escape($marker))) {
            Move-Item -LiteralPath $Path -Destination "$Path.bak" -Force
            Write-Host "  backup   $Path.bak (old copy replaced by a forwarding launcher)"
        }
    }
    $rel = $RepoRelative -replace '\\', '/'
    # Launchers live at <root>/stack.ps1 or <root>/Builds/<x>/<name>.ps1 (two levels down).
    $parentFull = (Resolve-Path -LiteralPath (Split-Path -Parent $Path)).ProviderPath.TrimEnd([char[]]'\/')
    $rootFull = (Resolve-Path -LiteralPath $layout.Root).ProviderPath.TrimEnd([char[]]'\/')
    $up = if ($parentFull -ne $rootFull) { "Join-Path (Join-Path `$PSScriptRoot '..') '..'" } else { '$PSScriptRoot' }
    $fallback = $RepoFallback -replace "'", "''"
    $content = @"
$marker
# Forwards to <$RepoVar>/$rel so this launcher survives git pulls on any OS.
`$layoutRoot = $up
`$repo = `$env:$RepoVar
if (-not `$repo) {
    `$f = Join-Path (Join-Path (Join-Path `$layoutRoot 'Run') '_host') 'host.env'
    if (Test-Path -LiteralPath `$f) {
        `$m = Select-String -LiteralPath `$f -Pattern '^\s*$RepoVar\s*=\s*(.+?)\s*$' | Select-Object -First 1
        if (`$m) { `$repo = `$m.Matches[0].Groups[1].Value.Trim('"', "'") }
    }
}
if (-not `$repo) { `$repo = '$fallback' }
if (-not `$env:NORNIR_DOCKER_USER_ROOT) { `$env:NORNIR_DOCKER_USER_ROOT = (Resolve-Path -LiteralPath `$layoutRoot).ProviderPath }
`$target = Join-Path `$repo '$rel'
if (-not (Test-Path -LiteralPath `$target)) { Write-Error "Not found: `$target (set $RepoVar in Run/_host/host.env)"; exit 1 }
& `$target @args
exit `$LASTEXITCODE
"@
    Set-Content -LiteralPath $Path -Value $content -Encoding utf8
    if (-not $isWin) { & chmod 755 $Path }
    Write-Host "  launcher $Path -> $rel"
}

Write-Host 'Directories:'
New-Dir $layout.Root
foreach ($d in @($layout.HostDir, $layout.Run, $layout.Builds, $layout.Data, $layout.Certs, $layout.Work, $layout.Logs)) { New-Dir $d }
New-Dir (Join-DockerHostPath $layout.HostDir 'secrets') -Private
$hostEnvMap = @{} + $existingHostEnv
$hostEnvMap.DEPLOY_REPO_ROOT_HOST = $DeployRoot
$hostEnvMap.NORNIR_REPO_ROOT_HOST = $NornirRepoRoot
$hostEnvMap.VIKING_REPO_ROOT_HOST = $VikingRepoRoot
$registry = Import-StackRegistry -HostEnv $hostEnvMap
foreach ($s in $Stacks) {
    $d = Get-StackDirs -Stack $s -Root $layout.Root
    New-Dir $d.Run
    New-Dir $d.Secrets -Private
    New-Dir $d.Data
    New-Dir $d.Logs
}

Write-Host 'Host files:'
$newHostEnv = -not (Test-Path -LiteralPath $layout.HostEnv)
Copy-IfMissing (Join-Path $hostTemplates 'example.host.env') $layout.HostEnv
# A compute host receives the web host's certificate (certs push), so a fresh compute host.env starts in manual mode.
if ($newHostEnv -and $Role -eq 'compute') {
    (Get-Content -LiteralPath $layout.HostEnv) -replace '^TLS_MODE=.*$', 'TLS_MODE=manual' | Set-Content -LiteralPath $layout.HostEnv -Encoding utf8
    Write-Host '  set      TLS_MODE=manual in host.env (compute receives the web host certificate)'
}
Copy-IfMissing (Join-Path $hostTemplates 'example.host.secrets.env') $layout.HostSecretsEnv -Private
Set-EnvFileDefault $layout.HostEnv 'NORNIR_DOCKER_USER_ROOT' $layout.Root
Set-EnvFileDefault $layout.HostEnv 'DEPLOY_REPO_ROOT_HOST' $DeployRoot -AppendIfMissing   # host.env from nornir-docker/deploy lacks it
# Repo roots are appended when missing: without them stack.ps1 loads no registry from that checkout.
Set-EnvFileDefault $layout.HostEnv 'NORNIR_REPO_ROOT_HOST' $NornirRepoRoot -AppendIfMissing
Set-EnvFileDefault $layout.HostEnv 'VIKING_REPO_ROOT_HOST' $VikingRepoRoot -AppendIfMissing
Set-EnvFileDefault $layout.HostEnv 'NORNIR_DOCKER_HOST_STACKS' $(if ($operator) { 'none' } else { $Stacks -join ',' })
# Stacks named with -Stacks that an existing list lacks are appended (never removed), so adding a stack to a running
# host needs no hand edit. A preset (-Role) only fills an empty list.
if ($PSBoundParameters.ContainsKey('Stacks') -and (Test-Path -LiteralPath $layout.HostEnv)) {
    $hsLines = @(Get-Content -LiteralPath $layout.HostEnv)
    $hsIdx = @(0..($hsLines.Count - 1) | Where-Object { $hsLines[$_] -match '^\s*NORNIR_DOCKER_HOST_STACKS\s*=' }) | Select-Object -First 1
    if ($null -ne $hsIdx) {
        $hsHave = @((($hsLines[$hsIdx] -replace '^\s*NORNIR_DOCKER_HOST_STACKS\s*=\s*', '').Trim('"', "'", ' ') -split '[,\s]+') | Where-Object { $_ })
        $hsAdd = @($Stacks | Where-Object { $_ -and $_ -notin $hsHave })
        if ($hsHave.Count -and $hsAdd.Count) {
            $hsLines[$hsIdx] = 'NORNIR_DOCKER_HOST_STACKS=' + ((@($hsHave) + @($hsAdd)) -join ',')
            Set-Content -LiteralPath $layout.HostEnv -Value $hsLines -Encoding utf8
            Write-Host "  added    $($hsAdd -join ', ') to NORNIR_DOCKER_HOST_STACKS"
        }
    }
}
# The default role (dev) brings a targets file only when the call relies on it entirely: a server set up with just
# -Stacks must not get the dev box's targets.
$devRole = $Role -eq 'dev' -and ($PSBoundParameters.ContainsKey('Role') -or -not $PSBoundParameters.ContainsKey('Stacks'))
if ($WithTargets -or $devRole -or $operator) { Copy-IfMissing (Join-Path $hostTemplates 'example.targets.psd1') $layout.Targets }

Write-Host 'Stack files:'
foreach ($s in $Stacks) {
    $e = $registry[$s]
    if (-not $e) {
        Write-Warning "  stack '$s' not in any registry: the checkout that registers it is not set in host.env"
        Write-Host (Get-StackRegistryHelp -Key $s) -ForegroundColor Yellow
        continue
    }
    if (-not $e.RepoRoot) { Write-Warning "  stack '$s' runs from the $($e.RepoRootVar) checkout; set it in host.env" }
    $d = Get-StackDirs -Stack $s -Root $layout.Root
    if ($e.Example) { Copy-IfMissing (Join-DockerHostPath $e.RegistryRoot $e.Example) $d.RunEnv }
    if ($e.ModelsExample) { Copy-IfMissing (Join-DockerHostPath $e.RegistryRoot $e.ModelsExample) (Join-DockerHostPath $d.Run 'models.json') }
    foreach ($sx in @($e.SecretExamples)) {
        if ($sx) { Copy-IfMissing (Join-DockerHostPath $e.RegistryRoot $sx.From) (Join-DockerHostPath $d.Secrets $sx.To) -Private }
    }
}
if ($Stacks -contains 'nornir-build') {
    $net = Join-DockerHostPath $layout.Run 'nornir-net-mounts'
    New-Dir (Join-DockerHostPath $net 'net-mounts')
    New-Dir (Join-DockerHostPath $net 'secrets' 'net-creds') -Private
    if ($NornirRepoRoot) {
        Copy-IfMissing (Join-DockerHostPath $NornirRepoRoot 'nornir-docker/dev/example.nas-mounts.tsv') (Join-DockerHostPath $net 'net-mounts' 'nas-mounts.tsv')
        Copy-IfMissing (Join-DockerHostPath $NornirRepoRoot 'nornir-docker/example.nornir-net-mounts.run.env') (Join-DockerHostPath $net 'nornir-net-mounts.run.env')
    }
    else { Write-Warning '  nornir-build net-mount templates come from the nornir checkout; pass -NornirRepoRoot' }
    Copy-IfMissing (Join-DockerHostPath $DeployRoot 'stacks/nornir-build/example.net-creds.cred') (Join-DockerHostPath $net 'secrets' 'net-creds' 'storage.cred') -Private
}
if ($Stacks -contains 'nornir-cursor-worker') {
    # docker-build.ps1 reads .build.<id>.env from the folder it runs in, so these make Builds/nornir the worker's
    # image-build folder (took over from the retired Initialize-NornirCursorWorkerLayout.ps1, nornir-docker 1b199b3).
    if ($NornirRepoRoot) {
        $nb = Join-DockerHostPath $layout.Builds 'nornir'
        New-Dir $nb
        Copy-IfMissing (Join-DockerHostPath $NornirRepoRoot 'nornir-docker/dev/example.nornir-dev-cursor-base.build.env') (Join-DockerHostPath $nb '.build.nornir-dev-cursor-base.env')
        Copy-IfMissing (Join-DockerHostPath $NornirRepoRoot 'nornir-docker/example.nornir-cursor-worker.build.env') (Join-DockerHostPath $nb '.build.nornir-cursor-worker.env')
    }
    else { Write-Warning '  nornir-cursor-worker build env templates come from the nornir checkout; pass -NornirRepoRoot' }
}

Write-Host 'Launchers:'
Write-ForwardingLauncher -Path (Join-DockerHostPath $layout.Root 'stack.ps1') -RepoVar 'DEPLOY_REPO_ROOT_HOST' -RepoFallback $DeployRoot -RepoRelative 'stack.ps1'
$legacyBuild = Join-DockerHostPath $layout.Builds 'nornir-build'
if ($NornirRepoRoot -and ((Test-Path -LiteralPath $legacyBuild) -or $Stacks -contains 'nornir-build')) {
    New-Dir $legacyBuild
    Write-ForwardingLauncher -Path (Join-DockerHostPath $legacyBuild 'start-nornir-build.ps1') -RepoVar 'NORNIR_REPO_ROOT_HOST' -RepoFallback $NornirRepoRoot -RepoRelative 'nornir-docker/start-nornir-build.ps1'
    Write-ForwardingLauncher -Path (Join-DockerHostPath $legacyBuild 'start-dashboard.ps1') -RepoVar 'NORNIR_REPO_ROOT_HOST' -RepoFallback $NornirRepoRoot -RepoRelative 'nornir-docker/start-dashboard.ps1'
}

if ($SetUserEnv) {
    Write-Host 'Environment:'
    $userEnv = [ordered]@{ NORNIR_DOCKER_USER_ROOT = $layout.Root; DEPLOY_REPO_ROOT_HOST = $DeployRoot }
    if ($NornirRepoRoot) { $userEnv.NORNIR_REPO_ROOT_HOST = $NornirRepoRoot }
    if ($VikingRepoRoot) { $userEnv.VIKING_REPO_ROOT_HOST = $VikingRepoRoot }
    if ($isWin) {
        foreach ($k in $userEnv.Keys) { [Environment]::SetEnvironmentVariable($k, $userEnv[$k], 'User') }
        Write-Host "  set user env $($userEnv.Keys -join ', ') (new shells)"
    }
    else {
        # Exports in ~/.profile (login shells, ssh); the alias in ~/.bashrc (every interactive bash). Each block sits
        # between markers and is replaced on every run, so a new -Root or checkout updates it.
        $exports = @($userEnv.Keys | ForEach-Object { "export $_='$($userEnv[$_])'" })
        Set-ShellBlock -Path (Join-Path $HOME '.profile') -Lines $exports
        Set-ShellBlock -Path (Join-Path $HOME '.bashrc') -Lines @("alias stack='pwsh -NoLogo -NoProfile -File $($layout.Root)/stack.ps1'")
        Write-Host '  open a new terminal (or re-login) to pick them up'
    }
}
$env:NORNIR_DOCKER_USER_ROOT = $layout.Root
$env:DEPLOY_REPO_ROOT_HOST = $DeployRoot
if ($NornirRepoRoot) { $env:NORNIR_REPO_ROOT_HOST = $NornirRepoRoot }
if ($VikingRepoRoot) { $env:VIKING_REPO_ROOT_HOST = $VikingRepoRoot }

Write-Host ''
# Full path: -SetUserEnv puts no folder on PATH (Windows) and the alias needs a new shell (Linux).
$stackCmd = Join-DockerHostPath $layout.Root 'stack.ps1'
Write-Host 'Next:' -ForegroundColor Cyan
if ($operator) {
    Write-Host "  1. Edit $($layout.Targets) (each target's Ssh, Root, Stacks, Repos)"
    Write-Host "  2. $stackCmd doctor     then     $stackCmd doctor -Target all"
}
else {
Write-Host "  1. Edit $($layout.HostEnv) (VIKING_DOMAIN, TLS_MODE, TLS_EMAIL, ...)"
Write-Host "  2. Edit each Run/<stack>/<stack>.run.env; generate secrets: $stackCmd secrets new <stack>"
if ($Stacks -contains 'viking-annotation') {
    Write-Host "     viking-annotation's VIKING_ANNOTATION_CLIENT_SECRET is a copy of viking-identity's IDENTITY_SERVER_API_SECRET (host secrets.env); don't generate a new one"
}
Write-Host "  3. $stackCmd doctor     then     $stackCmd all up   (starts $($Stacks -join ', ') in that order)"
Write-Host "     doctor reports FAIL until the secrets, the certificate and the source checkouts exist (see the docs page below)"
}
$docsPage = if ($operator) { 'set-up-a-new-operator-machine' } else { 'set-up-server-hosts' }
Write-Host "  Docs: https://connectomes.pitt.edu/how-to/$docsPage.html"

if (-not $SkipDoctor) {
    Write-Host ''
    & (Join-Path $PSScriptRoot 'stack.ps1') doctor -Root $layout.Root
}
