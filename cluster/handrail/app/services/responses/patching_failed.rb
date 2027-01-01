module Responses
  class PatchingFailed < Base
    title "Patching failed or overdue"
    alerts "PatchFailed", "PatchingStopped", "PatchLate"
    about "The patch workflow stops at the first failure. Check the last completed step."

    def vm? = node.nil? && alert&.labels&.fetch("instance", "").to_s.start_with?("vm")

    def late? = alert&.name == "PatchLate"
    # The pod that does not run, if a button can restart what it belongs to
    def broken_service
      pods = Array(@results&.dig(:services)&.lines).map { |line| line.split(":").first.sub(/-[^-]+-[^-]+\z/, "") }.uniq
      pods.first if pods.one?
    end

    check(:progress) { Checks::Graph.new("sum(kube_node_spec_unschedulable)", label: "Cordoned nodes", hours: 6) }
    check(:patched) { Checks::Metric.new(%(homecloud_patch_success{#{on(node || "vm")}}), label: "Latest patch result", pass: "The last patch run on #{node || 'the VM'} reported success.", otherwise: "Failed", wrong: :bad) if node || vm? }
    check(:patching) { Checks::Patching.new }
    check(:log) { Checks::Log.new(%({service="patching"}), label: "Patching workflow log, last 72 h", hours: 72, limit: 15) }
    check(:machine) { Checks::Machine.new(vm? ? "vm" : node, "logs patch", label: "Last lines of the patch log on #{vm? ? 'the VM' : node}", limit: 25) if vm? || node }
    check(:pis) { Checks::Every.new(:node, label: "Node readiness") }
    check(:nodes_wide) { Checks::Nodes.new }
    check(:open) { Checks::Metric.new(%(kube_node_spec_unschedulable == bool 0), label: "Node scheduling", pass: "All monitored nodes report that scheduling is enabled.", otherwise: "Cordoned") }
    check(:services) { Checks::Pods.new(label: "Pod readiness") }
    check(:safe) { Checks::Every.new(:vpnegress, is: { result: "Safe" }, label: "All VPN leak tests passed") }
    check(:late) { Checks::Reading.new("(time() - homecloud_patch_last_success_timestamp_seconds) / 86400", label: "Days since the last successful patch") }

    cause(:patching) { "The patch workflow is still running. Wait for the current step to finish." if state(:patching) == :waiting || says?(:patching, /: now$/) }
    cause(:safe, try: %i[stop_namespace test_lockdown]) { "A VPN egress check did not report Safe. Review the leak test before resuming patching." if bad?(:safe) }
    cause(:pis, guide: :patching, try: %i[restart_kubernetes undo_kubernetes_update]) { "A node readiness check failed or timed out. Check k3s on the affected node." if bad?(:pis) || (!ok?(:pis) && says?(:log, /Gave up after .*: Kubernetes/)) }
    cause(:log, guide: :replace_card, try: %i[restart_pi]) { "A node did not return before the reboot timeout. Check its power and network connection." if says?(:log, /Gave up after .*: restarting/) }
    cause(:log, try: %i[start_patching]) { "A preflight check blocked patching. Review the workflow log and resolve the failed check." if says?(:log, /Nothing was changed/) }
    cause(:machine, try: %i[start_patching]) { "A package download failed. Check DNS and repository connectivity before retrying." if says?(:machine, /Failed to fetch|Could not (resolve|download)|Temporary failure/i) }
    cause(:services, try: %i[restart_service]) { "One or more pods are unavailable. Check pod status before resuming patching." if bad?(:services) }
    cause(:patched, try: %i[patch_vm]) { "Retry the failed patch on the VM." if vm? && bad?(:patched) }
    cause(:patched, try: %i[start_patching]) { "Retry patching after checking the last failed step." if node && bad?(:patched) }
    cause(:late, try: %i[patch_vm]) { "The VM patch is overdue. Review the latest patch log before starting it." if late? && vm? }
    cause(:late, try: %i[start_patching]) { "Patching is overdue on #{node}. Review the latest workflow before restarting it." if late? }
    cause(:open, try: %i[uncordon start_patching patch_vm]) { "Review the last patch workflow and node scheduling status before resuming patching." }

    option :start_patching
    option :uncordon, node: :kubernetes_node
    option :patch_vm
    option :restart_kubernetes, node: :kubernetes_node
    option :undo_kubernetes_update, node: :worker
    option :restart_pi, machine: :node
    option(:restart_service, service: :broken_service) { broken_service }
    option :stop_namespace
    option :test_lockdown
  end
end
