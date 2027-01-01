module Checks
  class Nodes < Kubectl
    def initialize(label: "Kubernetes node status") = super(:nodes, label:)
  end
end
