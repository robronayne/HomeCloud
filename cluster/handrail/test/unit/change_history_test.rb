require_relative "../test_helper"

class ChangeHistoryTest < ActionDispatch::IntegrationTest
  test "source outages keep the commit title, body and release attempts visible" do
    post "/login", params: { password: ENV.fetch("HANDRAIL_PASSWORD") }
    stub_request(:get, /.*/).to_timeout
    stub_request(:get, %r{api.github.com/repos/.*/commits}).to_return(json([{ sha: "abcdef012",
      commit: { message: "Prefer worker2\n\nReserve worker1 for failover.", committer: { date: 1.hour.ago.iso8601 } } }]))
    kubernetes_has(Kubernetes.path(:helmrelease), items: [object("pi-hole", namespace: "dns", status: {
      history: %w[failed deployed].each_with_index.map { |state, i| { status: state, chartVersion: "2", lastDeployed: (i + 1).hours.ago.iso8601 } }
    })])
    get "/runs"
    assert_response :success
    assert_select ".revision b", "Prefer worker2"
    assert_select ".revision p", "Reserve worker1 for failover."
    assert_select ".changes details", 1
    assert_select ".changes .failed"
    assert_select ".feed-note", /Partial history/
    assert_select ".changes pre", /Helm status = failed/
    assert_no_match(/Alertmanager/, response.body)
    assert_no_match(/abcdef01/, response.body)
    get "/runs?filter=failed"
    assert_select ".changes details", 1
    assert_select ".changes .failed"
  end

  test "out of window latest patch stays visible and a failure does not inherit a success time" do
    time = 1.minute.ago.to_i
    series = { "homecloud_patch_last_success_timestamp_seconds" => 7.days.ago.to_i, "homecloud_patch_success" => 0,
               "node_textfile_mtime_seconds" => time - 100 }.map do |name, value|
      Prometheus::Row.new(labels: { "__name__" => name, "instance" => "worker2:9100", "file" => "/metrics/patch.prom" }, value: [[time, value]])
    end
    replace(Prometheus, :range) { |*| [10, series] }
    history = ChangeHistory.new(ChangeSources.new.maintenance)
    assert_equal [:failed], history.events.map(&:state)
    assert_includes history.events.first.evidence, "homecloud_patch_success = 0"
    series.pop
    history = ChangeHistory.new(ChangeSources.new.maintenance)
    assert_equal [:failed], history.events.map(&:state)
    assert_includes history.events.first.evidence, "Run time unavailable"
    series.pop
    assert_empty ChangeHistory.new(ChangeSources.new.maintenance).events
  end

  test "keeps infrastructure changes and drops content jobs" do
    %w[wind-scraper-hourly swell-scraper-hourly lint].each { |name| assert_not ChangeSources.infrastructure?(name) }
    ["patching", "Update the Container Images", "database-migration"].each { |name| assert ChangeSources.infrastructure?(name) }
  end

  test "a failure stays visible after something else of its kind worked" do
    release = ->(name, state, hours) { object(name, namespace: "flux-system", status: { history: [{ status: state, chartVersion: "2", lastDeployed: hours.hours.ago.iso8601 }] }) }
    kubernetes_has(Kubernetes.path(:helmrelease), items: [release.call("grafana", "failed", 5), release.call("loki", "deployed", 1), release.call("ntfy", "deployed", 2)])
    assert_equal [["flux-system/loki", :success], ["flux-system/grafana", :failed]], ChangeHistory.new(ChangeSources.new.releases).events.map { |event| [event.title, event.state] }

    secret = lambda do |name, ready, minutes|
      { metadata: { name:, namespace: "apps" }, status: { refreshTime: minutes.minutes.ago.iso8601, conditions: [{ type: "Ready", status: ready, lastTransitionTime: 3.hours.ago.iso8601 }] } }
    end
    kubernetes_has(Kubernetes.path(:externalsecret), items: [secret.call("a", "True", 5), secret.call("b", "False", 200), secret.call("c", "True", 9)])
    assert_equal [["apps/a", :success], ["apps/b", :failed]], ChangeHistory.new(ChangeSources.new.secrets).events.map { |event| [event.title, event.state] }
  end

  test "a newer successful job replaces its failure and unrelated jobs stay separate" do
    jobs = %w[patching patching cleanup].each_with_index.map do |cron, index|
      object("#{cron}-#{index}", namespace: "vault", ownerReferences: [{ kind: "CronJob", name: cron }],
             status: { conditions: [{ status: "True", type: index.zero? ? "Failed" : "Complete", lastTransitionTime: (4 - index).minutes.ago.iso8601 }] })
    end
    kubernetes_has(Kubernetes.path(:job), items: jobs)
    rows = ChangeHistory.new(ChangeSources.new.jobs).events
    assert_equal %w[vault/cleanup vault/patching], rows.map(&:title)
    assert_equal [:success, :success], rows.map(&:state)
    assert_includes rows.last.evidence, "patching-1"
  end
end
