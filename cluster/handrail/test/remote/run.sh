#!/bin/bash
# Tests what the key of Handrail can do on the Pis and the VM, in a container
set -euo pipefail
cd "$(dirname "$0")/../../../.."
docker run --rm -v "$PWD:/repo:ro" "${DEBIAN_IMAGE:-debian:trixie-slim}" bash /repo/cluster/handrail/test/remote/inside.sh
