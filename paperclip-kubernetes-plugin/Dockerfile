# Paperclip's Kubernetes plugin with our changes, for ktmb1/home-ops.
#
# The plugin starts a pod for every agent run. As released with 2026.1221.0
# (an alpha) it cannot run our agents, so plugin.patch adds:
#   - an image pinned by digest, reported back to the server. Without it the
#     server refuses its own runner ("paperclip_runner").
#   - remoteCwd on new and resumed leases, else file sync fails
#     (paperclipai/paperclip issue 13864, pull request 14769)
#   - nodeSelector, tolerations and volume sizes
#   - backend "pod": the same pod made directly. The original needs the
#     agent-sandbox controller, whose current release no longer serves the API
#     version the plugin speaks, and which may create and delete pods anywhere.
#   - manageTenant=false: the namespace and its rules come from git
#   - settings from /etc/paperclip-kubernetes/config.json, over the page's
#   - a writable folder at /paperclip, the home in the image's user list.
#     Paperclip puts the OpenCode launcher there; without it every OpenCode
#     agent fails with "native_provider_artifacts_remote_unavailable"
#   - an answer to "stop this pod": it ends the agent's processes and keeps the
#     pod, so that Paperclip can still save the files and then deletes the pod.
#     Paperclip asks when a run fails and whenever a review sends work back.
#     Without an answer the pod stays for ever ("agent_stop_unconfirmed"); if the
#     stop deletes the pod, the next run does not start ("source_unavailable")
#   - file sync into the one folder in the home where Paperclip puts a session's
#     launch files back. Without it every woken agent fails once ("Kubernetes
#     sync target path escapes the workspace remote dir") and then starts again
#     without the memory of its session. Paperclip's own fault, still there on
#     its main branch in December 2026.
#
# The server mounts this image and finds it through
# PAPERCLIP_KUBERNETES_PLUGIN_PATH. It holds two bundled files and no programs.
#
# MOVES TOGETHER WITH PAPERCLIP: PAPERCLIP_COMMIT is the commit of a release.
# Renovate proposes the next one. If the patch no longer applies, the build fails.
# After changing the patch, raise "ktmb1.N" in it (package.json and manifest.ts):
# the server takes over a changed manifest only when its version differs.
# Debian, like the pods: the tests run the shell scripts the plugin sends there.
FROM docker.io/library/node:26-trixie-slim@sha256:a74d637856659a6f5bb7e8e815a0c9c0be1901711ae0d0279c1e8a53e8d0c27e AS build

# Release 2026.1221.0
ARG PAPERCLIP_COMMIT=f5ed6c430eaae358e0312eaaebfc5c9ea036c9d7

# hadolint ignore=DL3008
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates git

# A git commit's name is its checksum, so this needs no other.
WORKDIR /src
RUN git init -q \
    && git remote add origin https://github.com/paperclipai/paperclip.git \
    && git sparse-checkout set --cone packages/plugins/sdk packages/plugins/sandbox-providers/kubernetes packages/shared \
    && git fetch -q --depth 1 --filter=blob:none origin "${PAPERCLIP_COMMIT}" \
    && git checkout -q FETCH_HEAD \
    && test "$(git rev-parse HEAD)" = "${PAPERCLIP_COMMIT}"

COPY plugin.patch /build/
RUN git apply /build/plugin.patch

# Only what the bundle and the tests need, instead of Paperclip's whole
# workspace.
COPY package.json package-lock.json /src/packages/plugins/
WORKDIR /src/packages/plugins
RUN npm ci --ignore-scripts --no-audit --no-fund \
    && mkdir -p node_modules/@paperclipai \
    && ln -s ../../sdk node_modules/@paperclipai/plugin-sdk \
    && ln -s ../../../shared node_modules/@paperclipai/shared \
    && ln -s ../plugins/node_modules ../shared/node_modules

WORKDIR /src/packages/plugins/sandbox-providers/kubernetes
COPY tsconfig.json /src/packages/plugins/sandbox-providers/kubernetes/tsconfig.ktmb1.json
# The SDK as one file, for the tests; its package.json points at dist/.
RUN npx esbuild ../../sdk/src/index.ts --bundle --platform=node --format=esm --outfile=../../sdk/dist/index.js \
    && npx tsc -p tsconfig.ktmb1.json && npx vitest run --config vitest.config.ts

# One file each, with everything in it: the server loads the plugin from
# outside its own folder, where no dependency would be found.
RUN npx esbuild src/worker.ts src/manifest.ts src/index.ts --bundle --platform=node --target=node24 --format=esm \
        --outdir=/out/dist --alias:@paperclipai/plugin-sdk=/src/packages/plugins/sdk/src/index.ts \
        --banner:js="import { createRequire as __ktmb1Require } from 'node:module'; const require = __ktmb1Require(import.meta.url);" \
    && node -e "const p=require('./package.json');const {name,version,description,license,type,paperclipPlugin}=p;require('fs').writeFileSync('/out/package.json',JSON.stringify({name,version,description,license,type,main:'./dist/index.js',exports:{'.':'./dist/index.js'},paperclipPlugin},null,2)+'\n')" \
    && cp /src/LICENSE /out/

FROM scratch
COPY --from=build /out/ /
