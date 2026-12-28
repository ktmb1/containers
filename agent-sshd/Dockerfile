# An SSH server and nothing else, for Paperclip's agent pods in ktmb1/home-ops.
#
# Paperclip reaches an agent's pod over SSH. The pod runs Paperclip's own image,
# which has Claude Code, OpenCode and an SSH client but no server. Building on
# that image would mean publishing 8 GB of other people's programs again for
# every release. So this holds only sshd, linked statically: the pod mounts it
# at /opt/sshd, and it runs whatever the image around it is.
#
# Without OpenSSL it knows only ed25519 keys, curve25519/ML-KEM key exchange and
# ChaCha20-Poly1305. That is all the pod needs, and leaves nothing older to
# switch off.
#
# The version is here and in the tag (build.yaml), written Alpine's way with an
# underscore. Renovate moves both, and verify.sh fails if they differ. It cannot
# know the new checksum, so its PR stays red until somebody has looked it up:
# OpenSSH's release notes give it, and so does Alpine's openssh APKBUILD.
FROM docker.io/library/alpine:3.23@sha256:469c9ea410b9215eaee7976ba6c0639039b444be8e5d638f7abbada189971eb2 AS build

ARG OPENSSH_VERSION=10.6_p2
ARG OPENSSH_SHA256=9ae44872090cf2f06b3cf9ff147e7f16f309671340763ed2f99248398ae29d5b

# hadolint ignore=DL3018
RUN apk add --no-cache build-base linux-headers

WORKDIR /src
RUN wget -q -O openssh.tar.gz "https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/portable/openssh-$(echo "${OPENSSH_VERSION}" | tr -d _).tar.gz" \
    && echo "${OPENSSH_SHA256}  openssh.tar.gz" | sha256sum -c - \
    && tar -xzf openssh.tar.gz --strip-components=1

# The paths are compiled in: sshd starts sshd-session and sshd-auth from
# libexecdir, so the image has to be mounted at /opt/sshd.
#
# The sed: without OpenSSL, 10.6p2 fails with "auth-passwd.c: implicit
# declaration of function 'free'". OpenSSL's headers would have pulled it in.
RUN sed -i '/^#include "includes.h"/a #include <stdlib.h>' auth-passwd.c \
    && ./configure --prefix=/opt/sshd --sysconfdir=/etc/agent-ssh \
        --libexecdir=/opt/sshd/libexec --with-privsep-path=/tmp \
        --without-openssl --without-zlib --without-pam --with-ldflags=-static \
    && make -j"$(nproc)" sshd sshd-session sshd-auth \
    && install -D -m 0755 -s sshd /out/sbin/sshd \
    && install -D -m 0755 -s sshd-session /out/libexec/sshd-session \
    && install -D -m 0755 -s sshd-auth /out/libexec/sshd-auth \
    && install -D -m 0644 LICENCE /out/LICENCE

FROM scratch
COPY --from=build /out/ /
