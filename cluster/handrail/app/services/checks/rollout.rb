module Checks
  class Rollout < Base
    # Longer than any of them needs to start
    PATIENCE = 3.minutes

    def initialize(service, label:)
      @namespace, @name = service.split("/")
      @label = label
    end

    def look
      deployment = ::Kubernetes.get(:deployment, @name, namespace: @namespace)
      wanted = deployment.dig("spec", "replicas")
      return bad("Scaled to 0") if wanted == 0

      status = deployment["status"] || {}
      new = status["observedGeneration"] == deployment.dig("metadata", "generation") && status["updatedReplicas"] == wanted
      return ok("Deployment #{@namespace}/#{@name} has #{wanted} of #{wanted} replicas updated and available.") if new && status["availableReplicas"] == wanted

      since = down_since(deployment)
      since && since < PATIENCE.ago ? bad("The deployment became unavailable #{ago(since)}.") : waiting("Starting")
    end

    private

    def down_since(deployment)
      available = ::Kubernetes.condition(deployment, "Available")
      Time.zone.parse(available["lastTransitionTime"].to_s) if available && available["status"] == "False"
    end
  end
end
