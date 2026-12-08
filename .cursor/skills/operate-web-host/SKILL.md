---
name: operate-web-host
description: Operate the running web host HypV1 (viking-proxy, viking-certs behind the Pitt load balancer) - check TLS passthrough and the balancer's health monitors, test proxied names from the host, keep key permissions, renew CertiNext certificates, clean root-owned files, and apply image updates. Use for any change, check or cleanup on HypV1 or the public proxy for connectomes.pitt.edu.
---

# Operate the web host (HypV1)

Written by the HypV1 host session from its own history (2026-11-21). HypV1 cannot push: repo changes go to the
dispatcher or the dev box for commit. On the host, only fast-forward pulls and edits to `host.env` and `Run/` files.

## What runs on HypV1

- viking-proxy on <internal-ip>; viking-identity on <internal-ip> (a placeholder on an empty throwaway SQL, `Run/`
  overlay); a <last-octet> nginx stand-in for the balancer monitors (keep until 2026-12-12, #116); viking-docs served through
  `VIKING_UPSTREAM_DEFAULT`/landing.
- Balancer SNAT sources: <internal-ip>-.138. `stack doctor` baseline: "All checks passed".

## Pitt load balancer (TLS passthrough since 2026-12-04)

- The balancer (<internal-ip>/.8) now passes TLS straight through; it no longer terminates it. Each public IP goes to
  its own backend: connectomes.pitt.edu 136.142.34.91 → viking-proxy <internal-ip>:443; identity 136.142.34.98 →
  viking-identity <internal-ip>:443 (not via the proxy); segmentation 136.142.157.26 → Build2 <internal-ip>.
- Clients see our CertiNext wildcard (SAN `connectomes.pitt.edu`, `*.connectomes.pitt.edu`; SHA-256 `95:CE:BA:22…72:8B`
  until 2027-06-18) with ALPN h2. The old balancer certificate `BD:B0:45…F2:5C` is gone.
- The balancer's health monitors still connect without SNI over TLS 1.2. Keep `VIKING_UPSTREAM_DEFAULT` pointed at a
  live listener (today `viking-docs:8450`, the docs site; the fallback is `127.0.0.1:8444`, the built-in landing
  page). Never use a closed port, or the balancer marks .91 down.
- Return traffic must leave on the VLAN: a container on both a bridge and the macvlan needs `gw_priority` 100 on the
  macvlan network. Otherwise the SYN-ACK leaves through the bridge and the balancer drops the connection.
- Check passthrough: compare
  `openssl s_client -connect connectomes.pitt.edu:443 -servername connectomes.pitt.edu -alpn h2 | openssl x509 -noout -fingerprint -sha256`
  with `openssl x509 -in Certs/<name>/fullchain.pem -noout -fingerprint -sha256`. They match, with ALPN h2.
- Every new public name needs a DNS record from Pitt IT; there is no wildcard DNS. Today only the apex, identity and
  segmentation resolve publicly.

## Testing proxied names from the host

- The host cannot reach its own macvlan IPs. Test from inside the proxy (its image has curl):
  `docker exec viking-proxy-viking-proxy-1 curl -s -o /dev/null -w '%{http_code}' --resolve <name>:443:<internal-ip> https://<name>/`
- Upstream directly: `curl -k https://<internal-ip>/`.
- With a macvlan as a container's gateway endpoint, Docker publishes no host ports: test it on its LAN IP (identity:
  <internal-ip>:443/5001/6001), never the host IP.
- A check from inside campus does not prove off-campus access. Check public DNS first with `dig @8.8.8.8 <name>`: a
  name with no record (annotation, corrections) is unreachable, whatever `--resolve` to .91 shows, and a record
  pointing at a private address (10.x, 172.16-31.x, 192.168.x) is unreachable off campus. Say which vantage point
  each check ran from.

## Certificates and keys

- viking-proxy's nginx workers (uid/gid 101) read `privkey.pem` on every handshake (the cert paths are variables).
  Keep `TLS_KEY_GID=101` in `host.env` so the renewer publishes `root:101 0640`. Never set `root:root 0600` on
  `privkey.pem` (that broke HTTPS on 2026-11-20).
- CertiNext `acme-eab` issues without an HTTP-01 challenge (the domain is pre-validated), so port 80 is not needed.
- Only James enters EAB secrets, into `Run/viking-certs/secrets/`; never in chat or git.
- `renew-loop.sh` is baked into the image: after changing it, `stack viking-certs rebuild`.

## Image updates and security patches

- After pulling a floating tag, `stack <s> up` recreates the containers whose image changed (Compose 5.8.1, tested
  2026-12-08); `restart [-Service <svc>]` forces a recreate even when nothing changed.
  `stack <s> model` warns about services still on an old image.
- Single-file bind mounts keep the old inode after a git pull, so a restart doesn't load the new file: mount folders.
- Don't run raw `docker compose` for stack-managed services: `stack.ps1` exports `STACK_DATA_DIR`,
  `DOCKER_CERTS_DIR` and other required variables.
- Before restarting for a security patch, read the vendor advisory ("Not vulnerable" column; nginx:
  https://nginx.org/en/security_advisories.html) and compare with `docker exec <c> nginx -v`. A new image ID on the
  same tag may carry identical packages: `docker run --rm --entrypoint sh <img> -c 'dpkg-query -W nginx openssl'`.
  Report whether the restart actually changed the version.
- `docker run --rm <image:tag>` pulls tags you don't have: remove images pulled only to compare (`docker rmi`) and
  prune dangling images after a recreate.

## Root-owned files under /srv/docker

- Delete them with a throwaway root container: `docker run --rm -v <dir>:/d alpine rm /d/<file>`, not sudo.
- certbot rotates its logs (`Logs/viking-certs`): check contents and numbering before deleting; delete only what you
  made or verified is the target.
