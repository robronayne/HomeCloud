module Actions
  class MountSsd < Base
    group "Disks"
    title "Mount the SSD"
    about "Mounts the SSD and k3s data directory, then starts k3s on master."
    evidence do |_|
      [Checks::Nodes.new, Checks::Machine.new("master", "ssd-state", label: "SSD mount state on master", fresh: 5), Checks::Resource.new(:node, "master", condition: "Ready", label: "Kubernetes readiness on master"),
       Checks::Pods.new(label: "Pod readiness")]
    end

    step("Mount the SSD and start k3s") { on_machine "master", "mount-ssd", timeout: 120 }

    step "Wait until the master is Ready" do
      wait_until("Kubernetes did not start", timeout: 600, every: 5) { Kubernetes.true?(Kubernetes.get(:node, "master"), "Ready") }
      conclude "The SSD is mounted and the master is Ready"
    end
  end
end
