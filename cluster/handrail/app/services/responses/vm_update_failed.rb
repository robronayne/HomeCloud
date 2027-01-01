module Responses
  class VmUpdateFailed < Base
    title "VM update failed"
    alerts "VMUpdateFailed"
    about "The nightly deployment applies changes from main to the VM services."

    check(:trend) { Checks::Graph.new("homecloud_update_success", label: "Nightly VM update · 1 is success", hours: 72) }
    check(:updated) { Checks::Metric.new("homecloud_update_success", label: "VM update status", pass: "The latest VM deployment reported success.", otherwise: "Failed", wrong: :bad) }
    check(:on) { Checks::Metric.new(%(up{job="vm"}), label: "VM metrics", pass: "Prometheus successfully scraped the VM metrics endpoint.", otherwise: "Prometheus could not scrape the VM.", wrong: :bad) }
    check(:log) { Checks::Machine.new("vm", "logs update", label: "Last lines of the update log", limit: 25, fresh: 20) }
    check(:services) { Checks::Metric.new(%(monitor_status{monitor_type!="group"}), label: "Uptime Kuma monitors", pass: "All reported non-group monitors returned a nonzero status.", otherwise: "Down", wrong: :bad) }
    check(:space) { Checks::Metric.new(%(node_filesystem_avail_bytes{job="vm", mountpoint="/"} / node_filesystem_size_bytes{job="vm", mountpoint="/"} > bool 0.05), label: "VM root filesystem capacity", pass: "More than 5% of the VM root filesystem is available.", otherwise: "5% or less free", wrong: :bad) }

    cause(:updated) { "The latest update succeeded." if ok?(:updated) }
    cause(:on) { "Prometheus cannot scrape the VM. Check the Windows host, VM and network connection." if bad?(:on) }
    cause(:space) { "The VM root filesystem has 5% or less available. Free space before retrying the update." if bad?(:space) }
    cause(:log, try: %i[update_vm]) { "The update log reports a network or registry error. Verify connectivity before retrying." if says?(:log, /timeout|TLS handshake|toomanyrequests|no such host|connection reset/i) }
    cause(:log, try: %i[restart_container update_vm]) { "The update log reports an unhealthy container or failed dependency. Check the affected service and recent changes." if says?(:log, /unhealthy|exited|dependency failed/i) }
    cause(:updated, try: %i[update_vm]) { "Retry the failed VM update and watch the deployment log." if bad?(:updated) && ok?(:space) && ok?(:on) }

    option :update_vm
    option :restart_container
  end
end
