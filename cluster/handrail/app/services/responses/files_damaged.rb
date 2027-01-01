module Responses
  class FilesDamaged < Base
    title "File integrity check failed"
    alerts "FilesDamaged"
    about "Review the affected files and check for storage errors."

    check(:damage) { Checks::Graph.new(%(max(homecloud_disk_damaged_files{#{on}})), label: "Damaged files", hours: 168) }
    check(:count) { Checks::Metric.new(%(homecloud_disk_damaged_files{#{on}} == bool 0), label: "File integrity", pass: "The last scan on #{node} reported zero damaged files.", otherwise: "Damaged files found", wrong: :bad) }
    check(:files) { Checks::Machine.new(node, "damaged-files", label: "Files that the scans reported, last 8 days", bad: /Damaged/, pass: "The file scan journal contains no damage reports from the last eight days.") }
    check(:log) { Checks::Machine.new(node, "disk-log", label: "Disk errors in the disk check log (40 days) and kernel log (7 days)", empty: "None") }
    check(:power) { power }
    check(:copies) { only_copies }

    cause(:count) { "The latest scan reported no damaged files." if ok?(:count) }
    cause(:log, try: %i[rescue_data], guide: :replace_card) { "The file scan and kernel log both report errors. Preserve the data before replacing the disk." if says?(:log, /I\/O error|EXT4-fs error|mmc\d.*error/i) }
    cause(:files, guide: :restore_passwords) { "The scan flagged database files. Preserve known-good backups and verify a restore before replacing data." if says?(:files, /\(databases\)/) }
    cause(:files, try: %i[repair_files check_disk]) { "The scan found damaged files. Reinstall affected packages, remove unused images and repeat the scan." if bad?(:files) }

    option :repair_files, machine: :node
    option :check_disk, machine: :node, kind: "files"
    option(:rescue_data, node: :worker) { worker }
    option :power_off_pi, machine: :node
  end
end
