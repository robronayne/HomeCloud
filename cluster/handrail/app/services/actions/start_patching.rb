module Actions
  class StartPatching < Base
    group "Backups and updates"
    title "Start monthly patching"
    about "Patches the Pis sequentially over about an hour."
    careful "Services on each Pi may be unavailable during its reboot."

    evidence { |_| [Checks::Patching.new, Checks::Log.new(%({service="patching"}), label: "Patching log, last 2 hours", hours: 2, limit: 12)] }

    step "Check that it is not running" do
      stop!("A patch workflow is already running.") if !dry && StartPatching.running?
    end

    step "Create the workflow" do
      kubectl "create", "-f", "-", stdin: dry ? nil : StartPatching.workflow.to_json
    end

    step "Wait for its first check to pass" do
      # It goes on without Handrail, which restarts too on the way. The page shows how far it is
      wait_until("it did not start", timeout: 180) do
        latest = StartPatching.latest
        phase = latest&.dig("status", "phase")
        note(latest&.dig("status", "progress"))
        stop!("The patch workflow failed during the initial check. Review the workflow log.") if %w[Failed Error].include?(phase)
        latest&.dig("status", "progress").to_s.split("/").first.to_i.positive?
      end
      say "The patch workflow is running in Argo."
    end

    LABEL = "homecloud.internal/started-by=handrail".freeze

    def self.workflow
      patching = Kubernetes.get(:cronworkflow, "patching", namespace: "argo")
      { apiVersion: "argoproj.io/v1alpha1", kind: "Workflow",
        metadata: { generateName: "patching-", namespace: "argo", labels: LABEL.split("=").each_slice(2).to_h },
        spec: patching.dig("spec", "workflowSpec") }
    end

    def self.all
      Kubernetes.list(:workflow, namespace: "argo").select { |workflow| workflow.dig("metadata", "name").start_with?("patching-") }
                .sort_by { |workflow| workflow.dig("metadata", "creationTimestamp") }
    end

    def self.latest = all.last
    def self.running? = all.any? { |workflow| ["Running", "Pending", nil].include?(workflow.dig("status", "phase")) }
  end
end
