# A simulated Pi or VM: the real sshd and the real homecloud-handrail.sh. What that script runs asks the simulator
ARG DEBIAN_IMAGE=debian:trixie
FROM ${DEBIAN_IMAGE}
RUN apt-get update -q && apt-get install -y -q --no-install-recommends openssh-server sudo curl ca-certificates && \
    rm -rf /var/lib/apt/lists/* /etc/ssh/ssh_host_* && mkdir -p /run/sshd
COPY cluster/ansible/roles/handrail /roles/pi
COPY vm/ansible/roles/handrail /roles/vm
COPY vm/ansible/group_vars/all.yaml /roles/vm.yaml
COPY cluster/handrail/sim/machine/ask cluster/handrail/sim/machine/start /sim/
RUN chmod 755 /sim/ask /sim/start && \
    for command in systemctl systemd-run journalctl uptime vcgencmd free df mountpoint mount umount ping ip k3s dpkg apt-get docker curl cat; do \
      ln -s /sim/ask "/usr/local/bin/$command"; done
CMD ["/sim/start"]
