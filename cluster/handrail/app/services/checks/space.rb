module Checks
  # How full one file system is. A missing measurement is never "full", so that nothing is cleaned up
  # because Prometheus did not answer
  class Space < Base
    # As in the alert DiskAlmostFull
    LIMIT = 85

    def initialize(machine, mount, label: "Space on #{mount}")
      @of = %({instance=~"#{machine}:.*", mountpoint="#{mount}"})
      @nowhere = "Missing filesystem size or available space for #{mount} on #{machine || 'this host'}."
      @label = label
    end

    def look
      free, size = %w[avail size].map { |name| ::Prometheus.query("node_filesystem_#{name}_bytes#{@of}").first&.value }
      return unknown(@nowhere) unless free && size&.positive?

      used = 100 * (1 - free / size)
      text = "#{used.round}% used, #{ActiveSupport::NumberHelper.number_to_human_size(free)} free"
      used > LIMIT ? bad(text) : ok("Usage is within the #{LIMIT}% limit. #{text}.")
    end
  end
end
