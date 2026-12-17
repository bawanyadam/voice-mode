import Foundation
import OSLog

// Keep a bounded timeline in each process's own cache for wireless debugging.
// Only pass stage names, timings and geometry. Never pass text or audio.
enum KeyboardDiagnostics {
    private static let queue = DispatchQueue(label: "com.adamgb.voicekeyboard.diagnostics")
    private static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"
    private static let file = URL.cachesDirectory.appending(path: "VoiceTiming-\(build).log")
    private static let logger = Logger(subsystem: "com.adamgb.voicekeyboard", category: "Timing")

    static func record(_ event: String) {
        let timestamp = Date.now.ISO8601Format(.iso8601(timeZone: .gmt, includingFractionalSeconds: true))
        let line = "\(timestamp) \(ProcessInfo.processInfo.processIdentifier) \(event)\n"
        queue.async {
            do {
                var history = (try? Data(contentsOf: file)) ?? Data()
                if history.count > 32_768 {
                    history = Data(history.suffix(16_384).drop(while: { $0 != 10 }).dropFirst())
                }
                history.append(contentsOf: line.utf8)
                try history.write(to: file, options: .atomic)
            } catch {
                logger.error("Could not save timing event.")
            }
        }
    }
}
