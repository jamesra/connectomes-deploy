# Find and read a stack's saved before-action console logs

Read the console log of a container that `stack.ps1` has since recreated or removed: where the saved copy is, how to
pick the right file, and what to look for in it.

A recreated container starts with an empty console log. So before `restart`, `rebuild`, `down` and a `model` change of a
compose stack, `stack.ps1` saves the whole stack's console log to a file on the host. After an incident that file may be the
only record of what the services did before the restart.

Commands run on the host the stack runs on (a bash shell there),
with the layout root `/srv/docker`. On the dev box the root is `D:\Docker`.

## 1. Know when a file was saved

| Command | Saves a `before-` file |
|---|---|
| `stack.ps1 <stack> restart`, `rebuild`, `down` (compose stacks), with or without `-Service` | Yes, for every service of the stack |
| `stack.ps1 <stack> up`, even when it recreates a container | No |
| `stack.ps1 viking-segmentation model <prefix> [<file>]` or `model` alone, when it recreates servers | Yes: `viking-segmentation-before-model-<time>.log`, for every service of the stack |
| `stack.ps1 viking-segmentation model -Remove <prefix>` | No |
| `nornir-build`, `nornir-dashboard` (script stacks), `viking-iis` | No |
| A container the certificate renewer restarts, or `docker restart` | No, and none is needed: a restart keeps the container and its log |
| A stack with no containers at the time | No |

`stack.ps1` printed `saved console logs to <file>` when it saved one.

## 2. List the files

```bash
ls -lt /srv/docker/Logs/<stack>/<stack>-before-*.log
```

The name is `<stack>-before-<action>-<yyyyMMdd-HHmmss>.log`: the action that was run and when, in the host's local
time. The newest 20 per stack are kept; the 21st save deletes the oldest.

`Logs/<stack>/` also holds other files: `viking-certs`' `letsencrypt.log` and the Identity apps' own log folders.
Those are not console logs.

Pick the file whose time is just after the event you are looking into. That file holds the console log up to that
restart.

## 3. Read it

Each line is `<service>-<n>  | <time in UTC> <the service's line>`, for every container of the stack, one container
after the other:

```text
grpc-annotation-service-1  | 2026-12-07T17:24:44.503513991Z <the line the service wrote>
```

The file name's time is local; the lines are in UTC.

1. See which services and how many lines it holds:

   ```bash
   f=/srv/docker/Logs/<stack>/<file>
   cut -d '|' -f 1 "$f" | sort | uniq -c
   ```

2. Read the last lines of one service, the moments before the restart:

   ```bash
   grep '^<service>-1 ' "$f" | tail -n 50
   ```

3. Read a time window (UTC). The timestamps sort as text, so `awk` can compare them:

   ```bash
   awk -F '[|] ' '{ split($2, a, " "); if (a[1] >= "2026-12-07T14:15" && a[1] < "2026-12-07T15:00") print }' "$f"
   ```

4. Find errors:

   ```bash
   grep -n -i -E 'error|fail|exception|traceback|\[emerg\]|\[crit\]' "$f" | head -n 50
   ```

5. Copy the file to your machine if you need it there (from your machine; `<ssh>` is the target's `Ssh` value):

   ```bash
   scp <ssh>:/srv/docker/Logs/<stack>/<file> .
   ```

   Keep it out of git and shared folders: console logs hold user names and client addresses.

## 4. What to look for

- **The last lines of each service.** They show what it was doing when the restart came: a request in progress, a
  wait for SQL Server or Identity, or nothing.
- **More than one start in one service.** The file covers the container from its creation. Several start-up blocks
  mean Docker restarted the process in place before the save (a crash or an out-of-memory kill). The time just
  before each start is when it stopped ([Read a container's logs and find why it restarted](read-a-containers-logs-and-find-why-it-restarted.md)).
- **The first line.** Lines before it are gone: Docker keeps only a limited log per container (on the Linux hosts 5
  files of 50 MB each). A busy service may have lost the hours you need.
- **The user's failure.** Match a reported time to a line.

The log of the container running now continues from the restart:
`stack.ps1 <stack> logs -Target <host> -Since <UTC time> -Tail 100000`.

## Troubleshooting

| What you see | Cause | Fix |
|---|---|---|
| The file you need is gone | 20 later saves of the same stack pushed it out. | Copy files out before restarting a stack repeatedly during an incident. |
| The file starts long after the container was created | Docker had already rotated the older lines away. | Nothing more is kept on the host. |
| The file is empty | The stack's containers had written nothing since they were created. | Look at the next older file. |
| `ls: cannot access ...: No such file or directory` | Wrong stack name or root, or no file was ever saved for that stack. | `ls /srv/docker/Logs/` lists the stacks that have a log folder. |
