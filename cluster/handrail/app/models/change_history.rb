# Group by the stable workload (not a run id, outcome, revision or job suffix).
# A successful retry replaces an earlier failure even in the failed filter.
class ChangeHistory
  WINDOW = 72.hours
  Event = Data.define(:at, :kind, :title, :source, :state, :evidence, :group, :url)
  FEEDS = { commits: "GitHub", pipelines: "GitHub Actions", releases: "Helm / Flux", workflows: "Argo",
            jobs: "CronJobs", maintenance: "Host metrics", ansible: "Ansible logs",
            certificates: "Certificates", secrets: "Secret sync" }.freeze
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
          ttl = %i[commits pipelines].include?(method) ? 5.minutes : 1.minute
          Rails.cache.fetch("automation/v3/#{method}", expires_in: ttl, race_condition_ttl: 5) { ChangeSources.new.public_send(method) }
        end
      rescue Unavailable, ArgumentError, KeyError, TypeError => e
        Events.warn("history.failed", "The history has no #{label}: #{e.class}: #{e.message}", error: e.class.name)
        label
      end
    end
    sources = workers.map(&:value)
    new(sources.grep(Array).flatten, sources.grep(String))
  end
end
