module Actions
  class StartNamespace < Base
    group "Keys and VPN"
    title "Start stopped deployments"
    button "Start stopped deployments in %{namespace}"
    about "Restores one replica per eligible deployment stopped by Handrail after a successful leak test."
    settles_at_once
    param :namespace, "Namespace", -> { Settings[:stop].keys.map(&:to_s) }

    evidence { |values| [Checks::Graph.new(%(sum(kube_deployment_status_replicas_available{namespace="#{values[:namespace]}"})), label: "Available pods in the namespace")] }

    # { "filebrowser" => { "replicas" => 2, "uid" => ..., "at" => ... } } for what is still off. One that somebody
    # started meanwhile, or that was created again, is not ours any more
    def self.pending(namespace)
      left = history(namespace).each_with_object({}) do |command, found|
        changes = command.steps.filter_map(&:changed).reduce({}, :merge)
        command.action_key == "stop_namespace" ? found.merge!(changes) : found.except!(*changes.keys)
      end
      return left if left.empty?

      off = StopNamespace.deployments(namespace).select { |deployment| deployment.dig("spec", "replicas") == 0 }
                         .to_h { |deployment| deployment["metadata"].values_at("name", "uid") }
      left.select { |name, was| off.key?(name) && off[name] == was["uid"] }
    end

    # Both buttons, the oldest first. The database has those from before Handrail itself restarted
    def self.history(namespace)
      keys = %w[stop_namespace start_namespace]
      memory = Commands.recent(nil).select { |command| keys.include?(command.action_key) && command.params[:namespace] == namespace && !command.dry }
      saved = Database.try([]) { CommandRecord.where(action: keys, dry_run: false).where("params->>'namespace' = ?", namespace).newest.limit(50).to_a }
      (saved.reject { |record| memory.any? { |command| command.id == record.id } } + memory).sort_by(&:started_at)
    end

    step "Check the latest leak test" do
      @pending = {}
      next if dry

      @pending = StartNamespace.pending(params[:namespace])
      stop!("No deployments stopped by Handrail are awaiting restart.") if @pending.empty?

      status = Kubernetes.get(:vpnegress, "vpn", namespace: params[:namespace])["status"] || {}
      stop!("The latest VPN test has no confirmed Safe result. Repeat the leak test.") unless status["result"] == "Safe" && status["testedAt"]
      stop!("The latest VPN test predates the shutdown. Repeat the leak test.") if Time.zone.parse(status["testedAt"]) < @pending.values.map { |was| Time.zone.parse(was["at"]) }.max
    end

    step "Scale the deployments up" do
      # The operator stopped these to protect the card, and starts them itself once there is space
      full = Kubernetes.list(:volumebudget, namespace: params[:namespace])
                       .flat_map { |budget| Array(budget.dig("status", "stopped")) }.map { |name| name.split("/").last }
      @started = []
      @pending.each do |name, was|
        next say("Deployment #{name} remains stopped because its volume is full.") if full.include?(name)

        # The cluster allows this account no more than one, see admission.yaml
        say("Deployment #{name} previously had #{was['replicas']} replicas. Handrail restores one replica.") if was["replicas"].to_i > 1
        kubectl "scale", "deployment", name, "-n", params[:namespace], "--replicas=1"
        @command.remember(name, was)
        @started << name
      end
    end

    step "Wait for the rollouts" do
      @started.each { |name| kubectl "rollout", "status", "deployment/#{name}", "-n", params[:namespace], "--timeout=5m", timeout: 320 }
    end
  end
end
