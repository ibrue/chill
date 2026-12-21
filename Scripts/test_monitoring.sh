#!/bin/bash
# Offline only. No app, XPC connection, live probe or power-setting changes.
# Scripts/installer_handoff_test.sh covers the installer separately.
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build/monitoring
export CLANG_MODULE_CACHE_PATH="$PWD/.build/monitoring/cache"
swiftc Shared/SMCKeys.swift Chill/Models/MonitorSnapshot.swift Scripts/monitor_tests.swift -o .build/monitoring/monitor
.build/monitoring/monitor
swiftc Shared/*.swift Chill/Models/MonitorSnapshot.swift Chill/Core/DeveloperTest.swift Scripts/developer_test_tests.swift -o .build/monitoring/developer-test
.build/monitoring/developer-test
swiftc Shared/*.swift Chill/Models/PowerFlow.swift Chill/Core/{ComponentMeter,PowerFlowReader}.swift Scripts/power_tests.swift -o .build/monitoring/power
.build/monitoring/power
swiftc Shared/*.swift ChillHelper/{ChillHelperDaemon,SMCBridgeHelper}.swift Scripts/helper_monitor_tests.swift -o .build/monitoring/helper-monitor
.build/monitoring/helper-monitor
swiftc Shared/*.swift ChillHelper/{ChillHelperDaemon,SMCBridgeHelper}.swift Scripts/fan_ack_tests.swift -o .build/monitoring/fan-ack
.build/monitoring/fan-ack
swiftc Shared/SMCKeys.swift Chill/Models/Monitor{History,Snapshot}.swift Scripts/history_tests.swift -o .build/monitoring/history
.build/monitoring/history
swift Scripts/monitor_probe.swift --self-test
swiftc Shared/*.swift Chill/Models/*.swift Chill/Core/{AppEnergyReader,ChillSettingsStore,FanController,PowerMonitor,ProfileApplier,ProfileEngine,SensorManager}.swift Scripts/adaptive_tests.swift -o .build/monitoring/adaptive
.build/monitoring/adaptive
swiftc Shared/*.swift Chill/Models/*.swift Chill/Core/{AppEnergyReader,ChillSettingsStore,FanController,PowerMonitor,ProfileApplier,ProfileEngine,SensorManager}.swift Scripts/timed_max_tests.swift -o .build/monitoring/timed-max
.build/monitoring/timed-max
