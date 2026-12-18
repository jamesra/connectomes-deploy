---
name: operate-web-host
description: Operate the production Docker host behind the campus load balancer (reverse proxy, docs site, identity, certificate renewer) - restart window, OS and image updates, TLS passthrough and health monitors, testing proxied names, key permissions, ACME-EAB certificates, root-owned files. Use for any change, check or cleanup on the production host or the public proxy for connectomes.pitt.edu.
---

# Operate the production Docker host

Addresses, container names, sessions, paths, schedules and the host's sudo scope are in the private environment
map for the production host (repo `connectomes-environments`, `hypv1.md`, with the host's full operating notes).
Read it first; this skill is the procedure.

## Purpose and limits

- The production host runs the public reverse proxy for connectomes.pitt.edu (with the docs site behind it), the
  certificate renewer, and identity, all behind the campus load balancer. Build hosts and dev boxes can break; the
  production host stays up.
- The public site and the load balancer's health monitors depend on it; a failed monitor takes the public address
  down.
- Identity on the production host is a staging copy for an eventual migration. James starts that migration. While
  identity runs on its throwaway database it can be restarted freely; once the real database is there, it follows
  the restart window.
- Restart window: quick restarts (recreate a container, restart Docker, an update that restarts containers) run
  inside the window given in the environment map. Outside it, anything that drops users needs James's OK. Every
  reboot needs James's OK.
- OS updates: the host takes security fixes as they become available (`apt-get update`, `upgrade`,
  `full-upgrade`), inside the restart window, since a Docker package upgrade restarts every container. Afterwards,
  re-arm any tmux watchers. If the host reports that a reboot is required, ask James.
- Container fixes go upstream: any change made on the host to get a container running (overlay, run-env setting,
  healthcheck, mount) is reported to the dispatcher with its reason, so it lands in the official release.
- The host edits only host-local settings (`host.env`, `Run/`); tracked repo files change through commits made
  elsewhere and fast-forward pulls. Secrets are checked by key name and never printed; EAB secrets are entered by
  James. Security findings stay out of public docs, repos and chat channels.
- Pull fast-forward only, daily and before running changed code.

## Load balancer (TLS passthrough)

- The balancer passes TLS straight through; each public address has its own backend (map: "Services").
- Clients see our ACME wildcard certificate with ALPN h2. Check passthrough by comparing the SHA-256 fingerprint
  from `openssl s_client -connect <name>:443 -servername <name> -alpn h2 | openssl x509 -noout -fingerprint -sha256`
  with `openssl x509 -in Certs/<name>/fullchain.pem -noout -fingerprint -sha256`; they match.
- The balancer's health monitors connect without SNI over TLS 1.2. Keep the proxy's default upstream
  (`VIKING_UPSTREAM_DEFAULT`) pointed at a live listener; a closed port marks the public address down.
- A container on both a bridge and the macvlan needs `gw_priority` 100 on the macvlan network, so return traffic
  leaves on the VLAN the balancer expects.
- Each public name needs a DNS record from campus IT until a wildcard record sends unmatched names to the proxy.

## Testing proxied names

- The host cannot reach its own macvlan addresses. Test from inside the proxy container:
  `docker exec <proxy-container> curl -s -o /dev/null -w '%{http_code}' --resolve <name>:443:<proxy-address> https://<name>/`
- With a macvlan as a container's gateway endpoint, Docker publishes no host ports: test the container on its LAN
  address, not the host address.
- A check from inside campus does not show off-campus reachability. Check public DNS with `dig @8.8.8.8 <name>`:
  a name without a record, or with a private address, is unreachable off campus. Say which vantage point each
  check ran from.

## Certificates and keys

- The proxy's nginx workers (gid 101) read the private key on every handshake, so `TLS_KEY_GID=101` in `host.env`
  makes the renewer publish the key as `root:101 0640`.
- ACME-EAB issues without an HTTP-01 challenge (the domain is pre-validated), so port 80 is not needed.
- `renew-loop.sh` is baked into the certificate image: after changing it, `stack viking-certs rebuild`.

## Image updates and security patches

- Install newly published images without asking; the restart they need follows the restart window.
- Third-party images are digest-pinned in run envs and moved with `release/Update-ImagePins.ps1` (dry-run first);
  it pulls, recreates, waits for health and rolls back on failure. A weekly timer runs it.
- After pulling a floating tag, `stack <s> up` recreates the containers whose image changed; `restart` forces a
  recreate. `stack <s> model` lists services still on an old image.
- Single-file bind mounts keep the old inode after a git pull, so mount folders.
- Run stack-managed services through `stack.ps1`, which exports `STACK_DATA_DIR`, `DOCKER_CERTS_DIR` and the other
  variables Compose needs.
- Before restarting for a security patch, compare the vendor advisory's "Not vulnerable" versions with the running
  version (`nginx -v`, or `dpkg-query -W nginx openssl` in the new image), and report whether the restart changed it.
- Remove images pulled only for comparison, and prune dangling images after a recreate.

## Root-owned files under the stack folders

- Delete them with a throwaway root container: `docker run --rm -v <dir>:/d alpine rm /d/<file>`.
- certbot rotates its logs: check contents and numbering, and delete only the files you made or verified.
