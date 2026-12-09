<#
.SYNOPSIS
  TLS certificate helpers for stack.ps1: validate/install a PEM pair, report status, reload, push.

.DESCRIPTION
  Every TLS service reads /certs/<TLS_CERT_NAME>/{fullchain,privkey}.pem from a read-only bind
  mount of <root>/Certs. These helpers own that folder for the `manual` mode (a certificate you
  obtained yourself, e.g. an InCommon/Sectigo cert from Pitt IT) and for distributing the files
  to other hosts. Automatic modes (letsencrypt, acme-eab) are written by the viking-certs renewer
  into the same layout.

  Files written per certificate:
    cert.pem       leaf certificate
    chain.pem      intermediates (may be empty when the issuer bundles none)
    fullchain.pem  leaf + intermediates (what nginx/Kestrel/Python load)
    privkey.pem    unencrypted private key (PEM)
    cert.pfx       PKCS#12 with key + chain, for IIS (password: -PfxPassword or TLS_PFX_PASSWORD; may be empty)
    .renewed-at    ISO-8601 UTC timestamp of the last install/renewal

  Uses .NET X509 APIs (PowerShell 7 / .NET 8), so it works the same on Windows and Ubuntu
  without openssl.
#>

function Split-PemCertificates {
    <#
    .SYNOPSIS
      Return each -----BEGIN CERTIFICATE----- block in a PEM text, in order.
    #>
    param([string]$Text)
    $ms = [regex]::Matches($Text, '-----BEGIN CERTIFICATE-----[\s\S]+?-----END CERTIFICATE-----')
    return , @($ms | ForEach-Object { $_.Value })
}

function Get-CertificateDnsNames {
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Cert)
    $names = [System.Collections.Generic.List[string]]::new()
    foreach ($ext in $Cert.Extensions) {
        if ($ext.Oid.Value -eq '2.5.29.17') {
            $san = [System.Security.Cryptography.X509Certificates.X509SubjectAlternativeNameExtension]::new($ext.RawData, $ext.Critical)
            foreach ($n in $san.EnumerateDnsNames()) { $names.Add($n.ToLowerInvariant()) }
        }
    }
    return , $names.ToArray()
}

function Test-CertificateCoversHost {
    <#
    .SYNOPSIS
      True when a SAN entry matches the hostname exactly or as a single-label wildcard.
    #>
    param([string[]]$DnsNames, [string]$Hostname)
    $h = $Hostname.ToLowerInvariant().TrimEnd('.')
    foreach ($n in $DnsNames) {
        if ($n -eq $h) { return $true }
        if ($n.StartsWith('*.')) {
            $suffix = $n.Substring(1)  # ".example.org"
            if ($h.EndsWith($suffix) -and ($h.Substring(0, $h.Length - $suffix.Length) -notmatch '\.')) { return $true }
        }
    }
    return $false
}

