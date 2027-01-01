module Responses
  class HandrailTrouble < Base
    title "Handrail availability alert"
    alerts "HandrailDown", "HandrailNoDatabase"
    about "Check the Handrail deployment, database connection and PostgreSQL host."

    check(:trend) { Checks::Graph.new("handrail_database_up", label: "Database connection · 1 is up") }
    check(:database) { Checks::Metric.new("handrail_database_up", label: "Handrail database connection", pass: "Handrail reported a successful database connection.", otherwise: "Failing", wrong: :bad) }
    check(:pi) { Checks::Metric.new(%(up{job="raspberry-pi-nodes", instance=~"postgres:.*"}), label: "Database host metrics", pass: "Prometheus successfully scraped node_exporter on postgres.", otherwise: "Failing", wrong: :bad) }
    check(:postgres) { Checks::Metric.new("pg_up", label: "PostgreSQL connectivity", pass: "The postgres_exporter probe connected to PostgreSQL.", otherwise: "Failing", wrong: :bad) }
    check(:health) { Checks::Machine.new("postgres", "health", label: "Load, memory, disk space and failed services on postgres, over SSH") }
    check(:kubectl) { Checks::Kubectl.new(:deployments, label: "Monitoring deployments", namespace: "monitoring") }

    cause(:database) { "Handrail reports a working database connection." if ok?(:database) }
    cause(:pi) { "Prometheus cannot scrape the postgres host. Check node_exporter and host connectivity." if bad?(:pi) }
    cause(:postgres, try: %i[restart_pi]) { "The PostgreSQL probe failed. Check the database service and host connectivity." if bad?(:postgres) }
    cause(:database, try: %i[sync_secret]) { "Handrail cannot connect to PostgreSQL. Check its network access and database credentials." if bad?(:database) }
    cause(:database) { "Prometheus has no Handrail database metric. Check the pod and scrape configuration." if unknown?(:database) }

    option :sync_secret, secret: "monitoring/handrail-database"
    option :restart_pi, machine: "postgres"
  end
end
