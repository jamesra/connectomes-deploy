# Find where a stack's setting or secret is set

Find which settings file sets a key for one stack, which copy the running container has, and whether a compose file
overrides it, without printing a value.

Use it before you change a key (so you edit the file that wins), when a service behaves as if a setting were
different from what you wrote, or after copying settings between hosts. Why the files combine the way they do:
[How stack.ps1 builds a stack's compose command](../explanation/how-stack-ps1-builds-a-stacks-compose-command.md).
To put back a bad edit: [Undo a bad run-env or host.env change on one stack](undo-a-bad-run-env-or-host-env-change-on-one-stack.md).

Run the commands on the host that runs the stack: `/srv/docker` is its layout root and `/srv/connectomes-deploy` its
connectomes-deploy checkout (on the dev box, `D:/Docker` and `D:/src/git/connectomes-deploy`). `<stack>` is the stack
key, `<KEY>` the setting. Every command is read-only.

> [!WARNING]
> These files hold passwords, client secrets and SQL logins. Don't `cat` them, `printenv` a secret, or run
> `docker compose config` or `docker inspect` on these stacks: each prints values. The commands below print file
> names, line numbers, states and "same" or "differs". `stack.ps1 <stack> config -Render` masks secret variables but
> prints the other values.

## Quick check

Often enough, and it runs from your operator machine. Which secret files set a key, without values:

```powershell
stack.ps1 secrets list <stack> -Target <host>
```

One row per key: `Scope` (`host` or the stack), `Key`, `State` (`set`, `empty`, `placeholder`, or `missing` for a
secret the stack needs that no file sets) and `File`. It lists every key of the two `secrets.env` files and the
secret-looking keys of the run env; ordinary settings are not in it.

Whether each service gets the key, and whether its running container has it:

```powershell
stack.ps1 <stack> env -Service <service> -Target <host>
```

`Config` is what the compose files give the service now, `Running` what the container has: `<set>`, `<empty>`,
`<placeholder>`, `-` (not there) or `(not running)`. `-` under `Config` with a value under `Running` means the image
sets it, not a settings file.

Neither tells you which file wins when two set the same key, or whether two `<set>` copies hold the same value: for
that, steps 1 to 3.

## Where a value can come from

For one stack, `stack.ps1` reads four files in this order. A later file wins for the same key, and in one file a
later line wins:

| Order | File | Holds |
|---|---|---|
| 1 | `Run/_host/host.env` | Settings every stack on the host shares: domain, names, checkout paths. |
| 2 | `Run/_host/secrets/secrets.env` | Secrets every stack shares: `GITHUB_TOKEN`, the shared `VIKING_<CLIENT>_CLIENT_SECRET` keys. |
| 3 | `Run/<stack>/<stack>.run.env` | The stack's own settings. |
| 4 | `Run/<stack>/secrets/secrets.env` | The stack's own secrets. |

Then `stack.ps1` adds its own variables
([Host layout](https://connectomes.pitt.edu/reference/host-layout.html), "Variables stack.ps1 adds"):

- always, whatever the files say: `NORNIR_DOCKER_USER_ROOT`, `STACK_NAME`, `STACK_RUN_DIR`, `STACK_SECRETS_DIR`,
  `STACK_DATA_DIR`, `STACK_LOGS_DIR`, `DOCKER_CERTS_DIR`, `DOCKER_WORK_DIR`;
- only when no file sets them: the checkout paths, `STACK_SOURCE_REVISION`, every `VIKING_HOSTNAME_*` (from
  `VIKING_DOMAIN`), `VIKING_IDENTITY_URL`, `VIKING_IDENTITY_API_URL` and `TLS_CERT_NAME`.

The compose file then decides what the container gets:

| The compose file has | The container gets |
|---|---|
| `KEY=${KEY...}` under `environment:` | The merged value: the last of the four files that sets it, else the `stack.ps1` value, else the default written after `:-`. |
| `KEY=<fixed value>` under `environment:` (for example `ASPNETCORE_URLS=`) | That fixed value. No settings file changes it. |
| No `environment:` line, but `env_file:` naming the run env (`viking-identity`, `viking-annotation`, `viking-corrections`) | The run env's value, as written there. The same key in `host.env` or a `secrets.env` is not used. |
| Neither | Nothing. A .NET service then uses its `appsettings*.json` from the checkout; `Section__Key` in the environment overrides `Section:Key` there. |

Some stacks also read whole files from their `secrets/` folder, not keys: `viking-identity` mounts `secrets.json` and
`Duende_License.key`. The registry's `Secrets` list names them.

## 1. List the files that set the key

On the host, names and line numbers only:

```bash
cd /srv/docker/Run && grep -nH -E '^[[:space:]]*<KEY>[[:space:]]*=' \
  _host/host.env _host/secrets/secrets.env <stack>/<stack>.run.env <stack>/secrets/secrets.env \
  2>/dev/null | cut -d= -f1
```

Each line is `<file>:<line>:<KEY>`, in the merge order. The last line printed is the copy that wins for the merged
value. No output: no file sets it, so the value comes from `stack.ps1` or the compose file.

A template's default often sits in the file as a comment. To see where:

```bash
cd /srv/docker/Run && grep -nH -E '^#[[:space:]]*<KEY>=' _host/host.env <stack>/<stack>.run.env
```

## 2. Find how the key reaches the container

1. Print the compose command for the stack. It checks the files and starts nothing:

   ```bash
   stack <stack> config
   ```

   The grey line lists every `--env-file` and every `-f` compose file. A path after `-f` without a leading `/` is
   relative to the stack's checkout.
2. Search those compose files for the key:

   ```bash
   grep -n '<KEY>' /srv/src/Viking/Servers/GrpcAnnotationService/docker-compose.yml
   ```

   Read the result with the second table above. Also check for `env_file:`: `grep -n -A2 'env_file:' <file>`.

## 3. Compare the running container with each file

This tells you which file's copy the container really has, without printing any value. Find the stack's service
name in the `SERVICE` column of `stack <stack> ps`, then run in `pwsh` on the host, with the first three lines
filled in:

```powershell
$stack = '<stack>'; $service = '<service>'; $key = '<KEY>'
$root = '/srv/docker'
. /srv/connectomes-deploy/lib/DotEnv.ps1
$files = "$root/Run/_host/host.env", "$root/Run/_host/secrets/secrets.env",
    "$root/Run/$stack/$stack.run.env", "$root/Run/$stack/secrets/secrets.env"
$c = docker ps -q --filter "label=com.docker.compose.project=$stack" `
    --filter "label=com.docker.compose.service=$service" | Select-Object -First 1
$live = if ($c) { docker exec $c printenv $key } else { $null }
foreach ($f in $files) {
    $v = (Read-NornirDotEnvFile $f)[$key]
    $state = if ($null -eq $v) { 'not set' } elseif (-not $c) { 'set (no running container)' } elseif ($null -eq $live) { 'set' } elseif ($v -ceq $live) { 'set, same as the container' } else { 'set, differs from the container' }
    '{0,-50} {1}' -f $f.Substring($root.Length + 1), $state
}
if ($c -and $null -eq $live) { "container: $key is not in its environment" }
```

It reads each file the way `stack.ps1` does (quotes removed) and compares it with the container's value inside
PowerShell. A rehearsal with the key in host secrets, run env and stack secrets printed:

% check: skip sample output from a rehearsal, not a command
```text
Run/_host/host.env                                 not set
Run/_host/secrets/secrets.env                      set, differs from the container
Run/demo-stack/demo-stack.run.env                  set, same as the container
Run/demo-stack/secrets/secrets.env                 set, same as the container
```

`nornir-build` runs without compose labels: replace the `$c = ...` line with
`$c = docker ps -q --filter name=^nornir-build$`.

## 4. Read the result

| What it shows | Meaning | Next |
|---|---|---|
| The last file that sets it says `same` | The container has the merged value. | To change it, edit that file (or a later one), then `stack <stack> up`. |
| An earlier file says `same`, a later one `differs`, on an `env_file:` stack | The run env's copy reached the container through `env_file:`; the later file only feeds interpolation, and no `environment:` line names the key. | Change it in the run env, or keep one copy only. |
| Every file says `differs` | The container was created before the last edit, or the compose file sets a fixed value. | Step 2; if the compose file uses `${KEY}`, `stack <stack> up` recreates it. |
| `container: <KEY> is not in its environment` | The compose file doesn't pass the key, or it is a key only `stack.ps1` reads (`STACK_*`, the checkout paths). | Step 2. |
| `set (no running container)` | The stack, or that service, isn't running, or the service name is wrong. | `stack <stack> ps`. |
| Every file says `not set` | The value comes from `stack.ps1`, a compose default or `appsettings*.json`. | The first section, then step 2. |

After any change, check with [Undo a bad run-env or host.env change on one stack](undo-a-bad-run-env-or-host-env-change-on-one-stack.md),
step 5. For a stack on another host, log in to that host to run these commands: `stack.ps1 -Target` forwards only
`stack.ps1` actions.

(redact-stack-output-before-you-share-it)=

## Redact stack output before you share it

These commands print no secret values, but other private details: `config -Render` prints host names, internal
addresses and paths; `secrets list` and `doctor` print paths and the host's name; with `-Target`, every command
first prints the host's SSH login (`==== <host> (<login>) ====`, `ssh <login> ...`). Before you paste their output into a ticket, a chat or a page, write
it to a file with those replaced. On the operator machine (default root `D:\Docker`; use your own `<root>`):

% check: skip a redaction pipeline around stack.ps1; its arguments are the reader's own command
```powershell
pwsh -NoProfile -File D:\Docker\stack.ps1 <stack> config -Render -Target <host> *>&1 | ForEach-Object { $_ -replace 'host: \S+', 'host: <host>' -replace '\b\d{1,3}(\.\d{1,3}){3}\b', '<ip>' -replace '\b[\w-]+(\.[\w-]+)*\.(edu|org|net|com|local|lan|internal)\b', '<host>' -replace '(/srv|/home|/mnt|[A-Za-z]:[\\/])[^\s",'']*', '<path>' } | Set-Content redacted.txt
```

Put any other `stack.ps1` arguments after `stack.ps1`. Run it through `pwsh -File` as shown: `env` and
`secrets list` print their tables straight to the console, so a pipe after a plain `stack.ps1 ...` gets nothing.
On a Linux host, after the `stack` alias:

% check: skip a redaction pipeline around the stack alias
```bash
stack <stack> config -Render 2>&1 | sed -E \
  -e 's/host: [^ ]+/host: <host>/' \
  -e 's/\b[0-9]{1,3}(\.[0-9]{1,3}){3}\b/<ip>/g' \
  -e 's/\b[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)*\.(edu|org|net|com|local|lan|internal)\b/<host>/g' \
  -e 's#(/srv|/home|/mnt)[^[:space:]",]*#<path>#g' > redacted.txt
```

It replaces dotted host names, IPv4 addresses and absolute paths; public image names (`ghcr.io/...`) stay. Short host
names without a dot (a bare machine name) and account names stay too: read `redacted.txt` and replace them by hand
before you share it.

## Troubleshooting

| Message or symptom | Cause | Fix |
|---|---|---|
| `<file> line <n>: Unclosed double quote in the value of <KEY>` (or `single quote`) | A value in that file opens a quote and doesn't close it; `stack.ps1` refuses the whole stack the same way. | Close the quote on that line. |
| `<file> line <n>: <KEY> contains $; compose interpolates it unless the value is in single quotes.` | A value has `$`. Compose shortens it on `env_file:` stacks, so the container may differ from the file. | Put the value in single quotes: `KEY='ab$cd'`. |
| `Access to the path '<file>' is denied.` | A `secrets.env` belongs to another account (mode 600). | Run as the deploy account that owns the layout. |
| `grep` prints nothing, but the container has the key | The key comes from a fixed `environment:` line, a compose default, or `stack.ps1`. | Step 2. |
| The script prints nothing for the container and `docker ps` shows it | The service name is wrong. | Copy it from the `SERVICE` column of `stack <stack> ps`. |
| You need to share `config -Render`, `env` or `secrets list` output | It names private hosts, addresses and paths. | [Redact stack output before you share it](#redact-stack-output-before-you-share-it). |
| `redacted.txt` is empty | `stack.ps1` ran inside the current PowerShell, whose tables go straight to the console. | Run it through `pwsh -NoProfile -File`, as in the redaction command. |
