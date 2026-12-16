# DailyCommit prelaunch waitlist

## Branch and scope

The dedicated `waitlist` branch serves a plain HTML/CSS/JavaScript site from
`waitlist/`. No frontend build, Node packages, backend code, database changes,
additional production containers or VM are needed. The implementation is in an
isolated Git worktree so uncommitted Roadmaps work on `daniel` remains untouched.
Nothing is pushed or deployed by creating these files.

## Required compatibility decision BEFORE first deployment

**Do not deploy while `dailycommit-dev` still contains the old Caddy setup.**
Its existing deployment script copies `deploy/dev/Caddyfile` and
`docker-compose.dev.yml` to the VM and recreates Caddy on every dev deployment.
A VM-only edit, or a change confined to the waitlist branch, cannot survive that.

This branch prepares exactly two additive compatibility changes, with no app or
dev-workflow changes:

1. `deploy/dev/Caddyfile` imports `/srv/waitlist/caddy/*.caddy` after the existing
   dev reverse-proxy block. Caddy permits an empty wildcard import.
2. `docker-compose.dev.yml` gives the **existing** Caddy service one read-only
   bind mount: `/opt/dailycommit-waitlist:/srv/waitlist:ro`.

The owner must separately approve/adopt **only these compatibility lines** into
the source used by future dev deployments. Do not merge the waitlist website,
workflow or this branch into development/production. No other branch has been
changed by this task. If all changes must remain exclusive to `waitlist`, leave
deployment blocked: persistence across the current dev pipeline is otherwise
impossible without changing its behavior.

The waitlist workflow checks a fresh checkout of `dailycommit-dev` for both
lines before SSH or deploying. The VM script also verifies the active Caddy
container's read-only mount and imported configuration. These gates deliberately
fail until the prerequisite is adopted. Keep those lines in future dev releases.
The site configuration and release files live outside dev bundles, so compatible
dev releases preserve them. Both deploy scripts acquire `/opt/dailycommit/.deploy.lock`.

## One-time Azure VM setup (manual; not executed here)

SSH with `ssh dailycommit-dev`. Confirm the existing dev service is healthy,
take your normal VM/config backup, then create the static site's host directory:

```sh
sudo install -d -o azureuser -g azureuser -m 755 /opt/dailycommit-waitlist
mkdir -p /opt/dailycommit-waitlist/{caddy,releases,backups,.incoming}
chmod 700 /opt/dailycommit-waitlist/.incoming
```

Substitute the actual deployment user if different. Python 3, Docker, Bash,
flock, curl, sha256sum and tar must exist on the Ubuntu VM. The user needs the
same Docker access and write access to `/opt/dailycommit/.deploy.lock` as the
existing dev deployment. No new SSH access, sudo privileges or registry login
is created by this workflow.

After adopting the compatibility lines, apply that Caddy mount/config under the
shared deployment lock during a reviewed maintenance window. The bind mount
requires recreating **only the existing Caddy container once**; the app, Redis,
PostgreSQL and their volumes must not be restarted/recreated for the waitlist.
Do not run an application deployment solely to apply this prerequisite if it
would also execute unrelated pending migrations.

From `/opt/dailycommit`, after the reviewed Caddyfile/Compose edits are installed:

```sh
flock -w 900 /opt/dailycommit/.deploy.lock bash -c '
  set -e
  docker compose --project-name dailycommit-dev --env-file .release.env -f docker-compose.dev.yml config --quiet
  docker compose --project-name dailycommit-dev --env-file .release.env -f docker-compose.dev.yml up -d --no-deps --pull never --force-recreate caddy
'
```

This one-time proxy recreation may briefly interrupt requests. Subsequent
waitlist deploys use `docker exec … caddy validate/reload` only and never run
Compose, restart containers, build images or modify the database.

## GitHub configuration

Create a GitHub environment named **`waitlist`**, allow only the `waitlist`
branch, and optionally require deployment approval. Configure these existing
SSH credentials as environment secrets (or reuse repository-level secrets):

| Secret | Value |
| --- | --- |
| `VM_HOST` | Existing Azure VM public IP/host; last recorded `20.164.2.34`, verify it |
| `VM_USER` | Existing deployment user; last recorded `azureuser` |
| `VM_SSH_KEY` | Existing private deployment SSH key, pasted privately into GitHub |
| `VM_KNOWN_HOSTS` | Trusted SSH host-key entries, verified through a trusted channel |

Secrets scoped only to the existing `dev` environment are not available in the
new `waitlist` environment; configure the four secrets explicitly. Never print
them in logs or commit them. Strict host-key checking is mandatory. No GHCR,
database, JWT or API secrets are required. **No GitHub variables are required**;
domains and deployment paths are intentionally fixed in the scripts.

The dedicated `.github/workflows/deploy-waitlist.yml` runs only on a push to
`waitlist`. No PR, scheduled or manual trigger is defined. After review, the
owner commits/pushes this branch explicitly; nothing here pushes automatically.
The existing development workflows remain unchanged.

## GoDaddy DNS and HTTPS

Point these records to the existing Azure VM's **current static** public IP:

| Type | Name | Value |
| --- | --- | --- |
| A | `@` | Azure VM public IPv4 |
| CNAME | `www` | `dailycommit.co.za` |
| A | `dev` | Keep its existing Azure VM public IPv4 |

Remove conflicting apex/www forwarding or A/CNAME records only after reviewing
the existing DNS. Remove/update stale AAAA records if the VM has no IPv6 route.
Keep MX/TXT and unrelated DNS records intact. If CAA restricts certificate
issuance, ensure it permits Caddy's configured certificate issuers.
Allow inbound TCP 80/443 in the Azure NSG and VM firewall. No new public ports
are needed. DNS must propagate before initial certificate validation.

