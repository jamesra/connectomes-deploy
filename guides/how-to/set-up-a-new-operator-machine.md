# Set up a new operator machine

Make a Windows or Linux machine that deploys the stacks to the hosts with `stack.ps1 -Target` but runs no service
itself and holds no host secrets.

An operator machine replaces the [dev box](https://connectomes.pitt.edu/reference/host-layout.html#dev-box) as the place you deploy from, or
adds a second one (a laptop, a second operator). Everything it does goes over SSH to the hosts; each host keeps its
own settings, secrets, certificate and registry login. A machine that also runs services is a host: set it up with
[Set up the server hosts](set-up-server-hosts.md) instead.

Placeholders: `<host>` is a target key in `targets.psd1` (for example `web`), `<root>` this machine's layout root.

## What it holds, and what it must not

| Holds | Must not hold |
|---|---|
| A connectomes-deploy checkout | A copy of any host's `Run/_host/secrets/secrets.env` values or `Run/<stack>/secrets/` |
| `<root>/Run/_host/targets.psd1` (names and paths, no secrets) | The certificate's private key (`<root>/Certs/` stays empty) |
| Your own SSH private key, with a passphrase | Someone else's key, or a key without a passphrase |
| Optional: Viking, Nornir and Sam2Trainer checkouts you change code in | Host archives, database backups, Identity's data-protection keys |
| Optional: a GitHub token, only if this machine publishes images | A host's GitHub token |

If the machine is lost, delete its key's line from the deploy account's `~/.ssh/authorized_keys` on every Linux host,
and from `administrators_authorized_keys` on the IIS host, the same day.

The Windows commands below use the default root `D:\Docker`; use your own `<root>` if you chose another.

## 1. Install the tools

- **Windows:** PowerShell 7 (`winget install Microsoft.PowerShell`), Git for Windows. The OpenSSH client is part of
  Windows.
- **Linux:** `pwsh` (PowerShell 7, from Microsoft's package repository for your distribution), `git`,
  `openssh-client`. Don't run `bootstrap-ubuntu.sh` here: it installs Docker and changes the firewall, which a machine
  that runs nothing doesn't need.

The pages write the launcher as `stack.ps1`. On Linux, `stack` works after step 3 in a new terminal; the full path always works.

Docker is not needed. Only `-Images load` (send images that exist on this machine) and building images locally use
it; with `-Images build` (the default) or `-Images ghcr` each host builds or pulls its own.

## 2. Clone connectomes-deploy

Windows:

```powershell
git clone https://github.com/jamesra/connectomes-deploy.git D:\src\git\connectomes-deploy
```

Linux:

```bash
git clone https://github.com/jamesra/connectomes-deploy.git ~/src/connectomes-deploy
```

The other checkouts are optional. `-Sync` fast-forwards the hosts' checkouts either way. When this machine has a
checkout of the same repository (named in its `host.env`), `-Sync` first refuses if your local branch is not pushed,
which stops you deploying work that only exists here. Clone Viking, Nornir or Sam2Trainer only if you change code
on this machine. Step 3 records them: add `-NornirRepoRoot <path>` and `-VikingRepoRoot <path>` to its command. For a
Sam2Trainer checkout there is no option; set `SAM2TRAINER_REPO_ROOT_HOST=<path>` in `<root>/Run/_host/host.env`.

## 3. Create the layout and the targets file

Windows (with no `D:` drive, add `-Root C:\Docker`):

```powershell
D:\src\git\connectomes-deploy\Initialize-DockerHost.ps1 -Role operator -SetUserEnv
```

Linux (a folder in your home, so no `sudo` is needed):

```bash
pwsh ~/src/connectomes-deploy/Initialize-DockerHost.ps1 -Role operator -Root ~/docker -SetUserEnv
```

`-Role operator` writes `NORNIR_DOCKER_HOST_STACKS=none` into `<root>/Run/_host/host.env`, so this machine runs no
stack, and copies the targets template. It prints `copied ... targets.psd1 (edit it)`, the files it made, and
`Next:` with two steps (edit the targets file; run `doctor`, then `doctor -Target all`: steps 4 and 6 below), each
with the launcher's full path (`<root>/stack.ps1`), then runs `doctor`, which on this machine checks only `ssh`, `scp`, `git`,
PowerShell 7 and that the targets file has entries (the template's count; step 4 replaces them).

A `stack.ps1 all ...` command that forgets `-Target` runs nothing here. A single-stack command without `-Target`
still tries to run on this machine, and fails only because Docker or the stack's checkout is missing; check every
command for `-Target` before you press Enter.

Open a new terminal (or log in again); on Linux the script prints `open a new terminal (or re-login) to pick them up`.
Linux: `-SetUserEnv` writes the `NORNIR_DOCKER_USER_ROOT` exports into `~/.profile` and the `stack` alias for
`<root>/stack.ps1` into `~/.bashrc`, so every interactive `bash` has it. Each part sits between
`# >>> nornir docker host (Initialize-DockerHost.ps1) >>>` and `# <<< nornir docker host <<<`; running the script
again (a new `-Root`, a moved checkout) replaces the block, and your other lines stay. Windows: `-SetUserEnv` adds no
`PATH` entry; run the full path `<root>\stack.ps1`, as `Next:` prints it, wherever these pages write `stack.ps1`.

## 4. Fill in the targets file

Replace the template's entries in `<root>/Run/_host/targets.psd1`:

- **From an operator who already deploys:** copy their `Run/_host/targets.psd1`. It holds names and paths only.
- **From scratch:** one entry per host, each field read from the host itself:
  [Set up the operator machine's targets file](set-up-the-operator-machines-targets-file.md). Do step 5 first: reading
  a field needs a working SSH login.
- **No host yet:** leave the template's entries, finish steps 1 to 3 and run `stack.ps1 doctor` (it passes on the
  template). Steps 5 to 7 need a host: the hosts are built with
  [Set up the server hosts](set-up-server-hosts.md) by someone who can reach the bare machines. To practise without
  one, use [Rehearse a stack change on a scratch layout](rehearse-a-stack-change-on-a-scratch-layout.md).

## 5. Give your key to every host

1. Make your own key, with a passphrase, and load it into the SSH agent so `stack.ps1` doesn't prompt for each
   command.
2. Send the public key (`.pub`) to an operator who can already log in. They add it to the deploy account of each
   Linux host and to `administrators_authorized_keys` on the IIS host. Never copy a private key
   between machines or people.

## 6. Check

```powershell
stack.ps1 doctor
stack.ps1 doctor -Target all
stack.ps1 all status -Target all
```

- `doctor` checks this machine: `operator host (NORNIR_DOCKER_HOST_STACKS=none): checking ssh, git, pwsh and
  targets only`, then one line each for `ssh`, `scp`, `git`, PowerShell and `targets: <your target keys>`. It ends
  with `All checks passed.`
- `doctor -Target all` runs on each host with no password prompt. Its `[WARN]` lines are about the hosts.
- `all status` shows each host's containers.

From here, deploy as in [Deploy and update stacks](deploy-and-update-stacks.md).

## 7. Keep it clean

- **Shared client secrets:** copy them host to host, never through a file here:

  ```powershell
  stack.ps1 secrets copy VIKING_SEGMENTATION_CLIENT_SECRET -From web -To compute
  ```

  `-From local` or `-To local` would read or write this machine's secrets file; don't use `local` here.
- **The certificate:** `stack.ps1 certs push -From web` fetches it into a private temporary folder and removes it
  afterwards. Check that no copy stayed:

  ```powershell
  Get-ChildItem D:\Docker\Certs
  ```

  Nothing should be listed.
- **The secrets file** (`Run/_host/secrets/secrets.env`) should have no values. List its key names and states,
  without the values:

  ```powershell
  stack.ps1 secrets list
  ```

  On a clean operator machine every row says `empty` (or it prints `No secret keys in ...`); `GITHUB_TOKEN` says
  `set` only if this machine publishes images.
- **Publishing images** from this machine needs Docker and a token with `write:packages`:
  [Release Nornir images](https://github.com/jamesra/nornir/blob/dev/guides/how-to/release-nornir-images.md) and
  [Publish and pin a release image set](publish-and-pin-a-release-image-set.md). The hosts have their own pull
  tokens.

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| `No targets file at <path>` (from `stack.ps1 targets`) | No `targets.psd1` in this layout, or `NORNIR_DOCKER_USER_ROOT` points at another root. | Step 3, then step 4; open a new shell after `-SetUserEnv`. |
| `No targets defined. Copy host/example.targets.psd1 to <path>.` | The same, from a command with `-Target`. | Step 4. |
| `Unknown target '<host>'. Known: ...` | No entry with that key. | Use a key from the list, or add the entry (step 4). |
| An `all` command prints nothing and changes nothing | It had no `-Target`, so it ran against this machine, which runs no stacks. | Add `-Target <host>`. |
| `[FAIL] no targets file <path> (copy host/example.targets.psd1)` (from `doctor`) | No `targets.psd1` in this layout. | Step 3, then step 4. |
| `[FAIL] <path> has no 'Targets = @{ ... }' table, or it is empty (see host/example.targets.psd1)` (from `doctor`) | The file is there, but its entries are not inside `Targets = @{ ... }`, or that table has no entries. | Step 4. |
| `[FAIL] docker CLI not installed ...`, then `[FAIL] NORNIR_DOCKER_HOST_STACKS is empty in <path>; list the stacks this host runs (comma separated).` (from `doctor`) | `host.env` lacks `NORNIR_DOCKER_HOST_STACKS=none`, so `doctor` checks this machine as a host. | Set the line to `NORNIR_DOCKER_HOST_STACKS=none`. Step 3 fills it only when it is empty; it never changes a value. |
| `[FAIL] NORNIR_DOCKER_HOST_STACKS is empty in <path>; list the stacks this host runs (comma separated).` (from `stack.ps1 all ...` without `-Target`) | The same line is empty, so `all` has no stack list. | The same fix. |
| `Permission denied (publickey)` | Your key is not on that host, or not loaded in the SSH agent. | Step 5. |
| `WARNING: [<host>] exit 255 (ssh failed: check the name, port, host key and your key; try: ssh <login> true)` | SSH did not connect (the first try gives up after 15 s). | Run the `ssh <login> true` it names; [Read `stack.ps1 -Target` SSH failures](read-stack-ps1-target-ssh-failures.md). |
| `WARNING: [<host>] exit 127 (pwsh not found on the target: install PowerShell 7 there)` | The host has no `pwsh` for a non-interactive login. | Install PowerShell 7 on the host. |
| `<KEY> (<path>) branch '<branch>' is not pushed (HEAD != upstream). Push before -Sync.` | A local checkout named in this machine's `host.env` has commits that aren't pushed. | Push them, or drop `-Sync`. |
| `Image <image> not present locally; skipping` | `-Images load` on a machine without the image (or without Docker). | Use `-Images ghcr` or the default `build`. |
| `-Root and -Target together: ...` | `-Root` names a layout on this machine; the target uses its own. | Drop `-Root`. |
| `Not found: <path> (set DEPLOY_REPO_ROOT_HOST in Run/_host/host.env)` | The connectomes-deploy checkout moved. | Fix `DEPLOY_REPO_ROOT_HOST` in `<root>/Run/_host/host.env`. |
