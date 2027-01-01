# Everything outside the house: Tailscale's servers, ProtonVPN, and a few websites. None of it is the real one
ARG DEBIAN_IMAGE=mirror.gcr.io/library/debian:trixie-slim
ARG HEADSCALE_IMAGE=ghcr.io/juanfont/headscale:v0.29.0
FROM ${HEADSCALE_IMAGE} AS headscale
FROM ${DEBIAN_IMAGE}
RUN apt-get update -q && apt-get install -y -q --no-install-recommends wireguard-tools iproute2 iptables dnsmasq-base socat openssl python3 sqlite3 curl jq && rm -rf /var/lib/apt/lists/*
COPY --from=headscale /ko-app/headscale /usr/local/bin/headscale
CMD ["/internet/start"]
