module Responses
  class SetupIncomplete < Base
    title "HomeService configuration incomplete"
    alerts "HomeServiceIncomplete"
    about "Check the operator status, service address, monitor and dashboard entry."

    check(:trend) { Checks::Graph.new(%(homecloud_home_service_created{name="#{name}",namespace="#{namespace}"}), label: "Service created · 1 is ready", hours: 6) }
    check(:service) { Checks::Resource.new(:homeservice, name, namespace:, condition: "Ready", label: "HomeService status for #{name}") }
    check(:kuma) { Checks::Rollout.new("monitoring/uptime-kuma", label: "Uptime Kuma deployment is available") }
    check(:log) { Checks::Log.new(%({service="homecloud-operator"} |= "#{name}"), label: "Operator log lines about #{name}, last 6 h", hours: 6, limit: 10) }
    check(:kubectl) { Checks::Kubectl.new(:services, label: "HomeService resources in #{namespace}", namespace:) if valid_namespace? }

    cause(:service) { "The HomeService resource reports Ready." if ok?(:service) }
    cause(:kuma, try: %i[restart_service]) { "The Uptime Kuma deployment is unavailable. Monitor creation may be blocked." if bad?(:kuma) }
    cause(:service, try: %i[deploy_now]) { "Check the HomeService conditions and operator log for the missing resource." }

    option :restart_service, service: "monitoring/uptime-kuma"
    option :deploy_now
  end
end
