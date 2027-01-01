module Responses
  class KubernetesDown < Base
    title "Kubernetes node unavailable"
    alerts "KubernetesDown"
    about "Check node readiness, k3s logs, storage and power."

    def independent_fixes
      return {} unless bad?(:ready) && bad?(:full) && ok?(:power) && says?(:drive, /unmounted|partly/)

      { full: :repair_files }
    end

    check(:availability) { Checks::Graph.new(%(kube_node_status_condition{node="#{node}",condition="Ready",status="true"}), label: "Node readiness · 1 is ready") }
    check(:ready) { Checks::Resource.new(:node, node, condition: "Ready", label: "Kubernetes readiness on #{node}") }
    check(:nodes_wide) { Checks::Nodes.new }
    check(:drive) { Checks::Machine.new("master", "ssd-state", label: "SSD mount state on master", fresh: 20) if node == "master" }
    check(:log) { Checks::Machine.new(node, "logs kubernetes", label: "Last lines of the k3s log", limit: 25, fresh: 20) }
    check(:full) { Checks::Metric.new(%(node_filesystem_avail_bytes{#{on}, mountpoint="/"} / node_filesystem_size_bytes{#{on}, mountpoint="/"} > bool 0.05), label: "Root filesystem capacity", pass: "More than 5% of the root filesystem is available on #{node}.", otherwise: "5% or less free", wrong: :bad) }
    check(:power) { power }
    check(:memory) { memory }
    check(:health) { health }
    check(:kubectl) { Checks::Kubectl.new(:pods, label: "Pods assigned to #{node}", node:) if kubernetes_node }

    cause(:ready) { "Kubernetes reports that #{node} is Ready again." if ok?(:ready) }
    cause(:drive, try: %i[mount_ssd restart_pi]) { "The SSD or k3s data mount is missing on master. The control plane needs both mounts." if says?(:drive, /unmounted|partly/) }
    cause(:full, try: %i[repair_files check_disk]) { "The root filesystem has 5% or less available. Removing unused container images can free space." if bad?(:full) }
    cause(:log, try: %i[undo_kubernetes_update restart_kubernetes]) { "The k3s log reports a configuration or migration error. Check compatibility with the installed version." if says?(:log, /unknown flag|incompatible|failed to migrate/i) }
    cause(:log, try: %i[restart_kubernetes], guide: :kubernetes_certificate) { "The k3s log reports an expired certificate. Restart the service to trigger certificate renewal." if says?(:log, /certificate has expired/) }
    cause(:power) { "The Pi reported undervoltage. Check its power supply and cable." if bad?(:power) }
    cause(:ready, try: %i[restart_kubernetes]) { "SSH to #{node} succeeded. Check the k3s log before restarting the service." if says?(:health, /load average/) }
    cause(:health, try: %i[restart_pi]) { "The SSH health check failed on #{node}. Verify host connectivity before rebooting." if unknown?(:health) }

    option :restart_kubernetes, node: :node
    option :restart_pi, machine: :node
    option(:mount_ssd) { node == "master" }
    option :repair_files, machine: :node
    option :check_disk, machine: :node
    option(:undo_kubernetes_update, node: :worker) { worker }
  end
end
