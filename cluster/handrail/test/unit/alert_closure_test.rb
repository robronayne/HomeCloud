require_relative "../test_helper"

class AlertClosureTest < ActionDispatch::IntegrationTest
  setup do
    @raw = raw_alert("PatchingStopped", priority: "P2")
    @api = "#{url(:alertmanager)}/api/v2/silences"
    @values = { occurrence: Time.iso8601(@raw[:startsAt]).iso8601(6) }
    @results = { patching: result(:bad), services: result(:bad), open: result(:ok), log: result(:info) }
    diagnosis = Object.new
    diagnosis.define_singleton_method(:refresh) { self }
    diagnosis.define_singleton_method(:results) { @results }
    diagnosis.instance_variable_set(:@results, @results)
    replace(Diagnosis, :for) { |_| diagnosis }
    alerts_are([@raw])
    silences_are
    post "/login", params: { password: ENV.fetch("HANDRAIL_PASSWORD") }
  end

  test "an open alert can be snoozed and not closed" do
    get "/"
    assert_select ".inbox-row .snooze-open"
    assert_select "form.dismiss", 0
    post "/alerts/abc123/close", params: @values
    assert_redirected_to "/"
    assert_equal "This incident is open. Snooze it first.", flash[:alert]
    assert_not_requested :post, @api
  end

  test "its page offers a snooze when no button can fix it, and never to close it" do
    get "/alerts/abc123"
    assert_select "button[aria-controls=snooze-abc123]", "Snooze"
    assert_select "dialog#snooze-abc123 form[action='/alerts/abc123/snooze']"
    assert_select "form[action$='/close']", 0

    snoozed
    get "/alerts/abc123"
    assert_select "button[aria-controls=snooze-abc123]", 0
    assert_select "p.quiet", /notifications are snoozed/
    assert_select "form[action$='/close']", 0
  end

  test "without a button that can fix it, another one marks it as resolved" do
    get "/alerts/abc123"
    assert_select "form[action='/alerts/abc123/resolve'] button.button", "Mark as resolved"
    assert_select "form[action='/alerts/abc123/resolve'] input[name=occurrence][value='#{@values[:occurrence]}']"
    snoozed
    get "/alerts/abc123"
    assert_select "form[action$='/resolve']", 0
  end

  test "nothing is marked as resolved without the database, or once it changed" do
    replace(Database, :up?) { false }
    post "/alerts/abc123/resolve", params: @values
    assert_equal "PostgreSQL is unavailable. Nothing was marked as resolved.", flash[:alert]
    post "/alerts/abc123/resolve", params: { occurrence: 1.day.ago.iso8601(6) }
    assert_equal "This incident has changed. Nothing was marked as resolved.", flash[:alert]
    replace(Database, :up?) { true }
    stub_request(:post, @api).to_timeout
    post "/alerts/abc123/resolve", params: @values
    assert_equal "Alertmanager could not confirm the change. Nothing was marked as resolved.", flash[:alert]
  end

  test "its page offers no snooze while a button can fix it" do
    @results.merge!(services: result(:ok), open: result(:waiting))
    get "/alerts/abc123"
    assert_select ".remedy button"
    assert_select "button[aria-controls=snooze-abc123]", 0
    assert_select "form[action$='/resolve']", 0
  end

  test "the X on a snoozed alert silences this alert whatever its priority, past the next monthly patching" do
    snoozed
    get "/?filter=quiet"
    assert_select ".inbox-row form.dismiss button[aria-label^=Close]"
    silence = stub_request(:post, @api).to_return(json(silenceID: "s2"))
    post "/alerts/abc123/close", params: @values
    assert_redirected_to "/?filter=quiet"
    assert_requested(silence.with do |request|
      body = JSON.parse(request.body)
      body["matchers"].pluck("name") == %w[alertname] && (Time.iso8601(body["endsAt"]) - 35.days.from_now).abs < 5
    end)
  end

  test "nothing is closed once it changed, or when Alertmanager does not answer" do
    snoozed
    post "/alerts/abc123/close", params: { occurrence: 1.day.ago.iso8601(6) }
    assert_equal "This incident has changed. Nothing was closed.", flash[:alert]
    post "/alerts/abc123/close", params: { occurrence: "older" }
    assert_equal "This incident has changed. Nothing was closed.", flash[:alert]
    stub_request(:post, @api).to_timeout
    post "/alerts/abc123/close", params: @values
    assert_equal "Alertmanager could not confirm the change. Nothing was closed.", flash[:alert]
  end

  test "a closed alert is in none of the lists, and its page still opens" do
    snoozed("s1", "s2")
    silences_are(closure("s2"))
    ["/", "/?filter=quiet", "/?filter=closed"].each do |page|
      get page
      assert_equal %w[0 0 0], css_select(".filters a span").map(&:text)
    end
    get "/alerts/abc123"
    assert_response :success

    silences_are(closure("s2").merge(comment: "Handrail notification snooze · incident"))
    get "/"
    assert_equal %w[0 1 0], css_select(".filters a span").map(&:text)
    stub_request(:get, @api).to_timeout
    get "/"
    assert_equal %w[0 1 0], css_select(".filters a span").map(&:text)
  end

  test "its silence ends once it was away for a while, so that the next one sends a message" do
    ended = stub_request(:delete, "#{url(:alertmanager)}/api/v2/silence/s2").to_return(status: 200)
    silences_are(closure("s2"))
    alerts_are([@raw, watchdog])
    sweep_twice
    assert_not_requested ended
    alerts_are([]) # Prometheus is away
    sweep_twice
    assert_not_requested ended
    alerts_are([watchdog])
    AlertClosure.sweep
    assert_not_requested ended
    travel(AlertClosure::GRACE + 1.minute) { AlertClosure.sweep }
    assert_requested ended
  end

  test "its silence stays when only the priority changes" do
    ended = stub_request(:delete, "#{url(:alertmanager)}/api/v2/silence/s2").to_return(status: 200)
    silences_are(closure("s2"))
    alerts_are([raw_alert("PatchingStopped", { severity: "critical", priority: "P1" }, fingerprint: "def456"), watchdog])
    sweep_twice
    assert_not_requested ended
  end

  test "the metrics do not need Alertmanager" do
    stub_request(:get, @api).to_timeout
    get "/metrics"
    assert_response :success
  end

  private

  def sweep_twice
    AlertClosure.sweep
    travel(AlertClosure::GRACE + 1.minute) { AlertClosure.sweep }
  end

  def snoozed(*ids) = alerts_are([@raw.merge(status: { state: "suppressed", silencedBy: ids.presence || ["s1"] })])
  def silences_are(*rows) = stub_request(:get, @api).to_return(json(rows))
  def watchdog = raw_alert("Watchdog", fingerprint: "dd")

  def closure(id)
    { id:, createdBy: "handrail", comment: AlertClosure::COMMENT, status: { state: "active" }, startsAt: 2.minutes.ago.iso8601, endsAt: 1.day.from_now.iso8601,
      matchers: @raw[:labels].map { |name, value| { name:, value:, isRegex: false, isEqual: true } } }
  end

  def result(state) = Checks::Result.new(state:, label: "x")
end
