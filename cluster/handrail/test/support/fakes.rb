# Waiting moves this clock forward, and takes no time
module Clock
  @extra = 0
  class << self
    attr_accessor :extra
  end
end
Database.define_singleton_method(:monotonic) { Process.clock_gettime(Process::CLOCK_MONOTONIC) + Clock.extra }
Actions::Base.define_method(:sleep) { |seconds| Clock.extra += seconds }

# Every alert there is. The tests run in the repository
ALERTS = %w[prometheus/files/alerts.yaml loki/files/rules.yaml].flat_map do |file|
  YAML.safe_load_file(File.expand_path("../../../helm/#{file}", __dir__))["groups"].flat_map { |group| group["rules"].filter_map { |rule| rule["alert"] } }
end.uniq - Alertmanager::HIDDEN

# Stands in for what Handrail asks and runs. No test in unit/ reaches the network or a database
module Fakes

  def url(name) = Settings.url(name)
  def json(body) = { body: body.to_json, headers: { "Content-Type" => "application/json" } }

  def no_alerts = alerts_are([])

  def alerts_are(list)
    stub_request(:get, "#{url(:alertmanager)}/api/v2/alerts").to_return(json(list))
  end

  def raw_alert(name, labels = {}, fingerprint: "abc123", title: "A title", state: "active", starts_at: 10.minutes.ago, **more)
    { fingerprint:, labels: { alertname: name, severity: "warning" }.merge(labels, more), annotations: { title:, message: "A message" },
      startsAt: starts_at.utc.iso8601(3), status: { state: } }
  end

  def alert(name, labels = {}, **) = Alert.from_alertmanager(raw_alert(name, labels, **).deep_stringify_keys)

  # prometheus_says(1), or with labels: prometheus_says([{node: "master"}, 0])
  def prometheus_says(*rows)
    rows = rows.map { |row| row.is_a?(Array) ? row : [{}, row] }
    stub_request(:get, %r{\A#{url(:prometheus)}/api/v1/query}).to_return(json(data: { result: rows.map { |labels, value| { metric: labels, value: [0, value.to_s] } } }))
  end

  # Different answers for different queries: prometheus_answers(/avail/ => 10, /size/ => nil). nil is no answer
  def prometheus_answers(answers)
    stub_request(:get, %r{\A#{url(:prometheus)}/api/v1/query}).to_return do |request|
      query = Rack::Utils.parse_query(request.uri.query)["query"]
      value = answers.find { |pattern, _| query.match?(pattern) }&.last
      json(data: { result: value.nil? ? [] : [{ metric: {}, value: [0, value.to_s] }] })
    end
  end

  def loki_says(*lines)
    values = lines.map { |time, text| [(time.to_i * 1_000_000_000).to_s, text] }
    stub_request(:get, %r{\A#{url(:loki)}/loki/api/v1/query_range}).to_return(json(data: { result: [{ values: }] }))
  end

  def kubernetes_has(path, *answers)
    stub_request(:get, "#{url(:kubernetes)}#{path}").to_return(*answers.map { |answer| json(answer) })
  end

  # Every deployment has one pod, unless a test says something else
  def deployments_run
    stub_request(:get, %r{\A#{url(:kubernetes)}/apis/apps/v1/namespaces/[^/]+/deployments/[^/]+\z}).to_return(json(object("any", spec: { replicas: 1 })))
  end

  def object(name, namespace: nil, status: {}, spec: {}, ready: nil, **metadata)
    status = status.merge(conditions: [{ type: "Ready", status: ready ? "True" : "False", message: "because" }]) unless ready.nil?
    { metadata: { name:, namespace:, **metadata }.compact, spec:, status: }
  end

  # Records what would run, and answers with the block
  def shell_answers(&answer)
    ran = []
    replace(Shell, :run) do |*argv, **options, &line|
      ran << [argv.map(&:to_s), options]
      text = answer ? answer.call(argv.map(&:to_s).join(" ")).to_s : ""
      text.each_line { |each| line&.call(each.chomp) }
      text
    end
    ran
  end

  def replace(target, name, &)
    original = target.method(name)
    target.define_singleton_method(name, &)
    (@replaced ||= []) << [target, name, original]
  end

  def after_teardown
    Array(@replaced).reverse_each { |target, name, original| target.define_singleton_method(name, original) }
    @replaced = nil
    super
  end

  # Runs an action to its end. The time it waits passes at once, see Clock
  def perform(action, params = {}, dry: false)
    command = Command.new(action:, params: action.check(params), dry:)
    Commands.perform(command)
    command
  end
end
