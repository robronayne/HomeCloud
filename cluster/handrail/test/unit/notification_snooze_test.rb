require_relative "../test_helper"

class NotificationSnoozeTest < ActionDispatch::IntegrationTest
  setup do
    @raw = raw_alert("DiskMissing", node: "master")
    @values = { scope: "type", minutes: "240", occurrence: Time.iso8601(@raw[:startsAt]).iso8601(6) }
    @api = "#{url(:alertmanager)}/api/v2"
    @path = "/alerts/abc123/snooze"
    alerts_are([@raw])
    post "/login", params: { password: ENV.fetch("HANDRAIL_PASSWORD") }
  end

  test "all hosts uses exactly the alert name and the requested duration" do
    silence = stub_request(:post, "#{@api}/silences").to_return(json(silenceID: "123"))
    post @path, params: @values.merge(alertname: "Other", matchers: [])
    assert_redirected_to "/?filter=quiet"
    assert_requested(silence.with do |request|
      body = JSON.parse(request.body)
      body["matchers"] == [{ "name" => "alertname", "value" => "DiskMissing", "isEqual" => true, "isRegex" => false }] &&
        (Time.iso8601(body["endsAt"]) - Time.iso8601(body["startsAt"]) - 4.hours).abs < 2
    end)
  end

  test "one incident preserves every label and an invalid or resolved occurrence does nothing" do
    silence = stub_request(:post, "#{@api}/silences").to_return(json(silenceID: "123"))
    post @path, params: @values.merge(scope: "incident")
    assert_redirected_to "/?filter=quiet"
    assert_requested(silence.with { |req| JSON.parse(req.body)["matchers"].size == @raw[:labels].size })
    post @path, params: @values.merge(scope: "everything")
    assert_response :unprocessable_content
    post @path, params: @values.merge(minutes: "99999")
    assert_response :unprocessable_content
    post @path, params: @values.merge(occurrence: "older")
    assert_redirected_to "/"
    no_alerts
    post @path, params: @values
    assert_redirected_to "/"
    assert_requested(silence, times: 1)
  end

  test "resume cannot remove an unrelated silence or another operator's silence" do
    rule = { id: "123", createdBy: "handrail", status: { state: "active" }, comment: "Handrail notification snooze · type",
             endsAt: 1.hour.from_now.iso8601, matchers: [{ name: "alertname", value: "DiskMissing", isRegex: false }] }
    stub_request(:get, "#{@api}/silences").to_return(json([rule, rule.merge(id: "456", createdBy: "admin"),
      rule.merge(id: "777", matchers: [{ name: "alertname", value: "Other", isRegex: false }])]))
    deletion = stub_request(:delete, "#{@api}/silence/123").to_return(status: 200)
    %w[456 777 other].each do |id|
      post @path, params: @values.merge(resume: id)
      assert_response :unprocessable_content
    end
    post @path, params: @values.merge(resume: "123")
    assert_redirected_to "/"
    assert_requested deletion, times: 1
  end

  test "a suppression caused solely by inhibition is not labelled snoozed" do
    row = @raw.deep_stringify_keys.merge("status" => { "state" => "suppressed", "silencedBy" => [], "inhibitedBy" => ["other"] })
    assert_not Alert.from_alertmanager(row).silenced
    row["status"]["silencedBy"] = ["123"]
    assert Alert.from_alertmanager(row).silenced
  end
end
