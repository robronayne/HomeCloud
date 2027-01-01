module Checks
  class Metric < Base
    # wrong: :bad when 0 means that something is broken, and not only that it is not there yet
    def initialize(query, label:, otherwise: "Not yet", wrong: :waiting, pass: nil)
      @query = query
      @label = label
      @otherwise = otherwise
      @pass = pass
      @wrong = wrong
    end

    def look
      rows = ::Prometheus.query(@query)
      return @wrong == :bad ? unknown("No data in Prometheus") : waiting(@otherwise) if rows.empty?

      wrong = rows.select { |row| row.value.zero? }
      wrong.empty? ? ok(@pass || "All #{rows.size} Prometheus samples returned a nonzero value for #{@query}.") : send(@wrong, [@otherwise, names(wrong)].compact.join(" · "))
    end

    private

    def names(rows) = rows.filter_map { |row| row.labels.values_at("node", "backup", "test", "instance", "name").compact.first }.uniq.join(", ").presence
  end
end
