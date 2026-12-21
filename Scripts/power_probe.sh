#!/bin/bash
# Compile just the same read-only energy and battery readers as the popup.
set -eu
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/chill-power.XXXXXXXX")"
trap 'rm -f "$work/probe"; rmdir "$work"' EXIT
swiftc -j 1 -num-threads 1 Shared/*.swift Chill/Models/PowerFlow.swift \
  Chill/Core/ComponentMeter.swift Chill/Core/PowerFlowReader.swift \
  Scripts/power_probe.swift -o "$work/probe"
"$work/probe" "$@"
