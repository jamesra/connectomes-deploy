# Read `stack.ps1` config and up refusals

Go from a message `stack.ps1` printed instead of starting a stack to its cause and fix.

`stack.ps1` checks a stack's settings before `up`, `restart`, `rebuild`, `config` and `model`, and stops before
anything changes when one is missing. Other messages come from reading the env files, from the arguments, or from
Docker Compose after the check. The tables give the text you see, with `<...>` for the parts that vary.

## 1. Get the whole list without changing anything

```powershell
stack.ps1 <stack> config -Target <host>
```

`config` runs the same check as `up` and then validates the merged compose files; it starts and stops nothing. Run it
again after each fix until it prints only the grey `docker compose ... config --quiet` line.

A refusal ends with a PowerShell error block. The message is the text after the last `|` lines, not the
`Exception:` header:

```text
Exception: <checkout>/stack.ps1:<line>
Line |
 <line> |          throw "Stack $($Entry.Key) is not configured. Fix the items a …
     |          ~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
     | Stack viking-identity is not configured. Fix the items above (stack.ps1 doctor lists everything).
```

Other read-only views:

- `stack.ps1 secrets list <stack> -Target <host>`: each secret key with `set`, `empty`, `placeholder` or `missing`,
  and the file it is in. No values.
- `stack.ps1 <stack> env -Target <host>`: each variable of each service, `<set>`, `<empty>` or `<placeholder>`, as
  configured and as the running container has it. No values.
- `stack.ps1 <stack> config -Render -Target <host>`: the merged compose configuration as JSON, secret-looking values
  replaced by `<set>` or `<empty>`. It skips the check, so it shows the compose files even while `up` refuses.
- `stack.ps1 doctor -Target <host>`: the same check for every stack of the host.

## 2. "Not configured": the `[<stack>]` lines

Each line `  [<stack>] <problem>` (printed in red) is one missing item; the last line is always
`Stack <stack> is not configured. Fix the items above (stack.ps1 doctor lists everything).`

