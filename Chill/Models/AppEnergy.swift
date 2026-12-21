import Foundation

/// Stagger four two-second measurements so the popup can refresh every
/// half second without treating a one-second burst as sustained demand.
struct PopupAppEnergy {
    private var windows = Array(repeating: AppEnergy(), count: 4)
    private var index = 0
    private var lastSample: Date?

    mutating func record(_ current: [pid_t: AppEnergy.Counter], at now: Date) -> AppEnergy.State {
        guard current.values.contains(where: { $0.nanojoules > 0 }) else {
            self = PopupAppEnergy()
            return .unavailable
        }
        if let lastSample, !(0.25...1).contains(now.timeIntervalSince(lastSample)) {
            self = PopupAppEnergy()
        }
        lastSample = now
        defer { index = (index + 1) % windows.count }
        return windows[index].record(current, at: now)
    }
}

/// Two consecutive intervals at or above 1 W. These are CPU energy deltas only,
/// independent of the Mac power graph, fan profile and energy mode.
struct AppEnergy {
    struct Counter {
        let app: pid_t
        let start: UInt64
        let nanojoules: UInt64
    }

    struct Reading: Identifiable, Equatable {
        let id: pid_t
        let watts: Double
    }

    enum State: Equatable {
        case measuring, unavailable
        case ready([Reading])
    }

    private var previous: [pid_t: Counter] = [:]
    private var lastDate: Date?
    private var lastWatts: [pid_t: Double]?

    /// Find the nearest regular app. A nested app owns its own helpers.
    static func owners(parents: [pid_t: pid_t], apps: Set<pid_t>) -> [pid_t: pid_t] {
        var children: [pid_t: [pid_t]] = [:]
        for (pid, parent) in parents { children[parent, default: []].append(pid) }
        var result = Dictionary(uniqueKeysWithValues: apps.map { ($0, $0) })
        var queue = Array(apps)
        while let pid = queue.popLast() {
            for child in children[pid] ?? [] where result[child] == nil {
                result[child] = result[pid]
                queue.append(child)
            }
        }
        // A job started outside a regular app can still be a large CPU load.
        // Count it individually rather than assigning it to a system daemon.
        for pid in parents.keys where result[pid] == nil { result[pid] = pid }
        return result
    }

    mutating func record(_ current: [pid_t: Counter], at now: Date) -> State {
        guard current.values.contains(where: { $0.nanojoules > 0 }) else {
            self = AppEnergy()
            return .unavailable
        }
        defer { previous = current; lastDate = now }
        let seconds = now.timeIntervalSince(lastDate ?? now)
        guard (1...5).contains(seconds), !previous.isEmpty else {
            lastWatts = nil
            return .measuring
        }
        var watts: [pid_t: Double] = [:]
        for (pid, value) in current {
            guard let old = previous[pid], old.start == value.start, old.app == value.app,
                  let root = current[value.app], previous[value.app]?.start == root.start,
                  value.nanojoules >= old.nanojoules else { continue }
            let delta = Double(value.nanojoules - old.nanojoules) / 1e9 / seconds
            watts[value.app, default: 0] += delta
        }

        guard watts.values.contains(where: { $0 > 0 }) else {
            lastWatts = nil
            return .unavailable
        }
        defer { lastWatts = watts }
        guard let lastWatts else { return .measuring }
        var readings: [Reading] = []
        for (pid, draw) in watts {
            guard draw >= 1, let previousDraw = lastWatts[pid], previousDraw >= 1 else { continue }
            readings.append(Reading(id: pid, watts: (draw + previousDraw) / 2))
        }
        readings.sort { $0.watts == $1.watts ? $0.id < $1.id : $0.watts > $1.watts }
        return .ready(Array(readings.prefix(3)))
    }
}