function Test-DockerHostCertificate {
    <#
    .SYNOPSIS
      Report the installed certificate: presence, key match, validity window, hostname coverage.

    .OUTPUTS
      Objects with Status (OK/WARN/FAIL/INFO) and Message.
    #>
    param(
        [Parameter(Mandatory)][string]$CertsDir,
        [string]$CertName,
        [string[]]$Hostnames = @()
    )
    $results = [System.Collections.Generic.List[object]]::new()
    function Add-R([string]$s, [string]$m) { $results.Add([pscustomobject]@{ Status = $s; Message = $m }) }
    if (-not $CertName) { Add-R FAIL 'TLS_CERT_NAME is not set (host.env)'; return , $results.ToArray() }
    $dir = Join-Path $CertsDir $CertName
    $full = Join-Path $dir 'fullchain.pem'
    $key = Join-Path $dir 'privkey.pem'
    if (-not (Test-Path -LiteralPath $full) -or -not (Test-Path -LiteralPath $key)) {
        Add-R FAIL "no certificate at $dir (stack.ps1 certs letsencrypt | acme-eab | manual)"
        return , $results.ToArray()
    }
    # The renewer makes privkey.pem root:<TLS_KEY_GID> 0640 by design, so a deploy user outside that group cannot read
    # it. That is the intended protection, not a fault: check the certificate alone and say the key pair was not checked.
    $keyReadable = $true
    try { [System.IO.File]::OpenRead($key).Dispose() }
    catch [System.UnauthorizedAccessException] { $keyReadable = $false }
    try {
        if ($keyReadable) {
            $x = [System.Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPemFile($full, $key)
        }
        else {
            $x = [System.Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPem((Get-Content -LiteralPath $full -Raw))
            Add-R WARN "privkey.pem is not readable by this user (group-restricted, TLS_KEY_GID); key/certificate match not checked. Run doctor with sudo to check it."
        }
    }
    catch {
        Add-R FAIL "fullchain.pem/privkey.pem do not load as a matching pair: $($_.Exception.Message)"
        return , $results.ToArray()
    }
    $days = [int][Math]::Floor(($x.NotAfter.ToUniversalTime() - [DateTime]::UtcNow).TotalDays)
    $issuer = $x.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $true)
    $msg = "cert $CertName issued by '$issuer', expires $($x.NotAfter.ToString('yyyy-MM-dd')) ($days days)"
    if ($days -lt 0) { Add-R FAIL "$msg - EXPIRED" }
    elseif ($days -lt 14) { Add-R FAIL "$msg - renew now" }
    elseif ($days -lt 30) { Add-R WARN $msg }
    else { Add-R OK $msg }
    $chainCount = (Split-PemCertificates (Get-Content -LiteralPath $full -Raw)).Count
    if ($chainCount -lt 2) { Add-R WARN 'fullchain.pem has no intermediate certificates; some clients (gRPC, Viking desktop) will reject it' }
    $dns = Get-CertificateDnsNames $x
    $missing = @($Hostnames | Where-Object { $_ -and -not (Test-CertificateCoversHost -DnsNames $dns -Hostname $_) })
    if ($missing.Count) { Add-R FAIL "certificate does not cover: $($missing -join ', ') (SAN: $($dns -join ', '))" }
    elseif ($Hostnames.Count) { Add-R OK "certificate covers all $($Hostnames.Count) hostnames" }
    $stamp = Join-Path $dir '.renewed-at'
    if (Test-Path -LiteralPath $stamp) { Add-R INFO "last installed/renewed: $((Get-Content -LiteralPath $stamp -Raw).Trim())" }
    # Without TLS_KEY_GID the renewer and certs push leave the key 0644 so services under another uid can read it,
    # which also lets every local user read it. Point at the group setting rather than changing the default.
    if (-not (Test-NornirWindowsHost)) {
        $mode = (Get-Item -LiteralPath $key -Force).UnixMode
        if ($mode -and $mode[7] -eq 'r') {
            Add-R WARN "privkey.pem is world-readable ($mode): set TLS_KEY_GID in host.env to the services' group so the key is 0640 (and CertKeyGid on certs push targets)"
        }
    }
    return , $results.ToArray()
}

function Install-DockerHostCertificate {
    <#
    .SYNOPSIS
      Validate a PEM certificate + key you obtained manually and install it into Certs/<name>/.

    .DESCRIPTION
      Fails (and changes nothing) when the key does not match, the certificate is expired or not
      yet valid, or the SAN does not cover every hostname. The previous files are kept in
      Certs/<name>/previous-<stamp>/. On Linux a root container replaces the files, as in `certs push`, so files
      viking-certs made root-owned are no obstacle; KeyGid (host.env TLS_KEY_GID) makes the key files 0640.
    #>
    param(
        [Parameter(Mandatory)][string]$CertsDir,
        [Parameter(Mandatory)][string]$CertName,
        [Parameter(Mandatory)][string]$CertPath,
        [Parameter(Mandatory)][string]$KeyPath,
        [string]$ChainPath = '',
        [string[]]$Hostnames = @(),
        [string]$PfxPassword = '',
        [string]$KeyGid = '',
        [switch]$Force
    )
    $bakName = ''
    foreach ($p in @($CertPath, $KeyPath) + $(if ($ChainPath) { @($ChainPath) } else { @() })) {
        if (-not (Test-Path -LiteralPath $p)) { throw "File not found: $p" }
    }
    $certText = Get-Content -LiteralPath $CertPath -Raw
    $keyText = Get-Content -LiteralPath $KeyPath -Raw
    if ($keyText -match 'ENCRYPTED') { throw 'The private key is encrypted. Decrypt it first (openssl pkey -in key.pem -out key.dec.pem).' }
    $blocks = Split-PemCertificates $certText
    if (-not $blocks.Count) { throw "$CertPath contains no PEM certificate (convert DER/PFX first: openssl x509 -inform der ... or openssl pkcs12 -nokeys ...)" }
    $leafPem = $blocks[0]
    $chainBlocks = @($blocks | Select-Object -Skip 1)
    if ($ChainPath) { $chainBlocks += Split-PemCertificates (Get-Content -LiteralPath $ChainPath -Raw) }
    # Drop duplicates and a self-signed root (servers should not send it).
    $chainBlocks = @($chainBlocks | Select-Object -Unique | Where-Object {
            $c = [System.Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPem($_)
            $c.Subject -ne $c.Issuer
        })

    try {
        $leaf = [System.Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPem($leafPem, $keyText)
    }
    catch { throw "Certificate and key do not match (or key format unsupported): $($_.Exception.Message)" }

    $now = [DateTime]::UtcNow
    if ($leaf.NotBefore.ToUniversalTime() -gt $now) { throw "Certificate is not valid until $($leaf.NotBefore)" }
    if ($leaf.NotAfter.ToUniversalTime() -lt $now) { throw "Certificate expired on $($leaf.NotAfter)" }
    $dns = Get-CertificateDnsNames $leaf
    $missing = @($Hostnames | Where-Object { $_ -and -not (Test-CertificateCoversHost -DnsNames $dns -Hostname $_) })
    if ($missing.Count) { throw "Certificate SAN ($($dns -join ', ')) does not cover: $($missing -join ', '). Ask the issuer for a SAN/wildcard cert, or set TLS_HOSTNAMES to the names this cert should serve." }
    if (-not $chainBlocks.Count) { Write-Warning 'No intermediate certificates supplied (-Chain). Clients that do not fetch intermediates will fail; get the issuer chain bundle.' }

    $dir = Join-Path $CertsDir $CertName
    if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Force -Path $dir }
    $existing = Join-Path $dir 'fullchain.pem'
    if (Test-Path -LiteralPath $existing) {
        $old = [System.Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPem((Split-PemCertificates (Get-Content -LiteralPath $existing -Raw))[0])
        if ($old.NotAfter -gt $leaf.NotAfter -and -not $Force) {
            throw "Installed certificate expires later ($($old.NotAfter)) than the new one ($($leaf.NotAfter)). Use -Force to replace it anyway."
        }
        $bakName = "previous-" + (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss')
    }

    # On Linux the folder's files may be root-owned (a running viking-certs, TLS_KEY_GID), so write them to a staging
    # folder and let the same root-container step as `certs push` back up and replace them.
    $linux = -not (Test-NornirWindowsHost)
    $out = if ($linux) {
        $s = Join-Path $HOME ".connectomes-certs-manual-$([guid]::NewGuid().ToString('N'))"
        $null = New-Item -ItemType Directory -Path $s
        & chmod 700 $s
        $s
    }
    else {
        if ($bakName) {
            $bak = Join-Path $dir $bakName
            $null = New-Item -ItemType Directory -Force -Path $bak
            Get-ChildItem -LiteralPath $dir -File -Force | Copy-Item -Destination $bak
        }
        $dir
    }

    $nl = "`n"
    $chainText = ($chainBlocks -join $nl)
    Set-Content -LiteralPath (Join-Path $out 'cert.pem') -Value ($leafPem + $nl) -NoNewline -Encoding ascii
    Set-Content -LiteralPath (Join-Path $out 'chain.pem') -Value ($(if ($chainText) { $chainText + $nl } else { '' })) -NoNewline -Encoding ascii
    Set-Content -LiteralPath (Join-Path $out 'fullchain.pem') -Value ((@($leafPem) + $chainBlocks) -join $nl) -NoNewline -Encoding ascii
    Add-Content -LiteralPath (Join-Path $out 'fullchain.pem') -Value '' -Encoding ascii
    Set-Content -LiteralPath (Join-Path $out 'privkey.pem') -Value $keyText -NoNewline -Encoding ascii

    $pfxPwd = if ($PfxPassword) { $PfxPassword } elseif ($env:TLS_PFX_PASSWORD) { $env:TLS_PFX_PASSWORD } else { '' }
    $coll = [System.Security.Cryptography.X509Certificates.X509Certificate2Collection]::new()
    [void]$coll.Add($leaf)
    foreach ($b in $chainBlocks) { [void]$coll.Add([System.Security.Cryptography.X509Certificates.X509Certificate2]::CreateFromPem($b)) }
    $pfxBytes = $coll.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Pkcs12, $pfxPwd)
    [System.IO.File]::WriteAllBytes((Join-Path $out 'cert.pfx'), $pfxBytes)
    Set-Content -LiteralPath (Join-Path $out '.renewed-at') -Value ([DateTime]::UtcNow.ToString('o')) -Encoding ascii

    if ($linux) {
        $sh = Join-Path $out 'install.sh'
        [System.IO.File]::WriteAllText($sh, (Get-CertificateInstallShell -StageExpr $out -Dest $dir -KeyGid $KeyGid -BackupName $bakName), [System.Text.UTF8Encoding]::new($false))
        & sh $sh
        if ($LASTEXITCODE -ne 0) {
            Remove-Item -LiteralPath $out -Recurse -Force -ErrorAction SilentlyContinue
            throw "Installing into $dir failed (exit $LASTEXITCODE); the old files are untouched unless the rename step ran."
        }
    }
    if ($bakName) { Write-Host "Previous files saved to $(Join-Path $dir $bakName)" }
    $days = [int]($leaf.NotAfter.ToUniversalTime() - $now).TotalDays
    Write-Host "Installed $CertName ($($dns -join ', ')), expires $($leaf.NotAfter.ToString('yyyy-MM-dd')) ($days days), chain: $($chainBlocks.Count) cert(s)." -ForegroundColor Green
    Write-Host "Set TLS_MODE=manual in host.env so the viking-certs renewer leaves these files alone." -ForegroundColor Yellow
}

function ConvertTo-MountComparablePath {
    # Docker Desktop reports bind sources as /run/desktop/mnt/host/d/Docker/...; Windows paths are D:\Docker\...
    param([string]$Path)
    if (-not $Path) { return '' }
    $p = ($Path -replace '\\', '/').TrimEnd('/')
    $p = $p -replace '^/run/desktop/mnt/host/', '/' -replace '^/host_mnt/', '/'
    $p = $p -replace '^([A-Za-z]):', '/$1'
    if (Test-NornirWindowsHost) { $p = $p.ToLowerInvariant() }
    return $p
}

function Restart-TlsReloadContainers {
    <#
    .SYNOPSIS
      Restart running containers labelled viking.tls-reload=true so they load new certificates.

    .DESCRIPTION
      With -CertDir, only containers that mount that folder (or a parent of it, such as Certs/) are restarted, so a
      certificate installed for one name never restarts services that use another one (on the dev box, the production
      RC1/RC2 gRPC servers carry the label but mount their own certificates).
    #>
    param([string]$CertDir = '', [switch]$ListOnly)
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
        Write-Warning 'docker CLI not found; restart the TLS services yourself.'
        $script:Rc = 0
        return
    }
    $ids = @(& docker ps -q --filter 'label=viking.tls-reload=true' 2>$null | Where-Object { $_ })
    if (-not $ids.Count) {
        Write-Host 'No running containers carry label viking.tls-reload=true.'
        $script:Rc = 0
        return
    }
    if ($CertDir) {
        $want = ConvertTo-MountComparablePath $CertDir
        $info = @(& docker inspect @ids | ConvertFrom-Json)
        $keep = @($info | Where-Object {
                @($_.Mounts | Where-Object {
                        $src = ConvertTo-MountComparablePath $_.Source
                        $src -and ($want -eq $src -or $want.StartsWith($src + '/'))
                    }).Count
            })
        $skipped = @($info | Where-Object { $_ -notin $keep } | ForEach-Object { $_.Name.TrimStart('/') })
        if ($skipped.Count) { Write-Host "Not restarted (they don't mount $CertDir): $($skipped -join ', ')" }
        $ids = @($keep | ForEach-Object { $_.Id })
        if (-not $ids.Count) {
            Write-Host "No running tls-reload container mounts $CertDir; nothing restarted."
            $script:Rc = 0
            return
        }
    }
    $names = @(& docker inspect -f '{{.Name}}' @ids) -replace '^/', ''
    if ($ListOnly) {
        Write-Host "Not restarted on this host; they load the new certificate after ``stack certs reload``: $($names -join ', ')" -ForegroundColor Yellow
        $script:Rc = 0
        return
    }
    Write-Host "Restarting: $($names -join ', ')"
    & docker restart @ids | Out-Null
    $script:Rc = $LASTEXITCODE
}

function Receive-DockerHostCertificate {
    <#
    .SYNOPSIS
      Copy Certs/<name>/ from a target (the host that issues certificates) into the local layout.
    #>
    param(
        [Parameter(Mandatory)][hashtable]$Target,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$CertsDir,
        [Parameter(Mandatory)][string]$CertName
    )
    $dir = Join-Path $CertsDir $CertName
    if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Force -Path $dir }
    $remoteDir = (($Target.Root -replace '\\', '/').TrimEnd('/')) + "/Certs/$CertName"
    foreach ($f in @('cert.pem', 'chain.pem', 'fullchain.pem', 'privkey.pem', 'cert.pfx', '.renewed-at')) {
        $scpArgs = @('-p', '-q') + @($Target.SshOptions | Where-Object { $_ }) + @("$($Target.Ssh):$remoteDir/$f", (Join-Path $dir $f))
        & scp @scpArgs
        if ($LASTEXITCODE -ne 0 -and $f -in 'fullchain.pem', 'privkey.pem') { throw "[$Name] could not fetch $remoteDir/$f" }
    }
    Write-Host "[$Name] fetched $CertName into $dir"
}

function Get-CertificateInstallShell {
    <#
    .SYNOPSIS
      The sh script that moves staged certificate files into a Certs/<name>/ folder on Linux through a throwaway root
      container (see Install-PushedCertificateLinux for why). Runs as the deploy user; removes the staging folder.
      With -BackupName it first copies the current files, as root, into <dest>/<BackupName>/ (they may be root-owned
      and unreadable to the deploy user).
    #>
    param(
        [Parameter(Mandatory)][string]$StageExpr,
        [Parameter(Mandatory)][string]$Dest,
        [string]$KeyGid = '',
        [string]$BackupName = ''
    )
    $sh = @'
set -eu
stage="__STAGE__"
dest="__DEST__"
keygid="__KEYGID__"
backup="__BACKUP__"
uid="$(id -u)"; gid="$(id -g)"
mkdir -p "$dest" 2>/dev/null || true
docker run --rm -v "$stage":/in:ro -v "$dest":/c alpine:3.24 sh -euc '
  order="cert.pem chain.pem cert.pfx .renewed-at privkey.pem fullchain.pem"
  if [ -n "$4" ] && [ -f /c/fullchain.pem ]; then
    mkdir -p "/c/$4"
    for f in $order; do [ -f "/c/$f" ] && cp -p "/c/$f" "/c/$4/$f"; done
  fi
  for f in $order; do
    [ -f "/in/$f" ] || continue
    cp "/in/$f" "/c/.$f.push"
    chown "$1:$2" "/c/.$f.push"; chmod 644 "/c/.$f.push"
    case "$f" in privkey.pem|cert.pfx)
      if [ -n "$3" ]; then chown "$1:$3" "/c/.$f.push"; chmod 640 "/c/.$f.push"; fi ;;
    esac
  done
  for f in $order; do [ -f "/c/.$f.push" ] && mv -f "/c/.$f.push" "/c/$f"; done
  chmod 755 /c
' sh "$uid" "$gid" "$keygid" "$backup"
rm -rf -- "${stage:?}"
'@
    return $sh.Replace('__STAGE__', $StageExpr).Replace('__DEST__', $Dest).Replace('__KEYGID__', $KeyGid).Replace('__BACKUP__', $BackupName).Replace("`r`n", "`n")
}

