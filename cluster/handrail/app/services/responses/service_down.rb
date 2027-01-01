module Responses
  class ServiceDown < Base
    title "Cluster service unavailable"
    alerts "OperatorDown", "SecurityServiceDown"
    about "Check the HomeCloud operator, Cilium, Falco or Kyverno deployment."

    def what = alert&.name == "OperatorDown" ? "homecloud-operator" : label(:what)

    check(:trend) { Checks::Graph.new('sum(kube_node_status_condition{condition="Ready",status="true"})', label: "Ready nodes") }
    check(:pods) { Checks::Pods.new(label: "Pod readiness") }
    check(:nodes) { Checks::Every.new(:node, label: "Node readiness") }
    check(:nodes_wide) { Checks::Nodes.new }
    check(:log) { Checks::Log.new(%({service=~"#{what}.*"}), label: "Service log for #{what}, last 6 h", hours: 6, limit: 15) }
    check(:deployed) { Checks::Every.new(:helmrelease, label: "Helm release readiness") }
    check(:kubectl) do
      case what
      when "homecloud-operator" then Checks::Kubectl.new(:deployments, namespace: "homecloud", label: "HomeCloud deployments")
      when "kyverno" then Checks::Kubectl.new(:deployments, namespace: "kyverno", label: "Kyverno deployments")
      else Checks::Kubectl.new(:agents, label: "Cluster DaemonSets")
      end
    end

    cause(:nodes, try: %i[restart_kubernetes]) { "At least one node is not Ready. Check whether it hosts #{what}." if bad?(:nodes) }
    cause(:deployed, try: %i[deploy_now]) { "A Helm release is not Ready. Review its Flux status and recent changes." if bad?(:deployed) }
    cause(:pods, try: %i[restart_service restart_kubernetes]) { "One or more pods are unavailable. Review their status and the #{what} logs." if bad?(:pods) }
    cause(:pods) { "All checked pods are Ready or completed." if ok?(:pods) }

    option(:restart_service, service: "homecloud/homecloud-operator") { what == "homecloud-operator" }
    option(:restart_service, service: "kyverno/kyverno-admission-controller") { what == "kyverno" }
    option :restart_kubernetes
    option :deploy_now
  end
end
