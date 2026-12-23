# Read a stack's health line in `stack.ps1` status and up

What each `health ...` line that `stack.ps1` prints means, and what to do about it.

`stack.ps1 <stack> status`, and `up`, `restart` and `rebuild` about 3 seconds after compose finishes, send one HTTP
request to the stack's health URL (`HealthUrl` in its registry) and print one line. It runs on the host that runs the
stack, so with `-Target` the request goes out from that host, with that host's DNS. For which stacks have a health
URL, and the normal answer for each, ask the person who runs your server.

This is not Docker's `(healthy)`/`(unhealthy)` container check:
[Read health-check output and fix an unhealthy container](read-health-check-output-and-fix-an-unhealthy-container.md).

## 1. Get the line

```powershell
stack.ps1 viking-annotation status -Target web
```

The line comes last, after the `docker compose ps` table. With `all status -Target all` there is one per stack that
has a health URL. No line at all means the stack has no health URL, or `docker compose ps` failed first (read its
error above).

The exit code does not tell you anything about the line: `status` exits 0 with a `[FAIL]` health line. Read the line;
don't script on the exit code.

Every line starts with a marker, so the result survives a copied log and a screen without colour: `[OK  ]` (note the two
spaces) is a pass, `[FAIL]` a failure, `[WARN]` a skipped check. After `->` a code below 500 is a pass; a code of 500 or
more, an error message or `000` is a failure. The marker is also coloured (green, red, yellow); the `Marker` column
below shows both, and the `Line` column already tells the cases apart.

## 2. Find the line in this table

`<url>` is the health URL after `{VARIABLE}`s are filled in from the stack's settings. The exception texts are
.NET's; on a Linux host they may be worded differently.

| Line | Marker (colour) | What it means | What to do |
|---|---|---|---|
| `[OK  ] health <url> -> 200` (any code below 500) | `[OK  ]` (green) | The service answered. `404` and `401` are green too: something answered, though not necessarily the right service. | Nothing. If users still report a failure, check the name from outside the host ([Troubleshoot the server hosts](troubleshoot-server-hosts.md)). |
| `[WARN] health check skipped: <VARIABLE>, ... unset (set in <run env path>)` | `[WARN]` (yellow) | A `{VARIABLE}` in the health URL has no value in `host.env`, the host secrets, the run env or the stack's `secrets.env`. The stack counts as passing; nothing was checked. | Set each named variable in the run env it names (compare with the stack's `example.<stack>.run.env`), then `status` again. |
| `[FAIL] health <url> -> 500` (any code of 500 or more) | `[FAIL]` (red) | The service answered with a server error. | Read the stack's log for the same minute: `stack.ps1 <stack> logs -Since 10m`. |
| `[FAIL] health <url> -> No connection could be made because the target machine actively refused it. (<host>:<port>)` | `[FAIL]` (red) | Nothing listens on that address and port: the container is down, restarting, or publishes another port. | Read the `compose ps` table above the line. A container that is `Restarting` or `Exited`: [Read a container's logs and find why it restarted](read-a-containers-logs-and-find-why-it-restarted.md). A port that differs: compare the run env's port variable with the `PORTS` column. |
| `[FAIL] health <url> -> The request was canceled due to the configured HttpClient.Timeout of 8 seconds elapsing.` | `[FAIL]` (red) | Something accepted the connection but sent no answer within 8 seconds: a service still starting, or one that hangs. | Right after `up`, wait a few minutes and run `status` again (Identity can take up to 15 minutes). Still red: the stack's log. |
| `[OK  ] health <url> -> 301 (<location>)` (or `302`, ...) | `[OK  ]` (green) | The URL answered with a redirect to `<location>`. `stack.ps1` does not follow it; a code below 500 passes. | Nothing. To make the check reach the service itself, the registry's health URL should name `<location>`: tell the registry's owner. |
| `[FAIL] health: no running container for service <service>` | `[FAIL]` (red) | `STACK_HEALTH_EXEC_SERVICE` names a service with no running container. | Start the stack, or fix the service name in the run env. |
| `[FAIL] health <url> (in <container>) -> 000` | `[FAIL]` (red) | `curl` inside the container got no HTTP answer at all (refused, timed out after 8 seconds, or name not resolved). | Check the stack's log. |

A health URL whose host is `0.0.0.0` or `[::]` (a bind host meaning "every address") is checked on `127.0.0.1`, so
`[OK  ] health http://127.0.0.1:<port>/ -> 200` is the normal line for such a stack.

## 3. Run the check again

After the fix:

```powershell
stack.ps1 viking-annotation status -Target web
```

The line starts with `[OK  ]` and ends in a code below 500, or it is the `[WARN] health check skipped` line only for a stack you know
has no value for that variable.

## See it on a throwaway stack

To see every line without touching a real service, add a health URL to the throwaway stack of
[Rehearse a stack change on a scratch layout](rehearse-a-stack-change-on-a-scratch-layout.md#rehearse-throwaway),
for example:

% check: skip a line for the reader's throwaway registry, not a stack.ps1 command
```powershell
HealthUrl    = 'http://{REHEARSE_BIND_HOST}:{REHEARSE_PORT}/'
```

Then leave the variables out of the run env (the `skipped` line), set them to a port where nothing listens (refused),
or to a small local web server you start yourself, and run `status -Root <scratch layout>`. `status` only lists
containers and sends the one request; it starts nothing.
