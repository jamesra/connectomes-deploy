# Set up the server hosts

Bring up the compute, web and IIS hosts behind `connectomes.pitt.edu` from bare machines to running stacks, driven
from one Windows dev box.

| Host | Machine | Stacks |
|---|---|---|
| compute | Ubuntu server with an NVIDIA GPU | `nornir-build`, `nornir-dashboard`, `viking-certs` (receives the web host's certificate), `viking-segmentation` |
| web | Ubuntu server | `viking-proxy`, `viking-docs`, `viking-certs`, `viking-identity`, `viking-annotation`, `viking-corrections` |
| iis | Windows Server with IIS | `viking-iis` |
| dev box | Windows with Docker Desktop and PowerShell 7 | deploys to all of them with `-Target <name>` |

A stack is one Docker Compose project or launcher script; what each is: [stack.ps1 commands](https://connectomes.pitt.edu/reference/stack-commands.html). The folders this creates:
[Host layout](https://connectomes.pitt.edu/reference/host-layout.html). Every public name is `<service>.connectomes.pitt.edu` and resolves to
the web host, whose proxy passes each TLS connection on unopened.

What you need before step 2: a machine for each host in the table with a login that can `sudo` (or, for the IIS
host, administrator rights), the dev box or an operator machine to deploy from, and the names, certificate and
accounts of step 1. Nothing here works from the dev box alone: with no host to log in to, read the pages, then
rehearse on a copy with
[Rehearse a stack change on a scratch layout](rehearse-a-stack-change-on-a-scratch-layout.md).

In the commands, `stack.ps1` is the launcher in the layout root (on Ubuntu, `stack` works after step 2 in a new terminal; the full path always works). The
domain is `VIKING_DOMAIN` in step 4: these pages show `connectomes.pitt.edu`; use your own parent domain.

## 1. Request what takes time

Send the DNS, firewall, certificate and account requests first:
[Accounts and tokens, step 1](accounts-and-tokens.md). For the firewall rules, ask the person who runs your
server.

## 2. Prepare each Ubuntu server

On the compute host, install the NVIDIA driver first: `sudo ubuntu-drivers install`, then reboot.

On each server, logged in as the account you will deploy as (it must be able to `sudo`):

1. Install Docker, PowerShell 7 and the rest:

   ```bash
   curl -fsSL https://raw.githubusercontent.com/jamesra/connectomes-deploy/main/bootstrap-ubuntu.sh -o bootstrap-ubuntu.sh
   sudo bash bootstrap-ubuntu.sh --gpu        # compute host
   sudo bash bootstrap-ubuntu.sh --open-web   # web host
   ```

   Log out and back in (this adds you to the `docker` group).

   The script also caps each container's console log and sets the address pools for new networks in
   `/etc/docker/daemon.json`, keeping what is already there
   ([Before creating a Docker network on a shared host](https://connectomes.pitt.edu/how-to/before-creating-a-docker-network-on-a-shared-host.html)), and
   restarts Docker. Containers already running: see [Less common](#setup-docker-not-restarted).
2. Clone connectomes-deploy:

   ```bash
   git clone https://github.com/jamesra/connectomes-deploy.git /srv/connectomes-deploy
   ```

3. Clone the source checkouts the host's stacks run from.

   Compute host:

   ```bash
   git clone --recurse-submodules https://github.com/jamesra/nornir.git /srv/src/nornir
   git clone --recurse-submodules https://github.com/jamesra/Sam2SegmentationTrainer.git /srv/src/Sam2Trainer
   ```

   Both hosts also need Viking (it defines `viking-certs` and the web host's stacks; only its `gRPC_Protos`
   submodule is needed):

   ```bash
   git clone -b dev https://github.com/jamesra/Viking.git /srv/src/Viking
   git -C /srv/src/Viking submodule update --init gRPC_Protos
   ```

4. Create the host layout.

   Compute host:

   ```bash
   pwsh /srv/connectomes-deploy/Initialize-DockerHost.ps1 -Role compute -NornirRepoRoot /srv/src/nornir -VikingRepoRoot /srv/src/Viking -SetUserEnv
   ```

   Web host:

   ```bash
   pwsh /srv/connectomes-deploy/Initialize-DockerHost.ps1 -Role web -VikingRepoRoot /srv/src/Viking -SetUserEnv
   ```

   It prints each file it made (`copied ... (edit it)`), a `Next:` list (the order `all up` uses, each command with the
   launcher's full path, `/srv/docker/stack.ps1`) and runs `doctor`. `Next:` also says `doctor reports FAIL until the
   secrets, the certificate and the source checkouts exist`; the output ends with `[FAIL]` lines for every empty setting, secret and the missing certificate, and
   `<n> problem(s).`: expected until sections 4 to 6 below.

5. Compute host only: fill in the Sam2Trainer checkout (`Initialize-DockerHost.ps1` has no option for it).
   `bootstrap-ubuntu.sh` ends with the command, which sets the empty `SAM2TRAINER_REPO_ROOT_HOST=` line of
   `/srv/docker/Run/_host/host.env`:

   ```bash
   sed -i 's|^SAM2TRAINER_REPO_ROOT_HOST=$|SAM2TRAINER_REPO_ROOT_HOST=/srv/src/Sam2Trainer|' /srv/docker/Run/_host/host.env
   ```

   Then run item 4 again: its closing note says "and run the Initialize-DockerHost line again (it registers
   viking-segmentation from that checkout)", and it copies the `viking-segmentation` templates.
6. Open a new terminal (or log in again). The script's `-SetUserEnv` wrote the exports into `~/.profile` and
   the alias `stack` (for `pwsh -NoLogo -NoProfile -File /srv/docker/stack.ps1`) into `~/.bashrc`, each between
   `# >>> nornir docker host (Initialize-DockerHost.ps1) >>>` and `# <<< nornir docker host <<<`. Running item 4 again
   replaces the block.

## 3. Prepare the dev box

In PowerShell 7, with the connectomes-deploy, Nornir and Viking checkouts cloned under `D:\src\git`. A machine
that only deploys and runs no stack is set up with
[Set up a new operator machine](set-up-a-new-operator-machine.md) instead; then go on at step 4.

1. Create the layout and the targets file:

   ```powershell
   D:\src\git\connectomes-deploy\Initialize-DockerHost.ps1 -Role dev -NornirRepoRoot D:\src\git\nornir -VikingRepoRoot D:\src\git\Viking -WithTargets -SetUserEnv
   ```

   `-SetUserEnv` adds no `stack` alias and no `PATH` entry on Windows. Open a new shell and run the launcher by the full
   path `Next:` prints (`D:\Docker\stack.ps1`) wherever the steps below write `stack.ps1`.

2. Edit `D:\Docker\Run\_host\targets.psd1`: `Ssh`, `Root` and `Repos` for each target. The compute target's
   `Repos` includes the Sam2Trainer checkout (`SAM2TRAINER_REPO_ROOT_HOST`), so `-Sync` updates it too; check its path.
3. Set up key login to every server and turn off password login.
   The IIS host needs Windows OpenSSH with `pwsh` as its default shell.

## 4. Fill in the settings

On each host, `Initialize-DockerHost.ps1` copied a template into every file below. Edit them on that host.

- `Run/_host/host.env`: `VIKING_DOMAIN` (your parent domain), `TLS_MODE` (`letsencrypt`, `acme-eab` or `manual`:
  [how each gets the certificate](https://connectomes.pitt.edu/reference/viking/server/deployment/tls.html)), `TLS_EMAIL` (checkout paths and `NORNIR_DOCKER_HOST_STACKS`
  are filled in). Compute host: keep the `TLS_MODE=manual` that `-Role compute` wrote; its `viking-certs` only
  receives the web host's certificate. Web host: also `VIKING_COMPUTE_HOST` and `VIKING_IIS_HOST`, the LAN names or
  addresses the proxy uses.
- `Run/<stack>/<stack>.run.env` for every stack the host runs. Each key is described in the template; Viking
  service keys are in the [Viking deployment pages](https://connectomes.pitt.edu/reference/viking/server/deployment/toctree.html).
- Web host: `DOCS_REPO` and `DOCS_SYNC_UID` in `Run/viking-docs/viking-docs.run.env`.
- Compute host: the NAS shares ([appliance nas shares](https://connectomes.pitt.edu/how-to/run-the-build-appliance.html#appliance-nas-shares)).
- Accounts and generated secrets: [Accounts and tokens, steps 2 to 4](accounts-and-tokens.md).
- Web host: the Identity names and client secrets, below.

Web host, before the first `viking-identity` start: put the Identity data-protection keys from the machine where
Identity ran before into `/srv/docker/Data/viking-identity/DataProtectionKeys/`. Without them every user is signed
out. They are not in git.

(setup-identity-names)=
### Web host: Identity names and client secrets

`viking-annotation` and `viking-corrections` each have a name in Identity, which you pick now (Identity need not
run yet). Until their Identity resources exist, the annotation server refuses every call for lack of rights, and the
correction service logs `Startup section-correction rebuild failed` and answers that Identity is unavailable.

1. Client secrets, on the web host:

   ```bash
   stack secrets new viking-identity
   ```

   Copy `IDENTITY_SERVER_API_SECRET` from `Run/viking-identity/` into `Run/_host/secrets/secrets.env` as
   `VIKING_ANNOTATION_CLIENT_SECRET`, without printing it ([Accounts and tokens](accounts-and-tokens.md), step 4.4);
   a value `stack secrets new viking-annotation` generates is unknown to Identity. Then:

   ```bash
   stack secrets new viking-identity VIKING_CORRECTIONS_CLIENT_SECRET
   ```

2. Choose the two names and write them: `IdentityServer__AnnotationServerName` in
   `Run/viking-annotation/viking-annotation.run.env` (for example `RC1`) and `CorrectionService__Name` in
   `Run/viking-corrections/viking-corrections.run.env`.
3. Check and start the host: steps 5 and 6 below (`doctor`, then `all up`). Two doctor lines belong to this list:

   | Line | Fix |
   |---|---|
   | `[FAIL] [viking-corrections] CorrectionService__Name is empty or a placeholder (Run/viking-corrections/viking-corrections.run.env, its secrets/secrets.env, or host.env): choose a name now; after Identity is up, create the CorrectionService resource with that name in the Identity management site and assign its volumes` | Item 2. |
   | `[FAIL] [viking-annotation] VIKING_ANNOTATION_CLIENT_SECRET must equal viking-identity's IDENTITY_SERVER_API_SECRET (copy it; don't generate a new one)` | Item 1: copy it again, then restart `viking-annotation`. |

4. After step 6, in the Identity management site, create the AnnotationServer and CorrectionService resources with
   exactly those names, and assign the correction service its volumes
   ([Section correction](https://connectomes.pitt.edu/reference/viking/server/deployment/corrections.html)). The annotation server works at once
   (it reads rights on each call); the correction service rebuilds at its next run (`Rebuild__Cron`), or now after:

   ```bash
   stack viking-corrections restart
   ```

## 5. Check every host

```powershell
stack.ps1 doctor -Target all
```

Fix every `[FAIL]` line. Certificate lines fail until step 6, and DNS lines warn until the DNS request is done.

## 6. Start the web host and get the certificate

1. Start the proxy (Let's Encrypt checks the name through it on port 80), then get and check the certificate:

   ```powershell
   stack.ps1 viking-proxy up -Target web
   stack.ps1 certs letsencrypt -Target web
   stack.ps1 certs status -Target web
   ```

   No port 80: see [Less common](#setup-no-port-80).
2. Copy the certificate to the hosts that terminate TLS themselves (every target with `CertPush = $true`: compute
   and iis):

   ```powershell
   stack.ps1 certs push -From web
   ```

3. Start the rest of the web host:

   ```powershell
   stack.ps1 all up -Target web
   ```

4. Create the annotation and correction resources in Identity:
   [Identity names and client secrets](#setup-identity-names), item 4.
5. Check the documentation site and send the bare domain to it (ask the person who runs your server).

## 7. Start the compute host

One command starts the four stacks in `NORNIR_DOCKER_HOST_STACKS` order:

```powershell
stack.ps1 all up -Target compute
```

`all up` runs one host's stacks in that order and stops at the first one that fails, because the later stacks need
the earlier ones; fix it and run `all up` again. With `-Target all` and `-Sync`, hosts are independent: a host whose
sync fails is skipped with a warning (exit 1) and the others go on.

`viking-segmentation up` starts the default model. Add the others on the compute host with
`stack viking-segmentation model <prefix> <file.pt>`
([Viking segmentation](https://connectomes.pitt.edu/reference/viking/server/deployment/segmentation.html)).

## 8. Deploy the IIS host

Ask the person who runs your server to set up the IIS host, in this order: Windows features and
runtimes, the certificate, the shared binaries, each volume's
pools and applications, then each volume's Export, test sets and the Export Portal. `stack.ps1 viking-iis deploy
-Target iis` alone is not enough: it runs only `Deploy-VikingIis.ps1 -Action Annotation` (the WCF annotation
server's binaries to `Release`) and creates no pools or applications, nor copies OData or Export.

`certs push` in step 6 already installed the certificate there; after changing the PFX by hand, run
`stack.ps1 certs install-iis -Target iis`. What runs on the host:
[IIS legacy services](https://connectomes.pitt.edu/reference/viking/server/deployment/iis_legacy_services.html).

## 9. Final check

```powershell
stack.ps1 doctor -Target all
stack.ps1 all status -Target all
```

Every `doctor` line should be `[OK  ]` or `[INFO]`, it should end with `All checks passed.`, and every health line
of `status` should start with `[OK  ]`. From here on, updates are
[Deploy and update stacks](deploy-and-update-stacks.md); problems are
[Troubleshoot the server hosts](troubleshoot-server-hosts.md).

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| `bootstrap-ubuntu.sh installs packages, so run it with sudo: sudo bash bootstrap-ubuntu.sh ...` | Run without `sudo`. | Step 2.1 as written. |
| `No deploy user. You are running as root directly, so there is no sudo account to default to.` | Logged in as `root`, so the script can't tell which account deploys. | Log in as the deploy account and use `sudo`, or add `--user <account>`. |
| `The deploy user '<name>' does not exist on this host. --user must name an existing account.` | `--user` names no account. | Create it (`sudo adduser <name>`) or leave `--user` out. |
| `<stacks> need a Viking checkout on branch dev: pass -VikingRepoRoot <path> (or set VIKING_REPO_ROOT_HOST in host.env). Nothing was written.` | `Initialize-DockerHost.ps1` ran before the Viking clone, or without `-VikingRepoRoot`. | Step 2.3, then step 2.4 again. |
| `[FAIL] stack '<stack>' in NORNIR_DOCKER_HOST_STACKS is not in any registry` | The checkout that defines the stack is not set in `host.env`. | Set its `*_REPO_ROOT_HOST` key; for `viking-segmentation`, step 2.5. |
| `[FAIL] no certificate at <folder> (stack.ps1 certs letsencrypt \| acme-eab \| manual)` | No certificate yet. | Expected until step 6. |
| `[WARN] DNS <name> does not resolve yet` | The DNS request of step 1 is not done. | Wait for it; check again. |
| `[WARN] nvidia-smi not on PATH (GPU stacks fall back to CPU or fail)` | The NVIDIA driver is not installed on the compute host. | The first command of step 2, then reboot. |
| `[WARN] nvidia container runtime not registered with docker (install nvidia-container-toolkit; nvidia-ctk runtime configure --runtime=docker)` | `bootstrap-ubuntu.sh` ran without `--gpu`, or before the driver. | Run it again with `--gpu` (it is safe to repeat). |
| `Stack <stack> is not configured. Fix the items above (stack.ps1 doctor lists everything).` | A required setting or secret is empty; the red lines above it name each one. | Step 4; [Read `stack.ps1` config and up refusals](read-stack-ps1-config-and-up-refusals.md). |
| `WARNING: <stack> failed (exit <n>); stopping.` | `all up` stops at the first stack that fails; the later stacks did not start. | Fix that stack, then run `all up` again: stacks already running are left alone. |

## Less common

(setup-no-port-80)=
### No port 80 for Let's Encrypt

In step 6, use `TLS_MODE=acme-eab` and `stack.ps1 certs acme-eab -Target web`, or install Pitt IT's certificate with
`stack.ps1 certs manual -Target web -Cert <crt> -Key <key> -Chain <chain>`
([Viking TLS](https://connectomes.pitt.edu/reference/viking/server/deployment/tls.html)).

(setup-docker-not-restarted)=
### Docker was not restarted

On a server where containers already run, `bootstrap-ubuntu.sh` prints
`containers are running, so the daemon was NOT restarted.` Run `sudo systemctl restart docker` at a quiet moment, then
`stack <stack> restart` for each stack: only containers created after the restart get the log limit. `nornir-build`'s
`restart` keeps its container; use `rebuild` when no build runs.
