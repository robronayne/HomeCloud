# Starts commands and keeps those that run, and the last few that ran, in memory
module Commands
  Busy = Class.new(StandardError)
  MOST_AT_ONCE = 4
  REMEMBER = 40

  @all = {}
  @unsaved = {}
  @lock = Monitor.new

  module_function

  def start(action, params, dry: false, by: nil, incident: nil, alert: nil)
    params = action.check(params)
    command = @lock.synchronize do
      # Pressing a button twice shows the first command again
      same = running.find { |other| other.action == action && other.given == params && other.dry == dry }
      raise Busy, "This command is running for another incident" if same && same.incident != incident
      return same if same
      raise Busy, "This incident already has a command in progress" if incident && running.any? { |item| item.incident == incident }
      raise Busy, "#{MOST_AT_ONCE} commands are running already. Wait for one of them" if running.size >= MOST_AT_ONCE

      Command.new(action:, params:, dry:, by:, incident:, alert:).tap do |new|
        @all[new.id] = new
        @all.delete(@all.find { |_, old| !old.running? }&.first) if @all.size > REMEMBER
      end
    end
    log(command, :info, "command.started", "Started", incident_since: incident&.last)
    save(command)
    Thread.new { Rails.application.executor.wrap { perform(command) } }
    command
  end

  # Everything that is written down meanwhile says which command it was for
  def perform(command)
    Events.with(command: command.id, action: command.action.key, alert: command.alert, fingerprint: command.incident&.first, drill: command.dry || nil,
                secrets: command.given.values_at(*command.action.secrets)) { attempt(command) }
  end

  def attempt(command)
    command.action.new(command).perform
    command.finish("done")
  rescue Shell::Failed, Unavailable, Actions::Base::Stop => error
    details = { failed_at: "handrail", reason: "stopped by a step" }.merge(error.details)
    command.add("ERROR #{error.message}")
    command.finish("failed", error.message)
  rescue StandardError => error
    details = { failed_at: "handrail", reason: "an error in the code" }
    Events.crash("command.crashed", "#{command.title} has an error", error)
    command.finish("failed", "Something in Handrail itself went wrong: #{error.class}")
  ensure
    command.finish("interrupted", "It was stopped halfway") if command.running?
    if command.state == "done"
      log(command, :info, "command.done", "Done")
    else
      step = command.steps.find { |item| item.state == command.state }
      log(command, :error, "command.failed", command.state.capitalize, step: step&.label, step_note: step&.note, error: command.error, output: Events.tail(command.output), **details.to_h)
    end
    save(command)
  end

  def running = @lock.synchronize { @all.values.select(&:running?) }
  # The newest first. nil is all that are remembered
  def recent(most = 10) = @lock.synchronize { most ? @all.values.last(most).reverse : @all.values.reverse }

  def find(id)
    @lock.synchronize { @all[id] } || Database.try { CommandRecord.find_by(id:) }
  end

  # "Usually 12 seconds"
  def usual_seconds(action)
    Rails.cache.fetch("usual/#{action.key}", expires_in: 5.minutes, skip_nil: true) do
      Database.try { CommandRecord.usual_seconds(action.key) }
    end
  end

  # At the start of the app, nothing of before still runs
  def forget_unfinished
    count = Database.try { CommandRecord.where(state: "running").update_all(state: "interrupted", finished_at: Time.current, error: "Handrail restarted meanwhile, so nobody watched the rest") }
    Events.warn("command.forgotten", "Handrail restarted while #{count} of its commands ran, so nobody knows how they ended", count:) if count.to_i.positive?
  end

  # What ran while the database was away is kept, since it may be what repaired the database
  def save(command)
    saved = Database.try { CommandRecord.upsert(command.to_row) && true }
    @lock.synchronize do
      saved ? @unsaved.delete(command.id) : @unsaved[command.id] = command
      @unsaved.shift if @unsaved.size > REMEMBER
    end
  end

  # Each time that Prometheus reads the metrics
  def save_again = @lock.synchronize { @unsaved.values }.each { |command| save(command) }

  # Ends up in Loki, so there is a record even without the database
  def log(command, level, event, what, **fields)
    Events.write(level, event, "#{what}: #{command.title}#{' (drill)' if command.dry} by #{command.by || 'unknown'}" \
                               "#{" after #{command.seconds}s" if command.finished_at}#{": #{command.error}" if command.error}",
                 command: command.id, action: command.action.key, title: command.title, params: command.params, by: command.by, alert: command.alert,
                 fingerprint: command.incident&.first, state: command.state, seconds: (command.seconds if command.finished_at), **fields)
  end

  def reset! = @lock.synchronize { [@all, @unsaved].each(&:clear) }
end
