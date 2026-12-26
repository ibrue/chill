#!/bin/bash
# Offline only. No app, XPC connection, live probe or power-setting changes.
# Scripts/installer_handoff_test.sh covers the installer separately.
# Suites share nothing, so up to four build and run at once.
set -eu
cd "$(dirname "$0")/.."
OUT=.build/monitoring
mkdir -p "$OUT"
export CLANG_MODULE_CACHE_PATH="$PWD/$OUT/cache"

HELPER="ChillHelper/ChillHelperDaemon.swift ChillHelper/SMCBridgeHelper.swift"
CORE="$(echo Chill/Models/*.swift) $(for name in AppEnergyReader ChillSettingsStore FanController PowerMonitor ProfileApplier ProfileEngine SensorManager; do echo "Chill/Core/$name.swift"; done)"

suite() { # name, sources
    local name="$1"
    shift
    swiftc "$@" -o "$OUT/$name" && "$OUT/$name"
}
recovery() {
    swiftc Shared/*.swift $HELPER $CORE Chill/Core/AppMonitor.swift Chill/App/MainMenu.swift \
        Scripts/control_recovery_tests.swift -o "$OUT/recovery" || return 1
    local pids=() part failed=0
    for part in wake freeze retry sensors settings; do "$OUT/recovery" "$part" & pids+=($!); done
    for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
    return $failed
}

names=()
pids=()
failed=0
finish() {
    local i
    for i in "${!pids[@]}"; do
        if wait "${pids[$i]}"; then echo "--- ${names[$i]}: passed"; else echo "--- ${names[$i]}: FAILED"; failed=1; fi
        cat "$OUT/${names[$i]}.log"
    done
    names=()
    pids=()
}
start() { # name, command
    local name="$1"
    shift
    "$@" >"$OUT/$name.log" 2>&1 &
    names+=("$name")
    pids+=($!)
    if [ "${#pids[@]}" -ge 4 ]; then finish; fi
}

start recovery recovery
start adaptive suite adaptive Shared/*.swift $CORE Scripts/adaptive_tests.swift
start fan-ack suite fan-ack Shared/*.swift $HELPER Scripts/fan_ack_tests.swift
start timed-max suite timed-max Shared/*.swift $CORE Scripts/timed_max_tests.swift
start monitor suite monitor Shared/SMCKeys.swift Chill/Models/MonitorSnapshot.swift Scripts/monitor_tests.swift
start developer-test suite developer-test Shared/*.swift Chill/Models/MonitorSnapshot.swift Chill/Core/DeveloperTest.swift Scripts/developer_test_tests.swift
start power suite power Shared/*.swift Chill/Models/PowerFlow.swift Chill/Core/ComponentMeter.swift Chill/Core/PowerFlowReader.swift Scripts/power_tests.swift
start helper-monitor suite helper-monitor Shared/*.swift $HELPER Scripts/helper_monitor_tests.swift
start history suite history Shared/SMCKeys.swift Chill/Models/MonitorHistory.swift Chill/Models/MonitorSnapshot.swift Scripts/history_tests.swift
start probe swift Scripts/monitor_probe.swift --self-test
if [ "${#pids[@]}" -gt 0 ]; then finish; fi
exit $failed
