import Foundation
import Observation

@MainActor
@Observable
final class LogStore {
    enum Level: String, Sendable {
        case info, success, error, raw
    }

    struct Entry: Identifiable, Sendable {
        let id = UUID()
        let time: Date
        let level: Level
        let text: String
    }

    let name: String
    private(set) var entries: [Entry] = []

    init(name: String) {
        self.name = name
    }

    func append(_ text: String, level: Level = .info) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        entries.append(Entry(time: Date(), level: level, text: clean))
        if entries.count > 1500 {
            entries.removeFirst(entries.count - 1500)
        }
        AppPaths.log("[\(name)] \(clean)")
    }

    func clear() {
        entries.removeAll()
    }
}
