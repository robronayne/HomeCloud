# One button. A subclass says what it is called, what it asks for, and what it does step by step:
#
#   class Uncordon < Base
#     group "Pis"
#     title "Uncordon a node"
#     button "Uncordon %{node}"
#     about "Enables Kubernetes scheduling on this node"
#     param :node, "Pi", -> { Settings.nodes }
#     step "Tell Kubernetes" do
#       kubectl "uncordon", params[:node]
#     end
#   end
#
# A value that is not in the list of its param is refused, whoever sends it.
module Actions
  class Base
    include Ssh

    Param = Data.define(:name, :label, :options, :secret, :hint) do
      # Typed or pasted, and not chosen
      def typed? = options.is_a?(Regexp)
    end
    StepDefinition = Data.define(:label, :work)
    Invalid = Class.new(StandardError)
    # "details" says what it waited for when the time was over, for the log
    class Stop < StandardError
      attr_reader :details

      def initialize(message = nil, **details)
        super(message)
        @details = details
      end
    end

    class << self
      def key = name.demodulize.underscore
      def params = @params ||= []
      def steps = @steps ||= []
      def careful_reason = @careful

      def group(text = nil) = text ? @group = text : @group
      def title(text = nil) = text ? @title = text : @title
      # The same with its target in it, for when that is known
      def button(text) = @button = text
      def about(text = nil) = text ? @about = text : @about
      # Show the impact next to the action
      def careful(reason) = @careful = reason
      # Most results are seen by Prometheus, which looks once a minute. Until then the old trouble still shows, and
      # a button for it would repeat what was just done. Not where the checks ask the thing itself
      def settle = @settle || 90
      def settles_at_once = @settle = 0
      # "options" is a list to choose from, or a pattern for something that is typed. A secret one is
      # never shown, logged or saved, and "clean" picks it out of what was pasted
      def param(name, label, options, secret: false, hint: nil) = params << Param.new(name:, label:, options:, secret:, hint:)
      def secrets = params.select(&:secret).map(&:name)
      # Checks and graphs to show beside the command, from the values that were chosen
      def evidence(&block) = @evidence = block
      def evidence_for(values) = @evidence ? Array(@evidence.call(values)).compact : []
      def step(label, &work) = steps << StepDefinition.new(label:, work:)

      def title_for(values)
        shown = params.reject(&:secret).filter_map { |param| values[param.name].presence }
        return format(@button, values) if @button && shown.size == params.size

        shown.any? ? "#{title}: #{shown.join(', ')}" : title
      end

      # Only what this action knows, and only values from its lists
      def check(values)
        params.to_h do |param|
          value = values[param.name].to_s
          raise Invalid, "Choose: #{param.label}" if value.empty?
          value = value.strip if param.secret
          raise Invalid, param.secret ? "#{param.label} does not look right. #{param.hint}" : "#{param.label} cannot be #{value.truncate(60).inspect}" unless allowed?(param, value)

          [param.name, value]
        end
      end

      # Whether what is already known of the values is in the lists, so that no button is shown that is always refused.
      # A list can come from Kubernetes, and the page asks every second
      def accepts?(values)
        Rails.cache.fetch(["accepts", key, values], expires_in: 1.minute) do
          params.all? { |param| !values.key?(param.name) || allowed?(param, values[param.name].to_s) }
        end
      rescue Unavailable
        false
      end

      private

      def allowed?(param, value)
        options = param.options.is_a?(Regexp) ? param.options : param.options.call
        options.is_a?(Regexp) ? value.match?(options) : options.map { |option| Array(option).last }.include?(value)
      end
    end

    delegate :params, :dry, to: :@command

    def initialize(command)
      @command = command
    end

    def perform
      self.class.steps.each_with_index do |definition, index|
        @command.step(index) { instance_exec(&definition.work) }
      end
    end

    private

    def say(text)
      @command.note(text)
      @command.add(text)
    end

    def note(text) = @command.note(text)
    def secret(name) = @command.given[name]

    # fix(:restart_pi, machine: "worker1") for what to press next
    def conclude(text, *fixes)
      @command.conclude(text, fixes.compact)
      say text
    end

    def fix(key, **values) = Responses::Button.new(action: Actions.find!(key), params: values)
    def stop!(text, **details) = raise(Stop.new(text, **details))

    def kubectl(*arguments, **options) = run("kubectl", *arguments, **options)

    def on_machine(name, request, **options) = run(*ssh(name, request), show: "ssh #{name} #{request}", **options)

    def answers?(machine)
      Events.with(expected: true) { on_machine(machine, "boot-id", quiet: true, timeout: 12).present? }
    rescue Shell::Failed
      false
    end

    # No alerts about a machine while it is being worked on. Kubernetes may be what does not work
    def quiet(machine, duration, reason)
      kubectl "delete", "maintenancewindow", "handrail-#{machine}", "--ignore-not-found"
      kubectl "create", "-f", "-", stdin: StartMaintenance.manifest(machine, duration, reason)
    rescue Shell::Failed => error
      say "Could not: #{error.message.lines.first&.strip}"
    end

    # Copies the newest value from Vaultwarden, and waits until it is there
    def sync_secret(secret)
      namespace, name = secret.split("/")
      before = Kubernetes.get(:externalsecret, name, namespace:).dig("status", "refreshTime") unless dry
      kubectl "annotate", "externalsecret", name, "-n", namespace, "force-sync=#{Time.now.to_i}", "--overwrite"
      wait_until("The ExternalSecret did not refresh", timeout: 120) do
        current = Kubernetes.get(:externalsecret, name, namespace:)
        ready = Kubernetes.condition(current, "Ready")
        note(ready&.fetch("message", nil))
        current.dig("status", "refreshTime") != before && ready&.fetch("status", nil) == "True"
      end
    end

    def run(*argv, show: argv.join(" "), quiet: false, **options)
      @command.prompt(show) unless quiet
      return "" if dry

      Events.with(quiet:) do
        Shell.run(*argv, **options) do |line|
          next if quiet

          line.start_with?("\x1e") ? @command.prompt(line.delete_prefix("\x1e").strip) : @command.add(line)
        end
      end
    end

    # Asks again and again, until the block returns something. In a drill it does not wait
    def wait_until(what, timeout:, every: 3)
      return if dry

      deadline = Database.monotonic + timeout
      last = nil
      loop do
        result = begin
          # Each failure on the way is normal. Only a new one gets a line
          Events.with(expected: true) { yield }
        rescue Unavailable, Shell::Failed => error
          note(error.message)
          Events.info("step.waiting", "Not yet: #{error.message}", **error.details) if error.message != last&.message
          last = error
          nil
        end
        return result if result

        if Database.monotonic > deadline
          stop!("Timed out after #{(timeout / 60.0).ceil} minutes. #{what.upcase_first}", failed_at: "handrail", **last&.details.to_h,
                reason: "timeout while waiting", last_problem: last&.message)
        end

        sleep(every)
      end
    end
  end
end
