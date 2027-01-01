module Loki
  Line = Data.define(:time, :text)

  module_function

  # What a count over time says now, with the labels of each
  def totals(query)
    HttpJson.get("#{Settings.url(:loki)}/loki/api/v1/query", name: "Loki", timeout: 15, params: { query: }).dig("data", "result").map { |row| [row["metric"], row["value"][1].to_f] }
  end

  # The newest first
  def lines(query, since: 1.hour.ago, limit: 50)
    HttpJson.get("#{Settings.url(:loki)}/loki/api/v1/query_range", name: "Loki", timeout: 8,
                 params: { query:, limit:, start: since.to_i * 1_000_000_000, end: (Time.now.to_i + 1) * 1_000_000_000, direction: "backward" })
            .dig("data", "result")
            .flat_map { |stream| stream["values"].map { |time, text| Line.new(time: Time.zone.at(time.to_i / 1_000_000_000), text:) } }
            .sort_by(&:time).reverse.first(limit)
  end
end
