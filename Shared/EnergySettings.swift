import Foundation

/// User-selected system preferences. macOS applies the saved mode per source.
struct EnergySettings {
    enum Source: String, CaseIterable {
        case battery = "Battery Power:"
        case adapter = "AC Power:"

        var title: String { self == .battery ? "On Battery" : "On Charger" }
        fileprivate var flag: String { self == .battery ? "-b" : "-c" }
    }

    enum Mode: Int, CaseIterable {
        case adaptive = 0, saver = 1, full = 2

        var shortName: String {
            switch self {
            case .saver: return "Low"
            case .adaptive: return "Auto"
            case .full: return "High"
            }
        }

        var systemName: String {
            switch self {
            case .saver: return "Low Power"
            case .adaptive: return "Automatic"
            case .full: return "High Power"
            }
        }
    }

    struct Choice: Equatable {
        let source: Source
        let mode: Mode
    }

    private enum Key: String { case power = "powermode", low = "lowpowermode" }
    private var keys: [Source: Key] = [:]
    private var highSupported = false
    private(set) var modes: [Source: Mode] = [:]

    init(custom: String = "", capabilities: String = "") {
        highSupported = capabilities.split(whereSeparator: \.isWhitespace).contains("highpowermode")
        var section: Source?
        for line in custom.split(whereSeparator: \.isNewline) {
            let row = line.trimmingCharacters(in: .whitespaces)
            if row.hasSuffix(":") {
                section = Source(rawValue: row)
                continue
            }
            let fields = row.split(whereSeparator: \.isWhitespace)
            guard let section, fields.count == 2, let key = Key(rawValue: String(fields[0])),
                  let number = Int(fields[1]), let mode = Mode(rawValue: number),
                  key == .power || mode != .full, keys[section] != .power else { continue }
            keys[section] = key
            modes[section] = mode
        }
    }

    func options(for source: Source) -> [Mode] {
        guard let key = keys[source] else { return [] }
        return key == .power && highSupported ? [.saver, .adaptive, .full] : [.saver, .adaptive]
    }

    /// Display a saved High Power mode even if the capability query failed.
    /// Only options(for:) can authorize a change.
    func displayModes(for source: Source) -> [Mode] {
        let available = options(for: source)
        if modes[source] == .full, !available.contains(.full) { return available + [.full] }
        return available
    }

    /// Only constants from these enums can reach the root helper's pmset call.
    func arguments(for choice: Choice) -> [String]? {
        guard let key = keys[choice.source], options(for: choice.source).contains(choice.mode) else { return nil }
        return [choice.source.flag, key.rawValue, String(choice.mode.rawValue)]
    }

    /// Runs in the helper. Success means the saved mode read back.
    static func change(to choice: Choice, read: () -> EnergySettings = current,
                       write: ([String]) -> Bool = { pmset($0) != nil }) -> Bool {
        let saved = read()
        if saved.modes[choice.source] == choice.mode { return true }
        guard let arguments = saved.arguments(for: choice), write(arguments) else { return false }
        return read().modes[choice.source] == choice.mode
    }

    static func current() -> EnergySettings {
        EnergySettings(custom: pmset(["-g", "custom"]) ?? "", capabilities: pmset(["-g", "cap"]) ?? "")
    }

    private static func pmset(_ arguments: [String]) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
