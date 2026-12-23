# Check what `stack.ps1 <stack> up` would change on a host

Find out, before you run `stack.ps1 <stack> up -Target <host> -Sync`, which code it brings, which containers it
recreates and whether it needs `rebuild` instead. Everything on this page only reads.

`up` recreates a container only when its settings or its image changed since the container was created; otherwise it
leaves it running. A recreated container drops its open connections: for Identity that is a short gap in sign-in, for
the annotation service an aborted save. Knowing the list first tells you whether you need a maintenance
window.

`stack.ps1` has no dry run (it refuses `-WhatIf`), so the steps below look at each cause on its own. `<host>` is a target in your
`Run/_host/targets.psd1`, `<ssh>` its `Ssh` value, and `<checkout>` a path from its `Repos`. `stack.ps1` commands run
on your operator machine in PowerShell 7; "on the host" means a bash shell there.

## 1. See the code that `-Sync` would bring

`-Sync` fast-forwards every checkout in the target's `Repos` to the commit you pushed, not only the stack's own.

1. Read the commit each checkout on the host is at:

   ```bash
   ssh <ssh> git -C <checkout> rev-parse HEAD
   ```

2. On your machine, in the same repository (it must be pushed, or `-Sync` stops), list what is new:

   ```bash
   git -C <local checkout> log --oneline <host commit>..HEAD
   ```

   Nothing printed: `-Sync` changes nothing in that checkout.

3. Narrow it to the stack's files. Step 2 of the next section prints the compose files (`-f`); take their folders and
   the stack's folder in connectomes-deploy (`stacks/<stack>/`):

   ```bash
   git -C <local checkout> diff --stat <host commit>..HEAD -- <compose folder>
   ```

A change to a compose file reaches the containers with `up`. A change to the service's source code reaches them only
through a new image: see section 3.

## 2. Check the stack's settings on the host

1. Check that the settings are complete and the compose files merge:

   ```powershell
   stack.ps1 <stack> config -Target <host>
   ```

   It prints the `docker compose` line in grey, then nothing more when all is well. A list of missing keys or a compose
   error means `up` would stop at the same place; fix it first
   ([Find where a stack's setting or secret is set](find-where-a-stacks-setting-or-secret-is-set.md)).
   To read the merged configuration `up` would apply (images, mounts, ports, variables), add `-Render`; secret
   variables show as `<set>` or `<empty>`, but host names and paths are printed, so keep the output to yourself.

2. Compare the variables the compose files would give each service with those its running container has. It
   prints names and `<set>`, `<empty>`, `<placeholder>` or `-`, never values:

   ```powershell
   stack.ps1 <stack> env -Target <host>
   ```

   A row whose `Config` and `Running` columns disagree (a key added, removed or emptied) is a change `up` applies by
   recreating that service. `(not running)` means `up` creates it. Rows with `-` under `Config` come from the image
   and are normal. Two `<set>` columns can still hold different values: the next step finds those.

3. On the host, list the settings files changed since the stack's container was created (`/srv/docker` is the layout
   root on Ubuntu hosts; the container's time is UTC, which `find` reads correctly):

   ```bash
   stack=<stack>; root=/srv/docker
   c=$(docker ps -q --filter "label=com.docker.compose.project=$stack" | head -n 1)
   t=$(docker inspect -f '{{.Created}}' "$c"); echo "container created $t"
   find "$root/Run/_host/host.env" "$root/Run/_host/secrets/secrets.env" "$root/Run/$stack" \
     -maxdepth 2 -type f -newermt "$t" 2>/dev/null
   ```

   Each file listed was saved after the container started. `up` recreates every service whose merged settings
   changed through it; a file that was saved with the same values changes nothing. To see whether one key really
   differs from the running container, without printing it:
   [Find where a stack's setting or secret is set](find-where-a-stacks-setting-or-secret-is-set.md), step 3.
   `Run/<stack>/` also holds `models.json` and `compose.generated.yaml` for `viking-segmentation`.

## 3. Check the images

1. On the host, compare each container with the image its tag names now. A container on an older build is
   recreated on the newer image by `up`.
2. Decide whether the code from section 1 needs a build. `up` builds an image only when it is missing. The Identity,
   annotation, corrections and certificate images are built on each host from its checkout, so a code change in
   their source reaches the containers only with `rebuild`. The segmentation server and Nornir images can come from
   GHCR instead: with `-Images ghcr`, `up` pulls first (`up` alone never pulls), and a tag that moved recreates the container
   ([Deploy and update stacks](deploy-and-update-stacks.md)).

## 4. Check for containers `up` would remove

`up` removes the stack's containers whose service is no longer in its compose files or active profiles
(`--remove-orphans`). Compare the running services with what the stack should run:

```powershell
stack.ps1 <stack> ps -Target <host>
```

A service listed there that a profile change, or a compose file edit in the new commits, took out goes away at the next `up`
([Turn a compose profile on or off safely](turn-a-compose-profile-on-or-off-safely.md)).

## 5. Choose the command

| What the checks found | Run | What happens |
|---|---|---|
| Nothing in sections 1 to 4 | Nothing, or `up` | Compose prints `Running` for each container; nothing restarts. |
| New commits touch only compose files, or settings files changed | `stack.ps1 <stack> up -Target <host> -Sync` | The services whose settings changed are recreated; the others keep running. |
| New commits change the source of a host-built image | `stack.ps1 <stack> rebuild -Target <host> -Sync` | Every service is rebuilt and recreated. Add `-Service <service>` to rebuild one. |
| `older build` in section 3, nothing else | `stack.ps1 <stack> up -Target <host>` | The containers on an older build are recreated. |
| A mounted file (an `appsettings*.json`, a script) changed | `stack.ps1 <stack> restart -Service <service> -Target <host>` | That one container is recreated and reads the new file; `up` doesn't see mounted files. [Recreate one container after its bind-mounted file or setting changed](recreate-one-container-after-its-bind-mounted-file-or-setting-changed.md) |
| A service will be removed (section 4) and you want to keep it | Fix the profile or the row first | Then run the check again. |

`restart`, `rebuild` and `down` save the stack's console logs to `Logs/<stack>/` first; `up` does not. If a container
that `up` will recreate holds a log you need, save it first.

Afterwards: `stack.ps1 <stack> status -Target <host>`.

## Troubleshooting

| What you see | Cause | Fix |
|---|---|---|
| `fatal: Invalid revision range <host commit>..HEAD` in section 1 | The host is at a commit your checkout doesn't have: someone committed or pulled on the host. | `git -C <local checkout> fetch`, then again. If it still fails, the host has local commits: `-Sync` (`git pull --ff-only`) will stop there. Ask who made them. |
| `... branch '<branch>' is not pushed (HEAD != upstream). Push before -Sync.` | The command `-Sync` runs first refuses an unpushed branch. | Push, then start again at section 1. |
| `Stack <stack> is not configured. Fix the items above ...` from `config` | A required key or secret file is missing on the host. | The red lines above it name each one. |
| `find` prints nothing, but you know a setting changed | The file was copied with its old time, or the container was recreated after the edit (it already has the value). | Compare the key itself: [Find where a stack's setting or secret is set](find-where-a-stacks-setting-or-secret-is-set.md), step 3. |
| `invalid container name or ID: value is empty` from `docker inspect` | No container of that stack runs on the host. | `up` creates every container; nothing to compare. |
| You want to paste `config -Render` or `env` output into a ticket or chat | It masks secrets but names private hosts, addresses, logins and paths. | Redact it first: [Redact stack output before you share it](find-where-a-stacks-setting-or-secret-is-set.md#redact-stack-output-before-you-share-it). |