function Install-PushedCertificateLinux {
    <#
    .SYNOPSIS
      Put pushed certificate files into Certs/<name>/ on a Linux target, even when the target's viking-certs made
      them root-owned.

    .DESCRIPTION
      Called by Send-DockerHostCertificate. A manual-mode viking-certs on the target runs as root: it replaces
      cert.pfx by mv and, with TLS_KEY_GID, chowns privkey.pem to 0:<gid>, so a plain scp by the deploy user failed
      on the second push ("Permission denied") and could leave a new fullchain.pem beside the old privkey.pem.
      Instead the files go to a staging folder in the deploy user's home, and a throwaway root container copies each
      to a temporary name in the target folder and renames them all into place (privkey.pem and fullchain.pem last,
      back to back, so the renewer's next poll sees a matching pair). Owner is the deploy user, mode 644 (as before:
      services running as another uid read the key); with CertKeyGid the key files (privkey.pem, cert.pfx) get group
      CertKeyGid, mode 640 (the renewer's TLS_KEY_GID rule, Viking 89fa59b0). The staging folder is removed afterwards.
    #>
    param(
        [Parameter(Mandatory)][hashtable]$Target,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string[]]$Files,
        [Parameter(Mandatory)][string]$RemoteDir
    )
    $stage = '.connectomes-certs-push'
    $keyGid = if ($Target.CertKeyGid) { [int]$Target.CertKeyGid } else { '' }
    $installer = Get-CertificateInstallShell -StageExpr "`$HOME/$stage" -Dest $RemoteDir -KeyGid "$keyGid"
    $script = Join-Path ([System.IO.Path]::GetTempPath()) "certs-push-$([guid]::NewGuid().ToString('N')).sh"
    [System.IO.File]::WriteAllText($script, $installer, [System.Text.UTF8Encoding]::new($false))
    try {
        Invoke-Ssh -Target $Target -Command "rm -rf -- `"`$HOME/$stage`" && mkdir -m 700 `"`$HOME/$stage`""
        if ($script:Rc -ne 0) { throw "[$Name] could not create the staging folder ~/$stage" }
        $scpArgs = @('-p', '-q') + @($Target.SshOptions | Where-Object { $_ }) + @($Files) + @($script) + @("$($Target.Ssh):$stage/")
        Write-Host "[$Name] scp $(Split-Path -Leaf $RemoteDir) -> ~/$stage, then install into $RemoteDir"
        & scp @scpArgs
        if ($LASTEXITCODE -ne 0) { throw "[$Name] scp to ~/$stage failed" }
        Invoke-Ssh -Target $Target -Command "sh `"`$HOME/$stage/$(Split-Path -Leaf $script)`""
        if ($script:Rc -ne 0) { throw "[$Name] installing the certificate into $RemoteDir failed (exit $($script:Rc)); the old files are untouched unless the rename step ran" }
    }
    finally { Remove-Item -LiteralPath $script -Force -ErrorAction SilentlyContinue }
}

