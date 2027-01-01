module Actions
  class BackUpMachine < Base
    group "Backups and updates"
    title "Back up a machine"
    button "Back up %{job}"
    about "Runs the encrypted backup to both AWS regions."
    param :job, "What", -> { BackUpMachine.jobs }

    def self.jobs
      Settings.machines.merge("vm" => Settings[:vm]).flat_map { |name, machine| Array(machine[:backups]).map { |job| "#{name}/#{job}" } }
    end

    evidence do |values|
      machine, job = values[:job].split("/")
      [Checks::Machine.new(machine, "backup-logs #{job}", label: "Last lines of the backup log", limit: 12, fresh: 10),
       Checks::Graph.new(%(sum(rate(node_network_transmit_bytes_total{instance=~"#{machine}:.*", device=~"eth.*|en.*"}[2m])) / 1048576), label: "Sent by #{machine}", unit: " MB/s", digits: 1)]
    end

    step "Start the backup" do
      machine, job = params[:job].split("/")
      on_machine machine, "backup #{job}"
    end

    step "Wait for the backup to finish" do
      machine, job = params[:job].split("/")
      answer = wait_until("the backup did not finish", timeout: 5400, every: 5) do
        state = on_machine(machine, "backup-state #{job}", quiet: true, timeout: 20).strip
        state unless state == "running"
      end
      next if dry

      stop!("The backup failed. Review the backup log.") unless answer == "ok"
      conclude "The backup completed successfully."
    end
  end
end
