# Adding an app to the catalog

This is the maintainer's path from "someone asked for an app" to "it is on the site". Each step has a
tool; nothing is written by hand from scratch.

You need: Podman 5+, `skopeo`, Python 3 with PyYAML, Node 22, and this repository.

## 1. Find the least privilege (probe)

Run the image on your own machine and let `probe` find the strictest settings that keep it running.
It starts from user 65534, read-only filesystem, no capabilities, and loosens one step at a time:

```bash
tools/new-app probe --image docker.io/org/app:1.2.3
# or, when upstream ships a compose file:
tools/new-app probe --compose compose.yml --service app --with db
```

When a start fails because the app cannot write a folder (`mkdir() "/var/cache/nginx/client_temp" failed
(30: Read-only file system)`, `Permission denied`, `EROFS`), the probe makes just that folder a small
writable in-memory folder owned by the app's user (`tmp=/var/cache/nginx:U`) and tries again, before it
ever makes the whole filesystem writable. When the image listens on a port below 1024 (nginx on 80), it
lets the app's user open that port inside the container's own network (`lowport=80`, written as
`Sysctl=net.ipv4.ip_unprivileged_port_start=80`) instead of adding the `NET_BIND_SERVICE` capability.

It ends with the `--loosen` option to pass to `gen`. "Running" is not "working": open the app
afterwards and use it for a minute.

## 2. Generate the entry (gen)

```bash
tools/new-app gen --id app --image docker.io/org/app:1.2.3 --port 8094:3000 --loosen app:tmp=/tmp+/run
tools/new-app gen --id app --compose compose.yml --main app --port 8094:3000 --loosen db:user=img
```

- `--port HOST:CONTAINER`: the host port must be one no other catalog app uses; `npm run check`
  reports clashes. 1024 and up only (rootless).
- It writes `catalog/<id>/` and nothing else: the units, networks, volumes, a draft `app.yaml`
  (`hidden: true`) and a draft `README.md.tmpl`.
- The image is pinned as `tag@sha256:<digest>`, and `arch` is filled from the image's manifest list.
- Secrets in the compose file become Podman secrets that `setup.sh` generates. Values that were
  equal (a database password and the app's copy of it) share one secret.
- It reports every compose setting it left out (published ports, bind mounts, `cap_add`, devices,
  host networking). Decide for each: an app field, a named volume, or nothing.

## 3. Finish the draft

- `app.yaml`: replace every `TODO` (name, description, category, upstream, `min_ram_mb`), set
  `requires_https: true` if logins or passkeys need HTTPS, and add `fields:` for anything the user
  must choose (for example a media folder: `{id: media_path, label: Media folder, type: path}`).
- Health: `setup.sh` waits until the app's page (`port.path`) answers before it says "running". If the
  app first shows a temporary startup page that already answers 200, add `expect:` to `port` with a
  word only the real page contains (Jellyfin: `port: {host: 8096, container: 8096, path: /health, expect: Healthy}`).
- `README.md.tmpl`: the first login, where the data lives, what to back up, and **why** for every
  loosened setting.
- Template variables every app has: `tz`, `mem`, `port`, `traefik`, `subdomain`, `domain`, `https_port`,
  and `public_url` (behind Traefik: the exact `https://...` address the browser shows, without `:443`;
  empty otherwise), and `public_host` (the same without `https://`, as browsers send it in the Host header).
  Use `public_url` for settings that passkeys or links depend on.
- Only if the app cannot start without a one-time step (for example a setup page that must be
  done before it can run unprivileged): a `first-run.sh.tmpl`. `setup.sh` runs it before anything is
  installed, with `QH_APP` and `QH_UNITS` (this download's units folder) set; if it fails, nothing is
  installed. It may only use what `podman run` gives it (named volumes are created on first use). It must do nothing when the step is already done, and must not contain
  `{{`, since it is a template too. See `catalog/adguard-home/`.
- `tests/install/values/<id>.json`: the form values CI installs the app with, for example
  `{"tz":"UTC","port":8094,"mem":"512m"}`.
- Keep `hidden: true` until CI is green.

## 4. Check locally

```bash
npm run check                       # catalog rules: pinned images, hardening, ports, variables
bash tests/install/run-app.sh <id> plain     # real install with Podman, then uninstall
bash tests/install/quadlet-dryrun.sh         # Quadlet accepts the units
tools/scan-generic.sh               # no private addresses or names
```

## 5. Pull request

Open a PR. CI checks the catalog rules, dry-runs the units with Podman 5.0 and the latest Podman,
and installs the app for real on x86 and arm64, with and without Traefik, and on a Debian 13 VM whose
CPU has no AVX (`tests/vm`). When everything is green, set `hidden: false`, merge, and the site lists the app
on the next deploy.

## Requests

People ask for apps with the "Request an app" issue form. A request needs a public container image
with version tags; apps that only run privileged or need host networking are declined, with the
reason, because every QuadletHub app runs rootless and hardened.
