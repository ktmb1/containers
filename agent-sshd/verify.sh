#!/usr/bin/env bash
# Verify a built agent-sshd image: run it the way the agent pods in home-ops do
# (mounted at /opt/sshd in another image, not root, read-only, no capabilities)
# and use it the way Paperclip does.
#
# A build proves little here: the paths to sshd-session and sshd-auth are
# compiled in, and a wrong one shows only when somebody connects.
#
# Usage: verify.sh <image> <expected version, as in the tag>
set -euo pipefail

image="${1:?image}"
version="${2:?expected version}"
port="${3:-12222}"
name="agent-sshd-verify-$$"
work="$(mktemp -d)"

cleanup() {
    docker rm -f "${name}" "${name}-files" >/dev/null 2>&1 || true
    rm -rf "${work:?}"
}
trap cleanup EXIT

fail() {
    echo "ERROR: $*" >&2
    docker logs "${name}" >&2 || true
    exit 1
}

mkdir "${work}/image" "${work}/etc"
# FROM scratch, so there is no command to create it with; any word will do.
docker create --name "${name}-files" "${image}" none >/dev/null
docker cp "${name}-files:/" "${work}/image" >/dev/null

ssh-keygen -q -t ed25519 -N '' -f "${work}/etc/host"
ssh-keygen -q -t ed25519 -N '' -f "${work}/client"
ssh-keygen -q -t ed25519 -N '' -f "${work}/stranger"
cp "${work}/client.pub" "${work}/etc/authorized_keys"
echo "agent:x:1000:1000::/home/agent:/bin/sh" >"${work}/passwd"
cat >"${work}/etc/sshd_config" <<'CONF'
Port 2222
HostKey /etc/agent-ssh/host
AuthorizedKeysFile /etc/agent-ssh/authorized_keys
AuthenticationMethods publickey
StrictModes no
PidFile none
AllowTcpForwarding local
PermitOpen 127.0.0.1:*
CONF
# Readable for uid 1000 in the container, whoever runs this. Throwaway keys.
chmod -R a+rX "${work}"
chmod 0644 "${work}/etc/host"

docker run -d --name "${name}" \
    --user 1000:1000 --read-only --cap-drop ALL --security-opt no-new-privileges \
    --tmpfs /tmp --tmpfs /home/agent:mode=1777 \
    -v "${work}/image:/opt/sshd:ro" -v "${work}/etc:/etc/agent-ssh-src:ro" \
    -v "${work}/passwd:/etc/passwd:ro" --tmpfs /etc/agent-ssh:mode=1777 \
    -p "127.0.0.1:${port}:2222" \
    debian:trixie-slim sh -c \
    'cp /etc/agent-ssh-src/* /etc/agent-ssh/ && chmod 0600 /etc/agent-ssh/host && exec /opt/sshd/sbin/sshd -D -e -f /etc/agent-ssh/sshd_config' \
    >/dev/null

echo "[127.0.0.1]:${port} $(cut -d' ' -f1,2 "${work}/etc/host.pub")" >"${work}/known_hosts"
chmod 0600 "${work}/client" "${work}/stranger"
connect() {
    local key="$1"
    shift
    ssh -F /dev/null -i "${work}/${key}" -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes \
        -o UserKnownHostsFile="${work}/known_hosts" -o StrictHostKeyChecking=yes -o ConnectTimeout=5 \
        -p "${port}" "$@"
}

for _ in $(seq 20); do
    connect client agent@127.0.0.1 true 2>/dev/null && break
    sleep 0.5
done

got="$(connect client agent@127.0.0.1 'id -u; pwd')" || fail "cannot log in"
[ "${got}" = $'1000\n/home/agent' ] || fail "expected uid 1000 in /home/agent, got: ${got}"
echo "==> logs in and runs a command"

# Not from the greeting: that leaves out the patch level.
banner="$(docker exec "${name}" /opt/sshd/sbin/sshd -V 2>&1 | sed -n 's/^OpenSSH_\([^, ]*\).*/\1/p')"
[ "${banner}" = "${version//_/}" ] || fail "tag says ${version}, the server is ${banner}"
echo "==> is OpenSSH ${banner}"

if connect stranger agent@127.0.0.1 true 2>/dev/null; then fail "let in a key it does not know"; fi
echo "==> refuses an unknown key"

# Paperclip's tunnel: ssh -N -L to a port on the pod's own loopback. Reaching
# sshd itself through it is enough to show that it forwards.
connect client -N -o ExitOnForwardFailure=yes -L "127.0.0.1:$((port + 1)):127.0.0.1:2222" agent@127.0.0.1 &
tunnel=$!
seen=""
for _ in $(seq 20); do
    seen="$( (exec 3<>"/dev/tcp/127.0.0.1/$((port + 1))" && head -c 7 <&3) 2>/dev/null || true)"
    [ "${seen}" = "SSH-2.0" ] && break
    sleep 0.5
done
kill "${tunnel}" 2>/dev/null || true
[ "${seen}" = "SSH-2.0" ] || fail "does not forward to its own loopback"
echo "==> forwards to its own loopback"
