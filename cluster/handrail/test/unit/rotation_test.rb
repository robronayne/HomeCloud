require_relative "../test_helper"

class RotationTest < ActionDispatch::IntegrationTest
  setup do
    post "/login", params: { password: ENV.fetch("HANDRAIL_PASSWORD") }
    @raw = raw_alert("Expiring", { namespace: "vpn", name: "protonvpn" })
    alerts_are([@raw])
    @results = { expires: :bad, known: :ok, vault: :ok, works: :ok }.transform_values { |s| Checks::Result.new(label: "Check", state: s) }
    results = @results
    diagnosis = Object.new
    diagnosis.define_singleton_method(:refresh) { self }
    diagnosis.define_singleton_method(:results) { results }
    replace(Diagnosis, :for) { |_| diagnosis }
  end

  test "manual instructions replace the form and a forged request cannot start a credential action" do
    get "/alerts/abc123"
    assert_response :success
    assert_select ".rotation", /Secure automatic rotation is unavailable/
    assert_select ".rotation a[href='#{RotationGuide::PROTON}']"
    assert_select ".rotation a[href='#{RotationGuide::VAULT}']"
    assert_select "input[type=password]", 0
    post "/alerts/abc123/commands", params: { key: "replace_vpn_key", check: "expires", occurrence: Time.iso8601(@raw[:startsAt]).iso8601(6),
                                              with: { item: "protonvpn-wireguard-cluster", key: "example" } }
    assert_response :unprocessable_content
    assert_select "#tray", /manual rotation/
    assert_empty Commands.recent
  end

  test "only HTTPS with a configured TLS writer can present a password input" do
    replace(Vault, :writer_url) { "https://writer.example.test" }
    get "/alerts/abc123"
    assert_select "input[type=password]", 0
    https!
    get "/alerts/abc123"
    assert_select "input[type=password][name='with[key]']"
    assert_select "input[value=protonvpn-wireguard-cluster]"
    @results[:expires] = Checks::Result.new(label: "Renewed", state: :ok)
    get "/alerts/abc123"
    assert_select "input[type=password]", 0
  end

  test "password generation is pinned to the known service and writer posts only to the approved item" do
    item = alert("Expiring", { namespace: "monitoring", name: "grafana-admin" })
    decision = IncidentDecision.new(Responses.for(item), @results)
    assert_equal Actions::NewPassword, decision.option.action
    assert_equal({ item: "grafana-login" }, decision.option.params)
    replace(Vault, :writer_url) { "https://writer.example.test" }
    writer = stub_request(:post, "https://writer.example.test/items/grafana-login")
      .with { |req| JSON.parse(req.body).fetch("password").match?(/\A[a-zA-Z0-9]{28}\z/) }.to_return(json({}))
    command = Command.new(action: Actions::NewPassword, params: decision.option.params)
    action = Actions::NewPassword.new(command)
    action.define_singleton_method(:sync_secret) { |_| true }
    action.perform
    assert_requested writer, times: 1
    assert_equal decision.option.params, command.to_row[:params]
    assert_raises(Unavailable) { Vault.store("other-item", password: "example") }
  end
end
