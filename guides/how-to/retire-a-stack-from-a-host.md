# Retire a stack from a host

Take one `stack.ps1` stack off a host for good: stop it, take it out of the host's lists, decide what happens to its
public name, and remove its images and files after a keep period, with a backup of what can't be rebuilt.

Use this after moving a stack to another host, or when a service is
no longer offered at all. Containers someone started outside the stacks are on
[Find containers a host runs outside its stacks](find-containers-a-host-runs-outside-its-stacks.md); a segmentation
model row is on [Retire or rename a segmentation model row safely](https://github.com/jamesra/Sam2SegmentationTrainer/blob/master/guides/how-to/retire-or-rename-a-segmentation-model-row-safely.md).

Commands run on the dev box in PowerShell 7 unless a step says otherwise. `<host>` is the target name in
`Run/_host/targets.psd1`, `<host-ssh>` its `Ssh` value, `<stack>` the stack key. Paths assume an Ubuntu host
(`/srv/docker`); on Windows the root is `D:\Docker`.

## Keep, back up or delete

| What | Rebuildable? | Do |
|---|---|---|
| Containers | Yes, from the image and `Run/` | Removed by `down` in step 1. |
| `Run/<stack>/` (settings, SQL logins, secrets) | Only with work | Archive to encrypted storage (step 5), then delete. |
| Image | Yes (build or pull) | Keep through the keep period: it is the quick way back. |
| `Data/<stack>/` | Depends on the stack (table below) | Back up what isn't rebuildable, then delete. |
| `Logs/<stack>/` | No, but rarely needed | Keep until any incident that involves the stack is closed. |

**Keep period: 14 days** after the stack stopped, or until its replacement has run that long without a roll-back.
Until then, delete nothing in steps 5 to 7.

| Stack | `Data/<stack>/` holds | Before deleting |
|---|---|---|
| `viking-annotation` | Nothing. With the `local-sql` profile, a named Docker volume holds a throwaway test database. | Nothing to keep. |
| `viking-corrections` | `corrections/` (published maps; `VIKING_CORRECTIONS_DIR` moves it) and `cache/` | Nothing: the service rebuilds both from the annotations. |
| `viking-docs` | The synced copy of the documentation site | Nothing: it syncs again from git. |
| `viking-proxy` | `models.d/` route files | Keep any `*.map` you wrote by hand with the `Run/` archive. |
| `viking-certs` | `names.d/`, the ACME webroot; certbot's account and lineage sit in named Docker volumes | Don't retire it on a host other stacks get their certificate from. |

## 1. Stop it (users of this host's copy notice)

Check first that nothing still sends traffic here: after a move, the proxy points elsewhere.

```powershell
stack.ps1 <stack> down -Target <host>
```

The console logs are saved to `Logs/<stack>/<stack>-before-down-<time>.log` first. `down` removes the containers
and the stack's network; the image, `Run/`, `Data/`, `Certs/` and named volumes stay, so `up` brings it back
unchanged.

## 2. Take it out of the host's lists

1. On the host, remove `<stack>` from `NORNIR_DOCKER_HOST_STACKS` in `/srv/docker/Run/_host/host.env` in an editor,
   so `all`, `status` and `doctor` stop expecting it. `Initialize-DockerHost.ps1` only adds stacks to this list,
   never removes them.
2. On the dev box, remove `<stack>` from that target's `Stacks` in `Run/_host/targets.psd1`.
3. Check:

   ```powershell
   stack.ps1 list -Target <host>
   ```

   `ThisHost` no longer says `yes` for the stack.

## 3. Decide what happens to its public name

Skip this step after a move: the name now routes to the new host.

If the service is gone everywhere, do these in order, after step 1 stopped it:

1. **Certificate names**, before the DNS record goes. The certificate keeps covering the name: `viking-certs` lists every
   `VIKING_HOSTNAME_*`, with defaults for the standard ones, plus every name in `Data/viking-certs/names.d/*.names`.
   - A `.names` file you added for this stack: delete it. Never edit `segmentation.names`; the segmentation model
     script writes it.
   - A standard name (annotation, corrections, ...) leaves the certificate only when `TLS_HOSTNAMES` in the web
     host's `host.env` lists the names to keep without it. The next renewal check then issues a new certificate,
     which signs everyone out, so tell users first.
     See also [TLS](https://connectomes.pitt.edu/reference/viking/server/deployment/tls.html), "Names on the certificate".
2. **DNS.** In `letsencrypt` mode, every name on the certificate must still point at the proxy at each renewal, or
   the renewal fails for all names. Ask IT to delete the record only after step 1 took the name off and a renewal
   succeeded ([Read viking-certs' renew log](https://github.com/jamesra/Viking/blob/dev/guides/how-to/read-viking-certs-renew-log.md)).
3. **Identity.** Remove the stack's shared client secret (`VIKING_<CLIENT>_CLIENT_SECRET`) from this host's
   `Run/_host/secrets/secrets.env` in an editor. The client or API resource in Identity stays until whoever runs
   Identity removes it there.

> [!NOTE]
> `viking-proxy` needs no change: it has no admin page, and its names come from `host.env` and the stack's run env, so
> a stopped service's name gets refused connections. If you run a different reverse proxy (for example Nginx Proxy
> Manager, which has an admin page), also remove the name's entry there.

## 4. Wait the keep period

Nothing to do. If the stack is needed back: on the host,
`pwsh /srv/connectomes-deploy/Initialize-DockerHost.ps1 -Stacks <stack> -SkipDoctor` puts it back in
`NORNIR_DOCKER_HOST_STACKS`; add it to the target's `Stacks` in `targets.psd1`; push the current certificate to the
host if it isn't the web host (`stack.ps1 certs push -From web -Target <host>`), then
`stack.ps1 <stack> up -Target <host>`.

## 5. Archive and delete its settings

On the host:

```bash
sudo tar -czf ~/retired-<stack>-$(date +%F).tgz -C /srv/docker Run/<stack>
```

Move the archive off the host to encrypted storage, where the other host backups are kept;
it holds SQL logins and secrets. Then delete the folder by
its exact path:

```bash
rm -r /srv/docker/Run/<stack>
```

## 6. Delete its data

Back up first what the table above says to keep. Then, on the host:

```bash
sudo rm -r /srv/docker/Data/<stack>
```

`sudo` because the containers wrote some files as root. For `viking-annotation` with the `local-sql` profile, list
and remove its named volume (the test database):

```bash
docker volume ls --filter name=viking-annotation
docker volume rm viking-annotation_annotation-sql-data
```

## 7. Remove its images

1. List the stack's images and check no container still uses one (another project can share the tag; on the dev
   box, `Deploy-AnnotationGrpc.ps1` projects run `viking-annotation:latest` too):

   ```bash
   docker image ls --filter 'reference=*<stack>*'
   docker image ls --filter 'reference=ghcr.io/jamesra/<stack>*'
   docker ps -a --filter ancestor=<image> --format '{{.Names}}'
   ```

2. Remove each image no container uses, by name:

   ```bash
   docker image rm <image>
   ```

Never `docker image prune -a`: it also removes the images of other stopped stacks
([Free disk space on a host](free-disk-space-on-a-host.md)).

## Troubleshooting

| What you see | Cause | Fix |
|---|---|---|
| `down` fails with `required variable VIKING_ANNOTATION_CLIENT_SECRET is missing a value: ...` (or another `required variable`) | The settings or secrets were removed before the containers. Compose still fills in the compose file on `down`. | Remove by project name, which needs no compose file: `docker compose -p <stack> down` on the host. |
| `Stack '<stack>' runs from the VIKING_REPO_ROOT_HOST checkout; set VIKING_REPO_ROOT_HOST in host.env.` | The host's Viking checkout is gone or unset. | As the row above. |
| `stack.ps1 doctor` on the web host: `[viking-proxy] upstream <host>:<port> did not answer ...` (within 3 s, or with the reason in parentheses) | The proxy still has an upstream for the retired stack's old host. | Step 3.1, or after a move check the proxy points at the new host. |
| `Error response from daemon: conflict: unable to remove repository reference "<image>" (must force) - container <id> is using its referenced image <id>` | A container, perhaps a stopped one, still uses the image. | `docker ps -a --filter ancestor=<image>` names it; find its owner before removing anything. |
| A renewal fails after the DNS record was deleted | The name is still on the certificate. | Ask IT to restore the record, or take the name off (step 3.1) first. The published certificate stays until it expires. |
