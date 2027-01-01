module Actions
  class UnmountSsd < Base
    group "Disks"
    title "Unmount the SSD"
    about "Stops k3s and its containers before unmounting the SSD."
    careful "The Kubernetes API remains unavailable until the SSD is mounted and k3s restarts."
    evidence do |_|
      [Checks::Machine.new("master", "ssd-state", label: "SSD mount state on master", fresh: 5),
       Checks::Graph.new(%(sum(rate(node_disk_written_bytes_total{instance=~"master:.*", device=~"sd.*"}[2m])) / 1024), label: "Written to the SSD", unit: " KB/s")]
    end

    step "Check that Handrail runs elsewhere" do
      stop!("Handrail itself runs on the master now, so it cannot do this. Turn the master off instead") if !dry && ENV["NODE_NAME"] == "master"
    end

    step("Silence its alerts") { quiet("master", "1h", "The SSD is unplugged, from Handrail") }
    step("Stop k3s and unmount") { on_machine "master", "unmount-ssd", timeout: 240 }

    step "Check that it is unmounted" do
      state = on_machine("master", "ssd-state", quiet: true).strip
      stop!("It is still #{state}. DO NOT UNPLUG IT") unless dry || state == "unmounted"
      conclude "The SSD is unmounted. Remount it after reconnecting the drive.", fix(:mount_ssd)
    end
  end
end
