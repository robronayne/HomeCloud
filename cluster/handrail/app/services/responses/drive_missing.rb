module Responses
  class DriveMissing < Base
    title "Drive mount missing"
    alerts "DiskMissing"
    about "The control plane stores its k3s data on the SSD attached to master."

    check(:mounted) { Checks::Metric.new(%(homecloud_disk_mounted{#{on}}), label: "Drive mounts", pass: "All monitored drives on #{node} report a mounted filesystem.", otherwise: "Not mounted", wrong: :bad) }
    check(:drive) { Checks::Machine.new("master", "ssd-state", label: "SSD mount state on master", fresh: 10) if node == "master" }
    check(:kernel) { Checks::Log.new(%({service="kernel", node="#{node}"} |~ "usb|sd[a-z]|EXT4|I/O error"), label: "Kernel messages about USB, drives and ext4, last 24 h", hours: 24) }
    check(:power) { power }
    check(:ready) { Checks::Resource.new(:node, node, condition: "Ready", label: "Kubernetes readiness on #{node}") if kubernetes_node }
    check(:mount_history) { Checks::Graph.new(%(min(homecloud_disk_mounted{#{on}})), label: "All drives mounted · 1 is yes", hours: 3) unless node == "master" }
    check(:written) { Checks::Graph.new(%(sum(rate(node_disk_written_bytes_total{#{on}, device=~"sd.*"}[5m])) / 1024), label: "Written to the SSD", unit: " KB/s", hours: 6) if node == "master" }

    cause(:mounted) { "The drive is mounted again." if says?(:drive, /\Amounted/) || (ok?(:mounted) && !says?(:drive, /unmounted|partly/)) }
    cause(:power) { "The Pi reported undervoltage. Check the drive power supply and USB connection." if bad?(:power) }
    cause(:kernel, try: %i[restart_pi mount_ssd]) { "The kernel logged a disconnect. Check the USB cable, port and drive power." if says?(:kernel, /disconnect/i) }
    cause(:kernel, try: %i[mount_ssd], guide: :replace_card) { "The kernel logged storage or filesystem errors. Check the drive before remounting it." if says?(:kernel, /I\/O error|EXT4-fs error/) }
    cause(:mounted, try: %i[mount_ssd restart_pi]) { "The expected mount is missing. Check the drive connection and mount configuration." if says?(:drive, /unmounted|partly/) || bad?(:mounted) }

    option(:mount_ssd) { node == "master" }
    option :restart_pi, machine: :node
    option(:unmount_ssd) { node == "master" }
    option :power_off_pi, machine: :node
  end
end
