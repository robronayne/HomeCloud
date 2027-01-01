# A machine of the simulated HomeCloud: Debian with systemd, as on the Pis and the VM. The playbooks of this
# repository set it up. What they would download is in the image already, in the same versions
ARG DEBIAN_IMAGE=mirror.gcr.io/library/debian:trixie-slim
FROM ${DEBIAN_IMAGE} AS base
# The image of Debian has no package lists, and starts no service that is installed. A Pi does both. The old date
# makes Ansible load the lists
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -q && apt-get install -y -q --no-install-recommends \
      systemd systemd-sysv dbus openssh-server sudo python3 python3-apt ca-certificates curl jq git acl \
      iproute2 iputils-ping iptables nftables kmod procps psmisc e2fsprogs util-linux tar age sqlite3 debsums smartmontools fail2ban python3-systemd dmsetup rsync gnupg && \
    rm -rf /var/lib/apt/lists/* /usr/sbin/policy-rc.d /etc/ssh/ssh_host_* /etc/machine-id && touch -d 2000-01-01 /var/lib/apt/lists && touch /etc/machine-id && \
    systemctl mask systemd-udevd systemd-udev-trigger systemd-modules-load getty.target console-getty systemd-networkd-wait-online sys-kernel-debug.mount sys-kernel-tracing.mount dev-hugepages.mount && \
    mkdir -p /etc/apt/keyrings /var/log/journal
# Mounted by compose.yaml, so that a change in them needs no new image
ENTRYPOINT ["/sim/power"]

FROM base AS exporter
ARG NODE_EXPORTER_VERSION NODE_EXPORTER_SHA256
RUN curl -fsSL -o /tmp/x.tgz "https://github.com/prometheus/node_exporter/releases/download/${NODE_EXPORTER_VERSION}/node_exporter-${NODE_EXPORTER_VERSION#v}.linux-arm64.tar.gz" && \
    echo "${NODE_EXPORTER_SHA256}  /tmp/x.tgz" | sha256sum -c - && tar -xzf /tmp/x.tgz -C /usr/local/bin --strip-components=1 --wildcards '*/node_exporter' && rm /tmp/x.tgz

# master and worker1 to worker3
FROM exporter AS pi
ARG K3S_VERSION
RUN base="https://github.com/k3s-io/k3s/releases/download/$(echo "$K3S_VERSION" | sed 's/+/%2B/')" && \
    curl -fsSL -o /usr/local/bin/k3s "$base/k3s-arm64" && \
    curl -fsSL "$base/sha256sum-arm64.txt" | awk '$2 == "k3s-arm64" {print $1 "  /usr/local/bin/k3s"}' | sha256sum -c - && chmod 755 /usr/local/bin/k3s

# The Pi with the database
FROM exporter AS postgres
ARG POSTGRES_EXPORTER_VERSION POSTGRES_EXPORTER_SHA256
RUN curl -fsSL -o /tmp/x.tgz "https://github.com/prometheus-community/postgres_exporter/releases/download/${POSTGRES_EXPORTER_VERSION}/postgres_exporter-${POSTGRES_EXPORTER_VERSION#v}.linux-arm64.tar.gz" && \
    echo "${POSTGRES_EXPORTER_SHA256}  /tmp/x.tgz" | sha256sum -c - && tar -xzf /tmp/x.tgz -C /usr/local/bin --strip-components=1 --wildcards '*/postgres_exporter' && rm /tmp/x.tgz
RUN apt-get update -q && apt-get install -y -q --no-install-recommends postgresql && rm -rf /var/lib/apt/lists/* && touch -d 2000-01-01 /var/lib/apt/lists

# The VM. Not Windows with WSL, but the Linux in it, with what its playbook would download
FROM base AS vm
RUN install -d /etc/apt/keyrings && . /etc/os-release && \
    curl -fsSL -o /usr/share/keyrings/tailscale-archive-keyring.gpg "https://pkgs.tailscale.com/stable/debian/$VERSION_CODENAME.noarmor.gpg" && \
    curl -fsSL -o /etc/apt/keyrings/docker.asc https://download.docker.com/linux/debian/gpg && \
    curl -fsSL -o /etc/apt/keyrings/fluentbit.asc https://packages.fluentbit.io/fluentbit.key && \
    echo "deb [signed-by=/usr/share/keyrings/tailscale-archive-keyring.gpg] https://pkgs.tailscale.com/stable/debian $VERSION_CODENAME main" > /etc/apt/sources.list.d/tailscale.list && \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian $VERSION_CODENAME stable" > /etc/apt/sources.list.d/docker.list && \
    echo "deb [signed-by=/etc/apt/keyrings/fluentbit.asc] https://packages.fluentbit.io/debian/$VERSION_CODENAME $VERSION_CODENAME main" > /etc/apt/sources.list.d/fluentbit.list && \
    apt-get update -q && apt-get install -y -q --no-install-recommends systemd-resolved gnupg htop rsync openssl \
      docker-ce docker-ce-cli containerd.io docker-compose-plugin docker-buildx-plugin tailscale fluent-bit prometheus-node-exporter && \
    rm -rf /var/lib/apt/lists/* && touch -d 2000-01-01 /var/lib/apt/lists && systemctl disable docker containerd tailscaled fluent-bit prometheus-node-exporter
