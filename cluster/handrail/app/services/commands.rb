# Starts commands and keeps those that run, and the last few that ran, in memory
module Commands
  Busy = Class.new(StandardError)
  MOST_AT_ONCE = 4
  REMEMBER = 40

  @all = {}
  @unsaved = {}
  @lock = Monitor.new

  module_function

  def start(action, params, dry: false, by: nil, incident: nil)
    params = action.check(params)
    command = @lock.synchronize do
      # Pressing a button twice shows the first command again
      same = running.find { |other| other.action == action && other.given == params && other.dry == dry }
      raise Busy, "This command is running for another incident" if same && same.incident != incident
      return same if same
      raise Busy, "This incident already has a command in progress" if incident && running.any? { |item| item.incident == incident }
      raise Busy, "#{MOST_AT_ONCE} commands are running already. Wait for one of them" if running.size >= MOST_AT_ONCE

      Command.new(action:, params:, dry:, by:, incident:).tap do |new|
        @all[new.id] = new
        @all.delete(@all.find { |_, old| !old.running? }&.first) if @all.size > REMEMBER
      end
    end
    log(command, "Started")
    save(command)
    Thread.new { Rails.application.executor.wrap { perform(command) } }
    command
  end

  def perform(command)
    command.action.new(command).perform
    command.finish("done")
  rescue Shell::Failed, Unavailable, Actions::Base::Stop => error
    command.add("ERROR #{error.message}")
    command.finish("failed", error.message)
  rescue StandardError => error
    Rails.logger.error("#{error.class}: #{error.message} #{error.backtrace&.first}")
    command.finish("failed", "Something in Handrail itself went wrong: #{error.class}")
  ensure
    command.finish("interrupted", "It was stopped halfway") if command.running?
    log(command, command.state.capitalize)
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
    Database.try { CommandRecord.where(state: "running").update_all(state: "interrupted", finished_at: Time.current, error: "Handrail restarted meanwhile, so nobody watched the rest") }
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
  def log(command, what)
    level = command.state == "failed" ? :error : :info
    Rails.logger.public_send(level, "#{what}: #{command.title}#{' (drill)' if command.dry} [#{command.action.key}] by #{command.by || 'unknown'}" \
                                    "#{" after #{command.seconds}s" if command.finished_at}#{": #{command.error}" if command.error}")
  end

  def reset! = @lock.synchronize { [@all, @unsaved].each(&:clear) }
end
