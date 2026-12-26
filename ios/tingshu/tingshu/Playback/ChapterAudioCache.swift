import Foundation

/// 后续章节音频的本地预缓存。
///
/// 设计要点：
/// - 只缓存整章音频文件，文件名由占位 URI 稳定派生；
/// - 使用现有 proxySession 下载，保留 B站 CDN 的 Referer/UA 与证书固定口径；
/// - 最多保留 10 个文件 / 300MB，优先保留当前章、接下来要听的章节和本书的新章；
/// - 下载中写入 .part，完成后原子改名，避免半文件被误命中。
final class ChapterAudioCache {
    static let shared = ChapterAudioCache()

    static let maxFiles = 10
    static let maxBytes: Int64 = 300 * 1024 * 1024

    private let fileManager = FileManager.default
    private let lock = NSLock()
    private var inFlight: [String: Task<URL?, Never>] = [:]

    private var priority = Priority()

    private init() {}

    func prioritize(source: String, albumId: Int64, chapters: [Int]) {
        let next = Priority(source: source, albumId: albumId, chapters: chapters)
        lock.lock()
        priority = next
        lock.unlock()
    }

    /// 文件名净化：占位 URI 含 scheme / 冒号 / 斜杠，直接做文件名不安全。
    static func sanitizedFileName(forKey key: String) -> String {
        sanitizedStem(key) + ".m4a"
    }

    private static func sanitizedStem(_ key: String) -> String {
        let replaced = key.replacingOccurrences(
            of: "[^A-Za-z0-9_.-]",
            with: "_",
            options: .regularExpression
        )
        return String(replaced.prefix(180))
    }

    private var rootDirectory: URL {
        let base = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("ChapterAudioPrefetch", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    /// 命中返回本地文件 URL；未命中返回 nil。
    func cachedFileURL(forKey key: String) -> URL? {
        let url = rootDirectory.appendingPathComponent(Self.sanitizedFileName(forKey: key))
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// 后台预取一章。重复 key 复用同一 Task，避免并发重复下载。
    func prefetch(key: String, request: URLRequest, session: URLSession) async -> URL? {
        if let existing = cachedFileURL(forKey: key) { return existing }

        lock.lock()
        if let running = inFlight[key] {
            lock.unlock()
            return await running.value
        }
        let task = Task { [weak self] () -> URL? in
            guard let self else { return nil }
            let dest = self.rootDirectory.appendingPathComponent(Self.sanitizedFileName(forKey: key))
            let partial = dest.deletingLastPathComponent()
                .appendingPathComponent(dest.lastPathComponent + ".part")
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode), !data.isEmpty,
                      Int64(data.count) <= Self.maxBytes else {
                    try? self.fileManager.removeItem(at: partial)
                    return nil
                }
                try data.write(to: partial, options: .atomic)
                return try self.install(partial: partial, dest: dest)
            } catch {
                try? self.fileManager.removeItem(at: partial)
                return nil
            }
        }
        inFlight[key] = task
        lock.unlock()

        let result = await task.value
        lock.lock()
        inFlight.removeValue(forKey: key)
        lock.unlock()
        return result
    }

    struct Entry {
        let name: String
        let date: Date
        let size: Int64
    }

    struct Priority {
        private let prefix: String?
        private let window: [String]

        init() {
            prefix = nil
            window = []
        }

        init(source: String, albumId: Int64, chapters: [Int]) {
            let base = PlayUri.chapterPrefix(src: source, albumId: albumId)
            prefix = ChapterAudioCache.sanitizedStem(base)
            window = chapters.map { ChapterAudioCache.sanitizedFileName(forKey: base + String($0)) }
        }

        private func rank(_ name: String) -> Int {
            guard let prefix, name.hasPrefix(prefix) else { return 0 }
            guard let index = window.firstIndex(of: name) else { return 1 }
            return window.count + 1 - index
        }

        func evictions(_ entries: [Entry]) -> [String] {
            let ordered = entries.sorted {
                let left = rank($0.name), right = rank($1.name)
                return left == right ? $0.date > $1.date : left > right
            }
            var count = 0
            var bytes: Int64 = 0
            var removed: [String] = []
            for entry in ordered {
                if count == ChapterAudioCache.maxFiles || entry.size > ChapterAudioCache.maxBytes - bytes {
                    removed.append(entry.name)
                } else {
                    count += 1
                    bytes += entry.size
                }
            }
            return removed
        }
    }

    /// 追更和播放预取共用容量，仅处理已完成的音频，跳过仍在写入的 .part。
    private func install(partial: URL, dest: URL) throws -> URL? {
        lock.lock()
        defer { lock.unlock() }
        if fileManager.fileExists(atPath: dest.path) {
            try? fileManager.removeItem(at: partial)
            return dest
        }
        try fileManager.moveItem(at: partial, to: dest)
        let contents = try fileManager.contentsOfDirectory(
            at: rootDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey],
            options: .skipsHiddenFiles)
        let entries = contents.compactMap { url -> Entry? in
            guard url.pathExtension == "m4a",
                  let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true, let size = values.fileSize,
                  let date = values.contentModificationDate else { return nil }
            return Entry(name: url.lastPathComponent, date: date, size: Int64(size))
        }
        let directory = dest.deletingLastPathComponent()
        for name in priority.evictions(entries) {
            try? fileManager.removeItem(at: directory.appendingPathComponent(name))
        }
        return fileManager.fileExists(atPath: dest.path) ? dest : nil
    }
}
