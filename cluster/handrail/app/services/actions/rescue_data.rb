module Actions
  class RescueData < Base
    group "Disks"
    title "Copy Pi volumes to SSD"
    button "Copy volumes from %{node} to SSD"
    about "Archives local volumes on the SSD attached to master."
    param :node, "Pi", -> { Settings.nodes - ["master"] }
    evidence do |values|
      [Checks::Graph.new(%(sum(rate(node_disk_read_bytes_total{instance=~"#{values[:node]}:.*", device=~"mmc.*"}[2m])) / 1048576), label: "Read from the card", unit: " MB/s", digits: 1),
       Checks::Graph.new(%(100 * (1 - node_filesystem_avail_bytes{instance=~"master:.*", mountpoint="/mnt/ssd"} / node_filesystem_size_bytes{instance=~"master:.*", mountpoint="/mnt/ssd"})), label: "SSD space used", unit: "%")]
    end

    step "Copy the volumes" do
      @command.prompt("ssh #{params[:node]} rescue-send | ssh master rescue-receive #{params[:node]}")
      say Shell.pipe(ssh(params[:node], "rescue-send"), ssh("master", "rescue-receive #{params[:node]}"), timeout: 7200).strip unless dry
    end

    step "List the copies" do
      on_machine "master", "rescue-list"
      conclude "The rescue archive was copied to the SSD. Verify its contents before replacing the card.", fix(:power_off_pi, machine: params[:node])
    end
  end
end
