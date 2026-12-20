import Foundation

/// All branches come from a single AppleSmartBattery snapshot in milliwatts.
/// Never combine PSTR, charger nameplate capacity or a previous poll with it.
struct PowerFlow: Equatable {
    let input: Double
    let battery: Double  // positive charging, negative discharging
    let system: Double

    init?(telemetry: [String: Any], external: Bool) {
        func watts(_ key: String) -> Double? {
            guard let number = telemetry[key] as? NSNumber else { return nil }
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let value = number.doubleValue / 1000
            guard value.isFinite, abs(value) <= 500 else { return nil }
            return value
        }
        guard let load = watts("SystemLoad"), load > 0 else { return nil }
        if external {
            guard let adapter = watts("SystemPowerIn"), adapter > 0,
                  let charge = watts("BatteryPower"),
                  abs(adapter - load - charge) <= max(0.5, adapter * 0.02) else { return nil }
            input = adapter
            battery = charge
        } else {
            // On battery the adapter/charging fields can remain latched.
            // The Mac's measured load has a single source.
            input = 0
            battery = -load
        }
        system = load
    }
}
