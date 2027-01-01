module Actions
  class CheckDisk < Base
    group "Disks"
    title "Run a disk check"
    about "Runs homecloud-disk-check now."
    param :machine, "Pi", -> { Settings.machines.keys }
    param :kind, "Check", -> { [["Write a file and read it back (seconds)", "write"], ["Look for damaged files (up to an hour)", "files"],
                                ["Read all of it (half an hour to 4 hours)", "read"]] }

    NAMES = { "write" => "write test", "files" => "damaged file scan", "read" => "full read test" }.freeze

    def self.title_for(values)
      values[:machine] && NAMES.key?(values[:kind]) ? "Run #{NAMES[values[:kind]]} on #{values[:machine]}" : super
    end

    evidence do |values|
      [Checks::Graph.new(%(sum(rate(node_disk_read_bytes_total{instance=~"#{values[:machine]}:.*", device=~"mmcblk.|sd."}[2m])) / 1048576), label: "Disk reads", unit: " MB/s", digits: 1),
       Checks::Machine.new(values[:machine], "logs disk", label: "Last lines of the disk check log", limit: 12, fresh: 10)]
    end

    step "Start the check" do
      on_machine params[:machine], "disk-check #{params[:kind]}"
    end

    step "Wait for the result" do
      # The long ones go on without anyone watching, and send an alert if they find something
      answer = wait_until("the check was still running. It goes on by itself, and an alert tells you what it finds",
                          timeout: params[:kind] == "write" ? 120 : 5400, every: params[:kind] == "write" ? 2 : 20) do
        state = on_machine(params[:machine], "disk-check-state #{params[:kind]}", quiet: true, timeout: 20).strip
        state unless state == "running"
      end
      next if dry

      stop!("The disk check reported errors. Review the journal.") if answer == "found"
      stop!("The disk check did not complete. Review the journal.") unless answer == "ok"
      next conclude("No damaged files or unreadable spots found") unless params[:kind] == "write"

      conclude "The write test passed. If Linux logged disk errors before, the disk is likely near its end of life, so plan to replace it"
    end
  end
end
