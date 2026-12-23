# Find containers a host runs outside its stacks

List every container on a host, find the ones no `stack.ps1` stack of that host owns, and decide what to do with each.

`stack.ps1 all` and `stack.ps1 all status` only see the stacks named in `NORNIR_DOCKER_HOST_STACKS` in
`Run/_host/host.env`. A container started by hand, a legacy deploy, a test stack, or a stack someone removed from the
list keeps running without showing up there. It can hold a port a stack needs, use GPU memory, or serve an old
build under a public name, and Docker starts it again after every reboot. Run this check after a reboot, an
incident, or a handover, and before `up` on a host that someone else ran.

Everything up to step 4 is read-only. Commands run on the host in PowerShell 7 (`pwsh`, which `stack.ps1` needs
anyway).

## 1. See which stacks the host should run

```powershell
stack.ps1 list
```

`ThisHost` is `yes` for every stack in `NORNIR_DOCKER_HOST_STACKS`. The compose project of a compose stack has the
stack's name (`viking-annotation`, `viking-segmentation`, ...).

## 2. Compare what runs with that list

% check: skip-inline the script below is saved by the reader, not a repository file
Save this as `stack-drift.ps1` in your home folder and run it with `pwsh ~/stack-drift.ps1`. Set `$root` to the
layout root first: `/srv/docker` on Ubuntu, `D:\Docker` on Windows.

```powershell
$root = '/srv/docker'
$line = Get-Content (Join-Path $root 'Run/_host/host.env') | Where-Object { $_ -match '^\s*NORNIR_DOCKER_HOST_STACKS\s*=' } | Select-Object -Last 1
$listed = @((($line -replace '^[^=]*=', '') -replace "[`"']", '') -split '[,\s]+' | Where-Object { $_ })
$projects = @(docker compose ls -a --format json | ConvertFrom-Json)
foreach ($p in $projects) {
    [pscustomobject]@{
        Project = $p.Name
        Status  = $p.Status
        Listed  = if ($listed -contains $p.Name) { 'yes' } else { 'NO' }
        From    = ($p.ConfigFiles -split ',')[0]
    }
}
foreach ($s in $listed) {
    if ($s -ne 'nornir-build' -and $projects.Name -notcontains $s) { "listed but no containers: $s" }
}
docker ps -a --format '{{.Label "com.docker.compose.project"}}|{{.Names}}  {{.Status}}  {{.Image}}' |
    Where-Object { $_.StartsWith('|') } | ForEach-Object { "no compose project: $($_.Substring(1))" }
```

It prints one row per compose project, then two kinds of extra lines:

```text
Project            Status       Listed From
-------            ------       ------ ----
viking-annotation  running(1)   yes    /srv/src/Viking/Servers/GrpcAnnotationService/docker-compose.yml
segmentation-test  exited(1)    NO     /home/<user>/segmentation-test/docker-compose.yml
listed but no containers: viking-corrections
no compose project: nornir-build  Up 3 hours  nornir:cupy
```

`From` is the first compose file the project was started with: it tells a stack (a file in a checkout that
`host.env` names) from a legacy deploy or a copy in someone's home folder.

## 3. Read each line

| Line | Meaning | Do |
|---|---|---|
| `Listed yes`, `running(...)` | A stack of this host. | Nothing here; `stack.ps1 all status` checks it. |
| `Listed yes`, `exited(...)` | A stack whose containers stopped. | `stack.ps1 <stack> logs`, then [Read a container's logs and find why it restarted](read-a-containers-logs-and-find-why-it-restarted.md). |
| `listed but no containers: <stack>` | Listed, but never started or taken `down`. | `stack.ps1 <stack> up`, unless it was taken down on purpose (ask in the operators' channel). |
| `Listed NO`, project named like a stack (`viking-*`, `nornir-dashboard`) | The stack runs here, but `host.env` doesn't list it, so `all`, `status` and the daily check skip it. | If the host should run it: add it to `NORNIR_DOCKER_HOST_STACKS`. If it moved to another host: step 4. |
| `Listed NO`, anything else | A test, a developer's copy, or another tool's project. | Find its owner (below the table). |
| `no compose project: nornir-build` | The build appliance: a plain container by design. | Nothing. |
| `no compose project: <other>` | Started with `docker run`. | Find its owner. |

To find an owner, read when and from what the container was made:

```powershell
docker inspect -f '{{.Config.Image}} {{.HostConfig.RestartPolicy.Name}} {{.Created}}' <container>
docker compose -p <project> ps -a
```

A restart policy of `unless-stopped` or `always` means it comes back after every reboot. `docker compose -p` works
from any folder, without the project's compose file.

## 4. Stop what nobody needs

Only after its owner agrees, or after asking in the operators' channel and waiting a day.

1. Stop it, but keep the containers, so it can be started again:

   ```powershell
   docker compose -p <project> stop
   ```

   For a container with no project: `docker stop <container>`. A stopped container stays stopped after a reboot.

2. 14 days later (the `prune -Days` default), if nobody missed it, remove the containers: `docker compose -p <project> down` (or
   `docker container rm <container>`). For a project that is a `stack.ps1` stack, use `stack.ps1 <stack> down`.
   Images and `Data/` folders stay; [Free disk space on a host](free-disk-space-on-a-host.md) covers those.

Segmentation model rows have their own clean-up:
[Retire or rename a segmentation model row safely](https://github.com/jamesra/Sam2SegmentationTrainer/blob/master/guides/how-to/retire-or-rename-a-segmentation-model-row-safely.md).

## Troubleshooting

| What you see | Cause | Fix |
|---|---|---|
| `stack.ps1 <stack> up` fails with `Bind for 0.0.0.0:<port> failed: port is already allocated` | Another container publishes that port. | `docker ps --filter publish=<port> --format '{{.Names}} {{.Ports}}'` names it; then step 3. |
| `NORNIR_DOCKER_HOST_STACKS is empty in <file>; list the stacks this host runs (comma separated).` | `host.env` lists no stacks. | Add the stacks this host runs ([Host layout](https://connectomes.pitt.edu/reference/host-layout.html)). |
| `docker compose ls` shows nothing, `docker ps` shows containers | Every container was started with `docker run`. | Read the `no compose project:` lines. |
