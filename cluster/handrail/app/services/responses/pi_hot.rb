module Responses
  class PiHot < Base
    title "High Pi temperature"
    alerts "PiHot"
    about "Compare sensor readings, CPU usage and fan control across hosts."

    check(:cool) { Checks::Metric.new(%(max(node_thermal_zone_temp{#{on}}) < bool 75), label: "Sensor temperature", pass: "The highest reported sensor temperature is below 75°C.", otherwise: "75°C or more", wrong: :bad) }
    check(:temperature) { temperature }
    check(:others) { Checks::Metric.new(%(max by (instance) (node_thermal_zone_temp{instance!~"#{node}:.*"}) < bool 70), label: "Peer temperatures", pass: "All other monitored hosts report temperatures below 70°C.", otherwise: "70°C or more", wrong: :bad) }
    check(:fan) { Checks::Metric.new(%(max(node_hwmon_pwm{#{on}}) > bool 0), label: "Fan control", pass: "The fan PWM setting is above zero. This check does not measure rotation.", otherwise: "Set to 0", wrong: :bad) }
    check(:busy) { Checks::Metric.new(%(sum(rate(node_cpu_seconds_total{#{on}, mode!="idle"}[10m])) < bool 3), label: "CPU load", pass: "Average CPU usage over ten minutes was below three cores.", otherwise: "3 or more in use", wrong: :bad) }
    check(:cpu) { Checks::Graph.new(%(sum(rate(node_cpu_seconds_total{#{on}, mode!="idle"}[5m]))), label: "CPU cores in use, of 4", hours: 6, digits: 1) }
    check(:pods) { Checks::Reading.new(%(topk(5, sum by (pod) (rate(container_cpu_usage_seconds_total{#{on}, name!="", pod!=""}[5m])))), label: "Top 5 pods by CPU cores", digits: 2) }
    check(:kubectl) { Checks::Kubectl.new(:pods, label: "Pods assigned to #{node}", node:) if kubernetes_node }

    cause(:cool) { "The highest sensor reading is now below 75°C." if ok?(:cool) }
    cause(:cool) { "No current temperature reading is available. Check the fan and airflow on #{node}." if unknown?(:cool) }
    cause(:others) { "Multiple hosts report elevated temperatures. Check ambient temperature and airflow." if bad?(:others) }
    cause(:busy, try: %i[cordon restart_service]) { "CPU usage averaged at least three cores over ten minutes. Cordoning #{node} prevents new pod placements and leaves existing pods running." if bad?(:busy) }
    cause(:cool) { "Other monitored hosts are below 70°C. Check fan operation and airflow on #{node}." if ok?(:others) }

    option :restart_service
    option(:cordon, node: :kubernetes_node) { kubernetes_node }
    option :restart_pi, machine: :node
    option :power_off_pi, machine: :node
  end
end
