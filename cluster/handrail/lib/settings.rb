# What the chart decides, from the file in HANDRAIL_CONFIG. Not in app/, because the initializers need it
module Settings
  module_function

  def all
    @all ||= YAML.safe_load_file(ENV.fetch("HANDRAIL_CONFIG", File.expand_path("../config/handrail.yml", __dir__))).deep_symbolize_keys
  end

  def [](key) = all[key]
  def url(name) = all.dig(:urls, name).to_s
  def machines = all[:machines].transform_keys(&:to_s)
  # The Pis that run Kubernetes
  def nodes = machines.select { |_, machine| machine[:kubernetes] }.keys
  def public_host = URI(all[:publicUrl]).host
  def github(path) = "#{all[:repositoryUrl]}/blob/main/#{path}"
end
