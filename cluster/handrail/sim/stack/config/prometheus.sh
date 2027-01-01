#!/bin/sh
# Fills Prometheus with the past of the simulated HomeCloud, and starts it
set -eu
mkdir -p /prometheus/data
wget -q -O /prometheus/past http://world:8900/history.openmetrics
promtool tsdb create-blocks-from --max-block-duration=336h openmetrics /prometheus/past /prometheus/data > /dev/null
rm /prometheus/past
exec prometheus --config.file=/shared/prometheus/prometheus.yml --storage.tsdb.path=/prometheus/data --storage.tsdb.retention.time=30d
