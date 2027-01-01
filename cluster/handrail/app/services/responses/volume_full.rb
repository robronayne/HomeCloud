module Responses
  class VolumeFull < Base
    title "Volume budget alert"
    alerts "VolumeOverLimit", "VolumeStopped", "VolumeNotMeasured"
    about "The operator monitors usage against soft and hard limits and can stop the workload at the hard limit."

    def claim = label(:claim)
    def service = "#{namespace}/#{claim}".then { |name| name if Settings[:restart].fetch(namespace.to_s.to_sym, []).include?(claim) }

    check(:budget) { Checks::Metric.new(%(homecloud_volume_used_bytes{claim="#{claim}",namespace="#{namespace}"} <= bool on (namespace,claim) homecloud_volume_soft_limit_bytes), label: "Volume budget", pass: "The measured usage of #{claim} is at or below its soft limit.", otherwise: "Above the soft limit", wrong: :bad) }
    check(:measured) { Checks::Metric.new(%(homecloud_volume_measured{namespace="#{namespace}",claim="#{claim}"}), label: "Volume measurement", pass: "The operator reported a size measurement for #{claim}.", otherwise: "Measurement failed", wrong: :bad) }
    check(:running) { Checks::Metric.new(%(homecloud_volume_stopped{namespace="#{namespace}",claim="#{claim}"} == bool 0), label: "Workload status", pass: "The operator has not stopped the workload for #{claim}.", otherwise: "Stopped", wrong: :bad) }
    check(:used) { Checks::Graph.new(%(max(homecloud_volume_used_bytes{namespace="#{namespace}",claim="#{claim}"}) / 1048576), label: "Volume usage", unit: " MB", hours: 168) }
    check(:limits) { Checks::Reading.new(%(max by (limit) (label_replace({__name__=~"homecloud_volume_(soft|hard)_limit_bytes", claim="#{claim}"}, "limit", "$1", "__name__", "homecloud_volume_(.+)_limit_bytes")) / 1048576), label: "Soft and hard limit", unit: " MB") }
    check(:log) { Checks::Log.new(%({namespace="#{namespace}", service="#{claim}"}), label: "Service log for #{claim}, last 6 h", hours: 6, limit: 12) }
    check(:kubectl) { Checks::Kubectl.new(:budgets, label: "Volume budgets in #{namespace}", namespace:) if valid_namespace? }

    cause(:running) { "The operator stopped the workload for #{claim}. Free space or adjust the volume budget in the chart." if bad?(:running) }
    cause(:measured) { "The operator could not measure the volume. Inspect the policy with kubectl describe volumebudget -n #{namespace} #{claim}." if bad?(:measured) }
    cause(:budget, try: %i[restart_service]) { "The volume exceeds its soft limit. The workload is still running. Check usage growth and the hard limit." if bad?(:budget) && ok?(:running) }

    option(:restart_service, service: :service) { service }
    option :deploy_now
  end
end
