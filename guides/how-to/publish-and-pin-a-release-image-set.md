# Publish and pin a release image set

Push the published server images to GitHub's container registry (GHCR), record the exact image of each one in
`images.psd1`, and check later that the record still matches the registry.

A tag such as `:latest` or `:cupy` moves each time someone pushes. A digest (`sha256:...`) names one image and never
changes. Pinning the digests of a release means you can say which code registered a volume's sections or served its
annotations, and run that same code again. For maintainers, on the dev box, in PowerShell 7.

> [!NOTE]
> `images.psd1` is a file on the operator machine, not in the repository: `release\images.psd1` in your
> connectomes-deploy checkout, next to `Update-ImageLock.ps1`, which reads and rewrites it. For each image it records
> `Repository`, `Tag`, `Digest`, `Source`, `Revision`, `Created` and the `Stacks` that run it. It is a record and a
> check; no stack reads it. A host runs the image its run env names, or the one `docker-pull.ps1` fetched. Step 6
> shows how to make a host run the pinned images.

You need `docker login ghcr.io` on the dev box with a token that can read and write packages
([Accounts and tokens, step 2](accounts-and-tokens.md)).

## 1. Build each image from a clean, pushed checkout

Commit and push first. Publishing refuses an image whose `org.opencontainers.image.revision` label is missing or
ends in `-dirty` (tracked files were modified when it was built).

| Images | Build command |
|---|---|
| Nornir `prod`, `cupy` | `.\nornir-docker\docker-build.ps1 -Images prod,cupy` (in the Nornir checkout) |
| Segmentation server | `stack.ps1 viking-segmentation build` (built from the Sam2Trainer checkout) |

