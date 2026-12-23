# Recreate one container after its bind-mounted script or setting changed

Make one service pick up a changed file it reads only when it starts, without restarting the rest of its stack.

Many service containers read files from the host: a settings file from the Viking checkout, a script, a secrets
file. `stack.ps1 <stack> up` does not notice when such a file changes, because compose compares only the service's
settings and image, not the files it mounts. After `-Sync` brings a new `appsettings.json`, `up` says `Running` and
the running container still sees the old file: when git replaces a file, the container keeps the old copy until it
restarts. A `docker restart` and a recreate both load the new one.

`restart -Service <service>` recreates that one container (`--no-deps`): the other services of the stack keep
running. Use it rather than a plain `docker restart`: it also saves the console log first and applies any change to
the compose file or settings. It still cuts the recreated service's open connections, so for Identity and the annotation service pick a
quiet time.

Commands run on your operator machine in PowerShell 7 unless a step says "on the host" (a bash shell there).
`<host>` is a target in `Run/_host/targets.psd1`. Options: [Stack commands](https://connectomes.pitt.edu/reference/stack-commands.html).

## 1. Find which service reads the file, and when

Look the file up here. "At start" means the container reads it once when it starts; a restart or a recreate loads a
new copy.

| Stack | Service | File (on the host) | Read | After a change |
|---|---|---|---|---|
| `viking-annotation` | `grpc-annotation-service` | `appsettings.json`, `appsettings.Development.json` (Viking checkout) | At start | `restart -Service grpc-annotation-service` |
| `viking-corrections` | `section-correction-service` | `appsettings.json`, `appsettings.Development.json` (Viking checkout) | At start | `restart -Service section-correction-service` |
| `viking-proxy` | `viking-proxy` | `nginx.conf`, `templates/`, `entrypoint.d/15-tls-key-group.sh` (Viking checkout) | At start (templates are filled in from the settings then) | `restart`, at a quiet time: every name stops for a few seconds |
| `viking-proxy` | `viking-proxy` | `Data/viking-proxy/models.d/*.map` | When nginx starts or reloads | No recreate: `nginx -t`, then a reload |
| `viking-docs` | `viking-docs` | `templates/` (Viking checkout) | At start | `restart -Service viking-docs` |
| `viking-docs` | `viking-docs-sync` | `sync/sync.sh` (Viking checkout) | At start | `restart -Service viking-docs-sync` |
| `viking-certs` | `viking-certs` | Its scripts are in the image, not mounted | At start | `rebuild` (the stack has one service) |
| `viking-certs` | `viking-certs` | `Data/viking-certs/names.d/*.names` | Every renewal cycle | Nothing |
| `viking-segmentation` | one per model row | Weights in the models folder | At start | `model <prefix>` ([Operate the segmentation server](https://github.com/jamesra/Sam2SegmentationTrainer/blob/master/guides/how-to/operate-the-segmentation-server.md)) |
| `nornir-dashboard` | `mosquitto` | `mosquitto.conf` (nornir-docker checkout) | At start | `down`, then `up` (step 4) |

TLS certificates are left out on purpose: the certificate renewer restarts the containers that need a new one.

A file that is not in the table: list what the container mounts (on the host):

```bash
docker inspect <container> --format '{{range .Mounts}}{{.Type}} {{.Source}} -> {{.Destination}}{{println}}{{end}}'
```

`bind` lines whose source is a file, not a folder, are the single-file mounts.

## 2. Check that the running container has the old copy

On the host, compare the file the container sees with the one on disk. Neither command prints the contents:

```bash
docker exec <container> sha256sum <path in the container>
sha256sum <path on the host>
```

Take both paths from the `docker inspect` line in step 1 (`Destination` and `Source`). Different hashes: the
container runs with the old file; go on. The same hash: the container already has it; nothing to do.

## 3. Recreate the one service

1. Bring the host's checkout up to date if the change came in git (skip `-Sync` for a file you edited on the host):

   ```powershell
   stack.ps1 viking-annotation restart -Service grpc-annotation-service -Target web -Sync
   ```

   Use the stack, service and command from step 1. `restart -Service` runs `docker compose up -d --force-recreate
   --no-deps <service>`: that one container is created again, the others are left alone, and no container is
   removed.

2. Read what it printed:

   - `saved console logs to .../Logs/<stack>/<stack>-before-restart-<time>.log`: the old container's log, for the whole
     stack ([Find and read a stack's saved before-action console logs](find-and-read-a-stacks-saved-before-action-console-logs.md)).
   - The grey `docker compose ... up -d --force-recreate --no-deps <service>` line, then `Recreated` and `Started` for
     that one container.
   - `[OK  ] health <url> -> <code>` (`[FAIL]` instead when the code is 500 or more), for stacks with a health URL (`viking-identity`, `viking-annotation`,
     `viking-corrections`, `viking-proxy`). A code below 500 passes.

3. Repeat step 2 on the host: the hashes now match.

Which action to use:

| Action with `-Service <service>` | Recreates the container | Builds the image | Use it when |
|---|---|---|---|
| `up` | Only if its settings or image changed | Only if the image is missing | A run-env or `host.env` key changed ([Check what `stack.ps1 <stack> up` would change](check-what-stack-ps1-up-would-change-on-a-host.md)) |
| `restart` | Always | No | A mounted file changed (this page) |
| `rebuild` | Always | Yes, that service only, with the newest base image | The service's own code or its image's scripts changed |

Without `-Service`, the same actions act on every service of the stack and remove containers whose service is no
longer in the stack. On `viking-annotation` with the `local-sql` profile, that also recreates the SQL Server
container.

## 4. Script stacks

`nornir-build` and `nornir-dashboard` run through their own launchers, which ignore `-Service`.

- `nornir-dashboard`: `stack.ps1 nornir-dashboard down`, then `stack.ps1 nornir-dashboard up`. Both containers are
  created again; the dashboard's history is in a named volume and stays. Nothing is saved to `Logs/` first: copy
  the logs yourself if you need them (`stack.ps1 nornir-dashboard logs -Tail 5000`).
- `nornir-build`: `restart` is a `docker restart` of the same container. `rebuild` removes the container and starts a
  new one, which stops any build running in it; wait until no build runs.

## Troubleshooting

| What you see | Cause | Fix |
|---|---|---|
| `up` prints `Running` and the service still uses the old file | `up` doesn't look at mounted files. | `restart -Service <service>`. |
| `no such service: <name>` | The service name is wrong; it is not the container name. | `stack.ps1 <stack> ps -Target <host>`: the `SERVICE` column. |
| The hashes still differ after the restart | The file changed on another host, or the checkout on the host is not at the commit you expect. | Run step 2 on the host the stack runs on; check the checkout with `git -C <checkout> log -1 --oneline` there. |
| `[FAIL] health <url> -> <code>` with a code of 500 or more, or `-> <error message>` instead of a code | The service did not come back in 3 seconds, or the new file is wrong. | `stack.ps1 <stack> status -Target <host>` after a minute; if the line stays like that, read the log ([Read a container's logs and find why it restarted](read-a-containers-logs-and-find-why-it-restarted.md)). To go back, restore the file and restart again. |
| `Stack <stack> is not configured. Fix the items above ...` | `restart` checks the stack's required keys first. | [Read `stack.ps1` config and up refusals](read-stack-ps1-config-and-up-refusals.md). |
| `docker exec` prints `sha256sum: not found` | The image has no `sha256sum`. | `docker exec <container> cat <path> \| sha256sum` on the host. |