| Line | Cause | Fix |
|---|---|---|
| `missing <root>/Run/<stack>/<stack>.run.env (copy from <example>)` | The stack's run env doesn't exist on this host. | Copy the example named in the line to that path, then fill it in ([Deploy and update stacks](deploy-and-update-stacks.md)). |
| `<KEY> is empty or a placeholder (Run/<stack>/<stack>.run.env, its secrets/secrets.env, or host.env)` | No file sets the key, or its value is empty or still contains `REPLACE_ME` or `REPLACE_WITH...`. | Set it in one of the three files ([Find where a stack's setting or secret is set](find-where-a-stacks-setting-or-secret-is-set.md)). Generated secrets: `stack.ps1 secrets new <stack> -Target <host>` ([Accounts and tokens](accounts-and-tokens.md)). |
| `missing secret file <root>/Run/<stack>/secrets/<file>` | A file the stack mounts (for `viking-identity`: `secrets.json`, `Duende_License.key`) is not there. | Put the file there ([Accounts and tokens](accounts-and-tokens.md)). |
| `STACK_COMPOSE_OVERLAYS names a missing file: <path>` | An overlay in the run env doesn't exist in the connectomes-deploy checkout on that host: a typo, or the checkout is behind. | Correct the name, or bring the checkout up to date with `-Sync`. |

The check reads the stack's merged settings, so a key in `host.env` counts. A key that is set but wrong passes the
check: the service fails later ([Undo a bad run-env or host.env change](undo-a-bad-run-env-or-host-env-change-on-one-stack.md)).

## 3. Stops before the check

| Message | Cause | Fix |
|---|---|---|
| `<file> line <n>: Unclosed double quote in the value of <KEY>` (or `single quote`) | A value starts with a quote and never closes it. The value is not printed. | Close the quote on that line. In `host.env` or the host `secrets.env` this stops every command, `doctor` included. |
| `-Root and -Target together: -Root is a layout on this machine, but -Target runs on the target with its own Root (targets.psd1). Drop one.` | `-Root` names a layout on your machine, but the command would run on the target. | Drop `-Root` to act on the target; drop `-Target` to rehearse on a scratch layout ([Rehearse a stack change on a scratch layout](rehearse-a-stack-change-on-a-scratch-layout.md)). |
| `Unknown stack '<stack>'. Known: <list>.`, after `Stack registries read ...` lines | The name is misspelled, or the registry that defines it was not read. | The lines above it say which registry was skipped: `not read <VAR> is not set in host.env` or `not read <path> does not exist`. Set the variable, clone the repository, or check out its deploy branch. |
| `Stack '<stack>' runs from the <VAR> checkout; set <VAR> in host.env.` | The stack's code is in a repository whose path `host.env` doesn't give. | Add `<VAR>=<path of the checkout>` to `Run/_host/host.env`. |
| `Unknown action '<action>'. Actions: <list>` | The action is not one of `stack.ps1`'s. | Use one from the list ([Stack commands](https://connectomes.pitt.edu/reference/stack-commands.html)). |
| "stack.ps1 has no -WhatIf: nothing was run. ..." | `-WhatIf` or `-Confirm` on the line; `stack.ps1` has no dry run. | Drop it. To preview, use `config -Render` ([Check what stack.ps1 up would change on a host](check-what-stack-ps1-up-would-change-on-a-host.md)). |
| `Unexpected arguments for '<stack> <action>': <args>. Nothing was run. ...` | An option `stack.ps1` doesn't have, or a stray word. Only `exec`, `model` and `deploy` take extra arguments. | Drop it; options are `-Name value` ([Stack commands](https://connectomes.pitt.edu/reference/stack-commands.html)). |
| `NORNIR_DOCKER_HOST_STACKS is empty in <path>; list the stacks this host runs (comma separated).` | `all` needs the host's list of stacks. | Set it in `Run/_host/host.env`. |
| `Unknown target '<name>'. Known: <list>` | Not a key of `Run/_host/targets.psd1` on your machine. | Use one from the list. |
| `No targets defined. Copy host/example.targets.psd1 to <path>.` | Your machine has no targets file. | Copy it as the message says and fill it in. |
| `viking-iis runs on a Windows IIS host; use -Target iis.` | The IIS stack deploys only on its Windows host. | Add `-Target iis`. |

## 4. Errors from Docker Compose

These come after the grey `docker compose ...` line, once the check has passed.

| Message | Cause | Fix |
|---|---|---|
| `error while interpolating <where>: required variable <VAR> is missing a value: <VAR> must be set (stack.ps1 exports it)` | Compose was run by hand. `stack.ps1` sets the layout variables (`STACK_DATA_DIR`, `DOCKER_CERTS_DIR`, ...) itself, and they are in no file. | Run it through `stack.ps1`. |
| `... required variable VIKING_DOMAIN is missing a value: VIKING_DOMAIN must be set`, or `... set VIKING_DOMAIN in host.env, or VIKING_IDENTITY_URL` | `VIKING_DOMAIN` is empty, and the host names are made from it. | Set `VIKING_DOMAIN` in `Run/_host/host.env`. |
| `compose file "<path>" is invalid: open <path>: ...` | A compose file the stack names is not in the checkout: it is on another branch, or behind. | Check the checkout's branch on that host (Viking: `dev`), then `-Sync`. |
| `no such service: <name>` | `-Service` names something that is not a service of the stack. | `stack.ps1 <stack> ps -Target <host>`: the `SERVICE` column. |
| You need help with an error and want to paste `config -Render` or `env` output | It masks secrets but names private hosts, addresses, logins and paths. | Redact it first: [Redact stack output before you share it](find-where-a-stacks-setting-or-secret-is-set.md#redact-stack-output-before-you-share-it). |

## 5. Warnings that don't stop

The command goes on and exits 0. Fix them anyway: the first can change what a service receives.

| Warning | Means | Fix |
|---|---|---|
| `<file> line <n>: <KEY> contains $; compose interpolates it unless the value is in single quotes.`, often followed by compose's `The "<name>" variable is not set. Defaulting to a blank string.` | `stack.ps1` reads the value as written, but compose reads the same file itself and replaces `$name` with a variable, usually blank: `ab$cd` can reach the container as `ab`. Often a hand-typed password. | Put the value in single quotes, `KEY='ab$cd'`, then `stack.ps1 <stack> up -Target <host>`. To see whether the running container has the full value: [Find where a stack's setting or secret is set](find-where-a-stacks-setting-or-secret-is-set.md), step 3. |
| `<OLD> is deprecated for the host repo path; set <NEW> in host.env.` | An old variable name gives a repository's path (for example `NORNIR_MONOREPO_ROOT`), in `host.env` or the shell's environment. | Set the new name and remove the old one. |
| `Stack '<stack>' in <path> replaces the one in <path>` | Two registries define the same stack; the later one wins. | Remove the stale definition, or set `STACK_EXTRA_REGISTRIES` so only one is read. |
| `STACK_EXTRA_REGISTRIES entry '<entry>' is not <RepoRootVar>:<path>; skipped` | An entry lacks the `:` between the variable and the path. | Correct it, e.g. `VIKING_REPO_ROOT_HOST:deploy/stacks.psd1`. |

The same warning may print more than once in one command: `stack.ps1` reads some files several times.
