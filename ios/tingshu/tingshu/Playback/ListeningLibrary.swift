import Foundation
import Observation

struct ListeningMark: Codable, Identifiable {
    let chapter: Int64
    let title: String
    let position: Int64
    var id: String { "\(chapter):\(position / 1000)" }
}

extension Album {
    var listeningKey: String { "\(source):\(albumId)" }
}

@Observable final class ListeningLibrary {
    static let shared = ListeningLibrary()
    private let defaults: UserDefaults
    private var heard: [String: Set<Int64>]
    private var marks: [String: [ListeningMark]]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let decoder = JSONDecoder()
        heard = (try? decoder.decode([String: Set<Int64>].self, from: defaults.data(forKey: "finished_chapters") ?? Data())) ?? [:]
        marks = (try? decoder.decode([String: [ListeningMark]].self, from: defaults.data(forKey: "listening_marks") ?? Data())) ?? [:]
    }

    func completed(_ key: String) -> Set<Int64> { heard[key] ?? [] }
    func bookmarks(_ key: String) -> [ListeningMark] { marks[key] ?? [] }

    func finish(_ chapter: Int64, in key: String) {
        guard heard[key, default: []].insert(chapter).inserted else { return }
        defaults.set(try? JSONEncoder().encode(heard), forKey: "finished_chapters")
    }

    func clear(_ key: String? = nil) {
        if let key { heard.removeValue(forKey: key) } else { heard.removeAll() }
        defaults.set(try? JSONEncoder().encode(heard), forKey: "finished_chapters")
    }

    func toggle(_ mark: ListeningMark, in key: String) {
        if let index = marks[key]?.firstIndex(where: { $0.id == mark.id }) {
            marks[key]?.remove(at: index)
        } else {
            marks[key, default: []].insert(mark, at: 0)
        }
        defaults.set(try? JSONEncoder().encode(marks), forKey: "listening_marks")
    }

    static func rate(_ value: Float) -> String {
        value.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    static func matches(_ chapters: [Chapter], query: String) -> [Int] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return Array(chapters.indices) }
        if let n = Int(text) { return n > 0 && n <= chapters.count ? [n - 1] : [] }
        return chapters.indices.filter { chapters[$0].title.localizedCaseInsensitiveContains(text) }
    }
}
