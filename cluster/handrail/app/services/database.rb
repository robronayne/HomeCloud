# The database only remembers. Without it the checks and buttons still work, since the
# postgres Pi may be what is broken. So everything that uses it goes through here
module Database
  ERRORS = [ActiveRecord::ActiveRecordError, PG::Error].freeze
  # After an error, do not make every page wait for the next one
  PAUSE = 15

  @failed_at = nil

  module_function

  def try(fallback = nil)
    return fallback if @failed_at && monotonic - @failed_at < PAUSE

    result = yield
    Events.info("database.back", "The database answers again") if @failed_at
    @failed_at = nil
    result
  rescue ActiveRecord::RecordNotFound, ActiveRecord::RecordInvalid
    raise
  rescue *ERRORS => error
    Events.warn("database.failed", "The database does not answer: #{error.class}: #{error.message.lines.first&.strip}", failed_at: "database", error: error.class.name)
    @failed_at = monotonic
    fallback
  end

  def up? = try(false) { ApplicationRecord.connection.select_value("SELECT 1") == 1 }
  def reset! = @failed_at = nil
  def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)
end
