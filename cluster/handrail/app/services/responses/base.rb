# One kind of incident: what to look at by itself, what that means, and what can be done about it.
#
#   class PiHot < Base
#     title "A Pi is too hot"
#     alerts "PiHot"
#     check(:now) { Checks::Metric.new("...", label: "It has cooled down", wrong: :bad) }
#     cause(:now, try: :restart_pi, guide: :disk) { "It got hot after ..." if bad?(:now) && ok?(:other) }
#     option :restart_pi, machine: :node
#   end
#
# The checks only read. They all start when the page opens, and each is shown as soon as it answers. The
# first cause whose block returns a text is what the page says, and its check is shown first. "node" and the
# like are labels of the alert. A "guide" is a key of Guide::ALL, or a method that returns one, for what has
# to be done by hand.
module Responses
  class Base
    Option = Data.define(:key, :values, :condition)
    Cause = Data.define(:check, :try, :guide, :text)
    Verdict = Data.define(:text, :try, :guide, :check)

    class << self
      def key = name.demodulize.underscore
      def title(text = nil) = text ? @title = text : @title
      def alerts(*names) = names.any? ? @alerts = names : @alerts
      # For the page that lists them all
      def about(text = nil) = text ? @about = text : @about
      def checks = @checks ||= {}
      def causes = @causes ||= []
      def options = @options ||= []

      def check(name, &block) = checks[name] = block
      def cause(check = nil, try: [], guide: nil, &text) = causes << Cause.new(check:, try: Array(try), guide:, text:)
      # A symbol is a label or a method, and any other value is itself. What is missing is asked on the page
      def option(key, **values, &condition) = options << Option.new(key:, values:, condition:)
    end

    attr_reader :alert

    def initialize(alert)
      @alert = alert
      @labels = Labels.new(alert)
    end

    delegate :key, :title, to: :class

    # Labels can come from log lines that anyone can cause, so only harmless characters are left
    def label(name) = alert&.labels&.key?(name.to_s) ? @labels[name] : nil
    def node = alert&.machine
    %i[namespace name page ip].each { |name| define_method(name) { label(name) } }
    # Only the Pis that run Kubernetes
    def kubernetes_node = (node if Settings.nodes.include?(node))
    def valid_namespace? = Checks::Kubectl.valid_namespace?(namespace)
    def worker = (node if (Settings.nodes - ["master"]).include?(node))
    def on(machine = node) = %(instance=~"#{machine}:.*")

    def checks
      @checks ||= self.class.checks.filter_map do |name, block|
        check = instance_exec(&block)
        check&.alert = alert
        [name, check] if check
      end.to_h
    end

    # Candidates for the incident. IncidentDecision only exposes a matched remedy.
    def options
      self.class.options.filter_map do |option|
        next if option.condition && !instance_exec(&option.condition)

        values = option.values.transform_values { |value| value.is_a?(Symbol) ? send(value) : value }.compact
        Button.new(action: Actions.find!(option.key), params: values)
      end
    end

    # Additional check-specific remedies only for independent failures. The
    # primary cause takes precedence over these for the same check.
    def independent_fixes = {}

    # results: the name of each check, and what it said
    def verdict(results)
      @results = results
      self.class.causes.each do |cause|
        text = instance_exec(&cause.text)
        next unless text

        keys = Array(cause.check)
        check = keys.find { |key| bad?(key) } || keys.first
        return Verdict.new(text:, try: cause.try, guide: Guide.find(respond_to?(cause.guide.to_s) ? public_send(cause.guide) : cause.guide), check:)
      end
      silent = results.values.select { |result| result.state == :unknown }
      return Verdict.new(text: "Cause undetermined. Missing results for #{silent.map(&:label).join(', ')}.", try: [], guide: nil, check: nil) if silent.any?

      Verdict.new(text: "No clear cause found. Review the check results below.", try: [], guide: nil, check: nil)
    end

    private

    def state(name) = @results[name]&.state
    def ok?(name) = state(name) == :ok
    def bad?(name) = state(name) == :bad
    def unknown?(name) = state(name) == :unknown
    # In what it says, in the text or in a line
    def says?(name, pattern) = @results[name].then { |result| result && [result.text, *result.lines].compact.any? { |line| line.match?(pattern) } }

    # Checks that several responses have
    def answers = Checks::Metric.new(%(up{job="raspberry-pi-nodes", #{on}}), label: "Metrics from #{node}", pass: "Prometheus successfully scraped node_exporter on #{node}.", otherwise: "Failing", wrong: :bad)
    def power = Checks::Metric.new(%(max_over_time(node_hwmon_in_lcrit_alarm_volts{#{on}}[6h]) == bool 0), label: "Supply voltage", pass: "No undervoltage alarm was recorded in the last six hours.", otherwise: "Undervoltage detected", wrong: :bad)
    def temperature(hours: 6) = Checks::Graph.new(%(max(node_thermal_zone_temp{#{on}})), label: "Temperature, hottest sensor", unit: "°C", hours:)
    def memory = Checks::Graph.new(%(100 * (1 - node_memory_MemAvailable_bytes{#{on}} / node_memory_MemTotal_bytes{#{on}})), label: "Memory in use", unit: "%", hours: 6)
    def kernel(hours: 24) = Checks::Log.new(%({service="kernel", node="#{node}"}), label: "Kernel log of #{node}, last #{hours} h", hours:, limit: 15)
    def only_copies = Checks::Volumes.new(node)
    def health = Checks::Machine.new(node, "health", label: "Load, memory, disk space and failed services on #{node}, over SSH")
  end
end
