module Checks
  # local-path keeps the only copy of a volume on the card of one Pi
  class Volumes < Base
    def initialize(node, label: "Volumes stored only on #{node}")
      @node = node
      @label = label
    end

    def look
      claims = ::Kubernetes.list(:persistentvolumeclaim).select do |claim|
        claim.dig("metadata", "annotations", "volume.kubernetes.io/selected-node") == @node
      end
      claims.empty? ? ok("No persistent volume claims specify #{@node} as their selected node.") : info(nil, lines: claims.map { |claim| claim["metadata"].values_at("namespace", "name").join("/") }.sort)
    end
  end
end
