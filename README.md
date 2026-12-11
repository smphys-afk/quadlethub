# QuadletHub

[![GitHub stars](https://img.shields.io/github/stars/smphys-afk/quadlethub?style=flat)](https://github.com/smphys-afk/quadlethub/stargazers)
[![CI](https://github.com/smphys-afk/quadlethub/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/smphys-afk/quadlethub/actions/workflows/ci.yml)
[![Licence: MIT](https://img.shields.io/badge/licence-MIT-blue)](LICENSE)

Hardened, rootless Podman setups for self-hosted apps. Pick an app, fill a short form, download a
zip, run one command: about five minutes from "I want Jellyfin" to Jellyfin running as a systemd
service, with no Docker, no root and no compose file.

**Site and app catalog: https://smphys-afk.github.io/quadlethub/**

## What you get

- **Rootless.** Apps run as your normal user under Podman 5 and systemd (Quadlets).
- **Hardened by default.** Read-only container filesystems, every Linux capability dropped, no new
  privileges, private networks for databases, images pinned by digest.
- **Tested for real.** Every app is installed by CI on amd64 and arm64, directly and behind Traefik,
  and on a Debian 13 machine whose CPU has no AVX.
- **One script per app.** `setup.sh` checks the machine, creates passwords as Podman secrets, installs
  the units, starts the app and waits until it answers. Run it again to update; `--uninstall` to
  remove.
- **Optional HTTPS.** The Traefik entry gives every app `https://<app>.<you>.duckdns.org` with a free
  wildcard certificate, without opening anything to the internet.

The catalog has 25 apps (Jellyfin, Navidrome, Immich, Nextcloud, Vaultwarden, Forgejo, the arr stack
and more) plus nightly encrypted Backups of all of them and a disk heartbeat for Uptime Kuma. The [setup guide](https://smphys-afk.github.io/quadlethub/docs/getting-started) covers
installing Podman 5, moving data off Docker, Traefik with DuckDNS, updates and backups.

**VPS path:** a cheap VPS becomes your front door with Pangolin: your own devices reach apps at home
through the Pangolin client, with no port open at home ([VPS guide](https://smphys-afk.github.io/quadlethub/docs/vps)).

## Screenshots

| | |
| --- | --- |
| ![The home page: from Docker to hardened Podman Quadlets in five minutes](docs/screenshots/home.png) | ![The app catalog with search and categories](docs/screenshots/apps.png) |
| Home page | The catalog |
| ![The Jellyfin page: a short form, the install command and a recording of a real install](docs/screenshots/app-form.png) | ![Preview of the files in the zip: the Jellyfin unit with a read-only filesystem, all capabilities dropped and a digest-pinned image](docs/screenshots/preview.png) |
| An app page: fill in the form, download the zip | The files are shown before you download them |

![The Why page: three real machines measured, the oldest a 2010 Core i3 running 34 containers in 4.1 GB](docs/screenshots/why.png)

The Why page: real machines, measured.

## Repository layout

| Path | What |
| --- | --- |
| `catalog/<app>/` | One app: `app.yaml` (form, ports, secrets) and its Quadlet templates and README |
| `core/` | The renderer (shared by the site and tests) and `setup.sh` |
| `site/` | The static site (Astro); zips are built in the browser |
| `tests/` | Unit tests, `setup.sh` tests, real installs (`tests/install`), the no-AVX VM (`tests/vm`) |
| `tools/` | Catalog checks and helpers for adding apps |

## For app developers

Maintain an app? Put it in the catalog. It gets QuadletHub's opinionated setup: rootless, a read-only
filesystem, every capability dropped, no new privileges, the image pinned by digest and databases on
internal networks. CI installs it for real on amd64, arm64 and a machine with no AVX, and Renovate keeps
the image updated through the same CI.

- [Request your app](https://github.com/smphys-afk/quadlethub/issues/new?template=request-an-app.yml)
  (tick "I maintain this app"), or
- add it yourself with the steps below and open a pull request.

Apps that need privileged mode, host networking or devices may not fit; say so in the request if you know.

## Adding an app

See [docs/adding-an-app.md](docs/adding-an-app.md). In short: a folder in `catalog/`, values for
the install test, `npm test && npm run check`, and a real install in both modes:

```bash
bash tests/install/run-app.sh <app> plain
bash tests/install/run-app.sh <app> traefik
```

## Help wanted

Reports of edge cases help most, especially:

- **SELinux and AppArmor:** an app that cannot read or write its folders on your system.
- **Rootless ports:** Traefik on 443/80, or `redirect.sh`, on a firewall setup the guide does not cover.
- **ARM64:** installs on a Raspberry Pi or another ARM board. CI installs every app on x86, and the
  ARM-ready ones on ARM64 cloud machines, but not on real boards.

Open an issue with your distribution, Podman version (`podman --version`) and what `setup.sh` printed.

## Licence

[MIT](LICENSE). The apps themselves are their authors' work, under their own licences; QuadletHub
ships only the setup files around them.
