# Patch the OS, Docker or the NVIDIA driver on a host

Install Ubuntu, Docker or NVIDIA driver updates on a server host without killing a running build, then check that
the GPU works and every container runs the same image as before.

Commands run on the dev box in PowerShell 7 unless a step says "on the host". The host comes back as after any
reboot; this page adds what to do before and after.

What each update stops:

| Update | Stops |
|---|---|
| Ubuntu packages without a reboot | Usually nothing. |
| A new kernel, or anything that asks for a reboot | Every container on the host, for the reboot. |
| Docker (`docker-ce`, `containerd.io`) | Docker restarts during the upgrade, so every container on the host restarts. `nornir-build` stays stopped. |
| NVIDIA driver | GPU work fails from the upgrade until the reboot. |

## 1. Note the running images

On the host, save which image each container runs, to compare in step 6:

```bash
docker ps --format '{{.Names}}\t{{.Image}}\t{{.Status}}' | sort > ~/before-patch-containers.txt
docker ps -q | xargs docker inspect --format '{{.Name}} {{.Image}}' | sort > ~/before-patch-images.txt
```

The second file holds each container's image ID.

## 2. Drain the builds (compute host)

A reboot or a Docker restart kills every build in `nornir-build`; a half-finished stage must then run again.

1. See what runs in the container. Each build's run id names its volume and owner:

   ```bash
   docker exec nornir-build ps -eo pid,etime,args | grep -i python
   ```

   The [dashboard](https://connectomes.pitt.edu/how-to/watch-builds-on-the-dashboard.html) shows the same builds with their stage.
2. Ask each owner to stop at the end of a stage, or wait until the list is empty.
3. Stop the appliance:

   ```powershell
   stack.ps1 nornir-build down -Target compute
   ```

On the web host and for `viking-segmentation`, there is nothing to drain, but annotators lose sign-in, annotation
or segmentation for the minutes the host is down. Pick a quiet time and tell them.

## 3. Install the updates (on the host)

**Ubuntu packages** (this includes Docker and the NVIDIA container toolkit, which come from apt):

```bash
sudo apt-get update
sudo apt-get upgrade
```

**The NVIDIA driver** (compute host): install the recommended driver.

```bash
sudo ubuntu-drivers install
```

The segmentation image is built on CUDA 13.2 and needs host driver 595 or newer; on an older driver its container
does not start. Don't install a driver older than the one running.

Then check whether a reboot is needed:

```bash
cat /var/run/reboot-required
```

A new kernel or a new driver always needs one.

## 4. Reboot

```bash
sudo reboot
```

Then check that the host's services came back before you go on.

Without a reboot (a Docker-only upgrade), start the appliance again:
`stack.ps1 nornir-dashboard up -Target compute`, then `stack.ps1 nornir-build up -Target compute`.

## 5. Check the GPU (compute host)

1. On the host:

   ```bash
   nvidia-smi
   ```

   The table lists the GPU and the new driver version.
2. Docker can use it:

   ```powershell
   stack.ps1 doctor -Target compute
   ```

   Expect `[OK  ] GPU: <name>, <driver>` and `[OK  ] docker GPU runtime available`.
3. The build appliance found it: the output of `stack.ps1 nornir-build up` shows `Image: nornir:cupy (GPU=True)`.
   To test without starting the appliance, on the host:

   ```bash
   pwsh /srv/src/nornir/nornir-docker/Test-NornirGpu.ps1
   ```

   It prints `GPU detected: NORNIR_DOCKER_GPU=1 (--gpus all)`.
4. The segmentation servers see it:

   % check: skip runs inside the segmentation container on the GPU host
   ```powershell
   stack.ps1 viking-segmentation exec -Service segmentation-server -Target compute -- nvidia-smi
   ```

   Their log shows `Using device: cuda` ([Operate the segmentation server](https://github.com/jamesra/Sam2SegmentationTrainer/blob/master/guides/how-to/operate-the-segmentation-server.md)).

| What you see | Cause | Fix |
|---|---|---|
| `Failed to initialize NVML: Driver/library version mismatch` | The driver was upgraded and the old kernel module is still loaded. | Reboot. |
| `NVIDIA-SMI has failed because it couldn't communicate with the NVIDIA driver` | The driver was not built for the new kernel. | `sudo ubuntu-drivers install`, then reboot. |
| `[WARN] nvidia container runtime not registered with docker (...)` | The NVIDIA container toolkit is missing or not registered with Docker. | On the host, `sudo bash bootstrap-ubuntu.sh --gpu` again (safe to re-run); it registers the runtime and restarts Docker, so every container on the host restarts. |
| `Image: nornir:prod (GPU=False)` | The GPU probe failed. | Fix the lines above, then `stack.ps1 nornir-build rebuild -Target compute`. |
| `Using device: cpu`, or the segmentation container does not start | No GPU in the container, or a driver older than 595. | Fix the driver, then `stack.ps1 viking-segmentation restart -Target compute`. |

## 6. Confirm the images did not change

An OS, Docker or driver update must not change any container's image. On the host:

```bash
docker ps -q | xargs docker inspect --format '{{.Name}} {{.Image}}' | sort > ~/after-patch-images.txt
diff ~/before-patch-images.txt ~/after-patch-images.txt && echo same
```

`same` is normal. A missing line is a container that did not come back: start its stack
(`stack.ps1 <stack> up -Target <host>`). A changed image ID means a container was recreated from a newer image
(for example a floating tag pulled earlier): compare with [Roll back an image](roll-back-an-image.md), step 1, and
decide whether to keep it.

Then run `stack.ps1 all status -Target <host>` and delete the two `before-patch` files and the `after-patch` file.

## 7. Tell the build owners

Tell the owners from step 2 that the appliance is back. They start their builds again
([Run the TEM scripts](https://connectomes.pitt.edu/how-to/run-the-tem-scripts.html)).

Patching the images themselves (a security fix in nginx or a base image) is a different task: pull and recreate the
stack and check the version inside the container.
