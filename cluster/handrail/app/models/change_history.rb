# Group by the stable workload (not a run id, outcome, revision or job suffix).
# A successful retry replaces an earlier failure even in the failed filter.
class ChangeHistory
  WINDOW = 72.hours
  Event = Data.define(:at, :kind, :title, :source, :state, :evidence, :group, :url)
  FEEDS = { commits: "GitHub", pipelines: "GitHub Actions", releases: "Helm / Flux", workflows: "Argo",
            jobs: "CronJobs", maintenance: "Host metrics", ansible: "Ansible logs",
            certificates: "Certificates", secrets: "Secret sync" }.freeze
  # GitHub refuses after 60 requests in an hour from the same address, which the whole home shares
  KEPT = %i[commits pipelines].freeze
  attr_reader :events, :problems, :commit

  def initialize(rows, problems = [])
    @problems = problems
    now = Time.current
    latest = rows.compact.select { |event| event.at.between?(now - WINDOW, now) }.sort_by(&:at).reverse.uniq(&:group)
    @commit = latest.find { |event| event.kind == :commit }
    @events = latest.reject { |event| event.kind == :commit }
  end

  def self.load
    workers = FEEDS.map do |method, label|
      Thread.new do
        Rails.application.executor.wrap do
          [read(method), nil]
        end
      rescue Unavailable, ArgumentError, KeyError, TypeError => e
        Events.warn("history.failed", "The history has no #{label}: #{e.class}: #{e.message}", error: e.class.name)
        rows, at = Rails.cache.read("automation/last/#{method}")
        rows ? [rows, "#{label} (as of #{((Time.current - at) / 60).round} minutes ago)"] : [[], label]
      end
    end
    rows, problems = workers.map(&:value).transpose
    new(rows.flatten, problems.compact)
  end

  def self.read(method)
    kept = KEPT.include?(method)
    Rails.cache.fetch("automation/v3/#{method}", expires_in: kept ? 5.minutes : 1.minute, race_condition_ttl: 5) do
      rows = ChangeSources.new.public_send(method)
      Rails.cache.write("automation/last/#{method}", [rows, Time.current], expires_in: WINDOW) if kept
      rows
    end
  end
  private_class_method :read
end
