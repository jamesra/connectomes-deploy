# Set up the operator machine's targets file

Write one entry per host in the operator machine's `targets.psd1`, read each field from the host itself, and check
the file before you deploy with it.

`stack.ps1 ... -Target <host>` looks up `<host>` in `<root>/Run/_host/targets.psd1` on the machine you run it on,
logs in with the entry's `Ssh`, and runs `<Root>/stack.ps1` there. A wrong field does not damage a host, but it
sends a command to the wrong host or folder, pulls the wrong images, or leaves a checkout out of `-Sync`.

Before you start: the operator machine is set up and your SSH key is on every host
([Set up a new operator machine](set-up-a-new-operator-machine.md), steps 1 to 3 and 5).

Placeholders: `<host>` is a target key (`web`, `compute`, `iis`), `<login>` the host's deploy account and name
(`deploy@<host name>`), `<root>` the host's layout root.

## 1. Start with the fields that reach each host

Open `<root>/Run/_host/targets.psd1` on the operator machine (Windows default: `D:\Docker\Run\_host\targets.psd1`).
`Initialize-DockerHost.ps1 -Role operator` copied the template there; without it, copy `host/example.targets.psd1`
from your connectomes-deploy checkout.

Replace the template's entries with one entry per host. Fill in only what you need to log in; leave the rest empty
for now:

% check: skip a fragment of targets.psd1, not a command
```powershell
@{
    Targets = @{
        web = @{
            Ssh        = 'deploy@<host name>'
            SshOptions = @()
            Os         = 'linux'
            Root       = '/srv/docker'
            Stacks     = @()
            Repos      = @{}
            Tunnels    = @()
            CertPush   = $false
        }
    }
}
```

- **Keys:** use the keys the other operators use (`web`, `compute`, `iis`). Commands on this site, such as
  `stack.ps1 certs push -From web`, name them.
- **`Ssh`:** `user@host`, or a `Host` alias from your `~/.ssh/config`. A non-standard port or a jump host goes in
  `SshOptions`, for example `@('-p', '2222')`.
- **`Os` and `Root`:** `linux` and `/srv/docker`, or `windows` and `D:\Docker` (the IIS host), unless the host was set
  up with another `-Root`. Step 2 shows the real values.
- The file is a PowerShell data file: literal strings, numbers, `@()`, `@{}`, `$true` and `$false` only. No
  `$env:` values, no expressions.

## 2. Read `Os` and `Root` from each host

```powershell
stack.ps1 targets
stack.ps1 doctor -Target all
```

`targets` prints one row per entry (`Target`, `Ssh`, `Os`, `Root`, `Stacks`). `doctor -Target all` logs in to each
host in turn; each section starts with `==== <host> (<login>) ====`, then:

| Line | Field it checks |
|---|---|
| `[INFO] host: <name>  os: <description>  pwsh: <version>` | `Os`: `windows` for a Windows description, otherwise `linux`. |
| `[INFO] layout root: <path>` | `Root`: must be this path exactly. |
| `[OK  ] [<stack>] configuration complete`, or `[FAIL] [<stack>] ...` | `Stacks` (step 3): one line per stack the host runs. |
| `[OK  ] Viking checkout on dev (<path>)` | `Repos` (step 4): the Viking checkout. |

A section that ends in `WARNING: [<host>] exit <n>` with no `[INFO]` lines never reached `stack.ps1`: see
Troubleshooting. The other `[WARN]` and `[FAIL]` lines are about the host, not the targets file.

## 3. Fill in `Stacks` and `CertPush`

`Stacks` is the host's own list (its `NORNIR_DOCKER_HOST_STACKS`): copy the names from the `[<stack>]` doctor lines.
Then cross-check with the secrets each host holds:

```powershell
stack.ps1 secrets list -Target all
```

