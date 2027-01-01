module Checks
  # A line over time. A mark shows when the button was pressed, and a gap that nothing answered
  class Graph < Base
    Line = Data.define(:name, :points, :unit, :digits, :step, :from, :to, :mark)

    def initialize(query, label:, unit: "", hours: 1, digits: 0)
      @query = query
      @label = label
      @unit = unit
      @hours = hours
      @digits = digits
    end

    def look
      to = Time.current
      from = to - @hours.hours
      step, rows = ::Prometheus.range(@query, from:, to:)
      return info("No data in the last #{@hours} hours") if rows.empty?

      # More than four small ones would be a wall
      lines = rows.first(4).map do |row|
        Line.new(name: rows.one? ? nil : row.labels.except("__name__", "job").values.join(" "), points: row.value, unit: @unit, digits: @digits,
                 step:, from: from.to_i, to: to.to_i, mark: (started_at.to_i if started_at && started_at > from))
      end
      info(nil, graph: lines)
    end
  end
end
