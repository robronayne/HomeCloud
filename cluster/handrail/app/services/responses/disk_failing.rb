module Responses
  class DiskFailing < Base
    title "Disk health alert"
    alerts "DiskReadOnly", "DiskTestFailed", "DiskUnhealthy", "DiskErrors", "DiskErrorLogged", "DiskNotChecked"
    about "Check drive mounts, write access, SMART status and recent storage errors."

    def worst? = alert && %w[DiskReadOnly DiskTestFailed DiskUnhealthy].include?(alert.name)

    def disk_test = %w[write read files].include?(label(:check)) ? label(:check) : "write"

    check(:recent) do
      if alert&.name == "DiskNotChecked"
        metric, limit = { "write" => ["write_test", 2700], "read" => ["read", 3456000], "files" => ["files", 777600] }.fetch(disk_test)
        Checks::Metric.new(%(time() - homecloud_disk_#{metric}_last_run_timestamp_seconds{#{on}} < bool #{limit}), label: "Disk check schedule", pass: "The last #{disk_test} check ran within #{ActiveSupport::Duration.build(limit).inspect}.", otherwise: "Overdue", wrong: :bad)
      end
    end
    check(:errors) do
      Checks::Metric.new(%((sum(homecloud_disk_filesystem_errors{#{on}}) + sum(homecloud_disk_read_errors{#{on}}) + (sum(homecloud_disk_smart_bad_sectors{#{on}}) or vector(0))) == bool 0),
                         label: "Disk error counters", pass: "The reported filesystem error, read error and bad sector counts sum to zero.", otherwise: "Nonzero error count", wrong: :bad)
    end
    check(:writes) { Checks::Metric.new(%(homecloud_disk_write_test_success{#{on}}), label: "Disk write test", pass: "The last test wrote a file and read it back without a mismatch.", otherwise: "Failed", wrong: :bad) }
    check(:writable) { Checks::Metric.new(%(node_filesystem_readonly{#{on}, mountpoint=~"/|/mnt/ssd|/mnt/postgres_data"} == bool 0), label: "Filesystem write access", pass: "None of the monitored root or data mounts reports a read-only filesystem.", otherwise: "Read-only", wrong: :bad) }
    check(:healthy) { Checks::Metric.new(%(homecloud_disk_smart_healthy{#{on}}), label: "SSD health", pass: "The SSD passed its SMART self-assessment.", otherwise: "Failing", wrong: :bad) if node == "master" }
    check(:mounted) { Checks::Metric.new(%(homecloud_disk_mounted{#{on}}), label: "Drive mounts", pass: "All monitored drives on #{node} report a mounted filesystem.", otherwise: "Not mounted", wrong: :bad) }
    check(:power) { power }
    check(:log) { Checks::Machine.new(node, "disk-log", label: "Disk errors in the disk check log (40 days) and kernel log (7 days)", pass: "No matching I/O, filesystem or USB errors in the returned journal entries.", bad: /ERROR|I\/O error|EXT4-fs error|mmc\d.*error|USB disconnect/i) }
    check(:speed) { Checks::Graph.new(%(max(homecloud_disk_write_test_seconds{#{on}})), label: "Write test duration", unit: " s", digits: 2, hours: 72) }
    check(:copies) { only_copies }

    cause(:mounted) { "At least one monitored drive is unmounted. Check its connection and mount point." if bad?(:mounted) }
    cause(%i[writes writable healthy], try: %i[rescue_data], guide: :replace_card) { "A disk health check failed. Copy the data before rebooting or replacing the disk." if worst? && (bad?(:writes) || bad?(:writable) || bad?(:healthy)) }
    cause(:power, try: %i[check_disk]) { "The Pi reported undervoltage. Check the power supply before repeating the disk test." if bad?(:power) }
    cause(:recent, try: %i[check_disk]) { "The scheduled disk check is overdue. Review its systemd unit and journal." if bad?(:recent) }
    cause(:log, try: %i[rescue_data check_disk], guide: :replace_card) do
      if bad?(:log) && passes?
        "The kernel logged disk errors. The write test passed and the filesystems are mounted read-write. The disk may be near its end of life. Verify the backup."
      end
    end
    cause(:log, try: %i[rescue_data check_disk], guide: :replace_card) { "The journal contains disk errors. Back up the data and check the drive." if bad?(:log) }
    cause(:errors, try: %i[check_disk]) { "The disk reports filesystem errors, read errors or bad sectors. Check the counters and verify the backup." if bad?(:errors) }
    cause(:writes, try: %i[check_disk]) { "The latest disk write test passed." if ok?(:writes) }

    # About lines in a log, and the disk works by every other measure
    def passes?
      alert&.name == "DiskErrorLogged" && %i[writes writable mounted].all? { |name| ok?(name) } && (!checks.key?(:healthy) || ok?(:healthy))
    end

    option(:rescue_data, node: :worker) { worker }
    option :check_disk, machine: :node, kind: :disk_test
    option(:unmount_ssd) { node == "master" }
    option :power_off_pi, machine: :node
    option :start_maintenance, machine: :node
    option(:delete_rescue) { worker }
  end
end
