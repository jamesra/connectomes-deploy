# Deploy and update stacks

Roll a pushed change out to a server host, check it came up, and read its logs, all from the machine you deploy from.

Every command here runs in PowerShell 7 on the machine that holds the targets file: the dev box or an
operator machine. Each option and action: [stack.ps1 commands](https://connectomes.pitt.edu/reference/stack-commands.html). First-time
set-up: [Set up the server hosts](set-up-server-hosts.md).

`stack.ps1` is the launcher in your layout root (on Linux type `stack`); the setup pages above put it on your
path. `-Target compute` names an entry of the targets file (`compute`, `web` or `iis` in the template; yours may
differ: `stack.ps1 targets` lists them). The examples use the segmentation stack on the compute host; any stack key
from `stack.ps1 list` and any target work the same way.

## Roll out a change

1. Check the target host; fix every `[FAIL]` line before going on:

   ```powershell
   stack.ps1 doctor -Target compute
   ```

   To see first what the step 3 command would change on the host (code, settings, image tags), read-only:
   [Check what `stack.ps1 <stack> up` would change on a host](check-what-stack-ps1-up-would-change-on-a-host.md).
2. Push the commits you want deployed (submodule commits first, then the parent repository). `-Sync` deploys what is
   on GitHub, not your working tree, and stops if your branch is not pushed.
3. Rebuild the stack on the target from the pushed code:

   ```powershell
   stack.ps1 viking-segmentation rebuild -Target compute -Sync
   ```

   Use `up` instead of `rebuild` when the image did not change.

   With `-Target all` the hosts are independent: a host whose `-Sync` fails prints a warning and the command exits 1,
   but the other hosts still run, because one unreachable host should not hold back the rest. `stack.ps1 all <action>`
   on one host is different: it runs that host's stacks in dependency order (`viking-proxy`, `viking-certs`,
   `viking-identity`, ...) and stops at the first failure, because the later stacks need the earlier ones. Only
   `all status` goes on and reports every stack.
4. Check it:

   ```powershell
   stack.ps1 viking-segmentation status -Target compute
   ```

   `status` prints the container list and, for stacks with a health URL, the HTTP code (`[OK  ]` below 500, else
   `[FAIL]`). The command exits 0 either way, and so does `up` after its own health line: read the line, don't rely on
   the exit code.
5. If anything looks wrong, read the logs:

   ```powershell
   stack.ps1 viking-segmentation logs -Target compute -Tail 500
   ```

## Use published images instead of building

Only the segmentation server and the Nornir images are published on GHCR. The Identity, annotation, corrections
and certificate images are not: those stacks are built on the host from its checkout, whatever `-Images` says.

For the segmentation stack, set `VIKING_SEGMENTATION_IMAGE` in its run env to a `ghcr.io/...` tag
([Roll back an image](roll-back-an-image.md), step 2). The host needs `docker login ghcr.io`
([Accounts and tokens](accounts-and-tokens.md)). Then:

```powershell
stack.ps1 viking-segmentation up -Target compute -Sync -Images ghcr
```

`-Images ghcr` pulls before `up`; `up` alone never pulls, so pull first (`stack.ps1 <stack> pull`). Use `up`, not `rebuild`: `rebuild` builds again after the pull. Then check that each
container runs the pulled image. To go back:
[Roll back an image](roll-back-an-image.md).

## Everyday commands

| Task | Command |
|---|---|
| Health of every host | `stack.ps1 doctor -Target all`, then `stack.ps1 all status -Target all` |
| Follow a stack's log | `stack.ps1 viking-identity logs -Follow -Target web` |
| Read a stack's log for a time window (UTC) | `stack.ps1 viking-identity logs -Target web -Since 2026-12-07T14:15:00Z -Until 2026-12-07T15:00:00Z -Tail 100000` (or `-Since 30m`) |
| Check a stack's variables without values | `stack.ps1 viking-annotation env -Target web`; secrets: `stack.ps1 secrets list viking-annotation -Target web` |
| Run a command in a container | `stack.ps1 viking-annotation exec -Service <service> -Target web -- ls /app` |
| Restart a stack (same image) | `stack.ps1 viking-identity restart -Target web` |
| Stop every stack on a host | `stack.ps1 all down -Target web` |
| Open the dashboard and debugger ports | `stack.ps1 tunnel -Target compute` |
| Build shell on the compute host | `stack.ps1 nornir-build shell -Target compute` ([Run the build appliance](https://connectomes.pitt.edu/how-to/run-the-build-appliance.html)) |
| Renew or replace the certificate | `stack.ps1 certs letsencrypt -Target web` (or `acme-eab`, `manual`), then `stack.ps1 certs push -From web` |
| Remove old build workspaces | `stack.ps1 prune -Target compute`, then again with `-Force` |

Without `-Target` the same commands act on the machine you are on.

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| `WARNING: [compute] -Sync failed, host skipped: NORNIR_REPO_ROOT_HOST (D:\src\git\nornir) branch 'dev' is not pushed (HEAD != upstream). Push before -Sync.` | Local commits not on GitHub. The host was skipped; with `-Target all` the others still ran. | Push, then run the command again. |
| `<VAR> (<path>) has uncommitted changes; they will NOT reach compute.` | A warning: uncommitted work stays on the dev box. | Commit and push if it should be deployed. |
| `WARNING: [compute] -Sync failed, host skipped: [compute] git sync of /srv/src/nornir failed (exit 1)` | The target's checkout has local changes or diverged. | Never edit files on a server; on the target, `git -C <checkout> status` and discard the stray change. |
| `WARNING: [compute] exit 255 (ssh failed: check the name, port, host key and your key; try: ssh <login> true)` | SSH did not connect (15 s limit). | Run the `ssh <login> true` it names; [Read `stack.ps1 -Target` SSH failures](read-stack-ps1-target-ssh-failures.md). |
| `WARNING: [compute] exit 127 (pwsh not found on the target: install PowerShell 7 there)` | The host has no `pwsh` for a non-interactive login. | Install PowerShell 7 on the host. |
| `Stack <stack> is not configured. Fix the items above (stack.ps1 doctor lists everything).` | A required setting or secret is empty on the host; the red lines above name each one. | [Read `stack.ps1` config and up refusals](read-stack-ps1-config-and-up-refusals.md). |
| `WARNING: <stack> failed (exit <n>); stopping.` | `all up`, `all rebuild` and the like stop at the first stack that fails; later stacks did not run. | Fix that stack, then run the command again. |
| "stack.ps1 has no -WhatIf: nothing was run. To see what a stack would change, use '<stack> config -Render'." | `-WhatIf` and `-Confirm` are not options. | [Check what `stack.ps1 <stack> up` would change on a host](check-what-stack-ps1-up-would-change-on-a-host.md). |
| You want to paste `env`, `config -Render` or `secrets list` output into a ticket or chat | It masks secrets but names private hosts, addresses, logins and paths. | Redact it first: [Redact stack output before you share it](find-where-a-stacks-setting-or-secret-is-set.md#redact-stack-output-before-you-share-it). |

More: [Troubleshoot the server hosts](troubleshoot-server-hosts.md).