The Identity, annotation, corrections and certificate images are built on each host by their stacks, not taken from
GHCR. `stack.ps1 <stack> build` without `-Target` builds on the dev box and stamps the image with the checkout's commit.
How Nornir names and tags its images: [Nornir Docker images](https://nornir.github.io/docker/images.html).

## 2. See what would be pushed

```powershell
.\nornir-docker\docker-push.ps1 -Images prod,cupy,dashboard,gallery,segmentation -List
```

These are Nornir `prod` and `cupy`, the build dashboard, the annotation gallery and the segmentation server. Each
row shows the floating tag and the versioned tag:

| State | Meaning |
|---|---|
| `clean` | GHCR already has this exact image under that tag. |
| `dirty` | The tag is missing on GHCR or holds a different image. |
| `missing` | The image is not built on this machine. The push prints the command that builds it. |
| `unknown` | The registry check failed. A floating tag is pushed anyway; a versioned tag is refused. |

The versioned tag is `prod-<VERSION>` and `cupy-<VERSION>` for Nornir, `<VERSION>` for the dashboard and gallery
(`VERSION` is the file at the Nornir checkout's root), and the first 8 characters of the build commit for the
segmentation image.

## 3. Push

```powershell
.\nornir-docker\docker-push.ps1 -Images prod,cupy,dashboard,gallery,segmentation
```

Unchanged tags are skipped. Versioned tags never move: a versioned tag is pushed
only when GHCR does not have it yet. If GHCR already holds it with another image, or cannot be checked, the script
pushes nothing at all, and `-Force` does not override this; do what the message says (for Nornir, bump `VERSION`)
and build again. Floating tags still move. After each push the script reads the tag back from GHCR and stops if the digest is not
the local image's. It ends with `Done. Pushed and verified <n> tag(s), skipped <m> image(s).`

Name a smaller set when only some images changed, for example `-Images cupy,prod` or `-Images segmentation`.

## 4. Pin the versioned tags

In the connectomes-deploy checkout on the operator machine:

1. In `release\images.psd1`, set `Tag` of each image you pushed to its versioned tag from step 2 (never a floating
   tag such as `latest`). A new image gets a new entry with `Repository`, `Tag` and `Stacks`; leave the other
   fields empty.
2. Fill in the digests:

   ```powershell
   pwsh release/Update-ImageLock.ps1
   ```

   It looks up each tag on its registry and writes `Digest`, `Created`, and `Revision` and `Source` from the image's
   labels. `-Name nornir-prod,nornir-cupy` refreshes only those entries. It prints `[<entry>] <image> -> <digest>`
   for each entry whose digest changed.
3. In `release\images.psd1`, check that each changed entry's `Revision` is the commit you built in step 1.

## 5. Check the pins

```powershell
pwsh release/Update-ImageLock.ps1 -Check
```

It changes nothing. It prints `[<entry>] <image> ok` for each pin and ends with `All pins match the registry.`, or
warns about each mismatch and exits 1. Run it before you deploy a release, and after any push to GHCR.

## 6. Run the pinned images on a host

- **Segmentation stack:** set `VIKING_SEGMENTATION_IMAGE` in its run env to the pinned tag, then pull and recreate:
  [Roll back an image, step 2](roll-back-an-image.md).
- **Nornir build appliance:** `-Sync` brings the host's Nornir checkout, and its `VERSION`, to what you pushed. Then,
  on the compute host:

  ```bash
  pwsh /srv/src/nornir/nornir-docker/docker-pull.ps1 -PreferVersioned
  ```

  It pulls `prod-<VERSION>` and `cupy-<VERSION>` and tags them `nornir:prod` and `nornir:cupy`. Then
  `stack.ps1 nornir-build rebuild -Target compute` from the dev box ([Run the build appliance](https://connectomes.pitt.edu/how-to/run-the-build-appliance.html)).
- **Upstream images** (nginx, Mosquitto, Alpine): the compose files name their tags; the pins record which image the
  tag meant at release time.

Check on the host that a container runs the pinned image: the pinned digest must be in

```bash
docker image inspect "$(docker inspect <c> --format '{{.Image}}')" --format '{{json .RepoDigests}}'
```

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| `imagetools inspect ghcr.io/jamesra/<image>:<tag> failed: ERROR: ghcr.io/jamesra/<image>:<tag>: not found` (`Update-ImageLock.ps1`) | That tag was never pushed. | Push it (steps 1 to 3), or pin a tag that exists. |
| `Not pushing anything: versioned tags are immutable`, then `<image>: <tag> already exists on GHCR with digest <d>; local <image> is <d2>. Versioned tags are immutable: <hint> and rebuild` | A versioned tag you selected is already on GHCR with another image. | Do what `<hint>` says (for Nornir, bump `VERSION`), build, and push again. |
| `... could not read <tag> from GHCR (...), so cannot confirm the versioned tag is new; fix the registry check and rerun` | The registry check failed for a versioned tag. | Check `docker login ghcr.io` and GHCR's status; push again. |
| `[<entry>] <image> is sha256:..., lock has sha256:...` | The tag was pushed again after it was pinned: the registry now holds a different image under the same tag. | If the new image is the one you want, `Update-ImageLock.ps1 -Name <entry>`. Otherwise the old image is lost from that tag; pin a newer version. |
| `Not pushing anything: these images were not built from this checkout (failed or partial build?)` | A Nornir `prod` or `cupy` image's version or revision label is not this checkout's `VERSION` and `HEAD`: a failed build left an older image. | Build again with the command the message names. |
| `Not pushing <image>: built from a dirty checkout (...)` or `no org.opencontainers.image.revision label` | Built from modified files, or not through `stack.ps1`. | Commit, push, and build again (step 1). |
| `Local image not found: <image> (build it first: <command>)` | You named an image that is not built here. | Run the command it names. |
| `Pushed <ref> but GHCR reports '<digest>' ...` | The registry did not end up with the local image. | Run the push again; if it repeats, check GHCR's status. |
| `denied` on push | The token can't write packages, or `docker login ghcr.io` is missing. | [Accounts and tokens](accounts-and-tokens.md). |
| `Unknown image '<name>'. Run .\nornir-docker\docker-push.ps1 -List` | Not a catalogue name, group or local tag. | Use a name from `-List`. |
