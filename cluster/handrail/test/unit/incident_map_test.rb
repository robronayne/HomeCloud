require_relative "../test_helper"
require_relative "../preview/service_maps"

class IncidentMapTest < ActiveSupport::TestCase
  test "each configured incident uses its own checks and action parameters" do
    names = ALERTS
    names.each do |name|
      item = alert(name, { "node" => "worker2", "namespace" => "apps", "name" => "example", "page" => "grafana", "ip" => "100.70.0.2" })
      response = Responses.for(item)
      assert response, name
      results = Diagnosis.new(response).results
      path, context = IncidentMap.new(item, results).layout.nodes.partition(&:key)
      assert_equal(name == "FailedLogins" ? ["100.70.0.2"] : [], context.map(&:name), name)
      assert path.all? { |node| node.key && results.key?(node.key) }, name
      assert response.checks.values.any? { |check| check.is_a?(Checks::Graph) }, name
      assert path.all? { |node| [:unknown, :loading].include?(node.state) }, name
      response.options.each do |option|
        assert_empty option.params.keys - option.action.params.map(&:name), name
      end
    end
  end

  test "the gallery covers the reviewed layouts and all response types" do
    layouts = ServiceMaps::EXAMPLES.map { |example| ServiceMaps.layout(example) }
    assert_equal %i[area link pair bridge area area area fork area area pair pair fork area bridge area
                    link link link link fork area pair area pair pair area pair], layouts.map(&:type)
    reviewed = ServiceMaps::EXAMPLES.map { |_, name, labels, _| Responses.for(alert(name, labels)).key }
    assert_equal Responses.all.map(&:key).sort, reviewed.uniq.sort
    layouts.each do |layout|
      assert layout.nodes.all? { |node| node.kind.nil? || IncidentsHelper::ICONS.key?(node.kind) }
    end
  end

  test "the VPN credential shows only the check for its target" do
    { "protonvpn" => :works, "protonvpn-vm" => :address }.each do |name, target|
      item = alert("Expiring", { "namespace" => "vpn", "name" => name })
      layout = IncidentMap.new(item, Diagnosis.new(Responses.for(item)).results).layout
      assert_equal :pair, layout.type
      assert_equal [target], layout.children.last.nodes.map(&:key)
    end
  end

  test "a failed exporter alone does not mark a host down" do
    item = alert("PiDown", { "node" => "worker2" })
    results = { answers: probe(:bad), network: probe(:bad), ssh: probe(:unknown) }
    path = IncidentMap.new(item, results)
    target = -> { path.layout.nodes.find { |n| n.key == :answers } }
    assert_equal "worker2", target.call.name
    assert_equal "Down", target.call.status
    results[:ssh] = probe(:info)
    assert_equal "Reachable", target.call.status
    results[:network] = probe(:unknown)
    results[:ssh] = probe(:unknown)
    assert_equal "No metrics", target.call.status
  end

  test "a Pi that does not answer a ping does not make the network look down" do
    lan = ->(results) { IncidentMap.new(alert("PiDown", { "node" => "postgres" }), results).layout.title.then { |node| [node.name, node.state, node.status] } }
    assert_equal ["Home LAN", :ok, "Works"], lan.(network: probe(:bad), others: probe(:ok))
    assert_equal ["Home LAN", :ok, "Works"], lan.(network: probe(:ok), others: probe(:ok))
    assert_equal ["Home LAN", :bad, "Check switch"], lan.(network: probe(:bad), others: probe(:bad))
    assert_equal ["Home LAN", :unknown, "Unknown"], lan.(network: probe(:unknown), others: probe(:ok))
  end

  test "the failed machine appears by name and clears when it comes back" do
    item = alert("OperatorDown")
    results = { nodes: Checks::Result.new(state: :bad, label: "Nodes", lines: ["worker1", "worker2"]) }
    map = IncidentMap.new(item, results)
    assert_equal %w[worker1 worker2], map.layout.nodes.filter_map { |n| n.name if n.state == :bad }
    results[:nodes] = probe(:ok)
    assert_empty map.layout.nodes.select { |n| n.state == :bad }
  end

  test "check results reorder the likely cause and withdraw stale remedies" do
    response = Responses.for(alert("HeartbeatNotReceived"))
    results = { last: probe(:bad), tailnet: probe(:bad), on: probe(:ok) }
    decision = IncidentDecision.new(response, results)
    assert_equal :tailnet, IncidentDecision.ranked(results, decision.primary).first.first
    assert_equal Actions::RestartService, decision.option.action
    results[:tailnet] = probe(:ok)
    assert_equal Actions::UpdateVm, IncidentDecision.new(response, results).option.action
    results[:last] = probe(:ok)
    assert_nil IncidentDecision.new(response, results).option
    results[:tailnet] = probe(:bad)
    results[:on] = probe(:bad)
    assert_nil IncidentDecision.new(response, results).option
    results[:on] = probe(:loading)
    assert_nil IncidentDecision.new(response, results).option
  end

  test "separate failures allow only their own targeted fixes" do
    item = alert("FailedLogins", { "page" => "grafana", "ip" => "100.70.0.2" })
    results = { got_in: probe(:bad), device: probe(:ok), requests: probe(:info).with(lines: ["POST /login"]) }
    decision = IncidentDecision.new(Responses.for(item), results)
    assert_equal Actions::NewPassword, decision.authorize!("new_password", "got_in").action
    assert_equal "100.70.0.2", decision.authorize!("sign_out_device", "requests").params[:address]
    assert_raises(Actions::Base::Invalid) { decision.authorize!("sign_out_device", "got_in") }
    results[:device] = probe(:unknown)
    assert_equal [:got_in], IncidentDecision.new(Responses.for(item), results).fixes.keys
  end

  private

  def probe(state) = Checks::Result.new(label: "probe", state:)
end
