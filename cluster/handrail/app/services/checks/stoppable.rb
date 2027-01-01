module Checks
  # What the button that stops a namespace would stop, and what it leaves alone
  class Stoppable < Base
    def initialize(namespace, label: "Deployments that can be scaled to 0")
      @namespace = namespace
      @label = label
    end

    def look
      deployments = ::Kubernetes.list(:deployment, namespace: @namespace)
      chosen = ::Actions::StopNamespace.deployments(@namespace, deployments)
      running, off = chosen.partition { |item| item.dig("spec", "replicas") != 0 }
      others = %i[statefulset daemonset].flat_map { |kind| ::Kubernetes.list(kind, namespace: @namespace).map { |item| "#{name(item)}: Excluded (#{kind})" } }
      lines = running.map { |item| "#{name(item)}: Eligible, desired replicas = #{item.dig('spec', 'replicas') || 1}" } +
              off.map { |item| "#{name(item)}: Scaled to zero" } +
              (deployments - chosen).map { |item| "#{name(item)}: Excluded by policy" } + others
      return ok("No eligible deployment in #{@namespace} requests more than zero replicas.", lines:) if running.empty?

      info("Deployments to scale down (#{running.size}) · #{running.map { |item| name(item) }.join(', ')}", lines:)
    end

    private

    def name(item) = item.dig("metadata", "name")
  end
end
