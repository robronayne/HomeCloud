module Actions
  class BackUpPasswords < Base
    group "Backups and updates"
    title "Back up Vaultwarden"
    about "Runs the nightly backup job now."

    evidence do |_|
      [Checks::Log.new(%({namespace="vault", service=~"vaultwarden-backup.*"}), label: "Log of the backup job, last hour", hours: 1, limit: 15),
       Checks::Reading.new(%(homecloud_backup_last_success_timestamp_seconds{backup="Vaultwarden backup"}), label: "Last successful backup", time: true)]
    end

    step "Create the backup job" do
      @job = "vaultwarden-backup-handrail-#{Time.now.to_i}"
      kubectl "create", "job", "-n", "vault", "--from=cronjob/vaultwarden-backup", @job
    end

    step "Wait for the job to finish" do
      wait_until("the backup did not finish", timeout: 1800) do
        job = Kubernetes.get(:job, @job, namespace: "vault")
        # Its log is in Loki. Handrail itself may not read the logs of the vault
        stop!("The backup failed. Review the backup log.") if Kubernetes.true?(job, "Failed")
        Kubernetes.true?(job, "Complete")
      end
      conclude "The backup completed successfully."
    end
  end
end
