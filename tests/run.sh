#!/bin/sh
# Usage: tests/run.sh [all|lint|test]. Needs only Docker on a Linux host.
# "test" starts privileged containers and uses the 10.10.40.0/24 subnet.
set -eu
repo=$(cd "$(dirname "$0")/.." && pwd)
docker build -q -t nl-test-controller -f "$repo/tests/controller.Dockerfile" "$repo/tests" >/dev/null
exec docker run --rm --init -v /var/run/docker.sock:/var/run/docker.sock -v "$repo:/src:ro" \
  nl-test-controller bash /src/tests/inside.sh "${1:-all}"
