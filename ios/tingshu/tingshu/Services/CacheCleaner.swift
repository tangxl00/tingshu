import Foundation

/// 缓存清理服务（v2.0.5）。
///
/// 语义：只清理**临时缓存**，不触碰用户主动添加的离线下载（ChapterAudioCache 的
/// 预取目录即本章清理对象，但用户显式加入书架的离线缓存走独立出口，不在本模块范围）。
/// 范围：
/// - Caches/ChapterAudioPrefetch（后续章节音频预取，最大头）；
/// - Caches/DiscoverCache（发现页分类缓存）；
/// - Caches/YtysxsCache（悦听章节列表 24h 磁盘缓存；清后下次进书重拉，等价于强制刷新）；
/// - URLCache.shared 的磁盘+内存缓存（封面图片，由 CoverImageCache 共用）。
///
/// 设计要点：统计与清理走同一组目录，口径一致；删除失败静默跳过。
enum CacheCleaner {
    private static let fileManager = FileManager.default

    private static var cacheDirectories: [URL] {
        let base = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return ["ChapterAudioPrefetch", "DiscoverCache", "YtysxsCache"].map {
            base.appendingPathComponent($0, isDirectory: true)
        }
    }

    /// 统计临时缓存占用字节数（含 URLCache 磁盘用量）。
    static func cacheSizeBytes() -> Int64 {
        var total: Int64 = 0
        for dir in cacheDirectories {
            guard let files = try? fileManager.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.fileSizeKey]
            ) else { continue }
            for file in files {
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                total += Int64(size)
            }
        }
        total += Int64(URLCache.shared.currentDiskUsage)
        return total
    }

    /// 清理临时缓存，返回释放字节数。
    @discardableResult
    static func clear() -> Int64 {
        let before = cacheSizeBytes()
        for dir in cacheDirectories {
            guard let files = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            else { continue }
            for file in files {
                try? fileManager.removeItem(at: file)
            }
        }
        URLCache.shared.removeAllCachedResponses()
        return max(0, before - cacheSizeBytes())
    }

    /// 人类可读体积。
    static func format(_ bytes: Int64) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
    }
}
