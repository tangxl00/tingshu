import Foundation
import SwiftData

/// 生命周期跟随应用容器，不随各个标签页的创建、销毁而重置。
@MainActor
final class ShelfUpdates {
    private var started = false
    static let maxNewChapters = 5

    func startIfNeeded(container: AppContainer) {
        guard !started else { return }
        started = true
        Task(priority: .utility) {
            let context = container.modelContainer.mainContext
            guard let favorites = try? context.fetch(FetchDescriptor<FavoriteModel>()) else { return }
            var descriptor = FetchDescriptor<HistoryModel>(
                sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
            descriptor.fetchLimit = 1
            var preferred = container.playbackManager.currentAlbum?.listeningKey
            if preferred == nil, let latest = try? context.fetch(descriptor).first {
                preferred = "\(latest.src):\(latest.albumId)"
                ChapterAudioCache.shared.prioritize(source: latest.src, albumId: latest.albumId,
                                                   chapters: [latest.chapterIdx])
            }
            await Self.refresh(
                books: favorites.map { $0.toAlbum() },
                preferred: preferred,
                eligible: { book in
                    guard container.sourceEnabledStore.enabledSearchSources().contains(book.source) else { return false }
                    return await container.albumRepository.isFavorite(src: book.source, albumId: book.albumId)
                },
                load: { book in
                    try await container.sourceRouter.chapters(
                        src: book.source, albumId: book.albumId,
                        detailPath: book.detailPath, forceRefresh: true)
                },
                cache: { book, chapter in
                    await container.playbackManager.cacheUpdate(book, chapter: chapter)
                },
                changed: { ListeningLibrary.shared.revision += 1 }
            )
        }
    }

    static func refresh(
        books: [Album],
        preferred: String? = nil,
        defaults: UserDefaults = .standard,
        eligible: @escaping @MainActor (Album) async -> Bool,
        load: @MainActor (Album) async throws -> [Chapter],
        cache: @escaping @MainActor (Album, Chapter) async -> Void,
        changed: () -> Void = {}
    ) async {
        var checked = Set<String>()
        var downloads: Task<Void, Never>?
        let ordered = books.filter { $0.listeningKey == preferred }
            + books.filter { $0.listeningKey != preferred }
        let snapshot = ordered.map { book in
            (book, defaults.object(forKey: "total_" + book.listeningKey) as? Int ?? book.chapterCount ?? 0)
        }
        for (book, prior) in snapshot {
            if Task.isCancelled { break }
            let key = book.listeningKey
            guard book.source != "import", checked.insert(key).inserted,
                  await eligible(book),
                  let list = try? await load(book), !list.isEmpty,
                  await eligible(book) else { continue }

            // 详情页可能已读到本次更新。只标注尚未看到的章节，不因短目录回退。
            let seen = defaults.object(forKey: "total_" + key) as? Int ?? prior
            if list.count > seen {
                defaults.set(list.count, forKey: "total_" + key)
                if seen > 0 {
                    let added = defaults.integer(forKey: "new_" + key) + list.count - seen
                    defaults.set(added, forKey: "new_" + key)
                }
                changed()
            }

            // 没有可信基线时只记录总数。目录和音频各自串行，慢下载不阻塞追更。
            guard prior > 0, list.count > prior else { continue }
            let fresh = Array(list.dropFirst(prior).lazy.filter { !$0.isPaid }.prefix(maxNewChapters))
            let previous = downloads
            downloads = Task(priority: .utility) {
                await previous?.value
                for chapter in fresh {
                    guard !Task.isCancelled, await eligible(book) else { return }
                    await cache(book, chapter)
                }
            }
        }
        await downloads?.value
    }
}
