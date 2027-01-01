module Prometheus
  Row = Data.define(:labels, :value)

  module_function

  def query(text)
    HttpJson.get("#{Settings.url(:prometheus)}/api/v1/query", params: { query: text }, name: "Prometheus")
            .dig("data", "result").map { |row| Row.new(labels: row["metric"], value: row["value"][1].to_f) }
  end

  # [[time, value], ...] for each series, with a gap where there was no answer
  def range(text, from:, to: Time.current)
    step = [((to - from) / 120).ceil, 15].max
    rows = HttpJson.get("#{Settings.url(:prometheus)}/api/v1/query_range", params: { query: text, start: from.to_i, end: to.to_i, step: }, name: "Prometheus").dig("data", "result")
    [step, rows.map { |row| Row.new(labels: row["metric"], value: row["values"].map { |time, value| [time.to_i, value.to_f] }) }]
  end

  # Puts a value between quotes in a query, so that it stays a value
  def quote(text) = text.to_s.gsub(/["\\\n`]/, "")
end
