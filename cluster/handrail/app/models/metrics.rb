# Read by Prometheus, for the alert HandrailNoDatabase
module Metrics
  module_function

  def render
    lines = []
    add = lambda do |name, type, help, samples|
      lines << "# HELP #{name} #{help}" << "# TYPE #{name} #{type}"
      samples.each { |labels, value| lines << "#{name}#{format_labels(labels)} #{value}" }
    end
    add.call("handrail_database_up", "gauge", "Whether the database answers", { {} => Database.up? ? 1 : 0 })
    add.call("handrail_commands_running", "gauge", "Buttons that were pressed and are not done", { {} => Commands.running.size })
    counts = Database.try({}) { CommandRecord.where.not(state: "running").group(:action, :state).count }
    add.call("handrail_commands_total", "counter", "Buttons that were pressed, by how it ended", counts.to_h { |(action, state), count| [{ action:, state: }, count] })
    "#{lines.join("\n")}\n"
  end

  def format_labels(labels)
    return "" if labels.empty?

    "{#{labels.map { |name, value| %(#{name}="#{value.to_s.gsub('\\', '\\\\\\\\').gsub('"', '\\"').tr("\n", ' ')}") }.join(',')}}"
  end
end
