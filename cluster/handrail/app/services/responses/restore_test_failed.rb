module Responses
  class RestoreTestFailed < Base
    title "Restore test failed or overdue"
    alerts "RestoreTestFailed", "RestoreTestLate"
    about "The monthly test restores a backup into an empty database on the VM."

    def test = label(:test).to_s.downcase.then { |name| name if Settings[:vm][:restoreTests].include?(name) }

    check(:trend) { Checks::Graph.new("min(homecloud_restore_test_success)", label: "Restore tests · 1 if all passed", hours: 168) }
    check(:worked) { Checks::Metric.new(%(homecloud_restore_test_success), label: "Latest restore test", pass: "All reported restore tests succeeded on their last run.", otherwise: "Failed", wrong: :bad) }
    check(:recent) { Checks::Metric.new("time() - homecloud_restore_test_last_success_timestamp_seconds < bool 3456000", label: "Restore test age", pass: "Each reported restore test succeeded within the last 40 days.", otherwise: "None", wrong: :bad) if alert&.name == "RestoreTestLate" }
    check(:last) { Checks::Reading.new("homecloud_restore_test_last_success_timestamp_seconds", label: "Last successful test", time: true) }
    check(:log) { Checks::Machine.new("vm", "restore-test-logs #{test || Settings[:vm][:restoreTests].first}", label: "Last lines of the restore test log", limit: 25) }
    check(:backup) { Checks::Metric.new(%(homecloud_backup_success), label: "Backup results", pass: "All reported backup jobs succeeded on their last run.", otherwise: "Failed", wrong: :bad) }

    cause(:backup) { "A backup job failed. Verify the source backup before retrying the restore." if bad?(:backup) }
    cause(:log) { "The restore log reports insufficient disk space on the VM." if says?(:log, /No space left/i) }
    cause(:recent, try: %i[test_restore]) { "No successful restore test was reported in the last 40 days." if bad?(:recent) }
    cause(:worked) { "The most recent restore test passed." if ok?(:worked) && alert&.name == "RestoreTestFailed" }
    cause(:worked, try: %i[test_restore]) { "The restore is unverified. Preserve older backups and review the restore log before retrying." }

    option :test_restore, test: :test
  end
end
