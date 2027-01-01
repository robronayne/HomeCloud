module Checks
  # Asks Kubernetes itself. Prometheus says it up to a minute later, and would offer the button again
  class Schedulable < Base
    def initialize(node, label: "Scheduling on #{node}")
      @node = node
      @label = label
    end

    def look
      ::Kubernetes.get(:node, @node).dig("spec", "unschedulable") ? waiting("The node is cordoned. Existing pods stay in place.") : ok("Kubernetes reports that the node is schedulable (spec.unschedulable is false or unset).")
    end
  end
end
