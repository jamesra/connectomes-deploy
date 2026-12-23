# Turn a compose profile on or off safely

Start the containers a compose profile adds to a stack, or stop them for good, without leaving a container running
that the stack no longer manages.

A profile is a group of optional services in a stack's compose file, for example `local-sql` in `viking-annotation`
(a throwaway SQL Server for tests, container `viking-annotation-sql`). Where the profiles come from and how
`STACK_PROFILES` and `-Profile` combine is in
[How stack.ps1 builds a stack's compose command](../explanation/how-stack-ps1-builds-a-stacks-compose-command.md#compose-cmd-profiles).
This page is the procedure.

`<stack>` is the stack key, `<profile>` the profile name. The settings file is `Run/<stack>/<stack>.run.env` in the
layout root (`/srv/docker` on the web and compute hosts, `D:\Docker` on the dev box).

(profile-rules)=

## Two rules to know first

1. **Turning a profile off doesn't stop its containers.** With the profile off, `up`, `restart` and `down` all leave
   them running. Only `stack.ps1 <stack> down -Profile <profile>` removes them. `ps` still lists them, so a forgotten
   one is easy to miss.
2. **On `viking-identity`, `viking-annotation` and `viking-corrections`, a `STACK_PROFILES` line is part of the
   service's environment.** Adding, changing or removing it makes the next `up` recreate the main service container
   too: a short break for Viking users of that service.

(profile-on)=

## Turn a profile on

1. Read what the profile starts: the services with `profiles: ["<profile>"]` in the stack's compose file, and their
   ports and memory. For `local-sql`: port 1433 on the host,
   up to 5 GB of memory
   ([Check or change the test SQL Server's memory cap](https://github.com/jamesra/Viking/blob/dev/guides/how-to/check-or-change-the-test-sql-servers-memory-cap.md)), and
   `MSSQL_SA_PASSWORD` set ([Accounts and tokens](accounts-and-tokens.md), "Less common").
2. Add one line to the run env. This keeps the profile on for every later `up`, `restart`, `logs` and `down`:

   ```text
   STACK_PROFILES=<profile>
   ```

   For several profiles: `STACK_PROFILES=<a>,<b>`. The line replaces the registry's default profiles; the stacks
   today have none.
3. Check the merged settings. The grey command line `stack.ps1` prints ends in `--profile <profile> config --quiet`:

   ```bash
   stack.ps1 <stack> config
   ```

   To try it before the live file changes, see
   [Rehearse a stack change on a scratch layout](rehearse-a-stack-change-on-a-scratch-layout.md).
4. Start it:

   ```powershell
   stack.ps1 <stack> up -Target <target>
   ```

   On `env_file:` stacks the main container is recreated too (rule 2).
5. Check: `stack.ps1 <stack> ps -Target <target>` lists the profile's containers as `Up`; run `up` again and every
   line says `Running`.

A one-off start, `stack.ps1 <stack> up -Profile <profile>`, works too, but the next `restart` or `rebuild` leaves
that container on its old settings and image, and `down` leaves it running. Use it only for a test you stop the same
day with `down -Profile <profile>`.

For `local-sql` the profile only adds a SQL Server. The annotation service still uses
`ConnectionStrings__AnnotationConnection`; point it at the test server only on a test copy
([Add a volume to the services](https://connectomes.pitt.edu/how-to/add-a-volume-to-the-services.html)).

(profile-off)=

## Turn a profile off

`down -Profile` stops the whole stack, not only the profile's containers. Pick a time when nobody uses the service.

1. See which containers run, profile ones included:

   ```powershell
   stack.ps1 <stack> ps -Target <target>
   ```

2. In the run env, comment out the `STACK_PROFILES` line, or set `STACK_PROFILES=none`. Both turn the profiles off
   for later actions; neither stops anything yet.
3. Stop the stack with the profile named, so compose also removes its containers:

   ```powershell
   stack.ps1 <stack> down -Profile <profile> -Target <target>
   ```

   The printed command ends in `--profile <profile> down`.
4. Start the rest again:

   ```powershell
   stack.ps1 <stack> up -Target <target>
   ```

5. Check: `stack.ps1 <stack> ps -Target <target>` no longer lists the profile's containers.

`down` keeps named volumes. For `local-sql` the test database stays in the compose volume `annotation-sql-data` (Docker name `viking-annotation_annotation-sql-data`) and comes
back the next time the profile is turned on.

(profile-troubleshooting)=

## Troubleshooting

| Message or symptom | Cause | Fix |
|---|---|---|
| A profile's container still runs after you turned the profile off | `up`, `restart` and `down` act only on services whose profile is on. | [Turn a profile off](#profile-off), step 3. |
| `up` recreated the main service container when you only changed `STACK_PROFILES` | The run env is that container's environment on `env_file:` stacks (rule 2). | Expected. Turn profiles on and off in a quiet time. |
| A profile container stays on the old image after `pull` and `restart` | The profile was turned on once with `-Profile` and is off in the files, so `restart` skips it. | Put the profile in `STACK_PROFILES`, then `restart`; or remove it with `down -Profile <profile>`. |
| `Bind for 0.0.0.0:1433 failed: port is already allocated` on `up` with `local-sql` | Another SQL Server, or another stack's `annotation-sql`, holds port 1433 on the host. | Set `ANNOTATION_SQL_HOST_PORT` in the run env to a free port. |
| `The "<name>" variable is not set. Defaulting to a blank string.`, or `stack.ps1` warns `<file> line <n>: <KEY> contains $; compose interpolates it unless the value is in single quotes.` | A value with `$` in the run env, often a password inside `ConnectionStrings__AnnotationConnection`. On `env_file:` stacks compose reads `$name` as a variable: `ab$cd` arrives as `ab`. | Put the value in single quotes: `KEY='ab$cd'`. |

More on `stack.ps1` actions and options: [stack.ps1 commands](https://connectomes.pitt.edu/reference/stack-commands.html).
