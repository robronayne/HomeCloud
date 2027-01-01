module Checks
  # Read-only tables complement the API checks. Only the API checks decide
  # which recovery actions are allowed. No pod logs or secrets are requested.
  class Kubectl < Base
    TABLES = {
      nodes: %w[nodes], pods: %w[pods -A], agents: %w[daemonsets -A],
      certificates: %w[certificates], budgets: %w[volumebudgets], vpn: %w[vpnegresses],
      backups: %w[cronjobs,jobs], services: %w[homeservices], deployments: %w[deployments]
    }.freeze

    def self.valid_namespace?(namespace) = namespace&.match?(/\A[a-z0-9][a-z0-9-]*\z/)

    def initialize(table, label:, namespace: nil, node: nil)
      @label = label
      @command = ["kubectl", "get", *TABLES.fetch(table)]
      if namespace
        raise ArgumentError unless self.class.valid_namespace?(namespace)

        @command.push("-n", namespace)
      end
      if node
        raise ArgumentError unless Settings.nodes.include?(node)

        @command.push("--field-selector", "spec.nodeName=#{node}")
      end
      @command.push("-o", "wide")
    end

    def fresh = 30

    def look
      lines = Shell.run(*@command, timeout: 12).lines.map(&:chomp)
      info(nil, lines:, transcript: display(lines))
    rescue Shell::Failed => error
      lines = error.message.lines.map(&:chomp)
      unknown("Kubernetes query failed.", lines:, transcript: display(lines))
    end

    private

    def display(lines) = ["$ #{@command.join(' ')}", *lines].join("\n")
  end
end