function Send-DockerHostCertificate {
    <#
    .SYNOPSIS
      Copy Certs/<name>/ to a target over scp, then reload TLS containers (Linux) or rebind IIS (Windows).
    #>
    param(
        [Parameter(Mandatory)][hashtable]$Target,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$CertsDir,
        [Parameter(Mandatory)][string]$CertName
    )
    $src = Join-Path $CertsDir $CertName
    $files = @('cert.pem', 'chain.pem', 'fullchain.pem', 'privkey.pem', 'cert.pfx', '.renewed-at') |
        ForEach-Object { Join-Path $src $_ } | Where-Object { Test-Path -LiteralPath $_ }
    if (-not $files) { throw "Nothing to push: $src is empty" }
    $remoteRoot = ($Target.Root -replace '\\', '/').TrimEnd('/')
    $remoteDir = "$remoteRoot/Certs/$CertName"
    if ($Target.Os -eq 'windows') {
        Invoke-Ssh -Target $Target -Command "New-Item -ItemType Directory -Force -Path '$remoteDir' | Out-Null"
        if ($script:Rc -ne 0) { throw "[$Name] could not create $remoteDir" }
        $scpArgs = @('-p', '-q') + @($Target.SshOptions | Where-Object { $_ }) + @($files) + @("$($Target.Ssh):$remoteDir/")
        Write-Host "[$Name] scp $CertName -> $remoteDir"
        & scp @scpArgs
        if ($LASTEXITCODE -ne 0) { throw "[$Name] scp failed" }
    }
    else {
        Install-PushedCertificateLinux -Target $Target -Name $Name -Files $files -RemoteDir $remoteDir
    }
    # A running viking-certs there (manual mode) notices the new PEMs and restarts the TLS containers itself within
    # its cycle; reloading here as well restarted them twice. Leave it to the renewer.
    if ($Target.Os -ne 'windows') {
        $renewer = Invoke-Ssh -Target $Target -Command "docker ps -q --filter label=com.docker.compose.project=viking-certs"
        if ($script:Rc -eq 0 -and "$renewer".Trim()) {
            Write-Host "[$Name] viking-certs runs there: it restarts the TLS containers itself within its cycle (about 5 min)."
            return
        }
    }
    $reloadVerb = if ($Target.Os -eq 'windows') { 'install-iis' } else { 'reload' }
    Invoke-Ssh -Target $Target -Command (Get-RemotePwshCommand -Target $Target -StackArgs @('certs', $reloadVerb))
    if ($script:Rc -ne 0) { Write-Warning "[$Name] certs $reloadVerb exited $($script:Rc)" }
}
