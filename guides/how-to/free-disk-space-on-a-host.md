# Free disk space on a host

Find what fills a server host's disk and remove what can be made again, without losing annotations, accounts or a
way back from the last update.

Act when a disk is about 85 % full. A full disk stops
a build mid-section and can stop Identity and the annotation services writing their logs. Commands run on the host
(Ubuntu, layout root `/srv/docker`) unless they start with `stack.ps1`.

> [!WARNING]
> Never delete these to make room: `Run/` (settings and secrets), `Data/viking-identity/DataProtectionKeys` (without
> them everyone is signed out), `Projects/`, the segmentation `models` folder, or anything on the NAS. They are the
> data a backup must keep.

## 1. Measure

```bash
df -h /srv/docker /var/lib/docker
docker system df
sudo du -xh --max-depth=2 /srv/docker | sort -h | tail -n 20
```

`docker system df` splits Docker's own use into images, containers, volumes and build cache, with a `RECLAIMABLE`
column. Work through the steps below for the largest item first, and run the three commands again after each one.

## 2. Old build workspaces (compute host)

Each `nornir-build` container gets a new `Work/nornir-build-<version>-<stamp>/` folder. From the dev box:

```powershell
stack.ps1 prune -Target compute
```

It lists folders older than 14 days (`-Days` changes that), skipping any a running container mounts. Builds write
to the NAS, so these folders are scratch ([Run the build appliance](https://connectomes.pitt.edu/how-to/run-the-build-appliance.html)). The age is the
folder's own date, not its newest file: read the list, and move anything still needed into the current workspace
first. The files are root-owned, so move them with a container:

```bash
docker run --rm --entrypoint mv -v /srv/docker/Work:/w nornir:cupy /w/<old folder>/<item> /w/<current folder>/
```

Then delete:

```powershell
stack.ps1 prune -Target compute -Force
```

## 3. Segmentation caches (compute host)

Tile and compiled-model caches under `Data/viking-segmentation/cache/`. Which can go, and how:
[Operate the segmentation server, caches](https://github.com/jamesra/Sam2SegmentationTrainer/blob/master/guides/how-to/operate-the-segmentation-server.md).

## 4. Old images

Each `rebuild` leaves the previous image on the host, untagged, and each Nornir version adds tags such as
`nornir:cupy-<VERSION>`.

> [!IMPORTANT]
> The untagged previous image is the quick way back from a bad update
> ([Roll back an image](roll-back-an-image.md)). Remove it only after the new image has run well for a day or two.

1. List untagged images, then remove them:

   ```bash
   docker image ls --filter dangling=true
   docker image prune
   ```

2. List old versioned tags and remove the ones no stack runs, by name:

   ```bash
   docker image ls nornir
   docker image ls --filter 'reference=ghcr.io/jamesra/*'
   docker image rm nornir:cupy-<old VERSION>
   ```

Don't use `docker image prune -a`: it also removes the images of stopped stacks, which then must be pulled or built
again before they start.

## 5. Build cache (hosts that build their images)

Every Viking stack is built on its host by default, and the build cache keeps old layers:

```bash
docker builder prune --filter until=168h
```

This removes cache older than a week. The next build of a changed image takes longer; nothing running is affected.

## 6. Container logs

Docker keeps everything a container prints in `/var/lib/docker/containers/<id>/<id>-json.log`. On a host set up
with `bootstrap-ubuntu.sh`, `daemon.json` caps each container at five 50 MB files, but only for containers created
after that setting; an older container, or a host set up another way, can still fill the disk.

1. Find the large ones:

   ```bash
   sudo sh -c 'du -h /var/lib/docker/containers/*/*-json.log' | sort -h | tail -n 5
   ```

2. Empty one in place (the container keeps running; its earlier output is gone):

   ```bash
   sudo truncate -s 0 /var/lib/docker/containers/<id>/<id>-json.log
   ```

3. To cap them for good, add log limits to `/etc/docker/daemon.json`. Merge them into the file; on a GPU host it
   already holds the NVIDIA runtime:

   ```json
   {
     "log-driver": "json-file",
     "log-opts": { "max-size": "50m", "max-file": "5" }
   }
   ```

   Then `sudo systemctl restart docker`. This pauses every container on the host: do it in a quiet hour. The limits
   apply to containers created afterwards, so recreate each stack (`stack.ps1 all restart -Target <host>`).

## 7. Host log folders

`Logs/<stack>/` holds the logs stacks write to files (Identity's three apps, the certificate renewer, Nornir builds).

```bash
sudo du -sh /srv/docker/Logs/*
```

Delete old files by exact name, never a whole folder: the certificate renewer rotates its own numbered files. The
files are root-owned; remove them with a throwaway container:

```bash
docker run --rm -v /srv/docker/Logs/<stack>:/d alpine rm /d/<file>
```

## Troubleshooting

| What you see | Cause | Fix |
|---|---|---|
| `Nothing older than 14 days.` from `prune`, but `Work/` is large | The current workspace holds the bulk. | Look inside it (`sudo du -h --max-depth=1 /srv/docker/Work/<folder>`); finished scratch output can go by name. |
| `keep (mounted): <folder>` | A running container uses that workspace. | Leave it. |
| `Error response from daemon: No such image: <id>` during a rollback | The old image was pruned. | [Roll back an image](roll-back-an-image.md), durable path. |
| `df` shows little free but `docker system df` and `du` add up to much less | A deleted file is still held open, often a log. | Restart the container that wrote it (`stack.ps1 <stack> restart -Target <host>`). |
| Docker does not start after editing `daemon.json` | A JSON error, or the NVIDIA `runtimes` entry was overwritten. | `sudo journalctl -u docker -n 50`; fix the file; on a GPU host run `sudo nvidia-ctk runtime configure --runtime=docker` again. |
