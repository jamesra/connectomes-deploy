# Read health-check output and fix an unhealthy container

Find out why a container shows `(unhealthy)` from its own probe results, and fix the cause. Every step until
"Fix" only reads.

Docker does not restart anything for a failed health check, so an unhealthy container stays unhealthy until someone
acts. What the check is, what Docker does with it, and how it differs from `stack.ps1`'s health line:
[What a Docker health check tells you](../explanation/what-a-docker-health-check-tells-you.md).
A container that restarts or exits is a different task:
[Read a container's logs and find why it restarted](read-a-containers-logs-and-find-why-it-restarted.md). For what each
stack's check asks, ask the person who runs your server.

On the [dev box](https://connectomes.pitt.edu/reference/host-layout.html#dev-box), run the `docker` commands in PowerShell 7. On the web host or
compute host, run them in a bash shell there.
`<c>` is a container name from `docker ps`.

This page is about Docker's check, not the `[OK  ]`/`[FAIL]` line `stack.ps1 <stack> status` prints; the two can disagree.

## 1. Find the unhealthy containers

```powershell
docker ps --filter health=unhealthy --format '{{.Names}}\t{{.Status}}'
```

| `Status` ends in | Means |
|---|---|
| `(healthy)` | The last probe passed. |
| `(health: starting)` | Still in `start_period` with no pass yet. Normal for up to 10 minutes on a segmentation server and up to 16 minutes on Identity (the `start_period` values below). |
| `(unhealthy)` | `retries` probes in a row failed. |
| nothing | The container has no health check (see the table in step 3). |

## 2. Read the probe results

```powershell
docker inspect <c> --format '{{json .State.Health}}' |
    ConvertFrom-Json |
    Select-Object Status, FailingStreak -ExpandProperty Log |
    Format-List Status, FailingStreak, Start, End, ExitCode, Output
```

On a Linux host: `docker inspect <c> --format '{{json .State.Health}}' | jq '.Status, .FailingStreak, .Log'`.

| Field | Tells you |
|---|---|
| `Status` | `starting`, `healthy` or `unhealthy`. |
| `FailingStreak` | Failures in a row. 0 after any pass. |
| `Log[].ExitCode` | 0 passed, 1 failed. `-1` means Docker could not run the probe or killed it at `timeout`. |
| `Log[].Output` | What the probe printed. This is the reason; read it before anything else. |
| `Log[].Start`, `End` | When each probe ran (UTC). `End` close to `Start + timeout` means the probe timed out: the service is slow, not down. |

A passing segmentation probe on the dev box on 2026-12-07 printed a harmless warning, so text in `Output` with
`ExitCode` 0 is not a failure:

```text
<frozen runpy>:130: RuntimeWarning: 'segmentation_server.healthcheck' found in sys.modules after import of package 'segmentation_server', but prior to execution of 'segmentation_server.healthcheck'; this may result in unpredictable behaviour
```

To see exactly what the probe runs:

```powershell
docker inspect <c> --format '{{json .Config.Healthcheck}}'
```

`Interval`, `Timeout` and `StartPeriod` are in nanoseconds (`30000000000` is 30 s).

## 3. Match the check to its service

% check: skip-inline /app/health-check.sh is written into the Identity image by IdentityServer.Dockerfile
| Container (stack) | The probe | It fails when |
|---|---|---|
| `viking-proxy` (`viking-proxy`) | `curl -fsS http://127.0.0.1/healthz` | nginx does not answer on port 80 inside the container. `/healthz` is a fixed `200 ok`, so it never fails because a backend is down. |
| `viking-docs` (`viking-docs`) | `curl -kfsS https://127.0.0.1:8450/` | nginx does not serve the docs page over TLS: no certificate in `/certs`, or no site files yet. |
| Identity (`viking-identity`, and the working Identity on the dev box) | `/app/health-check.sh`, a script Viking's `Servers/IdentityServer.Dockerfile` writes into the image: `curl -fsSk` to `:5001/.well-known/openid-configuration`, `:6001/health` and `:4001/`, stopping at the first failure | Any of the three processes (sign-in, WebApi, management site) does not answer. `curl: (7) Failed to connect to localhost port <port>` names the one. |
| Segmentation servers (`viking-segmentation`, every model row) | `python3 -m segmentation_server.healthcheck`: `GetServerStatus` over TLS to `localhost` | The server is not listening yet (certificate wait, model load), the certificate name does not match, or a request blocks it longer than 15 s. Output `segmentation server is not healthy: <reason>`. |
| Segmentation network helper (macvlan overlay) | `/tmp/segmentation-net.bound` exists | `SEGMENTATION_DHCP=1` and the DHCP server has not confirmed the address reservation. |
| `nornir-dashboard` (`nornir-dashboard`) | `GET http://127.0.0.1:<NORNIR_DASHBOARD_PORT>/api/health` | The dashboard web process does not answer. |
| `viking-annotation-sql` (`viking-annotation`, profile `local-sql` only) | `sqlcmd ... -Q "SELECT 1"` every 5 s, 30 retries | SQL Server is not accepting logins: still recovering, wrong `MSSQL_SA_PASSWORD`, or its disk is full. |
| gRPC annotation, section correction, `viking-certs`, Mosquitto, `viking-docs-sync` | none | No `(healthy)` ever shows. Use the stack's `HealthUrl` and the log. |

## 4. Run the probe yourself

Running the same command shows its full output and how long it takes. It reads only:

% check: skip runs inside the container; /app/health-check.sh exists only in the Identity image
```powershell
docker exec <c> python3 -m segmentation_server.healthcheck
docker exec <c> /app/health-check.sh
docker exec <c> curl -fsS http://127.0.0.1/healthz
```

Use the line for that container from step 3. Through the stack on another host:
`stack.ps1 viking-segmentation exec -Service segmentation-server -Target compute -- python3 -m segmentation_server.healthcheck`.
Prints nothing and returns at once when healthy.

## 5. Read the log for the same minutes

The probe says that the service does not answer; the service's own log says why. Read it for the time of the first
failing probe (`Log[].Start` from step 2):

```powershell
docker logs <c> --timestamps --since 2026-12-07T06:50:00Z --until 2026-12-07T07:05:00Z
```

Filters and exit codes: [Read a container's logs and find why it restarted](read-a-containers-logs-and-find-why-it-restarted.md),
step 3.

## 6. Fix

| Probe output or symptom | Cause | Fix |
|---|---|---|
| Segmentation: `(health: starting)` for minutes, log waits for `/tls/fullchain.pem` | No certificate yet. The server waits 120 s, exits and is restarted. | Issue the certificate ([Operate the segmentation server](https://github.com/jamesra/Sam2SegmentationTrainer/blob/master/guides/how-to/operate-the-segmentation-server.md), **Troubleshooting**). The next start picks it up; nothing to restart. |
| Segmentation: `not healthy: UNAVAILABLE` with a peer-name or certificate-name error | `SEGMENTATION_HEALTHCHECK_HOST` is empty or not a name on the certificate, so the probe checks `localhost`. The server itself is fine. | Set `VIKING_HOSTNAME_SEGMENTATION` (or `SEGMENTATION_HEALTHCHECK_HOST`) in the run env, then recreate with `stack.ps1 viking-segmentation restart`. |
| Identity: `curl: (22) The requested URL returned error: 500` | The process runs but fails, usually its database. | The Identity log line before it; SQL Server reachable from the container. |
| `viking-docs`: `curl: (35)` or `(7)` on `8450` | No certificate in `/certs`, or nginx failed to start TLS. | Read the `viking-certs` log for the domain's certificate ([Troubleshoot the server hosts](troubleshoot-server-hosts.md)), then the docs container's log. |
| Unhealthy, but the stack's `HealthUrl` shows `[OK  ]` and users work | The probe's own setup is wrong, not the service. | Report it to the stack's owner with the step 2 output. No restart. |

After a fix, the next passing probe sets `(healthy)` within one `interval` (5 to 30 s). Check with step 1.

> [!IMPORTANT]
> Save the log before `stack.ps1 <stack> restart` or `rebuild`: they recreate the container, and its health log and
> console log start empty.

## Troubleshooting

| What you see | Cause | Fix |
|---|---|---|
| Step 2 prints `null` (PowerShell: nothing) | The container has no health check. | Step 3: use its `HealthUrl` or log. |
| `jq: command not found` on a Linux host | `jq` is not installed. | Drop `| jq ...`; the JSON prints on one line. |
| `Log` shows passes but `docker ps` still says `(unhealthy)` | You read it between a pass and the next `docker ps` refresh. | Run step 1 again. |
| `Error response from daemon: No such container: <c>` | Compose names are `<project>-<service>-<n>`. | `docker ps --format '{{.Names}}'`. |
