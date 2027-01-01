module Checks
  # One line on the page. A subclass has "look", which returns one of the five words below
  class Base
    attr_accessor :alert, :started_at

    def result
      look
    rescue Unavailable => error
      Result.new(state: :unknown, label:, text: error.message)
    rescue StandardError => error
      Events.crash("check.crashed", "The check \"#{label}\" has an error", error, check_type: self.class.name.demodulize)
      Result.new(state: :unknown, label:, text: "The diagnostic check failed.")
    end

    # For how many seconds an answer is good enough to show again
    def fresh = 10

    private

    attr_reader :label

    %i[ok bad waiting unknown info].each do |state|
      define_method(state) { |text = nil, label: self.label, lines: [], graph: nil, transcript: nil| Result.new(state:, label:, text:, lines:, graph:, transcript:) }
    end

    def ago(time) = time ? "#{ActionController::Base.helpers.time_ago_in_words(time)} ago" : "never"
  end
end
