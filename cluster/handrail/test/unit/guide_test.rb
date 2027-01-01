require_relative "../test_helper"

class GuideTest < ActiveSupport::TestCase
  REPOSITORY = Pathname(File.expand_path("../../../..", __dir__))

  def anchors(file) = file.read.scan(/^#+ (.+)$/).flatten.map { |title| title.strip.downcase.gsub(/[^\p{Alnum}\s_-]/, "").gsub(/\s/, "-") }

  test "each one exists, with its heading" do
    Guide::ALL.each_value do |guide|
      path, anchor = guide.path.split("#")
      assert REPOSITORY.join(path).file?, path
      assert_includes anchors(REPOSITORY.join(path)), anchor if anchor
    end
  end

  test "a cause names one that there is" do
    Responses.all.each do |response|
      response.causes.filter_map(&:guide).each { |key| assert Guide.find(key) || response.method_defined?(key), "#{response}: #{key}" }
    end
  end

  test "each chore with a date has one, and no button" do
    chores = YAML.safe_load_file(REPOSITORY.join("cluster/helm/cluster-secrets/values.yaml"))["credentials"].select { |entry| entry["expires"] }
    assert_equal Responses::KeyRotation::CHORES.sort, chores.map { |entry| entry["name"] }.sort
    chores.each do |chore|
      response = Responses.for(alert("Expiring", name: chore["name"], namespace: "monitoring"))
      results = response.checks.to_h { |key, _| [key, Checks::Result.new(state: key == :expires ? :bad : :ok, label: key.to_s)] }
      decision = IncidentDecision.new(response, results)
      assert_match(/This chore is due/, decision.verdict.text)
      assert_equal chore["runbook"], decision.verdict.guide.path
      assert_empty decision.fixes
    end
  end

  test "a label cannot end the text it is put in" do
    labels = Responses::Labels.new(alert("X", ip: %(1.2.3.4"} or `x` #{'#{exit}'}\n)))
    assert_equal "1.2.3.4 or x exit", labels[:ip]
    assert_nil labels[:gone]
  end
end
