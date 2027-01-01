# A button that was pressed. While it runs, it is a Command in memory
class CommandRecord < ApplicationRecord
  self.table_name = "commands"

  scope :newest, -> { order(started_at: :desc) }

  def self.usual_seconds(action)
    times = where(action:, state: "done", dry_run: false).newest.limit(10).pluck(:started_at, :finished_at)
    times.map { |from, to| (to - from).round }.sort[times.size / 2] if times.size >= 2
  end

  # The same words as Command
  def steps = super.map { |step| Command::Step.new(label: step["label"], state: step["state"], note: step["note"], changed: step["changed"]).tap { |shown| shown.define_singleton_method(:seconds) { step["seconds"] } } }
  def action_key = action
  def running? = state == "running"
  def dry = dry_run
  def by = requested_by
  def seconds = ((finished_at || Time.current) - started_at).round
end
