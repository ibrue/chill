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

    /// Only constants from these enums can enter the privileged command.
    func command(for choice: Choice) -> String? {
        guard let key = keys[choice.source], options(for: choice.source).contains(choice.mode),
              modes[choice.source] != choice.mode else { return nil }
        return "/usr/bin/pmset \(choice.source.flag) \(key.rawValue) \(choice.mode.rawValue)"
    }

    /// Check for intervening changes before prompting, then verify the saved
    /// value. An authorization failure or unreadable result is never success.
    func applying(_ choice: Choice, read: () -> EnergySettings,
                  authorize: (String) -> Bool) -> (settings: EnergySettings, confirmed: Bool) {
        let current = read()
        guard let command = command(for: choice),
              modes[choice.source] == current.modes[choice.source],
              current.command(for: choice) == command else { return (current, false) }
        let approved = authorize(command)
        let result = read()
        return (result, approved && result.modes[choice.source] == choice.mode)
    }
}
