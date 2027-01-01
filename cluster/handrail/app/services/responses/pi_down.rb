module Responses
  class PiDown < Base
    title "Pi metrics unavailable"
    alerts "PiDown"
    about "Check the Prometheus scrape, network connectivity, SSH and hardware logs."

    # Another Pi on the same switch asks it
    def neighbor = (Settings.nodes - [node]).first
    def address = Settings.machines.dig(node, :address)

    check(:availability) { Checks::Graph.new(%(up{job="raspberry-pi-nodes",#{on}}), label: "Prometheus scrape · 1 is up") }
    check(:answers) { answers }
    check(:others) { Checks::Metric.new(%(up{job="raspberry-pi-nodes", instance!~"#{node}:.*"}), label: "Peer metrics", pass: "Prometheus successfully scraped node_exporter on the other monitored Pis.", otherwise: "Failing", wrong: :bad) }
    check(:network) { Checks::Machine.new(neighbor, "neighbor #{address}", label: "Ping #{node} from #{neighbor}", bad: /ping no/, say: "No ping reply from #{node}. SSH to #{neighbor} succeeded.", pass: "The peer probe from #{neighbor} received a ping reply from #{node}.", fresh: 20) }
    check(:ssh) { Checks::Machine.new(node, "health", label: "SSH login to #{node}: load, memory, disk space and failed services", fresh: 20) }
    check(:exporter) { Checks::Machine.new(node, "exporter-state", label: "Local metrics endpoint", pass: "The node_exporter service is active and accepts TCP connections on port 9100.", bad: /\A(?!active, answers)/, fresh: 20) }
    check(:nodes) { Checks::Nodes.new if kubernetes_node }
    check(:power) { power }
    check(:temperature) { temperature }
    check(:memory) { memory }
    check(:kernel) { kernel }
    check(:last_start) { Checks::Machine.new(node, "logs last-start", label: "Last 40 warnings logged before its previous shutdown", fresh: 300) }
    check(:copies) { only_copies }

    cause(:answers) { "Prometheus can scrape node_exporter on #{node} again." if ok?(:answers) }
    cause(:others) { "Prometheus cannot scrape multiple Pis. Check the shared network, power and Prometheus connectivity." if bad?(:others) }
    cause(:exporter, try: %i[restart_exporter restart_pi]) { "The local node_exporter check failed on #{node}. Check the service and TCP port 9100." if bad?(:exporter) }
    cause(:answers) { "The local node_exporter endpoint responds on #{node}. Check connectivity from Prometheus to port 9100." if ok?(:exporter) }
    cause(:answers) { "SSH to #{node} succeeded. Check node_exporter locally and verify that the Handrail SSH script supports exporter-state." if says?(:ssh, /load average/) }
    cause(:kernel, guide: :replace_card) { "The kernel logged storage errors. Preserve the data before power cycling the Pi or replacing the card." if says?(:kernel, /mmc\d.*error|I\/O error|EXT4-fs error/i) }
    cause(:network) { "The peer probe found a ping reply or a cached neighbor entry for #{node}. Check SSH and the local console." if says?(:network, /network (REACHABLE|STALE|DELAY)|ping yes/) }
    cause(:power) { "The Pi reported undervoltage in the last six hours. Check its power supply and cable." if bad?(:power) }
    cause(:network) { "The peer ping failed. Check power, Ethernet and the switch port on #{node}." if says?(:network, /ping no/) }

    option :restart_exporter, machine: :node
    option :restart_pi, machine: :node
    option(:rescue_data, node: :worker) { worker }
    option :start_maintenance, machine: :node
  end
end
