# Read `stack.ps1 -Target` SSH failures

Go from the message a forwarded `stack.ps1 ... -Target <host>` printed to the step that failed, its cause and its
fix.

A forwarded command runs on your operator machine, logs in to each host with the `Ssh` and `SshOptions` of its entry
in `targets.psd1`, and runs `<Root>/stack.ps1` there
([Set up the operator machine's targets file](set-up-the-operator-machines-targets-file.md)). None of the failures
on this page changed a stack on the host: SSH, `pwsh` or `-Sync` stopped before `stack.ps1` started there. A
`-Sync` failure can leave some checkouts on that host already pulled (section 5).

Placeholders: `<host>` is a target key (`web`, `compute`, `iis`), `<login>` its `Ssh` value, `<name>` the host name
in it, `<path>` a checkout path from its `Repos`.

## 1. Find the step that failed

Each host's part of the output starts with `==== <host> (<login>) ====`. Before each step on the host `stack.ps1`
prints the exact `ssh` command in grey. Read the lines between the last grey `ssh` line and the end of that host's
part:

| Last line of the host's part | Exit | What failed | Section |
|---|---|---|---|
| `WARNING: [<host>] exit 255 (ssh failed: check the name, port, host key and your key; try: ssh <login> true)` | 255 | `ssh` itself: no connection, or the login was refused. | 2 and 3 |
| `WARNING: [<host>] exit 127 (pwsh not found on the target: install PowerShell 7 there)` | 127 | The host has no `pwsh` on the login's `PATH`. | 4 |
| `WARNING: [<host>] exit 64 (wrong command form for the target: check Os in targets.psd1)` | 64 | `pwsh -File`, the `Os = 'windows'` form, found no script at `<Root>\stack.ps1`. | 4 |
| `WARNING: [<host>] exit 1` | 1 | `pwsh` ran but `stack.ps1` didn't start (section 4), or `stack.ps1` ran and refused. | 4 |
| `WARNING: [<host>] -Sync failed, host skipped: <message>` | 1 | A `-Sync` step. The command didn't run on this host. | 5 |

A failed host doesn't stop the run: the next host in the list runs, and `stack.ps1` exits with the code of the last
host that failed. With `-Target all` the hosts run in alphabetical order of their keys; with a list
(`-Target <host>,<host>`) in the order given.

When a host's part has `[INFO]`, `[OK  ]` or other `stack.ps1` lines, SSH and `pwsh` worked: the error is the
host's own: see [Read stack.ps1 config and up refusals](read-stack-ps1-config-and-up-refusals.md).

To test only the login, copy the grey `ssh` line and replace everything after the login with `true` (the grey line
already has the entry's `SshOptions` and the `-o ConnectTimeout=15` that `stack.ps1` adds):

```powershell
ssh <SshOptions> <login> true
```

It prints nothing and `$LASTEXITCODE` is `0` when the login works. The `try: ssh <login> true` in the exit 255 hint
leaves out `SshOptions`; when the entry has a port, key or jump host there, use the grey line instead.

## 2. Reaching the host

| Message | Cause | Fix |
|---|---|---|
| `ssh: Could not resolve hostname <name>: <reason>` | This machine can't resolve the name in `Ssh` (a typo, a name only campus DNS knows, or a `Host` alias missing from your `~/.ssh/config`). The reason text depends on the operating system. | Correct `Ssh`, or add the alias. |
| `ssh: connect to host <name> port <port>: Connection refused` | The address answers, but nothing listens on that port: wrong port in `SshOptions`, `sshd` stopped, or a firewall that rejects. | Check the port in `SshOptions`. Ask the host's operator whether `sshd` runs. |
| `ssh: connect to host <name> port <port>: Connection timed out`, after 15 seconds | No answer at all: the host is down or off the network, or a firewall drops the packets. | Check that this machine should reach the host (VPN, campus network). Ask the host's operator to check the host from its console. |
| `Connection timed out during banner exchange`, then `Connection to <name> port <port> timed out`, after 15 seconds | Something accepts the connection but no SSH server answers: a frozen host or a frozen `sshd`. | Ask the host's operator to check the host from its console. |

`stack.ps1` gives up connecting after 15 seconds and goes on to the next host. A host that is slow to answer (a long
VPN route, a jump host) can set its own limit in the entry's `SshOptions`, for example `'-o', 'ConnectTimeout=30'`;
then `stack.ps1` adds none.

## 3. Logging in

**A host key this machine has never seen.** The first login to a host stops at:

```text
The authenticity of host '<name> (<address>)' can't be established.
ED25519 key fingerprint is SHA256:<fingerprint>.
This key is not known by any other names.
Are you sure you want to continue connecting (yes/no/[fingerprint])?
```

Compare the fingerprint with the one the host prints at its console, read to you by its operator:
`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` (Linux) or
`ssh-keygen -lf C:\ProgramData\ssh\ssh_host_ed25519_key.pub` (IIS host). Type `yes` only if they match. Run without
a terminal (a scheduled task, a pipe), `ssh` can't ask and prints only `Host key verification failed.`: log in once
by hand with `ssh <login> true`.

**A host key that changed:**

```text
@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @
@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
...
Offending ED25519 key in <your known_hosts file>:<line>
Host key for <name> has changed and you have requested strict checking.
Host key verification failed.
```

The machine behind `<name>` has a different host key from the one you accepted. That is expected after the host was
rebuilt or replaced, and an attack otherwise. Ask the host's operator whether the host was reinstalled, and compare
the new fingerprint (in the message, above `Please contact your system administrator.`) with the one at its console,
as above. Only when they match, forget the old key and log in once:

```powershell
ssh-keygen -R <name>
ssh <login> true
```

With a port in `SshOptions`, the name in `known_hosts` is `[<name>]:<port>`, as in the message:
`ssh-keygen -R '[<name>]:<port>'`. `ssh-keygen -R` keeps the old file as `known_hosts.old`; delete it once the login
works.

**The key is refused:**

| Message | Cause | Fix |
|---|---|---|
| `<login>: Permission denied (publickey).` | None of the keys your `ssh` offered is in the login's key file on that host, or your SSH agent doesn't hold your key. | Check the agent: `ssh-add -l`. Otherwise ask the person who runs your server to add your key. |

## 4. Starting `stack.ps1` on the host

| Message | Exit | Cause | Fix |
|---|---|---|---|
| `bash: line 1: pwsh: command not found` | 127 | PowerShell 7 isn't installed on the host, or not on the `PATH` of a non-interactive login. | Check with `ssh <login> command -v pwsh`; it must print a path. The host's operator installs PowerShell 7 ([Set up the server hosts](set-up-server-hosts.md)). |
| `The argument '<Root>\stack.ps1' is not recognized as the name of a script file.`, then `pwsh`'s usage text | 64 | `Os` is `windows` (`pwsh -File`) and no script is at that path: `Os` is `windows` for a Linux host, or `Root` is wrong. | For a Linux host set `Os = 'linux'`; otherwise correct `Root`. |
| `&: The term '<Root>/stack.ps1' is not recognized as a name of a cmdlet, function, script file, or executable program.` | 1 | `Root` is not the host's layout root, or the host was never set up with `Initialize-DockerHost.ps1`. | `ssh <login> ls <Root>/stack.ps1`; correct `Root` ([Set up the operator machine's targets file](set-up-the-operator-machines-targets-file.md), step 2). |
| `Write-Error: Not found: <checkout>/stack.ps1 (set DEPLOY_REPO_ROOT_HOST in Run/_host/host.env)` | 1 | `Root` is right, but the host's launcher points at a connectomes-deploy checkout that isn't there. | Show the setting: `ssh <login> grep DEPLOY_REPO_ROOT_HOST <Root>/Run/_host/host.env`. The host's operator corrects it or clones the checkout there. |

## 5. `-Sync` failures

`-Sync` runs before the command, one host at a time. For each `Repos` key it first checks your own checkout of the
same key (from your `host.env`), then runs `git pull --ff-only` in `<path>` on the host. An entry without `Repos` has
nothing to sync; its command runs.

When a step fails, `stack.ps1` stops syncing that host, skips its command, and goes on to the next host:

```text
fatal: cannot change to '<path>': No such file or directory
WARNING: [<host>] -Sync failed, host skipped: [<host>] git sync of <path> failed (exit 128)
```

The run exits non-zero. The `Repos` entries before the failing one were already pulled on that host; the command
didn't run there. After the fix, run the command again for the skipped hosts (`-Target <host>,<host>`).

**On your machine:**

| Message | Cause | Fix |
|---|---|---|
| `WARNING: [<host>] -Sync failed, host skipped: <KEY> (<your path>) branch '<branch>' is not pushed (HEAD != upstream). Push before -Sync.` | Your checkout has commits that aren't pushed, or its branch has no upstream. That key was not pulled on that host. | Push, or leave out `-Sync`. |
| `WARNING: <KEY> (<your path>) has uncommitted changes; they will NOT reach <host>.` | A warning only: the run goes on, and the host gets what you pushed. | Commit and push first if the host needs those changes. |

**On the host** (the `git` lines just above `WARNING: [<host>] -Sync failed, host skipped: [<host>] git sync of
<path> failed (exit <n>)`):

| `git` message | Exit | Cause | Fix |
|---|---|---|---|
| The `ssh` messages of sections 2 and 3 | 255 | The login failed. | Sections 2 and 3. |
| `fatal: not a git repository (or any of the parent directories): .git` | 128 | The path is a folder, not a checkout. | The same. |
| `fatal: Not possible to fast-forward, aborting.` | 128 | The host's checkout has commits that aren't upstream. | See below. |
| `error: Your local changes to the following files would be overwritten by merge:`, the files, then `Aborting` | 1 | Someone edited files in the host's checkout. | See below. |
| `There is no tracking information for the current branch.` | 1 | The host's checkout is on a branch with no upstream. | Tell the host's operator; the checkout should be on the branch the other hosts deploy from: `git -C <path> switch <branch>`. |
| `fatal: detected dubious ownership in repository at '<path>'` | 128 | The checkout belongs to another account than the login (for example cloned with `sudo`). | The host's operator gives it to the deploy account: `sudo chown -R <account>: <path>`. |

**Host-only commits or edits.** These are someone's work on the host itself. Don't throw them away before they
are safe. Look first, on the host (`ssh <login>`):

```bash
git -C <path> status --short
git -C <path> log --oneline '@{u}..HEAD'
```

Save them to your home folder on the host and tell the person who made them (or the host's operator):

```bash
git -C <path> diff > ~/host-edits.patch
git -C <path> format-patch '@{u}' -o ~/host-commits
```

When that work is pushed from a checkout elsewhere, or its owner says it can go, bring the host's checkout back to
upstream and run `-Sync` again:

```bash
git -C <path> restore .
git -C <path> reset --hard '@{u}'
```

## Before you share the output

The output names your hosts, logins, ports and folders. Redact it before you paste it into a ticket or a public
chat: [Redact stack output before you share it](find-where-a-stacks-setting-or-secret-is-set.md#redact-stack-output-before-you-share-it).
