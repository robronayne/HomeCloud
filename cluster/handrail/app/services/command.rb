# A button that was pressed. It lives in memory while it runs, so that the page can show how far it
# is without the database, and is saved there each time something changes
class Command
  # changed: what it changed and how that was before, by name, so that it can be undone
  Step = Struct.new(:label, :state, :note, :started_at, :finished_at, :changed, keyword_init: true) do
    def seconds = started_at ? ((finished_at || Time.current) - started_at).round : nil
  end

  MAX_LINES = 400
  # What the page shows for each state of a step or a command
  STATES = %w[waiting running done failed skipped interrupted].freeze

  attr_reader :incident, :alert, :id, :action, :given, :params, :dry, :by, :started_at, :finished_at, :state, :steps, :error, :verdict, :fixes

  def initialize(action:, params:, dry: false, by: nil, incident: nil, alert: nil)
    @incident = incident
    @alert = alert # Its name, for the log
    @id = SecureRandom.uuid
    @action = action
    # A key that was pasted stays in memory until the command ends, and is never shown or saved
    @given = params
    @params = params.except(*action.secrets)
    @fixes = []
    @dry = dry
    @by = by
    @started_at = Time.current
    @state = "running"
    @steps = action.steps.map { |step| Step.new(label: step.label, state: "waiting") }
    @lines = []
    @lock = Monitor.new
  end

  def title = action.title_for(params)
  def action_key = action.key
  def running? = state == "running"
  def seconds = ((finished_at || Time.current) - started_at).round
  def output = @lock.synchronize { @lines.join("\n") }
  def current = steps.find { |step| step.state == "running" }

  def prompt(command)
    @lock.synchronize do
      add("") if @lines.last.present?
      add("$ #{command}")
    end
  end

  def add(line)
    @lock.synchronize do
      @lines << redact(line).gsub(/\e\[[\d;]*m/, "").first(500)
      @lines.shift if @lines.size > MAX_LINES
    end
  end

  def step(index)
    step = steps[index]
    step.state = "running"
    step.started_at = Time.current
    Events.with(step: step.label) do
      Events.info("step.started", "Step #{index + 1} of #{steps.size}: #{step.label}")
      yield
      step.finished_at = Time.current
      step.state = "done"
      Events.info("step.done", "Done: #{[step.label, step.note].compact.join('. ')}", seconds: step.seconds)
    end
  end

  # Saved at once, because Handrail can restart before the command ends
  def remember(name, was)
    current.changed = (current.changed || {}).merge(name => was)
    Commands.save(self)
  end

  def note(text) = current&.note = text && redact(text)

  # What it found out, and the buttons that help with it
  def conclude(text, fixes = [])
    @verdict = redact(text)
    @fixes = fixes
  end

  def redact(text)
    given.values_at(*action.secrets).compact.reject(&:empty?).reduce(text.to_s) { |shown, secret| shown.gsub(secret, "(hidden)") }
  end

  # What shows that it had an effect: checks and graphs of what it changes
  def evidence
    action.evidence_for(params).each { |check| check.started_at = started_at }
  end

  def finish(state, error = nil)
    @error = error && redact(error)
    @finished_at = Time.current
    if (step = current)
      step.finished_at = @finished_at
      step.state = state
    end
    steps.each { |other| other.state = "skipped" if other.state == "waiting" }
    @given = params
    @state = state
  end

  def to_row
    { id:, action: action.key, params:, title:, state:, dry_run: dry, requested_by: by, started_at:, finished_at:,
      output:, error:, verdict:, steps: steps.map { |step| step.to_h.slice(:label, :state, :note, :changed).compact.merge(seconds: step.seconds) } }
  end
end
