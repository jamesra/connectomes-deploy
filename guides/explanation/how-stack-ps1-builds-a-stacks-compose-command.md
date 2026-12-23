# How stack.ps1 builds a stack's compose command

What `stack.ps1` puts on the `docker compose` command line for a compose stack, in what order, and what each part
means when you change a setting.

Every compose stack (`viking-proxy`, `viking-identity`, `viking-annotation`, `viking-segmentation` and the rest)
runs through the same function in connectomes-deploy, `Get-StackComposeBaseArgs`. Knowing its order tells you which
file wins when a key is set twice, and why a change to one file recreates some containers and not others. Every
action and option is in [stack.ps1 commands](https://connectomes.pitt.edu/reference/stack-commands.html); the folders are in
[Host layout](https://connectomes.pitt.edu/reference/host-layout.html).

(compose-cmd-overview)=

## The parts, in order

```mermaid
flowchart TB
    accTitle: How stack.ps1 builds a compose command
    accDescr: stack.ps1 reads the stack's registry entry, then up to four env files, and adds its own variables. It adds the registry's compose files, then the overlays, then compose.generated.yaml, then the profiles, and runs docker compose from the stack's checkout.
    reg["Registry entry<br/>stacks.psd1"] --> envf["Env files<br/>host, then stack"]
    envf --> contract["Variables<br/>stack.ps1 adds"]
    contract --> files["Compose files<br/>from the registry"]
    files --> ovl["Overlays<br/>STACK_COMPOSE_OVERLAYS"]
    ovl --> gen["compose.generated.yaml"]
    gen --> prof["Profiles"]
    prof --> run["docker compose<br/>in the checkout"]
```

1. **Project.** `-p <stack>`: the stack key is the compose project name, unless the registry sets `ComposeProject`.
2. **Env files.** `--env-file` for each of the four settings files that exists, host first
   ([Host layout](https://connectomes.pitt.edu/reference/host-layout.html), "Settings merge order").
3. **Compose files.** `-f` for each of the registry's `ComposeFiles`, relative to the stack's checkout.
4. **Overlays.** `-f` for each file in `STACK_COMPOSE_OVERLAYS`.
5. **Generated file.** `-f Run/<stack>/compose.generated.yaml`, when it exists.
6. **Profiles.** `--profile` for each profile.
7. **The action.** `up -d --remove-orphans`, `config --quiet` and so on, from
   [stack.ps1 commands](https://connectomes.pitt.edu/reference/stack-commands.html).

`stack.ps1` prints the whole line, in grey, before it runs it. From a rehearsal, with the layout root shortened to
`<root>`:

% check: skip sample output from a rehearsal, not a command
```text
docker compose -p viking-proxy --env-file <root>\Run\_host\host.env --env-file <root>\Run\viking-proxy\viking-proxy.run.env -f D:\src\git\Viking\Servers\proxy\docker-compose.yml -f D:\src\git\connectomes-deploy\stacks\viking-proxy\compose.backend.yaml config --quiet
```

That host had no `secrets.env` files, so they were left out; the overlay came from the run env; there was no
generated file and no profile. `stack.ps1 <stack> config` is the safe way to see the line: it only checks the merged
files and touches no container.

(compose-cmd-settings)=

## Settings: two ways into a container

`stack.ps1` reads the four env files itself, later file winning for the same key, and adds its own variables
(`STACK_RUN_DIR`, `STACK_DATA_DIR`, `VIKING_HOSTNAME_*` and the others in
[Host layout](https://connectomes.pitt.edu/reference/host-layout.html), "Variables stack.ps1 adds"). It sets every merged value in the process
environment while `docker compose` runs. A setting then reaches a container in one of two ways:

| Way | What gets in | Stacks |
|---|---|---|
| **Interpolation.** The compose file names the key, `${KEY}` or `${KEY:-default}`. | Only keys a compose file names, with the merged value. | Every compose stack. For `viking-proxy`, `viking-certs`, `viking-docs` and `viking-segmentation` it is the only way. |
| **`env_file:`** in the compose file names the stack's run env. | Every key in `Run/<stack>/<stack>.run.env`, as written there. | `viking-identity`, `viking-annotation`, `viking-corrections`. |

What follows from that:

- **The run env wins over `host.env`.** The same key in both: the run env's value is used, by both ways.
- **`secrets.env` files only interpolate.** `Run/_host/secrets/secrets.env` and `Run/<stack>/secrets/secrets.env`
  reach a container only where a compose file names the key.
- **The files win over your shell** for every key they hold. A key that is only in your shell, and that a compose
  file names, still gets in. Open a fresh shell before you run `stack.ps1` if you exported test values.
- **A `$` in a value is read twice.** `stack.ps1` reads a value literally. Compose, reading an `env_file:`, treats
  `$name` in an unquoted or double-quoted value as a variable and warns
  `The "name" variable is not set. Defaulting to a blank string.` `stack.ps1` warns about such a value first
  (`<file> line <n>: <key> contains $; ...`). Put a value with `$` in single quotes:
  `KEY='ab$cd'`.
- **`stack.ps1` keys reach the container too.** `STACK_COMPOSE_OVERLAYS` and `STACK_PROFILES` live in the run env, so
  on an `env_file:` stack, changing them changes the container's environment and `up` recreates it.

A line `stack.ps1` cannot read stops every action on that stack with
`<file> line <n>: Unclosed double quote in the value of <key>`; the message never shows the value.

(compose-cmd-files)=

## Compose files, overlays and the generated file

Compose merges the `-f` files in order: a later file adds services and changes keys of earlier ones. The order is
fixed, so each kind of file has a place:

| File | Who writes it | Path |
|---|---|---|
| The registry's `ComposeFiles` | The stack's repository (Viking, Sam2Trainer, connectomes-deploy) | Relative to that checkout. `stack.ps1` runs compose from the checkout's root. |
| `STACK_COMPOSE_OVERLAYS` | You, in the run env: a comma list | Relative to the connectomes-deploy checkout (`stacks/<stack>/compose.*.yaml`), or absolute. |
| `Run/<stack>/compose.generated.yaml` | `stack.ps1 <stack> model` (the stack's `ModelScript`) | Always that path. |

An overlay is a host-specific variation kept out of the base stack: `compose.macvlan.yaml` gives a container its own
address on a VLAN,
`compose.backend.yaml` puts the proxy on the network shared with the segmentation servers. Each overlay names the
keys it needs; a missing key fails `config`, for example
`required variable VIKING_BACKEND_NETWORK is missing a value`. An overlay path that doesn't exist stops the stack
before compose runs: `STACK_COMPOSE_OVERLAYS names a missing file: <path>`.

The generated file holds one service per row of `Run/viking-segmentation/models.json`. Because it is merged last and
`up` passes `--remove-orphans`, a server whose row is gone is removed on the next `up`. Don't edit it by hand: the
next `model` overwrites it.

(compose-cmd-profiles)=

## Profiles

A compose service with `profiles:` starts only when one of its profiles is turned on. Examples in the stacks today:
`local-sql` in `viking-annotation` (a throwaway SQL Server for tests) and `template` in `viking-segmentation` (the
template the generated servers copy; never started).

The profiles come from three places:

1. The registry's `Profiles` for the stack: the default.
2. `STACK_PROFILES` in the env files **replaces** that default: a comma or space list, or `none` for no profiles.
3. `-Profile <p>[,<p>]` on the command line **adds** to the result, whatever `STACK_PROFILES` says.

Turning a profile off does not stop the containers it started. With `STACK_PROFILES=none`, `up` leaves them running,
and so does `down`, because compose only acts on services whose profile is on. Name the profile to stop them:
`stack.ps1 <stack> down -Profile <p>`, then `up`.

(compose-cmd-recreate)=

## When a change reaches a container

Compose compares each service's merged settings with the running container. On `up`:

- a container whose settings changed (an interpolated value, a key in its `env_file:`, a key from an overlay) is
  recreated, and the others say `Running`;
- a container whose tag now names a different image is recreated on it; `up` itself never pulls, so run `pull` (or
  `-Images ghcr`) first and prove it moved;
- a service that is no longer in any file is removed (`--remove-orphans`). With `-Service <name>`, `up` acts on that
  one service only (`--no-deps`, no `--remove-orphans`).

`restart` recreates every container of the stack, changed or not. Before `restart`, `rebuild` and `down`, `stack.ps1`
saves the old containers' console logs to `Logs/<stack>/` (the newest 20 per stack are kept); `up` doesn't save them. Script stacks (`nornir-build` and the other `script` stacks) don't go
through this function: they get the merged values as environment when their container is created.

Running `up` twice in a row is a cheap check: when every line of the second run says `Running`, the containers match
the files.

(compose-cmd-remote)=

## On another host

`stack.ps1 <stack> <action> -Target <name>` sends the stack, action and most options over SSH, and the host builds the
command from **its own** files and checkouts; nothing in your `Run/` is sent. `-Root` together with `-Target` is
refused: on the host the command uses the host's own layout root. Run a scratch-layout rehearsal on the host itself
([Undo a bad run-env or host.env change on one stack](../how-to/undo-a-bad-run-env-or-host-env-change-on-one-stack.md#undo-env-rehearse)).
