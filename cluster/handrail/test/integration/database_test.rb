require_relative "../test_helper"

# With the real tables, made from the same files that Ansible uses, and the same user
class DatabaseTest < ActionDispatch::IntegrationTest
  TOKEN = { "Authorization" => "Bearer #{ENV.fetch('HANDRAIL_WEBHOOK_TOKEN')}" }.freeze

  setup do
    admin = PG.connect(ENV.fetch("ADMIN_DATABASE_URL"))
    admin.exec("TRUNCATE handrail.alerts, handrail.commands RESTART IDENTITY")
    admin.close
    post "/login", params: { password: ENV.fetch("HANDRAIL_PASSWORD") }
  end

  def webhook(*alerts, status: "firing")
    post "/hooks/alertmanager", params: { alerts: alerts.map { |alert| alert.except(:status).merge(status:, endsAt: status == "resolved" ? Time.current.iso8601(3) : "0001-01-01T00:00:00Z") } }.to_json, headers: TOKEN
  end

  test "an alert is remembered once, and when it is over" do
    alert = raw_alert("DiskMissing", { node: "master" }, starts_at: 1.hour.ago)
    2.times { webhook(alert) }
    webhook(raw_alert("Watchdog", fingerprint: "dd"))
    assert_response :success
    assert_equal ["DiskMissing"], SeenAlert.pluck(:name)
    assert_nil SeenAlert.first.ends_at
    webhook(alert, status: "resolved")
    assert SeenAlert.first.ends_at
    assert_equal 1, SeenAlert.count
    get "/alerts/abc123" # The message on the phone still opens
    assert_select "h1", "A title"
  end

  test "the X on a resolved alert removes it from the list, and keeps its history" do
    raw = raw_alert("DiskMissing", { node: "master" }, starts_at: 1.hour.ago)
    alerts_are([])
    webhook(raw)
    webhook(raw, status: "resolved")
    get "/?filter=closed"
    occurrence = css_select("form.dismiss input[name=occurrence]").first["value"]
    post "/alerts/abc123/close", params: { occurrence: }
    assert_redirected_to "/?filter=closed"
    follow_redirect!
    assert_select ".inbox-row", 0
    assert_equal 1, SeenAlert.count
    webhook(raw_alert("DiskMissing", { node: "master" }, starts_at: 1.minute.ago), status: "resolved")
    get "/?filter=closed"
    assert_select ".inbox-row", 1
  end

  test "the tab counts every resolved alert, also those that do not fit in the list" do
    22.times { |i| webhook(raw_alert("DiskMissing", { node: "master" }, fingerprint: "f#{i}", starts_at: 1.hour.ago), status: "resolved") }
    get "/?filter=closed"
    assert_equal %w[0 0 22], css_select(".filters a span").map(&:text)
    assert_select ".inbox-row", 20
    assert_select ".close-all span", "The latest 20 of 22"
    occurrence = css_select("form.dismiss input[name=occurrence]").first["value"]
    fingerprint = css_select("form.dismiss").first["action"][%r{alerts/(\w+)/}, 1]
    post "/alerts/#{fingerprint}/close", params: { occurrence: }
    follow_redirect!
    assert_equal %w[0 0 21], css_select(".filters a span").map(&:text)
  end

  test "close all removes every resolved alert that the page knew about, and no other" do
    22.times { |i| webhook(raw_alert("DiskMissing", { node: "master" }, fingerprint: "f#{i}", starts_at: 1.hour.ago), status: "resolved") }
    webhook(raw_alert("PatchFailed", { node: "worker3" }, fingerprint: "aa"))
    get "/?filter=closed"
    assert_select ".close-all form[data-turbo-confirm='Close all 22 resolved alerts?']"
    time = css_select(".close-all input[name=until]").first["value"]
    travel(1.minute) { webhook(raw_alert("PiDown", { node: "worker1" }, fingerprint: "bb"), status: "resolved") }
    post "/alerts/close", params: { until: time }
    assert_equal "22 alerts closed.", flash[:notice]
    follow_redirect!
    assert_equal ["bb"], SeenAlert.where(closed_at: nil).where.not(ends_at: nil).pluck(:fingerprint)
    assert_nil SeenAlert.find_by(fingerprint: "aa").closed_at
    assert_select ".inbox-row", 1
    post "/alerts/close", params: { until: "x" }
    assert_equal "The list has changed. Nothing was closed.", flash[:alert]
    get "/"
    assert_select ".close-all", 0
  end

  test "a closed alert that still fires is silenced again after Alertmanager forgot it, until it is over" do
    raw = raw_alert("PatchFailed", { node: "worker3" })
    watchdog = raw_alert("Watchdog", fingerprint: "dd")
    api = "#{url(:alertmanager)}/api/v2/silences"
    webhook(raw)
    silence = stub_request(:post, api).to_return(json(silenceID: "s1"))
    AlertClosure.create(Alertmanager.tap { alerts_are([raw]) }.alerts.first)
    assert SeenAlert.sole.closed_at
    assert_requested silence, times: 1

    stub_request(:get, api).to_return(json([]))
    alerts_are([raw, watchdog])
    AlertClosure.sweep
    assert_requested silence, times: 2

    alerts_are([watchdog])
    AlertClosure.sweep
    assert_nil SeenAlert.sole.ends_at
    travel(AlertClosure::GRACE + 1.minute) { AlertClosure.sweep }
    assert SeenAlert.sole.ends_at
    alerts_are([raw, watchdog])
    AlertClosure.sweep
    assert_requested silence, times: 2
  end

  test "a closed alert stays closed when a deploy changes its priority, and no other alert is closed with it" do
    before = raw_alert("PatchFailed", { node: "worker3" }, starts_at: 2.hours.ago)
    after = raw_alert("PatchFailed", { node: "worker3", priority: "P2" }, fingerprint: "def456", starts_at: 1.minute.ago)
    other = raw_alert("PatchFailed", { node: "worker1", priority: "P2" }, fingerprint: "aa", starts_at: 1.minute.ago)
    watchdog = raw_alert("Watchdog", fingerprint: "dd")
    api = "#{url(:alertmanager)}/api/v2/silences"
    webhook(before)
    alerts_are([before])
    silence = stub_request(:post, api).to_return(json(silenceID: "s1"))
    AlertClosure.create(Alertmanager.alerts.first)

    webhook(after, other) # Alertmanager restarted, and forgot the silence
    alerts_are([after, other, watchdog])
    AlertClosure.sweep
    matchers = { "alertname" => "PatchFailed", "node" => "worker3" }
    assert_requested(silence.with { |request| JSON.parse(request.body)["matchers"].to_h { |row| row.values_at("name", "value") } == matchers }, times: 2)
    assert SeenAlert.find_by(fingerprint: "def456").closed_at
    assert_nil SeenAlert.find_by(fingerprint: "aa").closed_at

    # One from an older version of Handrail, which named the severity, does not match a changed one
    old = { id: "s1", createdBy: "handrail", comment: AlertClosure::COMMENT, status: { state: "active" } }
    rows = ->(labels) { labels.map { |name, value| { name:, value:, isRegex: false, isEqual: true } } }
    stub_request(:get, api).to_return(json([old.merge(matchers: rows.call(matchers.merge("severity" => "critical")))]))
    AlertClosure.sweep
    assert_requested silence, times: 3
    stub_request(:get, api).to_return(json([old.merge(matchers: rows.call(matchers))]))
    AlertClosure.sweep
    assert_requested silence, times: 3

    stub_request(:get, api).to_return(json([]))
    alerts_are([other, watchdog])
    AlertClosure.sweep
    travel(AlertClosure::GRACE + 1.minute) { AlertClosure.sweep }
    assert_equal ["aa"], SeenAlert.where(ends_at: nil).pluck(:fingerprint)
  end

  test "an alert that is marked as resolved stays under Resolved, also while it still fires" do
    raw = raw_alert("SuspiciousActivity", { rule_name: "A rule" }, starts_at: 2.hours.ago)
    labels = raw[:labels].map { |name, value| { name:, value:, isRegex: false, isEqual: true } }
    api = "#{url(:alertmanager)}/api/v2/silences"
    webhook(raw)
    alerts_are([raw])
    silence = stub_request(:post, api).to_return(json(silenceID: "s1"))
    post "/alerts/abc123/resolve", params: { occurrence: Time.iso8601(raw[:startsAt]).iso8601(6) }
    assert_redirected_to "/?filter=closed"
    assert_requested silence, times: 1

    quiet = raw.merge(status: { state: "suppressed", silencedBy: ["s1"] })
    stub_request(:get, api).to_return(json([{ id: "s1", createdBy: "handrail", comment: AlertClosure::COMMENT, status: { state: "active" }, matchers: labels }]))
    alerts_are([quiet, raw_alert("Watchdog", fingerprint: "dd")])
    webhook(raw) # Alertmanager restarted, and sent it once more
    AlertClosure.sweep
    get "/?filter=closed"
    assert_equal %w[0 0 1], css_select(".filters a span").map(&:text)
    assert_select ".inbox-row time", "less than a minute ago"
    get "/alerts/abc123"
    assert_select "p", /Resolved less than a minute ago/
    assert_select "form[action$='/resolve']", 0

    stub_request(:delete, "#{url(:alertmanager)}/api/v2/silence/s1").to_return(status: 200)
    alerts_are([raw_alert("Watchdog", fingerprint: "dd")])
    AlertClosure.sweep
    travel(AlertClosure::GRACE + 1.minute) { AlertClosure.sweep }
    assert SeenAlert.sole.ends_at
    stub_request(:get, api).to_return(json([]))
    get "/?filter=closed"
    assert_select ".inbox-row", 1
    post "/alerts/close", params: { until: css_select(".close-all input[name=until]").first["value"] }
    follow_redirect!
    assert_select ".inbox-row", 0
  end

  test "the activity chart counts every alert that was triggered, whatever is removed from the lists" do
    firing = raw_alert("SuspiciousActivity", { node: "master" }, fingerprint: "aa", starts_at: 130.minutes.ago)
    webhook(firing, raw_alert("PiHot", { node: "master" }, fingerprint: "bb", starts_at: 30.minutes.ago))
    webhook(raw_alert("DiskMissing", { node: "master" }, fingerprint: "cc", starts_at: 20.minutes.ago),
            raw_alert("DiskMissing", { node: "worker1" }, fingerprint: "dd", starts_at: 5.hours.ago - 1.minute), status: "resolved")
    chart = -> { get("/") && JSON.parse(css_select("[data-activity]").first["data-activity"]) }
    alerts_are([firing])
    before = chart.call
    assert_equal [1, 0, 0, 1, 0, 2], before.last(6)
    assert_select ".activity-count strong", "4"

    stub_request(:post, "#{url(:alertmanager)}/api/v2/silences").to_return(json(silenceID: "s1"))
    post "/alerts/aa/resolve", params: { occurrence: Time.iso8601(firing[:startsAt]).iso8601(6) }
    alerts_are([])
    assert_equal before, chart.call
    AlertClosure.remove_all(Time.current)
    assert_equal 0, SeenAlert.resolved.count
    assert_equal before, chart.call
    assert_equal 4, SeenAlert.count
  end

  test "a diagnosed incident records the exact command" do
    raw = raw_alert("PiOutOfService", { node: "worker2" })
    alerts_are([raw])
    webhook(raw)
    diagnosis = Object.new
    diagnosis.define_singleton_method(:refresh) { self }
    diagnosis.define_singleton_method(:results) { { ready: Checks::Result.new(state: :ok, label: "Node"), open: Checks::Result.new(state: :waiting, label: "Scheduling") } }
    replace(Diagnosis, :for) { |_| diagnosis }
    shell_answers { "node/worker2 uncordoned\n" }
    kubernetes_has("/api/v1/nodes/worker2", object("worker2", ready: true))
    post "/alerts/abc123/commands", params: { key: "uncordon", occurrence: Time.iso8601(raw[:startsAt]).iso8601(6), check: "open", with: { node: "worker2" } }
    assert_response :success
    50.times { CommandRecord.where(state: "done").none? ? sleep(0.02) : break }
    record = CommandRecord.last
    assert_equal ["done", { "node" => "worker2" }], [record.state, record.params]
    assert_equal %w[done done], record.steps.map(&:state)

    stub_request(:get, /.*/).to_timeout
    get "/runs"
    assert_select ".changes details", 0
    assert_no_match(/A title|Alertmanager/, response.body)
  end

  test "the metrics say that the database answers" do
    get "/metrics"
    assert_match(/^handrail_database_up 1$/, response.body)
  end

  test "a command that a restart cut off does not stay running" do
    CommandRecord.create!(id: SecureRandom.uuid, action: "restart_pi", title: "x", state: "running", started_at: 1.minute.ago)
    Commands.forget_unfinished
    assert_equal ["interrupted", 0], [CommandRecord.last.state, CommandRecord.where(state: "running").count]
    get "/commands/#{CommandRecord.last.id}"
    assert_select ".error", /restarted meanwhile/
  end

  test "it knows how long a button usually takes" do
    [4, 8, 60].each { |seconds| CommandRecord.create!(id: SecureRandom.uuid, action: "deploy_now", title: "x", state: "done", started_at: 1.day.ago, finished_at: 1.day.ago + seconds) }
    assert_equal 8, CommandRecord.usual_seconds("deploy_now")
  end

  test "a command that ended while the database was away is saved once it is back" do
    command = Command.new(action: Actions.find!("restart_pi"), params: { machine: "postgres" }, dry: false, by: "test", incident: nil, alert: nil)
    replace(CommandRecord, :upsert) { |*| raise ActiveRecord::ConnectionNotEstablished }
    command.finish("done")
    Commands.save(command)
    @replaced.pop.then { |target, name, original| target.define_singleton_method(name, original) }
    assert_equal 0, CommandRecord.count
    Clock.extra += Database::PAUSE + 1
    get "/metrics"
    assert_equal ["restart_pi", "done"], CommandRecord.sole.then { |record| [record.action, record.state] }
  end

  test "the user can delete nothing" do
    assert_raises(ActiveRecord::StatementInvalid) { ApplicationRecord.connection.execute("DELETE FROM commands") }
    assert_raises(ActiveRecord::StatementInvalid) { ApplicationRecord.connection.execute("CREATE TABLE handrail.x (id int)") }
  end

  test "it goes on when the database stops answering, and comes back" do
    replace(ApplicationRecord, :connection) { raise ActiveRecord::ConnectionNotEstablished }
    assert_not Database.up?
    get "/settings"
    assert_response :success
    @replaced.pop.then { |target, name, original| target.define_singleton_method(name, original) }
    assert_not Database.up?, "It waits a while before it asks again"
    Clock.extra += Database::PAUSE + 1
    assert Database.up?
  end
end