It prints key names with `set`, `empty`, `placeholder` or `missing`, never values. Its `Scope` column is `host` (the
host's shared secrets file) or one of the host's stacks; every stack name there must be in that host's `Stacks`. The
`File` column starts with the host's `Root`.

`all` on a host always runs the host's own list. `Stacks` picks the images `-Images load` sends; a stack missing from
it deploys with the image the host already has. For `-Images ghcr` the host pulls its own list (`all pull`), but only
if `Stacks` is not empty; otherwise `stack.ps1` warns
`-Images ghcr: target '<key>' has no Stacks in targets.psd1, so no images are pulled or sent there.`

Set `CertPush`, and `CertKeyGid` on a host that runs `viking-segmentation`, as in the field table of
[Add a new host to the deployment](add-a-new-host-to-the-deployment.md), step 5.

## 4. Fill in `Repos`

`Repos` names each checkout on the host that `-Sync` fast-forwards (`git pull --ff-only`). List the host's checkout
paths from its `host.env` (settings only; secrets are in a separate file):

```bash
ssh <login> grep _REPO_ROOT_HOST <root>/Run/_host/host.env
```

On the IIS host (OpenSSH with PowerShell as its shell):

```bash
ssh <login> Select-String _REPO_ROOT_HOST D:\Docker\Run\_host\host.env
```

Copy each `<KEY>=<path>` line into `Repos` as `<KEY> = '<path>'`. Leave out a checkout you never want `-Sync` to
touch. Check that each path is a checkout, without changing it:

```bash
ssh <login> git -C <path> log -1 --oneline
```

## 5. Add tunnels (optional)

`Tunnels` lists the `localhost:<port>` forwards `stack.ps1 tunnel -Target <host>` opens, in `ssh -L` form
(`<local port>:<address seen from the host>:<port>`). For which ports exist, ask the person who runs your server.

## 6. Check the whole file

```powershell
stack.ps1 targets
stack.ps1 doctor
stack.ps1 doctor -Target all
stack.ps1 secrets list -Target all
```

| Check | Expect |
|---|---|
| `targets` | One row per host, with the `Os`, `Root` and `Stacks` from steps 2 and 3. |
| `doctor` (this machine) | `[OK  ] targets: <your keys>` and `All checks passed.` |
| `doctor -Target all` | Every host section has `[INFO] layout root:` equal to its `Root`. |
| `secrets list -Target all` | Every stack in a `Scope` column is in that host's `Stacks`. |

The output of `doctor` and `secrets list` names your hosts, accounts and folders. Don't paste it into a ticket or a
public chat unedited: see the redaction row below.

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| `No targets file at <path>` (from `targets`) | No `targets.psd1` in this machine's layout, or `NORNIR_DOCKER_USER_ROOT` points at another root. | Step 1; open a new shell after `Initialize-DockerHost.ps1 -SetUserEnv`. |
| `No targets defined. Copy host/example.targets.psd1 to <path>.` | The same, from a command with `-Target`. | Step 1. |
| `[FAIL] no targets file <path> (copy host/example.targets.psd1)` (from `doctor`) | The same, from `doctor`. | Step 1. |
| `[FAIL] <path> has no 'Targets = @{ ... }' table, or it is empty (see host/example.targets.psd1)` (from `doctor`) | The file is there, but the entries are not inside `Targets = @{ ... }`, or that table has no entries. | Compare the file with the step 1 example. |
| `Unknown target '<host>'. Known: ...` | No entry with that key, or a typo. | Use a key from the list, or add the entry. |
| `Cannot generate a PowerShell object for a ScriptBlock evaluating dynamic expressions.` | A value is a variable or an expression (`$env:...`, `Join-Path ...`). | Write the literal string. |
| `The file '<path>' could not be parsed as a PowerShell Data File.` | A syntax error: a missing `=`, quote, `@` or closing brace. | Compare the entry with the step 1 example. |
| `ssh: Could not resolve hostname <name>: ...`, then `WARNING: [<host>] exit 255` | `Ssh` names a host this machine can't resolve. | Correct `Ssh`, or add a `Host` alias to `~/.ssh/config`. |
| `Permission denied (publickey)` | Your key is not on that host, or not loaded in the SSH agent. | [Set up a new operator machine](set-up-a-new-operator-machine.md), step 5. |
| `&: The term '<Root>/stack.ps1' is not recognized as a name of a cmdlet, function, script file, or executable program.` (Linux host) | `Root` is not the host's layout root, or the host was never set up with `Initialize-DockerHost.ps1`. | Ask the host's operator for its root, or log in and run `ls /srv/docker/stack.ps1`; correct `Root`. |
| `The argument '<Root>\stack.ps1' is not recognized as the name of a script file.` (Windows host) | The same, on the IIS host. | Correct `Root`. |
| `WARNING: [<host>] -Sync failed, host skipped: [<host>] git sync of <path> failed (exit <n>)` (with `-Sync`) | A `Repos` path is not a checkout on that host, or the host's checkout has local commits. | Step 4. |
| `<KEY> (<path>) branch '<branch>' is not pushed (HEAD != upstream). Push before -Sync.` | Your own checkout of a `Repos` key has unpushed commits. | Push them, or drop `-Sync`. |
| `certs push: pass -Target <name> or set CertPush = $true on targets in targets.psd1` | No entry has `CertPush = $true`. | Step 3. |
| `tunnel needs -Target <name>` | `tunnel` without `-Target`. | Add `-Target <host>`. |
| `tunnel needs -Target <name> from <path>` | `tunnel -Target <key>` with a key the file doesn't have. | Use a key from `stack.ps1 targets`. |
| `WARNING: [<host>] exit 255 (ssh failed: check the name, port, host key and your key; try: ssh <login> true)` | Any SSH failure; the line above it from `ssh` says which. | Run the `ssh <login> true` it names. |
| `WARNING: [<host>] exit 127 (pwsh not found on the target: install PowerShell 7 there)` | The host has no `pwsh` for a non-interactive login. | Install PowerShell 7 on the host. |
| `WARNING: [<host>] exit 64 (the target could not run stack.ps1 as called: check Os and Root in targets.psd1)` | `Os` or `Root` is wrong for that host. | Step 2. |
| You need to share `doctor` or `secrets list` output | It names private host names, accounts and folders. | Redact before pasting: [Redact stack output before you share it](find-where-a-stacks-setting-or-secret-is-set.md#redact-stack-output-before-you-share-it). |
