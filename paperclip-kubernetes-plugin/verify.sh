#!/usr/bin/env bash
# Verify a built paperclip-kubernetes-plugin image: mount it the way home-ops
# does (another image, read-only, no dependencies around it) and let a plain Node
# load the manifest and start the worker. The plugin's own tests ran in the build.
#
# Not covered: Paperclip itself. Its image is 8 GB.
#
# Usage: verify.sh <image> <version>, the version being the published tag
set -euo pipefail

image="${1:?image}"
version="${2:?version}"

# The tag has to say what is inside: the release in the Dockerfile, and our N.
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
release="$(sed -n 's/^# Release //p' "${here}/Dockerfile")"
ours="$(sed -n 's/^+const PLUGIN_VERSION = ".*ktmb1\.\([0-9]*\)";$/\1/p' "${here}/plugin.patch")"
if [[ "${version}" != "${release}-${ours}" ]]; then
    echo "ERROR: the tag is ${version}, but the Dockerfile and plugin.patch say ${release}-${ours}" >&2
    exit 1
fi
name="pc-plugin-verify-$$"
work="$(mktemp -d)"
trap 'docker rm -f "${name}" >/dev/null 2>&1 || true; rm -rf "${work:?}"' EXIT

# FROM scratch, so there is no command to create it with; any word will do.
docker create --name "${name}" "${image}" none >/dev/null
mkdir "${work}/plugin"
docker cp "${name}:/" "${work}/plugin" >/dev/null
chmod -R a+rX "${work}"

docker run --rm -i --read-only --user 1000:1000 -v "${work}/plugin:/plugin:ro" \
    docker.io/library/node:24-trixie-slim node --input-type=module - <<'JS'
import { spawn } from "node:child_process";
import { readFileSync } from "node:fs";
const pkg = JSON.parse(readFileSync("/plugin/package.json", "utf8"));
const { default: manifest } = await import("/plugin/dist/manifest.js");
const fail = (why) => { console.error("ERROR:", why); process.exit(1); };
if (manifest.id !== "paperclip.kubernetes-sandbox-provider") fail(`id ${manifest.id}`);
if (manifest.version !== pkg.version) fail(`version ${manifest.version} in the manifest, ${pkg.version} in package.json`);
if (!/ktmb1\.\d+$/.test(manifest.version)) fail(`version ${manifest.version} is not ours`);

const child = spawn(process.execPath, ["/plugin/dist/worker.js"], { stdio: ["pipe", "pipe", "inherit"], env: { PATH: process.env.PATH } });
const timer = setTimeout(() => fail("the worker did not answer in 20 s"), 20_000);
child.on("exit", (code) => fail(`the worker ended with ${code}`));
let out = "";
child.stdout.on("data", (data) => {
  out += data;
  const line = out.split("\n").find((l) => l.includes('"id":1'));
  if (!line) return;
  clearTimeout(timer);
  const reply = JSON.parse(line);
  if (!reply.result?.ok) fail(line);
  const methods = reply.result.supportedMethods ?? [];
  for (const m of ["environmentAcquireLease", "environmentExecute", "environmentStopLease", "environmentSyncIn", "environmentSyncOut"])
    if (!methods.includes(m)) fail(`the worker does not offer ${m}: ${methods}`);
  console.log(`OK: ${manifest.id} ${manifest.version}, the worker answers`);
  process.exit(0);
});
child.stdin.write(JSON.stringify({ jsonrpc: "2.0", id: 1, method: "initialize", params: {
  manifest, config: {}, instanceInfo: { instanceId: "verify", hostVersion: "0.0.0" }, apiVersion: 1 } }) + "\n");
JS
