import Foundation
import Observation

/// Lives across transient popovers so closing one during the system prompt
/// neither forgets the result nor issues a second request.
@Observable
final class EnergyController {
    private let queue = DispatchQueue(label: "com.chill.energy", qos: .utility)
    private(set) var settings = EnergySettings()
    private(set) var busy = false
    private(set) var message: String?

    func refresh() {
        guard !busy else { return }
        busy = true
        queue.async {
            let settings = Self.read()
            DispatchQueue.main.async {
                self.settings = settings
                self.busy = false
            }
        }
    }

    /// Called only after the user confirms a specific source and mode.
    func apply(_ choice: EnergySettings.Choice) {
        let initial = settings
        guard !busy, initial.command(for: choice) != nil else { return }
        busy = true
        message = nil
        queue.async {
            let result = initial.applying(choice, read: Self.read) { command in
                let script = "do shell script \"\(command)\" with administrator privileges"
                return Self.run("/usr/bin/osascript", ["-e", script]) != nil
            }
            DispatchQueue.main.async {
                self.settings = result.settings
                self.message = result.confirmed
                    ? nil : "Change unconfirmed. Check Battery settings."
                self.busy = false
            }
        }
    }

    private static func read() -> EnergySettings {
        EnergySettings(custom: run("/usr/bin/pmset", ["-g", "custom"]) ?? "",
                       capabilities: run("/usr/bin/pmset", ["-g", "cap"]) ?? "")
    }

    private static func run(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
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
