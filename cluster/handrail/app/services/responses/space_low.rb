module Responses
  class SpaceLow < Base
    title "Low disk space"
    alerts "DiskAlmostFull"
    about "Check filesystem usage and the largest persistent volumes."

    def mount = label(:mountpoint) || "/"
    def machine = node || ("vm" if alert&.labels&.fetch("instance", "").to_s.start_with?("vm"))
    # Old images can only be in the way on the disk that they are on
    def image_node = (kubernetes_node if kubernetes_node && Actions::CleanImages.mount(node) == mount)
    def used = %(100 * (1 - node_filesystem_avail_bytes{#{on(machine)}, mountpoint="#{mount}"} / node_filesystem_size_bytes{#{on(machine)}, mountpoint="#{mount}"}))

    check(:full) { Checks::Space.new(machine, mount) }
    check(:lately) { Checks::Graph.new(used, label: "Space used on #{mount}, last hour", unit: "%", digits: 1) }
    check(:grew) { Checks::Graph.new(used, label: "Space used on #{mount}, last 7 days", unit: "%", hours: 168) }
    check(:volumes) { Checks::Reading.new(%(topk(6, sum by (claim) (homecloud_volume_used_bytes{node="#{node}"})) / 1048576), label: "Largest volumes on #{node}", unit: " MB") if kubernetes_node }

    cause(:full) { "Filesystem usage is back within the 85% limit." if ok?(:full) }
    cause(:full) { "Filesystem usage is unknown. Check the missing metrics before deleting data." unless bad?(:full) }
    cause(:full) { "Media filesystem usage exceeds 85%. Review downloads and library sizes in the media applications." if mount == "/mnt/media" }
    cause(:full, try: %i[clean_images]) { "Filesystem usage exceeds 85%. Remove unused container images or review the largest volumes on #{node}." if image_node }
    cause(:full) { "Filesystem usage exceeds 85%. Compare the trend with recent changes on this host." }

    option(:clean_images, node: :image_node) { image_node }
  end
end
