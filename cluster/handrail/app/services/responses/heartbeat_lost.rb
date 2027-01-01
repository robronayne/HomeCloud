module Responses
  class HeartbeatLost < Base
    title "Cluster heartbeat overdue"
    alerts "HeartbeatNotReceived"
    about "The VM monitors heartbeats from Alertmanager over Tailscale."

    check(:delay) { Checks::Graph.new("time() - homecloud_heartbeat_last_received_timestamp_seconds", label: "Heartbeat delay", unit: " s") }
    check(:on) { Checks::Metric.new(%(up{job="vm"}), label: "VM metrics", pass: "Prometheus successfully scraped the VM metrics endpoint.", otherwise: "Prometheus could not scrape the VM.", wrong: :bad) }
    check(:last) { Checks::Metric.new("time() - homecloud_heartbeat_last_received_timestamp_seconds < bool 1800", label: "Heartbeat age", pass: "The VM received a heartbeat within the last 30 minutes.", otherwise: "Heartbeat overdue", wrong: :bad) }
    check(:sender) { Checks::Log.new(%({service="alertmanager"} |= "heartbeat"), label: "Alertmanager log lines about the heartbeat, last 6 h", hours: 6, limit: 8) }
    check(:receiver) { Checks::Log.new(%({service="homecloud-heartbeat"}), label: "Heartbeat receiver log on the VM, last 24 h", hours: 24, limit: 8) }
    check(:tailnet) { Checks::Rollout.new("networking/networking-tailscale", label: "Tailscale connector deployment is available") }
    check(:kubectl) { Checks::Kubectl.new(:deployments, label: "Networking deployments", namespace: "networking") }

    cause(:last) { "The VM received a cluster heartbeat within the last 30 minutes." if ok?(:last) && !bad?(:on) }
    cause(:on) { "Prometheus cannot scrape the VM. Check the Windows host, VM and network connection." if bad?(:on) }
    cause(:tailnet, try: %i[restart_service]) { "The VM metrics endpoint responds, but the Tailscale connector deployment is unavailable." if ok?(:on) && bad?(:tailnet) }
    cause(:last, try: %i[update_vm]) { "The VM metrics endpoint and Tailscale deployment are available. Check the heartbeat receiver and Alertmanager delivery logs." if ok?(:on) && ok?(:tailnet) && bad?(:last) }

    option :restart_service, service: "networking/networking-tailscale"
    option :update_vm
  end
end
