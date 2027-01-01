module Checks
  # A number, or one for each machine
  class Reading < Base
    def initialize(query, label:, unit: "", digits: 0, time: false)
      @query = query
      @label = label
      @unit = unit
      @digits = digits
      @time = time
    end

    def look
      rows = ::Prometheus.query(@query)
      return info("No data in Prometheus") if rows.empty?
      return info(show(rows.first)) if rows.one?

      info(nil, lines: rows.map { |row| "#{row.labels.except('__name__', 'job').values.join(' ')}: #{show(row)}" })
    end

    private

    def show(row)
      @time ? ago(Time.zone.at(row.value)) : "#{ActiveSupport::NumberHelper.number_to_rounded(row.value, precision: @digits)}#{@unit}"
    end
  end
end
