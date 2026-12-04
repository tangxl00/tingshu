import SwiftUI
import SwiftData

/// v2.0.10：时间戳书签列表——展示所有书签，点击直达对应章节位置，可删除。
struct BookmarkListScreen: View {
    @Environment(\.appContainer) private var container
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \BookmarkModel.createdAt, order: .reverse) private var bookmarks: [BookmarkModel]

    var body: some View {
        Group {
            if bookmarks.isEmpty {
                ContentUnavailableView(
                    "还没有书签",
                    systemImage: "bookmark",
                    description: Text("播放时点「书签」按钮，即可记录当前章节的时间点")
                )
            } else {
                List {
                    ForEach(bookmarks) { bm in
                        bookmarkRow(bm)
                    }
                    .onDelete { indexSet in
                        for idx in indexSet {
                            let bm = bookmarks[idx]
                            modelContext.delete(bm)
                        }
                        try? modelContext.save()
                    }
                }
            }
        }
        .navigationTitle("书签")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func bookmarkRow(_ bm: BookmarkModel) -> some View {
        Button {
            jumpTo(bm)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(bm.albumTitle).font(.subheadline).lineLimit(1)
                    Spacer()
                    Text(bm.positionText).font(.caption).monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Text("\(bm.chapterTitle)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let note = bm.note, !note.isEmpty {
                    Text(note).font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 通过历史定位：把书签指向的书与位置写入历史，再由播放器恢复入口直达。
    private func jumpTo(_ bm: BookmarkModel) {
        guard let pm = container?.playbackManager else { return }
        // 复用现有 SourceRouter：拿到该书的章节列表后定位到目标章与位置。
        Task {
            let album = bm.toAlbum()
            let chapters = try? await container?.sourceRouter.chapters(
                src: bm.src, albumId: bm.albumId, detailPath: nil)
            guard let chapters, bm.chapterIdx < chapters.count else { return }
            await MainActor.run {
                pm.prepareQueue(album: album, chapters: chapters, startIdx: bm.chapterIdx,
                                 startPosMs: bm.positionMs)
                pm.play()
            }
        }
    }
}

extension BookmarkModel {
    func toAlbum() -> Album {
        Album(albumId: albumId, title: albumTitle, author: nil, teller: nil,
              coverUrl: nil, intro: nil, category: nil, categoryId: nil,
              type: nil, typeId: nil, status: nil, chapterCount: nil,
              updatedAt: nil, playCount: nil, available: nil,
              source: src, detailPath: nil)
    }
}

/// v2.0.10：添加书签面板——显示当前章与时间点，可附一句话备注。
struct BookmarkComposerSheet: View {
    @Binding var note: String
    let chapterTitle: String
    let positionText: String
    let saved: Bool
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Label("在当前时间点添加书签", systemImage: "bookmark.badge.plus")
                    .font(.headline)
                VStack(alignment: .leading, spacing: 4) {
                    Text(chapterTitle).font(.subheadline)
                    Text("位置 \(positionText)").font(.caption).foregroundStyle(.secondary)
                }
                TextField("备注（可选）", text: $note)
                    .textFieldStyle(.roundedBorder)
                Spacer()
            }
            .padding(16)
            .navigationTitle("添加书签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { note = ""; dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { onSave(note) }
                }
            }
        }
    }
}
