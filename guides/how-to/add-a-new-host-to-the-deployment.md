# Add a new host to the deployment

Bring one more Ubuntu server into a deployment that already runs: its layout, settings, secrets, the dev box's
target entry, the certificate, its first stack, and the checks.

Use it for a second compute host, or a host that takes a stack off the web host. For the first hosts of a new
deployment, follow [Set up the server hosts](set-up-server-hosts.md). To move a running stack once the host is ready,
and for a Windows IIS host, ask the person who runs your server.

Placeholders: `<new>` is the target key you choose (short, lower case, for example `compute2`); `<new host>` its LAN
name; `<stack>` a stack it will run. Commands run on the dev box in PowerShell 7 unless a step says otherwise. Every
option: [stack.ps1 commands](https://connectomes.pitt.edu/reference/stack-commands.html).

## Before you start

1. **Choose the stacks.** List the stacks the host will run, for example `viking-segmentation`. A public name points
   at one host at a time, through the web host's proxy.
2. **Size it.** For a GPU host: [Size a new compute host](https://connectomes.pitt.edu/how-to/size-a-new-compute-host.html).
3. **Send the requests that take days**:
   - SSH to the new host from the dev box;
   - the firewall request for this host: ask the deploy maintainers for it (it covers the stacks you chose and what
     the host must reach).

   The public names stay on the web host, so no public DNS change is needed. A segmentation host on its own address
   on the LAN needs more from IT: [New segmentation host on its own MAC and IP](https://github.com/jamesra/connectomes-deploy/blob/main/docs/segmentation-host.md).

## 1. Prepare the machine

On the new host, follow [Set up the server hosts](set-up-server-hosts.md), step 2, items 1 to 3: the NVIDIA driver
on a GPU host, `bootstrap-ubuntu.sh`, the connectomes-deploy clone, and the source checkouts. Clone only what the
host's stacks run from:

| Stacks | Checkout | `host.env` key |
|---|---|---|
| `viking-*` except `viking-segmentation` | Viking, branch `dev`, with its `gRPC_Protos` submodule | `VIKING_REPO_ROOT_HOST` |
| `viking-segmentation` | Sam2Trainer, with submodules | `SAM2TRAINER_REPO_ROOT_HOST` |
| `nornir-build`, `nornir-dashboard` | Nornir, with submodules | `NORNIR_REPO_ROOT_HOST` |

## 2. Create the layout

On the new host, name the role nearest to it and the stacks it runs:

```bash
pwsh /srv/connectomes-deploy/Initialize-DockerHost.ps1 -Role compute -Stacks <stack>[,<stack>] -SetUserEnv
```

- `-Stacks` writes the list into `NORNIR_DOCKER_HOST_STACKS`; the role's own list is then ignored.
- `-Role` (`compute` or `web`) fills the host's defaults for that kind of host.
- Add `-VikingRepoRoot /srv/src/Viking` or `-NornirRepoRoot /srv/src/nornir` for the checkouts you cloned. A
  `viking-*` stack other than `viking-segmentation` needs `-VikingRepoRoot` (or `VIKING_REPO_ROOT_HOST` in an
  existing `host.env`); without it the script stops before writing anything. There is no option for Sam2Trainer: for
  `viking-segmentation`, add `SAM2TRAINER_REPO_ROOT_HOST=/srv/src/Sam2Trainer` to `/srv/docker/Run/_host/host.env`
  and run the command again, so it copies that stack's templates.

It never overwrites a file. Each file it makes prints `copied   <path>  (edit it)`. Open a new terminal (or log in again): `stack` is
then the alias for `pwsh /srv/docker/stack.ps1` (in `~/.bashrc`; running the script again replaces that block). The
`Next:` list prints each command with the full path, `/srv/docker/stack.ps1`.

## 3. Fill in host.env

Edit `/srv/docker/Run/_host/host.env` on the new host. The script already filled in the layout root, the checkout
paths and `NORNIR_DOCKER_HOST_STACKS`.

The public names, the certificate name and Identity must be the same as on the web host. These lines hold names,
not secrets; print them on both hosts and copy what differs:

```bash
grep -E '^(VIKING_DOMAIN|TLS_CERT_NAME|VIKING_HOSTNAME_[A-Z_]+|VIKING_IDENTITY_URL|VIKING_IDENTITY_API_URL)=' /srv/docker/Run/_host/host.env
```

Leave out the web host's own keys: `VIKING_COMPUTE_HOST`, `VIKING_IIS_HOST`, `TLS_EMAIL`. Keep `TLS_MODE=manual`: with `-Role compute` the
script wrote it into the new `host.env`, because the host's own `viking-certs` only restarts its services after each
certificate push.

## 4. Add the secrets

Every command here writes values without printing them. Don't paste a value into chat, a ticket or a command line.

1. **Image pulls.** If the host pulls private images from GHCR, put `GITHUB_TOKEN` in
   `/srv/docker/Run/_host/secrets/secrets.env` and log Docker in once, as that file's comment says
   ([Accounts and tokens](accounts-and-tokens.md)).
2. **Shared client secrets.** A stack that signs in to Identity reads its client secret from the host secrets file
   under the same name Identity uses. Copy each from the host that runs `viking-identity`:

   | Stack | Key |
   |---|---|
   | `viking-annotation` | `VIKING_ANNOTATION_CLIENT_SECRET` |
   | `viking-corrections` | `VIKING_CORRECTIONS_CLIENT_SECRET` |
   | `viking-segmentation` | `VIKING_SEGMENTATION_CLIENT_SECRET` |

   ```powershell
   stack.ps1 secrets copy VIKING_SEGMENTATION_CLIENT_SECRET -From web -To <new>
   ```

   Run it after step 5, which makes `<new>` a target. Never run `secrets new` for these keys on the new host: a new
   value is one Identity doesn't know, and every token is refused.
3. **The stack's own settings and secrets.** For a stack that runs on another host today, copy its `Run/<stack>`
   folder from there. For a stack new to the deployment, fill in `Run/<stack>/<stack>.run.env` from its template, then
   generate its own empty secrets on the new host: `stack secrets new <stack>`.

Which file wins when a key is in several: [Find where a stack's setting or secret is set](find-where-a-stacks-setting-or-secret-is-set.md).

## 5. Add the target on the dev box

1. Add an entry under `Targets` in `D:\Docker\Run\_host\targets.psd1`, next to the others:

   % check: skip a fragment of targets.psd1, not a command
   ```powershell
   compute2 = @{
       Ssh        = 'deploy@<new host>'
       SshOptions = @()
       Os         = 'linux'
       Root       = '/srv/docker'
       Stacks     = @('viking-segmentation')
       Repos      = @{
           DEPLOY_REPO_ROOT_HOST      = '/srv/connectomes-deploy'
           SAM2TRAINER_REPO_ROOT_HOST = '/srv/src/Sam2Trainer'
       }
       Tunnels    = @()
       CertPush   = $true
       CertKeyGid = 1001
   }
   ```

   | Field | Set it to |
   |---|---|
   | `Ssh` | The deploy account and the host's LAN name, or a `Host` alias from your SSH config. |
   | `Root` | The host's layout root, `/srv/docker`. `stack.ps1` runs `<Root>/stack.ps1` there. |
   | `Stacks` | The same list as the host's `NORNIR_DOCKER_HOST_STACKS`. `-Images load` and `-Images ghcr` move the images of these stacks; `all` on the host runs its own list. |
   | `Repos` | Each checkout on the host that `-Sync` fast-forwards. Your own checkout of the same key must be pushed first. |
   | `CertPush` | `$true` when any of its stacks serves HTTPS itself (`viking-annotation`, `viking-corrections`, `viking-identity`, `viking-segmentation`); the proxy only passes connections through. `certs push` without `-Target` then includes it after every renewal. |
   | `CertKeyGid` | `1001` on a host running `viking-segmentation`, whose server reads the private key as that group. |

2. Set up key login and turn off password login.
3. Check the entry:

   ```powershell
   stack.ps1 targets
   ```

   The new row shows its `Ssh`, `Os`, `Root` and `Stacks`.

## 6. Put the certificate on it

Only when `CertPush` is `$true`:

```powershell
stack.ps1 certs push -From web -Target <new>
stack.ps1 certs status -Target <new>
```

The push prints `[<new>] ...` lines; the status line `cert <name> issued by '...', expires <date> (<n> days)` must
show `[OK  ]`. From now on, check and push the shared certificate to this host too after each renewal.

## 7. Check the host

```powershell
stack.ps1 doctor -Target <new>
```

Fix every `[FAIL]` line.
Each stack must show `[<stack>] configuration complete` and, for compose stacks, `[<stack>] compose config valid`.
`DNS <name> does not resolve yet` is a warning only.

## 8. Start the first stack

1. Fast-forward the checkouts and build the image on the host (nothing starts yet):

   ```powershell
   stack.ps1 <stack> build -Target <new> -Sync
   ```

   For a stack whose run env names a published image, run `stack.ps1 <stack> pull -Target <new>` instead.
2. Start it and read its first lines:

   ```powershell
   stack.ps1 <stack> up -Target <new>
   stack.ps1 <stack> logs -Target <new> -Tail 50
   ```

3. Its containers and health:

   ```powershell
   stack.ps1 <stack> status -Target <new>
   ```

Users reach it only once the web host's proxy sends a name to it. To route that name, or to take over a stack
another host runs, ask the person who runs your server.

## 9. Add it to the routine

- **Daily check:** `stack.ps1 doctor -Target all` and `stack.ps1 all status -Target all` now include it.
- **Backups:** add an archive of its `Run/` (and any `Data/` its stacks keep).
- **Patches and reboots:** [Patch the OS, Docker or NVIDIA driver](patch-a-host.md) applies to it.

## Troubleshooting

| Message or symptom | Cause | Fix |
|---|---|---|
| `Unknown target '<new>'. Known: ...` | No entry with that key in the dev box's `targets.psd1`, or a typo. | Step 5. |
| `No targets defined. Copy host/example.targets.psd1 to <path>.` | This machine has no `targets.psd1`. | Run the command on the dev box, or create the file there. |
| `<KEY> (<path>) branch '<branch>' is not pushed (HEAD != upstream). Push before -Sync.` | Your own checkout of a `Repos` key has unpushed commits. | Push, or run without `-Sync`. |
| `WARNING: [<new>] -Sync failed, host skipped: [<new>] git sync of <path> failed (exit <n>)` | That path isn't a checkout on the host, or it has local commits that block a fast-forward. | Fix the path in `Repos`, or clean up the checkout on the host. |
| `NORNIR_DOCKER_HOST_STACKS is empty in <path>; list the stacks this host runs (comma separated).` | `Initialize-DockerHost.ps1` ran before `host.env` had the key. | Run step 2 again with `-Stacks`. |
| `<stack>, ... need a Viking checkout on branch dev: pass -VikingRepoRoot <path> (or set VIKING_REPO_ROOT_HOST in host.env). Nothing was written.` | Step 2 named a Viking stack without its checkout. | Clone Viking (step 1), then run step 2 again with `-VikingRepoRoot`. |
| `stack '<stack>' not in any registry: the checkout that registers it is not set in host.env` (step 2), or `stack '<stack>' in NORNIR_DOCKER_HOST_STACKS is not in any registry` (doctor) | The checkout the stack runs from isn't named in `host.env`. The lines under it list the registry files read and not read. | Set its key (step 1's table), then run step 2 again. |
| `docker engine not reachable (is the service running / are you in the docker group?)` | You haven't logged in again since `bootstrap-ubuntu.sh`. | Log out and back in. |
| `nvidia container runtime not registered with docker (...)` | The NVIDIA container toolkit isn't set up on a GPU host. | Run `bootstrap-ubuntu.sh --gpu` again after the driver is installed. |
| `<KEY> is not set on web (...)` from `secrets copy` | The Identity host has no value for that client. | Follow the message: `secrets new viking-identity` there first, or set it by hand there ([Accounts and tokens](accounts-and-tokens.md)). |
| `<KEY> is empty or a placeholder (Run/<stack>/<stack>.run.env, its secrets/secrets.env, or host.env)` | A required key is still empty or `REPLACE_...`. | Fill it in (steps 3 and 4). |
| `Nothing to push: <path> is empty` | The dev box's copy of the certificate wasn't fetched. | Run the push with `-From web`. |
| The status line shows the self-signed or an old certificate | `CertPush` was `$false` when you pushed, or the push wasn't run. | Step 6. |
