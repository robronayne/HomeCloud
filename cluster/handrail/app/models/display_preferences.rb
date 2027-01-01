class DisplayPreferences
  DEFAULTS = { "theme" => "dark", "zone" => "UTC", "compact" => false, "minutes" => "60", "trend" => true,
               "order" => "priority", "log" => true }.freeze
  def self.read(value)
    saved = JSON.parse(value || "{}")
    saved = %w[theme zone compact].zip(saved).to_h if saved.is_a?(Array)
    DEFAULTS.merge(saved)
  end
end
