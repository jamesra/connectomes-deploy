# Rehearse a stack change on a scratch layout

Try a change to a stack's settings, or to how `stack.ps1` acts on it, in a throwaway folder before the live stack
reads it.

`stack.ps1 -Root <folder>` treats `<folder>` as the layout root: it reads `<folder>/Run/...` instead of the host's
own `Run/`, and writes logs to `<folder>/Logs/`. The compose files still come from the host's checkouts, read-only.
Two kinds of rehearsal follow:

- [Check a real stack's settings](#rehearse-config): a copy of the stack's settings, checked with `config` and
  `doctor`. These touch no container.
- [Try up and down on a throwaway stack](#rehearse-throwaway): your own small stack in its own compose project,
  to see what `up`, `down`, profiles and overlays do.

Pages that use this: [Undo a bad run-env or host.env change on one stack](undo-a-bad-run-env-or-host-env-change-on-one-stack.md),
[Turn a compose profile on or off safely](turn-a-compose-profile-on-or-off-safely.md). Why the files combine the way
they do: [How stack.ps1 builds a stack's compose command](../explanation/how-stack-ps1-builds-a-stacks-compose-command.md).

(rehearse-rules)=

## Rules

1. **Run it on the host itself, or on the dev box.** `-Root` names a folder on this machine; `stack.ps1` refuses
   `-Root` together with `-Target`: `-Root and -Target together: -Root is a layout on this machine, but -Target runs on the target with its own Root (targets.psd1). Drop one.`
   To rehearse a web host change, log in to the web host (or copy its settings to the dev box) and run without
   `-Target`.
2. **Only `config` and `doctor` on a copy of a real stack.** The compose project name is the stack key, so
   `stack.ps1 viking-annotation up -Root <scratch>` acts on the **live** `viking-annotation` containers: it recreates
   them with the scratch settings and the scratch `Data/` folders. Some services also have a fixed container name
   (`viking-annotation-sql`). `up`, `restart`, `rebuild` and `down` belong on a [throwaway stack](#rehearse-throwaway)
   only.
3. **The copy holds secrets.** Make the folder private, never print the files, and delete it at the end.

(rehearse-config)=

## Check a real stack's settings

The commands are for a Linux host, layout root `/srv/docker`. On the dev box use `D:\Docker` and a folder under
`$env:TEMP`.

1. Copy the host's settings and the stack's folder into a private scratch layout:

   ```bash
   mkdir -m 700 $HOME/rehearse && mkdir -p $HOME/rehearse/Run
   cp -a /srv/docker/Run/_host /srv/docker/Run/<stack> $HOME/rehearse/Run/
   ```

   For a `host.env` change that reaches several stacks, copy each of their `Run/<stack>` folders too.
2. Make the change in `$HOME/rehearse/Run/...`, not in `/srv/docker`.
3. Check the merged settings:

   ```bash
   stack.ps1 <stack> config -Root $HOME/rehearse
   ```

   It prints the `docker compose` line in grey: check its `--env-file`, `-f` and `--profile` parts. Then nothing more
   and exit 0 when the files merge. Read every `WARNING:` line; for example
   `<file> line <n>: <KEY> contains $; compose interpolates it unless the value is in single quotes.` means the
   container would get a shortened value.
4. Optionally, the host checks against the copy:

   ```bash
   stack.ps1 doctor -Root $HOME/rehearse
   ```

   Read only the lines for the stacks you copied. `[FAIL] <root>/Work missing (run Initialize-DockerHost.ps1)` (also
   `Data`, `Certs`, `Logs`), `[FAIL] no certificate at <root>/Certs/...` and the lines for stacks you didn't copy are
   expected on a scratch layout.
5. Fix and run `config` again until it is clean. Then make the same change in the live file and run
   `stack.ps1 <stack> config` without `-Root`.
6. Delete the scratch layout:

   ```bash
   rm -r -- "$HOME/rehearse"
   ```

(rehearse-throwaway)=

## Try up and down on a throwaway stack

Use this to see how `stack.ps1` and compose behave (a profile, an overlay, a `$` in a value, which change recreates a
container) without any real service. It needs Docker and a small image already on the host, for example
`alpine:3.20` (`docker image ls alpine`).

1. Make a private folder with a registry, a compose file and a layout:

   ```bash
   mkdir -m 700 $HOME/rehearse && cd $HOME/rehearse
   mkdir -p repo layout/Run/_host layout/Run/rehearse-demo
   ```

2. `repo/stacks.psd1`, the registry with one stack. Give the stack a name no real stack has; it is also the compose
   project name:

   % check: skip the throwaway registry the reader creates, not a stack.ps1 command
   ```powershell
   @{
       Stacks = @{
           'rehearse-demo' = @{
               Engine       = 'compose'
               ComposeFiles = @('compose.yml')
               Profiles     = @()
               Required     = @()
               Secrets      = @()
               Ports        = @()
               Os           = @('linux', 'windows')
               Description  = 'throwaway rehearsal stack'
           }
       }
   }
   ```

3. `repo/compose.yml`: copy the part of the real compose file you want to try. For example, one service that reads
   the run env like `viking-annotation` does, and one in a profile:

   ```yaml
   services:
     app:
       image: alpine:3.20
       command: ["sleep", "3600"]
       env_file:
         - ${STACK_RUN_DIR}/rehearse-demo.run.env
     extra:
       image: alpine:3.20
       command: ["sleep", "3600"]
       profiles: ["extra"]
   ```

   Leave out ports, fixed `container_name:` lines, external networks and bind mounts of real data: they would
   collide with, or reach, the live services.
4. `layout/Run/_host/host.env`. `STACK_EXTRA_REGISTRIES` replaces the default registries, so the Viking, Nornir and
   Sam2Trainer stacks are not even loaded; `REHEARSE_REPO_ROOT_HOST` is any variable name that holds the folder:

   ```text
   STACK_EXTRA_REGISTRIES=REHEARSE_REPO_ROOT_HOST:stacks.psd1
   REHEARSE_REPO_ROOT_HOST=/home/<you>/rehearse/repo
   NORNIR_DOCKER_HOST_STACKS=rehearse-demo
   ```

5. `layout/Run/rehearse-demo/rehearse-demo.run.env`: the settings to try, for example

   ```text
   DEMO_VALUE=plain
   DOLLAR_VALUE=ab$cd
   QUOTED_VALUE='ab$cd'
   ```

6. Check that `stack.ps1` sees the stack, then run it:

   % check: skip rehearse-demo is the throwaway stack made in steps 2-5
   ```bash
   stack.ps1 list -Root $HOME/rehearse/layout
   stack.ps1 rehearse-demo up -Root $HOME/rehearse/layout
   docker exec rehearse-demo-app-1 sh -c 'echo "[$DOLLAR_VALUE] [$QUOTED_VALUE]"'
   ```

   From the rehearsal: `[ab] [ab$cd]`. The unquoted value lost `$cd`, and compose warned
   `The "cd" variable is not set. Defaulting to a blank string.`
7. Change a file, run the action you want to try, and read what compose prints for each container (`Recreate`,
   `Running`, `Removed`). `docker ps -a --filter label=com.docker.compose.project=rehearse-demo` lists every
   container of the project, whatever its profile.
8. Remove the containers and network, profiles included, then the folder:

   % check: skip rehearse-demo is the throwaway stack made in steps 2-5
   ```bash
   stack.ps1 rehearse-demo down -Profile extra -Root $HOME/rehearse/layout
   docker ps -a --filter label=com.docker.compose.project=rehearse-demo
   cd && rm -r -- "$HOME/rehearse"
   ```

   The `docker ps` list must be empty before you delete the folder.

(rehearse-troubleshooting)=

## Troubleshooting

| Message or symptom | Cause | Fix |
|---|---|---|
| `-Root and -Target together: -Root is a layout on this machine, but -Target runs on the target with its own Root (targets.psd1). Drop one.` | `-Root` names a folder here; the target would use its own. | Run on the host itself without `-Target` ([Rules](#rehearse-rules)). |
| `stack.ps1 list -Root ...` doesn't show the throwaway stack | `host.env` in the scratch layout doesn't name the registry, or the variable's folder is wrong. | Check `STACK_EXTRA_REGISTRIES` and the folder variable (step 4). |
| `STACK_EXTRA_REGISTRIES entry '<x>' is not <RepoRootVar>:<path>; skipped` | The entry lacks the `:`. | Write it as `<VARIABLE>:stacks.psd1`. |
| `config` on the copy passes but the live `config` fails | The copy is not the same as the live files (a `secrets.env` or another stack's folder not copied), or the live host's checkout differs. | Copy again with `cp -a`, and compare the checkout's commit (`git -C <checkout> log -1`). |
| `<file> line <n>: Unclosed double quote in the value of <KEY>` (or `single quote`) | A value opens a quote and doesn't close it. | Close the quote; the message doesn't print the value. |
| `<file> line <n>: <KEY> contains $; compose interpolates it unless the value is in single quotes.` | A value with `$`: on `env_file:` stacks compose reads `$name` as a variable (`ab$cd` becomes `ab`). | Put the value in single quotes: `KEY='ab$cd'`. |
| A throwaway container is still running after `down` | It belongs to a profile that was off for `down`. | `down -Profile <profile>` ([Turn a compose profile on or off safely](turn-a-compose-profile-on-or-off-safely.md)). |
