# Remote deploy targets for `stack.ps1 ... -Target <name>`.
# Copy to <root>/Run/_host/targets.psd1 on the machine you deploy FROM (usually the dev box).
# Each target needs: an SSH login that works without a password prompt (authorized_keys),
# pwsh 7 on the target, and the target's own layout (Initialize-DockerHost.ps1 run there).
@{
    Targets = @{
        compute = @{
            Ssh        = 'deploy@compute.connectomes.pitt.edu'   # REQUIRED user@host, or a Host alias from ~/.ssh/config
            SshOptions = @()                                      # OPTIONAL e.g. @('-p', '2222') or @('-J', 'jump.example.edu')
            Os         = 'linux'                                  # linux | windows
            Root       = '/srv/docker'                            # that host's NORNIR_DOCKER_USER_ROOT
            Stacks     = @('nornir-dashboard', 'nornir-build', 'viking-certs', 'viking-segmentation')
            Repos      = @{                                       # checkouts that -Sync fast-forwards
                DEPLOY_REPO_ROOT_HOST = '/srv/connectomes-deploy'
                NORNIR_REPO_ROOT_HOST = '/srv/src/nornir'
                VIKING_REPO_ROOT_HOST = '/srv/src/Viking'
                SAM2TRAINER_REPO_ROOT_HOST = '/srv/src/Sam2Trainer'   # viking-segmentation comes from Sam2Trainer
            }
            Tunnels    = @(                                       # stack.ps1 tunnel -Target compute
                '8087:127.0.0.1:80'                               # nornir dashboard UI (NORNIR_DASHBOARD_HOST_PORT, default 80)
                '5678:127.0.0.1:5678'                             # debugpy (NORNIR_DEBUGPY=1)
            )
            CertPush   = $true                                    # `stack.ps1 certs push` (run on web) copies the cert here
            #CertKeyGid = 1001                                    # OPTIONAL: after a push, privkey.pem and cert.pfx are
                                                                  # owner deploy user, this group, mode 640 (viking-
                                                                  # segmentation runs as 1001; same as TLS_KEY_GID).
                                                                  # Default: the files keep their own mode.
        }
        web = @{
            Ssh        = 'deploy@web.connectomes.pitt.edu'
            SshOptions = @()
            Os         = 'linux'
            Root       = '/srv/docker'
            Stacks     = @('viking-proxy', 'viking-certs', 'viking-identity', 'viking-annotation', 'viking-corrections', 'viking-docs')
            Repos      = @{
                DEPLOY_REPO_ROOT_HOST = '/srv/connectomes-deploy'
                VIKING_REPO_ROOT_HOST = '/srv/src/Viking'
            }
            Tunnels    = @(
                '4024:127.0.0.1:4024'                             # Identity .NET remote debugger
                '1433:sql-host.example.edu:1433'                  # SQL Server as seen from web (edit host)
            )
            CertPush   = $false
        }
        iis = @{
            Ssh        = 'administrator@iis-host.example.edu'     # Windows OpenSSH; its DefaultShell must be pwsh
            SshOptions = @()
            Os         = 'windows'
            Root       = 'D:\Docker'
            Stacks     = @('viking-iis')
            Repos      = @{
                DEPLOY_REPO_ROOT_HOST = 'D:\src\git\connectomes-deploy'
                VIKING_REPO_ROOT_HOST = 'D:\src\git\Viking'
            }
            Tunnels    = @()
            CertPush   = $true
        }
    }
}
