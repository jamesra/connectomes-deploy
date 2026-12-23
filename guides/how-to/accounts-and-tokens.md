# Set up accounts and tokens

Get every account, licence and secret the Nornir and Viking server stacks need, and put each one in the file that
reads it.

Do this once per installation, before the first `stack <stack> up`. For the ports, ask the person who runs your
server.

> [!NOTE]
> The working Identity is not set up this way (ask the person who runs your server which Identity you use);
> the `viking-identity` rows on this page set up the web host's placeholder stack. A client secret that another stack
> shares with Identity must hold the same value on the [dev box](https://connectomes.pitt.edu/reference/host-layout.html#dev-box).

## Where secrets go

`<root>` is the host layout root (`/srv/docker` on Linux, `D:\Docker` on Windows) that `Initialize-DockerHost.ps1`
creates. With `-SetUserEnv` on a Linux host it also puts the `stack` alias for `pwsh <root>/stack.ps1` in `~/.bashrc`.

| File | Holds |
|---|---|
| `<root>/Run/_host/secrets/secrets.env` | Secrets for every stack on this host: `GITHUB_TOKEN` and the client secrets that Identity shares with another stack (`VIKING_<CLIENT>_CLIENT_SECRET`) |
| `<root>/Run/<stack>/<stack>.run.env` | The stack's settings; the `viking-identity` template also keeps Identity's own client secrets here |
| `<root>/Run/<stack>/secrets/` | The stack's secret files (`secrets.env`, `secrets.json`, licence keys) |
| `<root>/Run/nornir-net-mounts/secrets/net-creds/*.cred` | NAS share logins for `nornir-build` |

Never put a secret in `host.env`, in git, or in a ticket.

## 1. Request what takes time

Ask for these first; each needs someone else.

1. **DNS** (Pitt IT): `*.connectomes.pitt.edu`, or one record per `VIKING_HOSTNAME_*` name, pointing at the web
   host's public address.
2. **Firewall** (Pitt IT): ask the deploy maintainers for the firewall request for this host.
3. **Certificate.** Let's Encrypt needs nothing but a contact address (step 4). Only if Let's Encrypt or port 80 is
   not allowed, ask Pitt IT (InCommon) for either ACME EAB credentials (directory URL, key id, HMAC key) or a
   certificate file with its key and chain.
4. **SQL Server logins** (the SQL Server administrator): one login for the Identity databases, one for the
   annotation databases, each with rights on its own databases only.
5. **SMTP relay** (Pitt IT): relay host, port, any user and password, and an allowed sender address. Identity uses
   it for registration and password mail.
6. **Duende IdentityServer licence**: download the key file from your account at duendesoftware.com.
7. **NAS share account** (lab storage administrator): an SMB login that can read the volume shares, and write
   them if the host builds volumes.

## 2. Give every host access to the images

1. On github.com, open **Settings > Developer settings > Personal access tokens > Tokens (classic)** and create a
   token with only the **read:packages** scope (GitHub's container registry does not accept fine-grained tokens).
   Use one token per host, with a short expiry.
2. Add it to `<root>/Run/_host/secrets/secrets.env`:

   ```text
   GITHUB_TOKEN=github_pat_...
   ```

3. Log Docker in once on that host; paste the token as the password:

   ```bash
   docker login ghcr.io -u <github-user>
   ```

The machine that publishes images needs **write:packages** instead.

## 3. Fill in the account values

On each host, edit the files below with what you got in step 1.

| Value | File | Keys |
|---|---|---|
| Identity SQL login | `Run/viking-identity/viking-identity.run.env` | `SQL_SERVER_HOST`, `SQL_SERVER_USER`, `SQL_SERVER_PASSWORD`, `SQL_SERVER_IDENTITY_DB`, `SQL_SERVER_GRANTS_DB` |
| Annotation SQL login | `Run/viking-annotation/viking-annotation.run.env` | `ConnectionStrings__AnnotationConnection` |
| Duende licence | `Run/viking-identity/secrets/Duende_License.key` | the file itself |
| SMTP relay | `Run/viking-identity/secrets/secrets.json` | the `Email` section (template: Viking `deploy/examples/example.secrets.json`) |
| Let's Encrypt contact | `Run/_host/host.env` | `TLS_MODE=letsencrypt`, `TLS_EMAIL` (use a group mailbox) |
| ACME EAB | `Run/_host/host.env`; `Run/viking-certs/secrets/secrets.env` | `TLS_MODE=acme-eab`, `TLS_ACME_SERVER` in host.env; `TLS_EAB_KID`, `TLS_EAB_HMAC_KEY` in secrets.env |
| Certificate files | (installed by command) | `stack certs manual -Cert <crt> -Key <key> -Chain <chain>` |
| NAS login | `Run/nornir-net-mounts/secrets/net-creds/storage.cred` | `username`, `password`, `domain` |

The IIS host keeps its SQL connection strings in the IIS application settings, not in a run env.

## 4. Generate the service secrets

Client secrets are random values you make, not accounts. `stack secrets new <stack>` fills the stack's empty
required `*_SECRET`, `*_TOKEN` and `*_PASSWORD` keys, every `REPLACE_WITH_GENERATED...` value, and any key you
name. It keeps values that are already set, so it is safe to re-run. It never generates SQL passwords or
connection strings.

On the web host:

1. Generate the four required Identity client secrets:

   ```bash
   stack secrets new viking-identity
   ```

2. Generate the optional clients you use. An empty secret means Identity does not serve that client, and a plain
   `secrets new` generates none of them, so name each one you need. They go in the host secrets file
   `Run/_host/secrets/secrets.env`, where Identity and the stack that uses the client read the same name. Don't
   also put them in a run env: it is read after the host secrets file, so a line there, even an empty one, hides
   the value.

   ```bash
   stack secrets new viking-identity VIKING_CORRECTIONS_CLIENT_SECRET VIKING_SEGMENTATION_CLIENT_SECRET
   ```

3. A stack on the same host reads the secret as it is. For a stack on another host, copy it there **before**
   running `secrets new` on that host (otherwise it gets a different random value). `-From` and `-To` are keys in
   `Run/_host/targets.psd1`; `local` is this machine:

   ```bash
   stack secrets copy VIKING_SEGMENTATION_CLIENT_SECRET -From local -To <compute host target>
   ```

   | Secret | Used by |
   |---|---|
   | `VIKING_CORRECTIONS_CLIENT_SECRET` | `viking-corrections` |
   | `VIKING_SEGMENTATION_CLIENT_SECRET` | `viking-segmentation` (compute host) |
   | `VIKING_GALLERY_TEM_CLIENT_SECRET`, `VIKING_GALLERY_SEM_CLIENT_SECRET` | the SAM2 galleries; copy the value into their env file in the Sam2Trainer repository (`docker/.env`), same name |
   | `VIKING_SBFSEM_TOOLS_CLIENT_SECRET` | the SBFSEM-tools operators |

4. Annotation service: `VIKING_ANNOTATION_CLIENT_SECRET` in `Run/_host/secrets/secrets.env` holds the value of
   Identity's `IDENTITY_SERVER_API_SECRET` (generated in step 4.1). Copy it by hand, never with `secrets new`.
   Until then `doctor` prints `[FAIL] [viking-annotation] VIKING_ANNOTATION_CLIENT_SECRET is empty or a placeholder (Run/viking-annotation/viking-annotation.run.env, its secrets/secrets.env, or host.env)`; a value that
   differs prints `[FAIL] [viking-annotation] VIKING_ANNOTATION_CLIENT_SECRET must equal viking-identity's IDENTITY_SERVER_API_SECRET (copy it; don't generate a new one)`.
   On a new web host, the order of the secrets, the two Identity names and the Identity resources is in
   [Set up the server hosts, Identity names and client secrets](set-up-server-hosts.md#setup-identity-names).

5. Check every stack on the host:

   ```bash
   stack doctor
   ```

6. Restart each stack you changed: `stack <stack> restart`.

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| `IDENTITY_SERVER_SECRET is empty or a placeholder (Run/viking-identity/viking-identity.run.env, its secrets/secrets.env, or host.env)` (any key) | A required key still holds `REPLACE_...` or nothing. | Step 3 for accounts, step 4 for secrets. |
| `The "<name>" variable is not set. Defaulting to a blank string.`, or `<file> line <n>: <KEY> contains $; compose interpolates it unless the value is in single quotes.` | A value with `$`, often a SQL password from step 3. Compose reads `$name` in a run env as a variable, so the service gets a shortened value (`ab$cd` becomes `ab`) and its sign-in fails. | Put the value in single quotes: `SQL_SERVER_PASSWORD='ab$cd'`, then `up` the stack. |
| `missing secret file .../Run/viking-identity/secrets/Duende_License.key` | Licence or `secrets.json` not copied. | Step 3. |
| `SQL_SERVER_PASSWORD is an existing account's password: set it by hand` | `secrets new` never invents SQL passwords. | Enter the password from the SQL Server administrator. |
| `No empty *_SECRET / *_TOKEN / *_PASSWORD keys to generate.` | Every key already has a value. | Nothing to do; to rotate, see below. |
| `denied` from `docker pull ghcr.io/...` | No `docker login ghcr.io` on this host, or the token lacks **read:packages**, is fine-grained, or has expired. | Step 2. |
| The corrections or segmentation server is refused by Identity. | Its host's `VIKING_<CLIENT>_CLIENT_SECRET` differs from the one on the Identity host. | Copy it again with `stack secrets copy` (step 4.3) and restart both stacks. |
| Identity does not serve a client (for example SBFSEM-tools) although `Run/_host/secrets/secrets.env` has its secret. | The stack's run env also has a line for that key, perhaps empty; the run env wins. | Delete the line from the run env (step 4.2) and restart the stack. |
| `required variable VIKING_GALLERY_TEM_CLIENT_SECRET is missing a value: copy VIKING_GALLERY_TEM_CLIENT_SECRET from the Identity host secrets.env into docker/.env (...)` (or `SEM`) | The galleries are not a `stack.ps1` stack and do not read the host secrets file. | Copy the value from the Identity host's `Run/_host/secrets/secrets.env` into Sam2Trainer `docker/.env`, same name. |

## Less common

- **Rotate a secret:** delete its line, run `stack secrets new <stack> <KEY>`, copy it to every consumer, restart
  each one.
- **Build dashboard token** (`NORNIR_DASHBOARD_TOKEN`): only before widening `NORNIR_DASHBOARD_BIND_HOST` beyond
  loopback. `stack secrets new nornir-dashboard`.
- **Segmentation demo token** (`SEGMENTATION_DEMO_TOKEN`): only with the demo page on; the page has no login.
  `stack secrets new viking-segmentation SEGMENTATION_DEMO_TOKEN`, then give it to the people who use the page.
- **Local test SQL** (`MSSQL_SA_PASSWORD`): only for the `viking-annotation` `local-sql` profile; production uses
  the external SQL Server.
- **PFX password** (`TLS_PFX_PASSWORD` in host.env): optional password on `Certs/<name>/cert.pfx` for the IIS host.
- **Cursor API key** (`CURSOR_API_KEY`): only for the `nornir-cursor-worker` stack, in its run env.
- **Docs publishing** (`NORNIR_ORG_GITHUB_IO_DEPLOY_TOKEN`): a GitHub Actions secret on `jamesra/nornir` (a PAT
  with write access to `nornir/nornir.github.io`), not a host file.
- **Code signing** for Viking client releases stays on the YubiKey, never on a server.
