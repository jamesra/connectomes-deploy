# Empty the section-correction service's transform cache and force a rebuild

Make the section-correction service read a volume's `.stos` files from the server again, and rebuild its correction
maps from them, when the server's files were replaced by older ones.

The service (`viking-corrections`) maps every annotation into volume space through the volume's
slice-to-volume transform to build its correction set, and maps structures the same way when Viking
asks it to straighten them. It keeps its own copy of each `.stos` file in a cache folder. If that copy is out of date,
the maps describe a registration the volume no longer has, and Viking straightens cells against the wrong frame.
The annotations themselves are never changed.

> [!WARNING]
> The steps below follow the code but were not run while this page was written. Step 3 deletes files inside the
> service's container.

## When the cache is stale

The service replaces a cached `.stos` file whenever the server's copy has different contents, and stamps it with the
time it was replaced, so its next check sees the section as changed and rebuilds it. You need this page only if the
server itself still serves the wrong files, or the service runs an out-of-date build.

An out-of-date build replaces a cached `.stos` file only when the server's copy is **newer** than it. A server
copy that is older or the same age is ignored. So its cache goes stale when:

- a registration was restored from a backup with its original file times
  ([Roll back a SliceToVolume1 rebuild after positions were refreshed](https://connectomes.pitt.edu/how-to/roll-back-a-slicetovolume1-rebuild-after-positions-were-refreshed.html));
- a `.stos` file or a group zip was replaced by a copy that kept an older modification time.

Signs of it: after such a change, a rebuild answered with `N` logs `<StosGroup>: unchanged since the last publish`,
or the status shows a fresh build but cells still jog where the old registration was off.

A newer registration (a normal TEMAlign run, a Pyre fix) needs none of this: the service sees the newer files
and rebuilds the changed sections at its next check
([Operate the section-correction service](https://github.com/jamesra/Viking/blob/dev/guides/how-to/operate-the-section-correction-service.md), "When maps are rebuilt").

## Where the cache is

| Where | Path |
|---|---|
| Inside the container | `/cache/<volume>/`, one folder per volume, named as in the VikingXML's `Volume` element (for example `RC1`) |
| On the web host | `VIKING_CORRECTIONS_CACHE_DIR` in the host's `host.env`; by default `<STACK_DATA_DIR>/cache` |

Each volume folder holds `StosZip/<StosGroup>/` (the files unpacked from each group's zip) and may hold other cached
transforms, each kept while it is not older than the `.stos` it came from. The published maps are elsewhere
(`/corrections`); this page does not touch them.

The service runs as root in its container, so the files on the host belong to root. Delete them from inside the
container, as below.

## 1. Check that no rebuild is running

```powershell
stack.ps1 viking-corrections exec -Service section-correction-service -Target web -- correction-menu
```

Choose `1`. Go on only when it shows `Rebuild: idle`. Choose `3` to leave.

## 2. Look at the cache

```powershell
stack.ps1 viking-corrections exec -Service section-correction-service -Target web -- ls /cache
```

Find the volume's folder. On the web host itself, drop `-Target web` in this and the next steps.

## 3. Delete the volume's folder

Replace `RC1` with the folder name from step 2:

```powershell
stack.ps1 viking-corrections exec -Service section-correction-service -Target web -- rm -rf /cache/RC1
```

The next request or rebuild for the volume downloads its `.stos` files from the server again. The service keeps
serving the maps it has until the rebuild replaces them. No restart is needed: every rebuild and every structure
request loads the volume afresh.

## 4. Force a rebuild

1. Open the menu as in step 1 and choose `2`.
2. Enter the volume's number.
3. Answer `y` to `Rebuild <volume> even if its corrections are current?`.
4. Wait for `Rebuild finished.`

Force it. Without `y` the service also notices the changed files, but it waits until the volume's newest
annotation edit is `Rebuild__QuietMinutes` old (default 60) before it rebuilds.

## 5. Check the rebuild

```powershell
stack.ps1 viking-corrections logs -Target web -Tail 500
```

For each of the volume's groups the log should show, in this order:

```text
Loading volume <VikingXML address>
<StosGroup>: rebuilding (forced)
<StosGroup>: published <n> sections to <folder>
```

The menu's status (`1`) then shows the new Built time. Failures: [Operate the section-correction service](https://github.com/jamesra/Viking/blob/dev/guides/how-to/operate-the-section-correction-service.md), step 4.

## The builder run by hand

`SectionCorrectionBuilder` run outside the service keeps the same cache in the folder its `--cache` option names,
by default `SectionCorrectionBuilder` in the system temporary folder. Delete that volume's folder there, then run it
with `--force`.

## Troubleshooting

| What you see | Cause | Fix |
|---|---|---|
| `A rebuild is already running.` | A scheduled or earlier rebuild is running. | Wait for `Rebuild: idle`, then step 4. If it began before step 3, it may have re-cached the old files: repeat step 3. |
| `<StosGroup>: unchanged since the last publish (...); skipping. Use --force to rebuild.` | The rebuild was not forced and nothing looked changed. | Step 4 with `y`. |
| `<StosGroup>: <n> sections changed but the newest edit (...) is within the 60 minute quiet period; waiting.` | Not forced, and annotators are working. | Step 4 with `y`. |
| The rebuilt maps still show the old frame | The server still serves the newer files (the restore did not reach the VikingXML's folder), or the cache was refilled before the restore. | Check the restored files' times on the volume server, then repeat steps 3 and 4. |
