import Foundation

/// Local, rolling CPU energy deltas. No estimates from the Mac-wide power meter.
struct AppEnergy {
    struct Application {
        let pid: pid_t
        let bundleID: String?
        let bundleURL: URL?
        let regular: Bool
        let launched: Date?
    }

    struct Counter {
        let app: pid_t
        let start: UInt64
        let nanojoules: UInt64
        var ownerLaunch: Date?
    }

    struct Reading: Identifiable, Equatable {
        let id: pid_t
        let watts: Double

        var formatted: String {
            watts < 0.01 ? "<0.01 W" : String(format: watts < 1 ? "%.2f W" : "%.1f W", watts)
        }
    }

    enum State: Equatable {
        case measuring, unavailable
        case ready([Reading])
    }

    /// Group instances of the same app. Some registered helpers are relaunched
    /// by launchd, so use an exact enclosing app bundle when ancestry is lost.
    static func roots(_ applications: [Application]) -> [pid_t: pid_t] {
        var result: [pid_t: pid_t] = [:]
        var bundles: [String: pid_t] = [:]
        var locations: [String: pid_t] = [:]
        for app in applications.sorted(by: { $0.pid < $1.pid }) where app.regular {
            var owner = app.pid
            if let id = app.bundleID, !id.isEmpty {
                owner = bundles[id] ?? app.pid
                bundles[id] = owner
            }
            result[app.pid] = owner
            if let url = app.bundleURL { locations[url.path] = owner }
        }
        for helper in applications where !helper.regular {
            guard var url = helper.bundleURL, url.isFileURL else { continue }
            while url.pathComponents.count > 1 {
                if let owner = locations[url.path] {
                    result[helper.pid] = owner
                    break
                }
                url.deleteLastPathComponent()
            }
        }
        return result
    }

    /// Stop at the nearest known application. Unattributed jobs and system
    /// daemons cannot displace an app in the top five.
    static func owners(parents: [pid_t: pid_t], roots: [pid_t: pid_t]) -> [pid_t: pid_t] {
        var children: [pid_t: [pid_t]] = [:]
        for (pid, parent) in parents { children[parent, default: []].append(pid) }
        var result = roots
        var queue = Array(roots.keys)
        while let pid = queue.popLast() {
            for child in children[pid] ?? [] where result[child] == nil {
                result[child] = result[pid]
                queue.append(child)
            }
        }
        return result
    }

    private struct Owner: Hashable {
        let pid: pid_t
        let launch: Date?
        let start: UInt64?
    }

    private struct Interval {
        let start: Date
        let joules: [Owner: Double]
    }

    private var previous: [pid_t: Counter] = [:]
    private var lastDate: Date?
    private var intervals: [Interval] = []

    mutating func record(_ current: [pid_t: Counter], at now: Date) -> State {
        defer { previous = current; lastDate = now }
        guard current.values.contains(where: { $0.nanojoules > 0 }) else {
            intervals.removeAll()
            return .unavailable
        }
        guard let lastDate, (0.1...3).contains(now.timeIntervalSince(lastDate)), !previous.isEmpty else {
            intervals.removeAll()
            return .measuring
        }

        var energy: [Owner: Double] = [:]
        for (pid, value) in current {
            guard let old = previous[pid], old.start == value.start, old.app == value.app,
                  old.ownerLaunch == value.ownerLaunch, value.nanojoules >= old.nanojoules else { continue }
            // A readable child still counts if macOS denied the parent's
            // energy counter. Require a stable launch identity in that case.
            let root = current[value.app]?.start
            if value.ownerLaunch == nil {
                guard let root, previous[value.app]?.start == root else { continue }
            }
            let owner = Owner(pid: value.app, launch: value.ownerLaunch,
                              start: value.ownerLaunch == nil ? root : nil)
            energy[owner, default: 0] += Double(value.nanojoules - old.nanojoules) / 1e9
        }
        guard !energy.isEmpty else {
            intervals.removeAll()
            return .measuring
        }
        // Sum measured intervals, including the observed work of helpers
        // that exited within the window. Divide by actual elapsed time.
        intervals.append(Interval(start: lastDate, joules: energy))
        while intervals.count > 1, now.timeIntervalSince(intervals[0].start) > 2.25 {
            intervals.removeFirst()
        }
        let readings = energy.keys.compactMap { owner -> Reading? in
            // A newly launched app may have just one measured interval in a
            // full window. Missing samples are unknown, never zero-watt time.
            var joules = 0.0
            var start = now
            for interval in intervals.reversed() {
                guard let measured = interval.joules[owner] else { break }
                joules += measured
                start = interval.start
            }
            guard joules > 0, start < now else { return nil }
            return Reading(id: owner.pid, watts: joules / now.timeIntervalSince(start))
        }.sorted { $0.watts == $1.watts ? $0.id < $1.id : $0.watts > $1.watts }
        return .ready(Array(readings.prefix(5)))
    }
}
