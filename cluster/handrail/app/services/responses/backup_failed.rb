module Responses
  class BackupFailed < Base
    title "Backup failed or overdue"
    alerts "BackupFailed", "BackupLate"
    about "Check the latest job result, backup age and storage access."

    # The alerts name it in words: "Vaultwarden backup", "SSD apps backup", "Immich backup to us-west-1"
    def backup = (label(:backup) || label(:service)).to_s
    def job = { "Vaultwarden" => "vault", "Kubernetes" => "master/kubernetes", "SSD" => "master/ssd", "Actual" => "vm/actual", "VM" => "vm/settings", "Settings" => "vm/settings",
                "Immich" => "immich_s3_sync", "Photos" => "immich_s3_sync", "Papra" => "papra_backup", "Documents" => "papra_backup" }.find { |word, _| backup.start_with?(word) }&.last
    def machine_job = (job if job&.include?("/"))
    def container = (job if job&.include?("_"))
    def key_item = { "vault" => "aws-vaultwarden-backup" }.fetch(job, ("aws-machines-backup" if machine_job))

    REFUSED = /InvalidAccessKeyId|SignatureDoesNotMatch|ExpiredToken|InvalidClientTokenId|AccessDenied|Access Denied|Forbidden/

    # The key is replaced by hand, so nothing here knows when AWS accepts it again. Trying does no harm
    def independent_fixes
      return {} unless bad?(:worked) && says?(:log, REFUSED)

      { worked: %i[back_up_machine back_up_passwords restart_container] }
    end

    check(:worked) { Checks::Metric.new(%(homecloud_backup_success{backup=~"#{backup}.*"}), label: "Latest backup status", pass: "The last run of each matching backup job reported success.", otherwise: "Failed", wrong: :bad) }
    check(:recent) do
      if alert&.name == "BackupLate"
        Checks::Metric.new(%(time() - max(last_over_time(homecloud_backup_last_success_timestamp_seconds{backup=~"#{backup}.*"}[14d])) < bool 129600), label: "Backup age", pass: "A matching backup completed successfully within the last 36 hours.", otherwise: "None", wrong: :bad)
      end
    end
    check(:last) { Checks::Reading.new(%(max by (backup) (homecloud_backup_last_success_timestamp_seconds{backup=~"#{backup}.*"})), label: "Last successful backup", time: true) }
    check(:log) do
      if machine_job then Checks::Machine.new(machine_job.split("/").first, "backup-logs #{machine_job.split('/').last}", label: "Last lines of the #{machine_job} backup log", limit: 25, fresh: 20)
      elsif container then Checks::Machine.new("vm", "container-logs #{container}", label: "Last lines of the #{container} container log", limit: 25, fresh: 20)
      else Checks::Log.new(%({namespace="vault", service=~"vaultwarden-backup.*"}), label: "Log of the vaultwarden-backup job, last 48 h", hours: 48, limit: 25)
      end
    end
    check(:vm) { Checks::Metric.new(%(up{job="vm"}), label: "VM metrics", pass: "Prometheus successfully scraped the VM metrics endpoint.", otherwise: "Prometheus could not scrape the VM.", wrong: :bad) if job != "vault" && !job&.start_with?("master") }
    check(:vpn) { Checks::Rollout.new("vpn/gluetun", label: "Gluetun deployment for backup traffic") if job == "vault" }
    # Nothing measures the one of Vaultwarden, which is a job in Kubernetes
    check(:size) { Checks::Graph.new(%(max(homecloud_backup_size_bytes{backup=~"#{backup}.*"})), label: "Backup size", unit: :bytes, hours: 336) if job != "vault" }
    check(:kubectl) { Checks::Kubectl.new(:backups, label: "Vaultwarden jobs", namespace: "vault") if job == "vault" }

    cause(:worked) { "The most recent backup succeeded." if ok?(:worked) && alert.name == "BackupFailed" }
    cause(:vm) { "Prometheus cannot scrape the VM. Verify that the Windows host, VM and backup service are running." if bad?(:vm) }
    cause(:log, try: %i[replace_aws_key replace_photos_key back_up_passwords back_up_machine]) { "AWS rejected the backup credentials. Check the IAM user and replace an invalid key." if says?(:log, /InvalidAccessKeyId|SignatureDoesNotMatch|ExpiredToken|InvalidClientTokenId/) }
    cause(:log, try: %i[replace_aws_key replace_photos_key back_up_passwords back_up_machine]) { "AWS denied the backup request. Check the IAM permissions and bucket policy." if says?(:log, /AccessDenied|Access Denied|Forbidden/) }
    cause(:log) { "The backup log reports insufficient disk space. Check free space on the source host." if says?(:log, /No space left/i) }
    cause(:log, try: %i[check_disk]) { "The backup log reports an integrity error. Preserve earlier backups and verify the source data." if says?(:log, /is damaged|malformed|integrity/i) }
    cause(:vpn, try: %i[restart_service back_up_passwords]) { "The Gluetun deployment is unavailable. The Vaultwarden backup uses this VPN connection." if bad?(:vpn) }
    cause(:log, try: %i[back_up_machine back_up_passwords restart_container]) { "The backup log reports a connection failure. Check DNS and connectivity to AWS before retrying." if says?(:log, /Could not connect|timed? ?out|resolve host|EndpointConnection|connection (reset|refused)/i) }
    cause(:recent, try: %i[back_up_machine back_up_passwords restart_container]) { "No matching backup succeeded in the last 36 hours. Check the schedule and retry the job." if bad?(:recent) }
    cause(:worked) { "The most recent backup succeeded." if ok?(:worked) }
    cause(:worked, try: %i[back_up_machine back_up_passwords restart_container]) { "The available log entries do not identify the cause. Review the backup job output before retrying." }

    option(:back_up_passwords) { job == "vault" }
    option(:back_up_machine, job: :machine_job) { machine_job || job.nil? }
    option(:restart_container, container: :container) { container }
    option(:replace_aws_key, item: :key_item) { key_item }
    option(:replace_photos_key) { container }
    option(:restart_service, service: "vpn/gluetun") { job == "vault" }
    option(:check_disk, machine: "master", kind: "write") { job&.start_with?("master") }

    def links
      user = { "vault" => "homecloud-prod-vault-backup" }.fetch(job, container ? "immich-prod-user" : "homecloud-prod-vault-machines")
      { "Make a new key at AWS" => "https://console.aws.amazon.com/iam/home#/users/details/#{user}?section=security_credentials" }
    end
  end
end
