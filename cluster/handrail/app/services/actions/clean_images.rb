module Actions
  class CleanImages < Base
    group "Disks"
    title "Remove unused images"
    button "Remove unused images on %{node}"
    about "Prunes unused images from the k3s container runtime."
    param :node, "Pi", -> { Settings.nodes }

    # Where k3s keeps its images: the SSD on the master, and the card on the others
    def self.mount(node) = node == "master" ? "/mnt/ssd" : "/"

    evidence do |values|
      mount = CleanImages.mount(values[:node])
      of = %({instance=~"#{values[:node]}:.*", mountpoint="#{mount}"})
      [Checks::Space.new(values[:node], mount),
       Checks::Graph.new("100 * (1 - node_filesystem_avail_bytes#{of} / node_filesystem_size_bytes#{of})", label: "How full #{mount} is", unit: "%", digits: 1)]
    end

    step("Run crictl rmi --prune") { on_machine params[:node], "clean-images", timeout: 300 }
  end
end
