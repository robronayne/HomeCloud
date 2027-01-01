# The computer of the person who runs the cluster: Ansible, helm and kubectl, with a login for the simulation only
ARG DEBIAN_IMAGE=mirror.gcr.io/library/debian:trixie-slim
ARG K3S_IMAGE=mirror.gcr.io/rancher/k3s:v1.37.4-k3s1
FROM ${K3S_IMAGE} AS k3s
FROM ${DEBIAN_IMAGE}
ARG HELM_VERSION HELM_SHA256
RUN apt-get update -q && apt-get install -y -q --no-install-recommends ansible-core openssh-client ca-certificates curl jq git python3-yaml && rm -rf /var/lib/apt/lists/* && \
    ansible-galaxy collection install -p /usr/share/ansible/collections ansible.posix community.general > /dev/null
RUN curl -fsSL -o /tmp/h.tgz "https://get.helm.sh/helm-${HELM_VERSION}-linux-arm64.tar.gz" && echo "${HELM_SHA256}  /tmp/h.tgz" | sha256sum -c - && \
    tar -xzf /tmp/h.tgz -C /usr/local/bin --strip-components=1 linux-arm64/helm && rm /tmp/h.tgz
COPY --from=k3s /bin/k3s /usr/local/bin/k3s
RUN ln -s k3s /usr/local/bin/kubectl
ENV KUBECONFIG=/root/.kube/k3sconfig
CMD ["sleep", "infinity"]
