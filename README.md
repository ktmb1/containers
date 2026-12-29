# containers

Custom container images for the [ktmb1](https://github.com/ktmb1) homelab,
built and published to GHCR by [`.github/workflows/build.yaml`](.github/workflows/build.yaml).

Two kinds of build live here:

- **Images with a `Dockerfile` in this repo** — one directory each, built by
  [`build.yaml`](.github/workflows/build.yaml). Add a matrix entry to add one.
- **Images built from someone else's source** — a dedicated workflow checks out
  the upstream repo and builds its Dockerfile. These have no directory here.

| Image                   | Built from                          | Purpose                                               |
| ----------------------- | ----------------------------------- | ----------------------------------------------------- |
| `timescaledb-extension` | this repo (`Dockerfile`)            | TimescaleDB as a CloudNativePG extension image volume |
| `postgis-extension`     | pgdg package, repackaged            | PostGIS as a CloudNativePG extension image volume     |
| `chrony`                | this repo (`Dockerfile`)            | Serve-only NTP server for the LAN                     |
| `predbat`               | this repo (`Dockerfile`)            | Home battery prediction and control, off the Supervisor |
| `woolworths-mcp`        | `amasolov/woolworths-mcp` (release) | Woolworths MCP server over HTTP, for the MCP gateway  |
| `nemo-guardrails`       | this repo (`Dockerfile`), PyPI lock | Proxy that masks personal data before an LLM call     |
| `rutracker-cf-proxy`    | `rofl3228/rutracker-cf-proxy` image | RuTracker proxy for Prowlarr, search query capped     |
| `agent-sshd`            | OpenSSH source                      | SSH server to mount into Paperclip's agent pods       |
| `paperclip-kubernetes-plugin` | `paperclipai/paperclip` source, patched | Paperclip's plugin that runs agents as pods     |
| `aiolists`              | `amasolov/AIOLists` (`deploy`)      | AIOLists Stremio addon, from our fork                 |
| `stremio-web`           | `Stremio/stremio-web` (release tag) | Stremio web UI                                        |

Only images whose own directory changed are built on a push; a change to
[`build.yaml`](.github/workflows/build.yaml) rebuilds everything, since it
carries the build args and verify steps. The weekly cron and a manual
`workflow_dispatch` rebuild everything unconditionally. Pull requests build
without pushing.

Rebuilding an unchanged image is not free: it republishes the same tag with a
new digest — the contents are identical apart from build timestamps — and each
of those becomes a Renovate PR in `ktmb1/home-ops`, which is noise a real
change would have to be spotted among.

Base-image CVE fixes still land without a code change, but by a better route
than a blind rebuild: Renovate pins base images by digest here, so a rebased
`debian:trixie-slim` or CNPG operand opens a PR against the Dockerfile that
pins it — which makes that image changed, and rebuilds exactly it.

Renovate runs unscheduled and every base image is digest-pinned, so a rebased
upstream tag — a Debian security rebuild of `trixie-slim`, a CNPG operand
repush — is an update: it opens a PR, `build.yaml` builds and verifies it, and
it automerges.

A digest-only rebuild republishes the *same* tag with new contents, since the
tag comes from the matrix `version`. That is fine for `ktmb1/home-ops`, which
pins every `ghcr.io/ktmb1/*` image by digest alongside the tag and so sees the
rebuild as a digest update. It does mean the tag alone does not identify the
bytes: a consumer pinning by tag would swap contents silently on the next pull.

## timescaledb-extension

CloudNativePG 1.30 can mount extensions into the Postgres operand from OCI
images (`Cluster.spec.postgresql.extensions`), which means a cluster can run the
official `ghcr.io/cloudnative-pg/postgresql` operand and still get an extension
that image does not ship.

Nobody publishes TimescaleDB in that form — CNPG ships `pgvector` and `pgaudit`
only, and Timescale ships whole Postgres images — so this builds it.

The image is `FROM scratch` with `lib/` and `share/extension/` at the root,
mirroring `ghcr.io/cloudnative-pg/pgvector`.

### Licensing: this package must stay private

The image is built with TSL included (`-DAPACHE_ONLY=OFF`), because compression
and continuous aggregates are Timescale-License features, not Apache-2.0 ones.
It was previously built `-DAPACHE_ONLY=ON` under the mistaken belief that the
Apache core covered them; it does not. An Apache-only build ships no
`timescaledb-tsl-<version>.so`, installs cleanly, creates hypertables happily,
and then fails the first time a compression policy is added with
`functionality not supported under the current license`.

Running TSL costs nothing — the TSL grants use "without charge". What TSL §2.2
prohibits is database-as-a-service and "copying or distributing any TSL Licensed
Software". Publishing these binaries from a public registry is distribution.

**So `ghcr.io/ktmb1/timescaledb-extension` must be a private GHCR package.** That
is a package setting on GitHub, not something this repo can enforce — check it
under the package's *Package settings → Danger Zone → Change visibility*.

Two consequences for consumers:

- Nodes need pull credentials. CNPG's `spec.postgresql.extensions[].image` is a
  Kubernetes *image volume* and has only `reference` and `pullPolicy` — there is
  no `imagePullSecrets` on it, and the cluster-level `spec.imagePullSecrets`
  does not apply to it. The pull uses the node's own registry credentials, so
  the nodes must be able to authenticate to GHCR.
- `docker pull` of this image now requires a login.

Consumed by `ktmb1/home-ops` as:

```yaml
spec:
    imageName: ghcr.io/cloudnative-pg/postgresql:18.6-standard-trixie
    postgresql:
        extensions:
            - name: timescaledb
              image:
                  reference: ghcr.io/ktmb1/timescaledb-extension:2.29.2-18@sha256:...
        shared_preload_libraries:
            - timescaledb
```

The operand tag there and the one this image is built against must match: the
`.so` links against Postgres server internals, which change between minors.
home-ops pins the extension by digest as well as tag, so a rebuild under the
same tag arrives as a reviewable Renovate PR rather than silently on the next
pull.

`shared_preload_libraries` is still required: the volume supplies the `.so` on
`dynamic_library_path`, but the library must be preloaded for Postgres to start
once anything references it.

The extension is compiled **against the operand image itself**, not Docker Hub's
`postgres`. A TimescaleDB `.so` links against Postgres server internals that
change between minor releases, and `postgres:18-trixie` floats ahead of the
operand — it was 18.6 while the operand was 18.3 — so an extension built there
loads with `undefined symbol: palloc0_mul` and Postgres refuses to start. The
build stays green throughout. The `operand` matrix entry in
[`build.yaml`](.github/workflows/build.yaml) must therefore match the
`Cluster.spec.imageName` the cluster runs.

Every build then mounts the extension into that operand and checks each shipped
version actually loads: `CREATE EXTENSION` at that exact version, a plain query
(which is what fails for *every* session when a `.so` is missing), a hypertable
round-trip, and — for legacy versions — `ALTER EXTENSION ... UPDATE` to the
default with the data intact. Nothing is pushed until that passes.

## postgis-extension

The second CNPG extension image volume, built so the Home Assistant **LTSS**
table can live on `db1`: LTSS stores `location geometry(Point,4326)`, and the
official operand ships no PostGIS.

Unlike `timescaledb-extension` this is **not compiled from source**. pgdg
publishes `postgresql-<major>-postgis-3` built against the same Postgres
packaging the operand uses, so the image installs that and repackages it into
the `lib/` + `share/extension/` layout CNPG mounts.

### Why it bundles shared libraries

CNPG adds the image's `lib/` to `dynamic_library_path`, which is how Postgres
finds `postgis-3.so`. That path means nothing to the **dynamic linker**, which
then has to resolve that file's own `NEEDED` entries — `libgeos_c`, `libproj`,
`libjson-c`, `libprotobuf-c`. The operand ships none of them, `LD_LIBRARY_PATH`
is empty there, and `/etc/ld.so.conf.d` never mentions `/extensions`.

So those libraries travel inside the image, and the consuming `Cluster` **must**
set `ld_library_path`, plus `PROJ_DATA` so PROJ can find its grid database:

```yaml
- name: postgis
  image:
      reference: ghcr.io/ktmb1/postgis-extension:3.6.4-18@sha256:...
  ld_library_path:
      - /lib
  env:
      - name: PROJ_DATA
        value: /extensions/postgis/proj
```

Only libraries the operand does *not* already provide are copied. The build
snapshots `/usr/lib` before and after installing PostGIS and copies only the
difference — bundling a library the operand already has would shadow its
security-updated copy with a frozen one.

`postgis_raster` and `postgis_sfcgal` are deliberately **not** shipped. Raster
links against GDAL, which pulls in HDF5, poppler, MariaDB and the DejaVu fonts —
95 packages against 22, and roughly 400MB against 66MB. Nothing in LTSS uses
raster. `postgis` and `postgis_topology` are included.

### Gotcha: `cp -aL`, not `cp -a`

Debian routes the unversioned control files through `/etc/alternatives`
(`postgis.control` → `/etc/alternatives/postgresql-18-postgis.control`), which
does not exist inside a `FROM scratch` image. Preserving those symlinks yields a
file `ls` shows and `cat` cannot read, and Postgres reports only
`extension "postgis" is not available`. The build now fails on any dangling
symlink instead.


## agent-sshd

An SSH server and nothing else, 3 MB, statically linked. Paperclip (in
`ktmb1/home-ops`) gives each agent a pod of its own and reaches it over SSH. The
pod runs Paperclip's own image, which has every program an agent needs except a
server, and mounts this image at `/opt/sshd` as an image volume. That way the
agents' programs always match the server's, and nobody else's software is
published again from here.

The path is compiled in, so it works at `/opt/sshd` only. There is no OpenSSL
in it: it takes ed25519 keys and nothing older.

A new OpenSSH release needs a hand: Renovate opens the PR but cannot fill in the
checksum, so the build stays red until `OPENSSH_SHA256` is right.

## paperclip-kubernetes-plugin

Paperclip's own Kubernetes plugin, which starts a pod for every agent run, with
[`plugin.patch`](paperclip-kubernetes-plugin/plugin.patch) on top. As released it
refuses the runner our agents use and needs a controller with rights in the whole
cluster; the Dockerfile lists what the patch changes. The server in
`ktmb1/home-ops` mounts this image and loads the plugin from it.

It belongs to one Paperclip release. Renovate proposes each new one three days
after it appeared (`PAPERCLIP_COMMIT` and the version in `build.yaml`). If the
patch no longer applies or a test fails, the build stops and the patch needs
work; if all is well it merges itself, and `ktmb1/home-ops` can move to it
together with the server. When the patch
itself changes, raise `ktmb1.N` in it too, or the server keeps the old settings
page. To change it, apply the patch in a checkout of Paperclip, edit, and save
`git diff` over the file. Once Paperclip has these changes itself, this image
goes.

## chrony

A serve-only NTP server, so LAN devices can get time from something on the
cluster instead of reaching the internet themselves. Consumed by `ktmb1/home-ops`
as the `network/chrony` app, on a pinned LoadBalancer address.

There is no official chrony container image — upstream ships source only — and
the third-party wrappers all generate `chrony.conf` from environment variables
in their own entrypoint. This builds Debian's packaged chrony instead and takes
the config from the consumer, so what the daemon reads is whatever the
HelmRelease mounted and nothing else.

Two things about it are deliberate and easy to undo by accident:

**It runs `chronyd -x` and is not granted `CAP_SYS_TIME`.** A container shares
the host's time namespace, so a chrony that disciplines "its" clock is really
disciplining the *node's* clock — the one Talos' own chronyd already owns. `-x`
costs nothing in served accuracy: chronyd still tracks its sources and still
serves the real upstream stratum, applying the offset it has computed to its
replies rather than to the local clock. Measured at stratum 4 with refid
`162.159.200.1`, stable across a multi-minute soak.

**Its `chrony.conf` must not contain a `local` directive.** Combined with `-x`
that pins the served stratum at 10 — chronyd keeps tracking Cloudflare at
microsecond accuracy but answers clients from its own reference, so the source
looks far worse than it is. `verify.sh` asserts the served stratum is below 10
for exactly this reason.

The image pins the exact Debian package version (`ARG CHRONY_VERSION`), and
Renovate tracks it through the `deb` datasource against the trixie index, so a
Debian security update opens a PR here instead of arriving unannounced in the
weekly rebuild. Upstream chrony is frozen within a Debian stable release, so
what actually moves is the packaging revision — `4.6.1-3+deb13u2` → `-3+deb13u3`.
A stale pin fails the build loudly (`Version '...' for 'chrony' was not found`)
rather than letting the image drift to a version the tag does not name. The
published tag is that version with `+` mapped to `_`, since `+` is not a legal
OCI tag character.

`verify.sh` starts the built image with the consuming pod's capability set,
waits for synchronisation, and queries it as a real NTP client. Every failure
this image hit in development produced an image that built perfectly and failed
at runtime, so the build alone is not evidence.

## predbat

[Predbat](https://github.com/springfall2008/batpred) predicts home battery
behaviour and drives charging against a tariff. It is consumed by
`ktmb1/home-ops` as the `smarthome/predbat` app, controlling the Powerwall 3
through Home Assistant.

Upstream supports two deployments: a Home Assistant add-on, which needs the
Supervisor and so cannot run on Talos, and a community Docker fork
(`nipar44/predbat_addon`) — a third party rebuilding someone else's
application. This builds the upstream sources directly, from a release tag,
with the dependency set pinned.

Off the Supervisor there is no `SUPERVISOR_TOKEN`, so Predbat talks to Home
Assistant over the ordinary REST + websocket API using `ha_url` and `ha_key`
in `apps.yaml`. That is a supported upstream path, not a workaround.

Three things about the image are deliberate:

**The logs are redirected off the state volume.** Predbat writes its logs *and*
its state — `predbat_config.json`, the ML models, `cache/` — into the working
directory, by bare relative filename. On the cluster that directory is a
replicated PVC, and the logs dominate it: on the add-on this replaced, 95MiB of
`predbat.log` + `predbat.1-9.log` against 56MiB of real state. `patch-log-dir.py`
routes the eight log call sites through `$PREDBAT_LOG_DIR`, which the
HelmRelease points at an `emptyDir`. With the variable unset every path is
byte-identical to upstream, which is what keeps the patch safe across version
bumps — and each substitution is asserted, so an upstream refactor fails the
build instead of silently reverting to the PVC.

This cannot be done from outside the code, which is worth recording because
both alternatives look like they work:

- A **symlink farm** does not survive rotation. `os.rename("predbat.log",
  "predbat.1.log")` renames the *symlink*, and the `open("predbat.log", "w")`
  that follows creates a real file on the PVC — so logs migrate back after the
  first 10MiB. `verify.sh` is run against a deliberately-broken symlink build
  to confirm it catches exactly this.
- **Pointing the CWD at the log directory** moves the state off the PVC
  instead. Only `apps.yaml` is relocatable (`PREDBAT_APPS_FILE`); the config
  JSON, the models and `cache/` are not.

**The application is baked into the image, not downloaded at runtime.**
Predbat's own `startup.py` fetches the latest release from GitHub into the
config volume on first boot. That makes the running version a property of
whenever the volume was created, needs egress to GitHub at runtime, and puts
the application inside the backup. The Dockerfile downloads a pinned tag
instead, and Renovate tracks it.

**The install self-check does not need the network.** Predbat validates the
files next to `hass.py` against a `manifest.yaml` on every start. The release
tarball has no manifest — it is written by Predbat's GitHub downloader, the
install path this image replaces — so without one Predbat calls the GitHub
contents API on *every* start and then fails to write the result into
root-owned `/opt/predbat`, leaving an error that reads like a fault.
`write-manifest.py` generates it at build time from the files actually in the
image, which matters because the image is not a byte-identical copy of the
tarball: the non-amd64 prediction kernels are deleted and two files are
patched, so an upstream manifest would report missing files and SHA mismatches
on every start. The image starts clean with `--network none`.

**There is no restart loop.** Upstream's standalone entrypoint wraps Predbat in
a `while(1)` csh loop. That is not reproduced: Predbat exits cleanly when it
cannot reach Home Assistant, and the loop would turn that into a container that
looks healthy while failing every few seconds, instead of a visible
`CrashLoopBackOff`.

`verify.sh` starts the image against a stub Home Assistant and checks where the
bytes land — including across a forced rotation, which is the case that
separates a working redirect from one that has quietly reverted to the PVC. A
build alone cannot show this: a broken redirect produces an image that starts
perfectly and writes 100MiB onto the volume it was meant to keep clean.

## woolworths-mcp

[amasolov/woolworths-mcp](https://github.com/amasolov/woolworths-mcp) - product
search, prices and specials from Woolworths Australia - as a gateway backend
for the `mcp` namespace in `ktmb1/home-ops`. It continues
[elijah-g/Woolworths-mcp](https://github.com/elijah-g/Woolworths-mcp), which is
dormant, with its history: slim product responses, a headless browser by
default, a committed lockfile, and tagged releases.

The server serves stateless Streamable HTTP itself (`MCP_TRANSPORT=http`) and
fetches its own Woolworths cookies: the first tool call launches headless
Chromium, captures them and closes it, and a 403 later refreshes them. No
session id is issued, so a pod restart does not strand clients. This image
adds:

**Debian's `chromium`, not Puppeteer's download.** Puppeteer 23 would fetch
Chrome 131 from late 2024 and keep it forever; Debian's package gets security
updates, which matters for a browser that loads a public website.

The build downloads a release tag and installs that tag's own
`package-lock.json` with `npm ci`. The matrix `version` is the tag without its
`v`, and so is the published image tag - which is what lets home-ops' Renovate
order releases and offer them as updates. Renovate here follows the repo's
releases through `github-releases` and moves the matrix entry and the
Dockerfile `ARG` together. Dependency updates (MCP SDK, Puppeteer) happen in
the source repo, and arrive here as a new release.

`verify.sh` runs the image as the pod does (non-root, read-only root, `/tmp`
writable), checks the server is stateless, that the tools home-ops allow-lists
are there and the cart tools are not, and calls `woolworths_search_products`
to prove Chromium launches. Whether woolworths.com.au then answers from a CI
runner is not asserted - that is the runner's network and Woolworths' bot
protection, not the image.

## nemo-guardrails

[NeMo Guardrails](https://github.com/NVIDIA-NeMo/Guardrails) 0.24.1 as an
OpenAI-compatible proxy that masks personal data with
[Presidio](https://github.com/microsoft/presidio) before a request leaves the
house. In `ktmb1/home-ops` it sits between Heym and the envoy-ai gateway, for
models whose provider may log or train on prompts. CPU only: Presidio's NER is
a spaCy pipeline (`en_core_web_lg`, baked in), not an LLM.

**What is masked.** Every message forwarded - the system prompt, every earlier
turn, multi-part text, tool results and the arguments of earlier tool calls -
not just the latest user turn, which is all NeMo's built-in masking rail
touches. Entities: people, email, phone (AU numbering added), IP, card, IBAN
and the AU TFN/ABN/ACN/Medicare recognizers. Not locations: a forecast for
Katoomba is data. Measurements are kept, and a PERSON hit containing a digit
is dropped, because spaCy tags things like `12345 Wh` as people.

**Household names are the guarantee; NER is best effort.** spaCy misses names
in plenty of sentences and never finds them in identifiers like
`person.<name>` or `device_tracker.<name>_phone`, which is most of what Home
Assistant returns. So the deployment mounts a names file
(`SCRUBBER_NAMES_FILE`, one per line) and those are matched wherever they are
not part of a longer word. The list is not in the image: this repository is
public, and the names are the very thing being protected.

**How.** `rails/scrub/` is the one config the server loads. Its action masks
NeMo's outgoing request in place through an internal context variable - there
is no supported hook for messages other than the last in 0.24.1 - and a
second flow works around a 0.24.1 bug where a request ending in a tool result
never reaches the model. The model, upstream URL and key are per deployment:
the request's `model`, `MAIN_MODEL_BASE_URL` and `OPENAI_API_KEY`. The
caller's own `Authorization` is not forwarded.

**Fail closed.** `serve.py` runs the scrubber over canaries and every
household name before starting the server, and exits if anything survives or
a configured names file is missing. NeMo refuses streaming combined with
tools, and refuses any config id but `scrub`. If the masking action itself
throws, NeMo sends nothing upstream - checked by replacing it with one that
raises - but tells the caller with an HTTP 200 whose content is "I'm sorry, an
internal error has occurred.", not with an error status. A caller treating
that as the model's answer is the visible symptom.

`verify.sh` runs the image as the pod does, on a network with no route out,
behind a fake upstream that records what it receives. It sends each shape of
request - system and history, multi-part, tools offered, one and two tool
results - and fails if any canary reaches the upstream, if a case comes back
empty (the 0.24.1 bug's symptom), or if measurements were masked.

**Upgrading NeMo** is held from automerge. Upstream has fixed the tool-result
bug and renamed the rail (NVIDIA-NeMo/Guardrails#2188, #2312), so the next
release needs `tool_input` renamed to `tool_result` in `config.yml` and the
resume flow in `rails.co` removed. On upstream `main` as of 2026-11-05, a
request ending in a tool result still had its user turn put back unmasked
after the rails ran; the actions.py approach covered it on 0.24.1. Expect
`verify.sh` to show whether it still does.

## rutracker-cf-proxy

[rutracker-cf-proxy](https://github.com/rofl3228/rutracker-cf-proxy) lets
Prowlarr search RuTracker from behind Cloudflare: it takes a clearance cookie
from Byparr and makes every request itself with a matching Firefox
fingerprint, login POST included. `ktmb1/home-ops` runs it in `media`, and
installs the Prowlarr definition it ships with an init container.

This image is upstream's, unchanged, plus one keywords filter in that
definition (`patch-definition.py`): **queries are cut to the longest run of
whole words within 90 characters.** RuTracker's search returns nothing for
queries of roughly 100+ characters, and Shelfarr builds them from title +
subtitle + author. A 118-character query for a book on RuTracker found
nothing; the same title cut to 88 found it. The measurements are in the
script.

`verify.sh` installs the definition the way home-ops does, checks the filter
is in place and still parses, runs the cut against real and edge-case
queries, and starts the proxy. Drop this image and go back to upstream's if
upstream adds its own length cap.

## aiolists

Built from our fork (`amasolov/AIOLists`, `deploy` branch), which carries a
search-encoding fix that has no path into an upstream published image.
Temporary: once [SebastianMorel/AIOLists#102](https://github.com/SebastianMorel/AIOLists/pull/102)
merges and appears upstream, point the HelmRelease back at the upstream image
and delete the workflow.

Builds on demand, or when the fork pushes to `deploy` and triggers it:

```bash
gh api repos/ktmb1/containers/dispatches -f event_type=aiolists-rebuild
```

## stremio-web

Built weekly from the latest `Stremio/stremio-web` release tag. The run is a
no-op when that tag is already in GHCR, so it only builds on a real release.
Renovate then opens a PR in `ktmb1/home-ops` to bump the pin.
