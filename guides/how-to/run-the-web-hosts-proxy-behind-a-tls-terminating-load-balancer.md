# Run the web host's proxy behind a TLS-terminating load balancer

Set `viking-proxy` up for a load balancer that decrypts HTTPS itself and forwards plain HTTP to port 80, and give
the balancer health checks that pass.

> [!NOTE]
> Rehearsed on 2026-12-07 in throwaway containers (see `sources:`); the table of answers below comes from that
> rehearsal. Nothing was changed on the web host. The campus balancer in front of the web host today passes TLS
> through instead of decrypting it ([Containers](https://connectomes.pitt.edu/explanation/architecture/containers.html)), so this page applies when
> a balancer, or a new host behind one, terminates TLS.

By default `viking-proxy` answers every plain-HTTP request on port 80 with a redirect to `https://`. A balancer that
has already decrypted the request and forwards it to port 80 then receives the redirect, sends the browser back to
`https://`, and the browser loops (`ERR_TOO_MANY_REDIRECTS`). `PROXY_HTTP_REDIRECT=off` stops that. Port 443 does not
change: it still routes still-encrypted connections by name.

## What port 80 answers

`Host` is the name in the request. `<domain>` is the bare domain (`VIKING_HOSTNAME_LANDING`).

| Host | Path | Redirect on (default) | `PROXY_HTTP_REDIRECT=off` |
|---|---|---|---|
| `<domain>` | `/` | `301` to https | `200`, the proxy's built-in landing page, with HSTS |
| `<domain>` | `/healthz` | `301` | `404` |
| a service name (annotation, Identity, segmentation, ...) or `websvc` | `/` | `301` | `404` |
| a gallery name | `/` and `/healthz` | `301` | `404` |
| `websvc`, with `VIKING_HTTP_UPSTREAM_WEBSVC` set | any | passed as plain HTTP to the IIS host | passed as plain HTTP to the IIS host |
| any name but `<domain>` and the gallery names, an address, or none | `/healthz` | `200`, body `ok` | `200`, body `ok` |
| any name but `<domain>` | `/.well-known/acme-challenge/<file>` | served from the certificate webroot | served |
| `<domain>` | `/.well-known/acme-challenge/<file>` | `301` | served |

So with `off`, plain HTTP reaches only the landing page, the health check and certificate challenges. No service
that can change data is reachable without TLS.

## Choose what the balancer forwards

| The balancer | Works? |
|---|---|
| Passes port 443 through unchanged (TCP or SNI passthrough), to the proxy's 443 | Yes, for every name. This is what the campus balancer does today. `PROXY_HTTP_REDIRECT` does not matter. |
| Decrypts `<domain>` and forwards plain HTTP to port 80 | Only for the bare domain, with `PROXY_HTTP_REDIRECT=off`. It shows the built-in landing page, even when `VIKING_UPSTREAM_LANDING` sends `<domain>` on 443 to the documentation site. |
| Decrypts any other name and forwards plain HTTP to port 80 | No: `404`. Services present their own certificate and speak gRPC or HTTPS; pass their names through on 443. |
| Decrypts and re-encrypts to the proxy's 443 without sending the name (SNI) | Every connection takes `VIKING_UPSTREAM_DEFAULT`, whatever name the browser asked for. Only usable for one site. |

The usual set-up is therefore: pass 443 through for every name, and forward port 80 only if the balancer itself
answers plain HTTP for the bare domain.

## Turn the redirect off

On the web host:

1. Back up the run env:

   ```bash
   cp /srv/docker/Run/viking-proxy/viking-proxy.run.env /srv/docker/Run/viking-proxy/viking-proxy.run.env.bak-$(date +%Y%m%d-%H%M%S)
   ```

2. Add the key to `/srv/docker/Run/viking-proxy/viking-proxy.run.env`:

   ```text
   PROXY_HTTP_REDIRECT=off
   ```

   Any other value, or none, keeps the redirect.

3. Check that the settings resolve, then restart the proxy. The templates are rendered at start, so the key needs a
   restart; every name the proxy routes stops for a few seconds:

   ```bash
   stack.ps1 viking-proxy config
   stack.ps1 viking-proxy restart
   ```

4. Check port 80 from inside the proxy. The first prints `200` (it was `301`), the second `404`, the third `200`:

   ```bash
   stack.ps1 viking-proxy exec -- curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: <domain>' http://127.0.0.1/
   stack.ps1 viking-proxy exec -- curl -s -o /dev/null -w '%{http_code}\n' -H 'Host: annotation.<domain>' http://127.0.0.1/
   stack.ps1 viking-proxy exec -- curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1/healthz
   ```

To go back, copy the backup over the run env and restart the proxy.

## Health checks the balancer needs

Give the balancer's team these, one per port it checks. All answer within the proxy, without any other service.

| Port | Check | Healthy answer | Don't |
|---|---|---|---|
| 80 (HTTP) | `GET /healthz` with the host's address, or no name, as `Host` | `200`, body `ok` | Use `Host: <domain>` or a gallery name: `404` with `off`, `301` with the redirect on. |
| 80 (HTTP), checking the page users get | `GET /` with `Host: <domain>` | `200` with `off` | Expect this with the redirect on: `301`. |

The container's own health check (`docker ps` shows `(healthy)`) uses the same `/healthz` and does not depend on
`PROXY_HTTP_REDIRECT` ([Read health-check output and fix an unhealthy container](read-health-check-output-and-fix-an-unhealthy-container.md)).

<!-- media wanted: top-to-bottom diagram: browser, balancer (443 passthrough for every name; 80 plain for the bare
domain only), viking-proxy (443 SNI map, 80 landing/healthz/acme), services. -->

## Other things that change behind a balancer

- **The address services see.** The proxy does not add the client's address on 443 (`proxy_protocol off`); services
  see the proxy's address, and only the proxy's own error log shows the balancer's. Ask the balancer's team for their logs when you need the client address.
- **Certificates.** A balancer that decrypts presents its own certificate for the names it decrypts. The proxy's
  certificate (renewed by `viking-certs`) is then seen only by the balancer. With HTTP-01 renewal, the balancer must
  forward `/.well-known/acme-challenge/` on port 80 to the proxy.
- **HSTS.** The landing page sends `Strict-Transport-Security` on port 80 too. The browser receives it over the
  balancer's HTTPS, so only switch to a decrypting balancer once every name works on HTTPS.

## Troubleshooting

| What you see | Cause | Fix |
|---|---|---|
| The browser shows `ERR_TOO_MANY_REDIRECTS` for `<domain>` | The balancer forwards plain HTTP to port 80 and the redirect is on. | [Turn the redirect off](#turn-the-redirect-off). |
| The balancer marks the address down; the proxy is `(healthy)` | The HTTP monitor sends `Host: <domain>` or a gallery name to `/healthz`, or the TLS monitor reaches a closed default upstream. | Change the monitor as in [Health checks the balancer needs](#health-checks-the-balancer-needs). |
| A service name answers `404 Not Found` from nginx through the balancer | The balancer decrypts that name and forwards it to port 80. | Pass that name through on 443. |
| Every name shows the same site through the balancer | The balancer re-encrypts to 443 without the name, so every connection takes the default upstream. | Pass 443 through, or have the balancer send SNI. |
| `<domain>` shows the small landing page, not the documentation site | Port 80 always serves the built-in landing page for the bare domain. | Pass `<domain>` through on 443 as well. |