`deploy/waitlist/waitlist.caddy` serves both `dailycommit.co.za` and
`www.dailycommit.co.za` directly, with the apex as the page's canonical URL.
The dev hostname retains its existing `reverse_proxy app:80` block. Caddy
handles automatic HTTPS and HTTP redirects. Its existing certificate/config
volumes remain unchanged. Never add certificate files or TLS keys to GitHub.

## Backend owner handoff

The browser sends `POST https://dev.dailycommit.co.za/api/waitlist`, JSON body
`{"email":"user@example.com"}`, with `Content-Type: application/json`, no JWT,
no Authorization header and `credentials: omit`. It never saves emails locally
or logs them. The static site adds no backend route and no proxy API rewrite.

The endpoint must already be routed correctly on the dev host. The separate
backend must allow CORS for **both** `https://dailycommit.co.za` and
`https://www.dailycommit.co.za`, including unauthenticated `OPTIONS` preflight,
POST and the Content-Type header. These routes must not redirect to login.
Confirm rate limiting/server-side email validation with the backend owner.

Only the request contract was supplied. The current client treats any 2xx
(including empty 204) as success and HTTP **409** as already registered. Confirm
409 with the backend owner before launch; if duplicates are returned as 2xx they
receive the ordinary success message. No undocumented response-body field is
assumed or rendered. 400/422 show input feedback, 429 asks the visitor to wait,
other errors show unavailability, and a 20-second timeout reports an unconfirmed
outcome. CORS/network failures cannot be distinguished in browser JavaScript.

## Local testing

```sh
python3 -m http.server 8085 --bind 127.0.0.1 --directory waitlist
# Open http://127.0.0.1:8085
python3 -m unittest discover -s tests/waitlist -v
bash -n deploy/waitlist/deploy.sh
# Optional form-state unit checks using the already-installed Bun test runtime:
bun test tests/waitlist/form.test.js
```

No npm install or build is needed. The Bun tests add no packages and are not
included in the deployed directory. They mock fetch; they do not register real
emails. Do not submit real emails during local QA without intending to register
them. Real browser local submissions need the backend to allow the local origin;
do not weaken production CORS just for these mocked checks.

Check 320/375px mobile and desktop widths, keyboard focus, email errors and
loading/success/duplicate/error states. The repository's workflow runs the
Python artifact/compatibility checks and shell syntax check before transfer.
Actual backend integration cannot be certified until the endpoint exists.

Implementation verification: 4 Python artifact/compatibility tests, 11 mocked
form-state tests and all 25 existing dev deployment safety tests passed.
Actionlint, ShellCheck, Python lint and shell syntax checks passed. The combined
Caddy configuration passed validation in a disposable local container with
networking disabled (no certificates requested). Browser checks at desktop,
375px and 320px confirmed assets, layout and client-side invalid-email feedback.
No real registration, Azure connection, DNS edit or deployment was performed.

## Deployment, verification and rollback

Once the prerequisites are satisfied, an authorized push to `waitlist`:

1. Checks that future dev deployments retain the persistent import/mount.
2. Validates the static release and transfers a checksum-protected tarball over
   pinned-host-key SSH. Only `waitlist/` files and the deployment script/fragment
   are transferred; no repository checkout, `.env`, database credentials or app
   source is sent to the VM.
3. Acquires the shared dev lock and verifies the existing dev HTTPS health.
4. Creates `/opt/dailycommit-waitlist/releases/<SHA>-<run>-<attempt>`, then
   atomically switches the `current` symlink and persistent Caddy fragment.
5. Validates and gracefully reloads the existing Caddy container. No app rebuild
   or container restart occurs. Both hosts must return the exact `release.txt`
   plus index/CSS/JS/logo over trusted HTTPS. Dev API health must still pass.
6. Restores the previous symlink/config and reloads it if verification fails.

The VM checks use curl `--resolve` to avoid Azure public-IP hairpin routing;
TLS verification remains enabled. After deployment, manually open both public
URLs from outside the VM to confirm DNS/firewall routing and perform one
intentional registration once the real endpoint is ready. Successful static
deployment does not mean the separately implemented API is available.

Release and configuration backups are retained; no automatic pruning deletes
older releases. `previous-release.txt` records the prior release after a healthy
deployment. To roll back, upload/use a reviewed copy of the script on the VM:

```sh
bash /path/to/reviewed/deploy.sh rollback <SHA>-<run>-<attempt>
```

The rollback uses the same lock, checks, symlink swap and Caddy reload. A timeout
or kill after file switching may need this explicit recovery; inspect `current`
and Caddy first rather than assuming a failed SSH command made no change.

## Removing the waitlist at launch

Disable its GitHub workflow before changing the apex/www routing. Back up the
last release and fragment. Under the shared lock, replace/remove **only**
`/opt/dailycommit-waitlist/caddy/waitlist.caddy` according to the reviewed launch
routing plan, validate Caddy and gracefully reload. Preserve the dev site block
and all application/database/certificate volumes. No automatic launch redirect
or replacement destination is included. The optional import/mount can remain
harmlessly in the dev setup; removing them later is a separate reviewed change.
Retain/delete archived static releases only after confirming rollback is no
longer needed. Waitlist registration records live in the separate backend and
are unaffected by removing static files.

References: [Caddy optional imports](https://caddyserver.com/docs/caddyfile/directives/import),
[graceful reloads](https://caddyserver.com/docs/command-line),
[GitHub environments](https://docs.github.com/en/actions/concepts/workflows-and-actions/deployment-environments).
