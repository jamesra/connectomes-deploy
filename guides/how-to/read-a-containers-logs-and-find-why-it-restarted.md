# Read a container's logs and find why it restarted

Find out, without touching the container, whether a service container restarted, how often, with which exit code,
and the log lines just before each restart.

Use it when `docker ps` shows `Restarting`, `Up 2 minutes` on a service that should have run for days, or
`Exited (<code>)`. It reads only. Going from a user's error message to a log line is a different task.

On the [dev box](https://connectomes.pitt.edu/reference/host-layout.html#dev-box), run the `docker` commands in PowerShell 7. On the web host
or compute host, run them in a bash shell there.
`<c>` is a container name from `docker ps -a` or `stack.ps1 <stack> ps -Target <host>`.

> [!IMPORTANT]
> Don't run `stack.ps1 <stack> restart`, `rebuild` or `down` until you have read the log. They recreate the
> container, and a recreated container starts with an empty log, a `RestartCount` of 0 and a fresh `State`. A plain
> `docker restart <c>` keeps the log but resets `RestartCount`.

## 1. List what is not up

```powershell
docker ps -a --filter status=restarting --filter status=exited --format '{{.Names}}\t{{.Status}}'
```

| `Status` column | Means |
|---|---|
| `Restarting (<code>) <n> seconds ago` | The process exited with `<code>` and Docker is about to start it again. It is in a loop (step 3). |
| `Up <n> minutes` on a service that should run for days | It restarted. `Up` alone does not say when or why: step 2. |
| `Up ... (unhealthy)` | The process runs but fails its health check. Docker does **not** restart an unhealthy container; it only marks it. |
| `Exited (<code>) ...` | It stopped and was not started again: its restart policy is `no`, or someone stopped it. |

## 2. Read the container's state

```powershell
docker inspect <c> --format 'restarts={{.RestartCount}} policy={{.HostConfig.RestartPolicy.Name}} status={{.State.Status}} exit={{.State.ExitCode}} oom={{.State.OOMKilled}} started={{.State.StartedAt}} finished={{.State.FinishedAt}} error={{.State.Error}}'
```

| Field | Tells you |
|---|---|
| `RestartCount` | Restarts made by the restart policy since the container was last started by hand or by the Docker engine starting. 0 after a Docker Desktop or host restart. |
| `RestartPolicy` | `unless-stopped` for every service stack: Docker restarts the process whatever its exit code, unless someone stopped it. `no` for one-off and development containers. |
| `ExitCode` | The code of the last exit, but only while the container is stopped or `Restarting`. Once the restart policy has started it again, it reads 0. Read it with the table in step 4. |
| `OOMKilled` | `true`: the kernel killed a process in the container for memory since it last started: the main process, or a child process while the container stays `Up` with `ExitCode` 0. A restart sets it back to `false`. |
| `StartedAt`, `FinishedAt` | The last start and the last exit, in UTC. `FinishedAt` a few seconds before `StartedAt` is one restart. `0001-01-01` means it never exited. |
| `Error` | Docker's own failure to start the process (a missing mount, a port in use). Empty when the process itself exited. |

`ExitCode`, `OOMKilled` and the container's `oom_kill` counter in `/sys/fs/cgroup/memory.events` are reset at every
start, restart policy included. A throwaway container killed for memory read `exit=0 oom=false restarts=2` a few
seconds later (Docker 29.9.3, 2026-12-07). So read them while the container is still `Exited` or `Restarting`.
For a container that is `Up` again, the exit code and the cause are only in the log (step 3) and, for a memory
kill, the kernel log.

For a container with a health check, the last five probes and their output:

```powershell
docker inspect <c> --format '{{json .State.Health}}'
```

To scan a whole host, the dev box answer on 2026-12-07 had one container that stood out among about 30 with
`restarts=0`:

```text
gallery-router  restarts=625 policy=unless-stopped status=running exit=0 started=2026-12-06T23:38:19Z finished=2026-12-06T23:37:19Z
```

with this loop over every container:

```powershell
docker ps -a --format '{{.Names}}' | ForEach-Object { docker inspect $_ --format '{{.Name}} restarts={{.RestartCount}} exit={{.State.ExitCode}} oom={{.State.OOMKilled}} finished={{.State.FinishedAt}}' }
```

## 3. Read the log around the last exit

A restart by the policy, or a `docker restart`, keeps the container's log: every run's lines are in one stream.
Read the minutes before `FinishedAt` from step 2:

```powershell
docker logs <c> --timestamps --since 2026-12-06T23:30:00Z --until 2026-12-06T23:38:30Z
```

Only the end of a long log:

```powershell
docker logs <c> --timestamps --tail 300
```

`--since` and `--until` take UTC times (`Z`) or a length (`--since 30m`). The same through the stack:
`stack.ps1 <stack> logs -Target <host> -Service <service> -Since <time> -Until <time>`.

Filter for the lines that end a process:

```powershell
docker logs <c> --since 2h 2>&1 | Select-String -Pattern 'emerg|fatal|critical|exception|Cannot start|exiting'
```

On a Linux host: `docker logs <c> --since 2h 2>&1 | grep -Ei 'emerg|fatal|critical|exception|cannot start|exiting'`.

The `gallery-router` loop above, read this way, printed the same line once a minute until its configuration was fixed (it named a certificate path that did not
exist on the dev box):

```text
2026-12-06T23:37:19.502760738Z nginx: [emerg] cannot load certificate "/tls/fullchain.pem": BIO_new_file() failed (SSL: error:80000002:system library::No such file or directory:calling fopen(/tls/fullchain.pem, r) error:10000080:BIO routines::no such file)
```

### How fast Docker retries

Docker waits 100 ms before the first restart and doubles the wait after each quick failure, up to one minute. A
process that runs for 10 seconds or more resets the wait. So a container that fails at start settles at one restart
a minute, about 60 an hour: 625 restarts is roughly ten hours of a missing file.

## 4. Read the exit code

| `ExitCode` | `OOMKilled` | Means | What to read next |
|---|---|---|---|
| 0 | true | The container is `Up`, but a child process (a worker, a data loader) was killed for memory since it last started. The main process lived on. | The log for the program's own error about the lost child; the kernel log (below). |
| 0 | false | The process ended by itself without an error. With `unless-stopped` Docker starts it again anyway. | The last log lines: something told it to stop (a script, a finished one-off job). |
| 1 | false | The program failed. The segmentation server exits 1 on purpose after `CUDA context lost (...); exiting so Docker can restart the process` (a GPU reset or host sleep). nginx exits 1 after an `[emerg]` line. | The log's last error. |
| 2 | false | The segmentation server could not start: `Cannot start: TLS certificate files not found after 120s ...` or `Cannot start: Could not bind the TLS gRPC port ...`. | [Operate the segmentation server](https://github.com/jamesra/Sam2SegmentationTrainer/blob/master/guides/how-to/operate-the-segmentation-server.md), "Troubleshooting". |
| 125, 126, 127 | false | Docker could not run the command: 126 not executable, 127 not found (a wrong entrypoint or a missing file in the image). `Error` is often set. | `docker inspect <c> --format '{{json .Config.Entrypoint}} {{json .Config.Cmd}}'` |
| 137 | true | Killed for memory. No server stack sets a memory limit, so the host (or, on the dev box, the WSL VM) ran out. | [Capacity of the services](https://connectomes.pitt.edu/reference/capacity-of-the-services.html); what else used memory at that time. |
| 137 | false | Killed with SIGKILL: `docker kill`, or a `docker stop` that waited 10 seconds without the process ending. Also a memory kill the flag missed: check the kernel log (below). | `docker events` (step 5) if it was minutes ago; who ran a stop. |
| 139 | false | Segmentation fault in native code (a driver, a library). | The log's last lines; report it to the service's owner. |
| 143 | false | Stopped with SIGTERM (a normal `docker stop`, a recreate). Expected after a deploy. | Nothing, unless nobody deployed. |

A memory kill on a Linux host, in the kernel log:

```bash
sudo journalctl -k --since "2026-12-06 23:00" | grep -i 'killed process'
```

## 5. Watch the next restart as it happens

`docker events` reads the engine's event list, which holds only the most recent 256 events and is lost when the
engine restarts. Health checks fill it quickly: on the dev box on 2026-12-07 the oldest event was 3.5 minutes old.
So use it to catch the **next** exit, not to look back:

```powershell
docker events --filter container=<c> --filter event=die --filter event=start --filter event=oom --format '{{.Time}} {{.Action}} exit={{index .Actor.Attributes "exitCode"}}'
```

It runs until you press Ctrl+C. Each `die` line carries the exit code. In throwaway containers with a memory limit
(Docker 29.9.3, 2026-12-07), a memory kill of the main process gave `oom` and then `die exit=137` in the same
second; a memory kill of a child process gave `oom` alone, with no `die`, and the container stayed `Up`. Whether a
host-wide kill (no container limit, as on the service hosts) gives `oom` was not tested: check the kernel log
(step 4) too. Read the log (step 3) for the seconds before each `oom` or `die`.

## 6. Decide

| You found | Do |
|---|---|
| A loop on a missing file, certificate or mount | Fix the cause; the next retry picks it up within a minute. No restart needed. |
| A loop on a code fault (exception, 139) | Save the log, then report it with the container's build to the person who runs your server. |
| Memory kills | [Capacity of the services](https://connectomes.pitt.edu/reference/capacity-of-the-services.html). |
| One restart after a host sleep, GPU reset, renewal or reboot | Expected. `viking-certs` logs `Restarting <container> to load the new certificate.`, which restarts the same container and build. |
| `(unhealthy)` with no restarts | The health check output (step 2) says why; restart the service through its own page once the cause is fixed. |

## Troubleshooting

| What you see | Cause | Fix |
|---|---|---|
| `RestartCount` is 0 but `Up` is minutes old | The engine restarted (reboot, Docker Desktop restart), someone ran `docker restart`, or the container was recreated. | Compare `docker inspect <c> --format '{{.Created}}'` with `StartedAt`: equal means recreated. |
| `docker events` prints nothing for the time | The event list only holds the last 256 events. | Use `State` (step 2) and the log (step 3). |
| `Error response from daemon: No such container: <c>` | The name changed: compose names are `<project>-<service>-<n>`. | `docker ps -a --format '{{.Names}}'`. |
