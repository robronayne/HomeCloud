module Responses
  class LogsTrouble < Base
    title "Log ingestion or retention alert"
    alerts "LogFlood", "OldLogsNotDeleted"
    about "Compare log volume by service with Loki retention status."

    def old? = alert&.name == "OldLogsNotDeleted"
    # The one that writes the most, if a button can restart it
    def loudest = @results&.dig(:who)&.lines&.first&.split(":")&.first
    def deployment = Settings[:restart].filter_map { |namespace, names| "#{namespace}/#{loudest}" if names.include?(loudest) }.first
    def container = (loudest if Settings[:vm][:containers].include?(loudest))

    check(:rate) { Checks::Graph.new(%(sum(rate(loki_distributor_bytes_received_total[10m])) * 3600 / 1048576), label: "Logs received per hour", unit: " MB", hours: 24, digits: 1) }
    check(:who) { Checks::LogVolume.new(label: "Log volume by service, last 6 h") }
    check(:loki) { Checks::Rollout.new("monitoring/loki", label: "Loki deployment is available") }
    check(:deleted) { Checks::Reading.new("max(loki_compactor_apply_retention_last_successful_run_timestamp_seconds > 0)", label: "Last successful retention run", time: true) }
    check(:errors) { Checks::Log.new(%({service="loki"} |= "level=error"), label: "Errors in the Loki log, last 6 h", hours: 6, limit: 8) }

    cause(:deleted, try: %i[restart_service]) { "Loki retention is overdue. Review the compactor log and the last successful retention run." if old? }
    cause(:who, try: %i[restart_service restart_container]) { "Review the largest log sources over the last six hours and compare them with the ingestion trend." }

    option(:restart_service, service: "monitoring/loki") { old? }
    option(:restart_service, service: :deployment) { !old? && deployment }
    option(:restart_container, container: :container) { !old? && container }
  end
end
