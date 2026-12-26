import SwiftUI

struct BookGrid<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.dynamicTypeSize) private var type
    @ViewBuilder let content: () -> Content

    var body: some View {
        let count = type.isAccessibilitySize ? 2 : (width == .regular ? 5 : 3)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
                                 count: count), spacing: 16) {
            content()
        }.buttonStyle(.plain)
    }
}

struct BookTile: View {
    let book: Album
    var showSource = false
    var rank: Int? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                GeometryReader { geo in
                    CoverImage(url: book.coverUrl, size: geo.size.width, source: book.source)
                }
            }
            .overlay(alignment: .topLeading) {
                if let rank {
                    Text("\(rank)").font(.caption.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(rank <= 3 ? Color.orange : Color.black.opacity(0.65), in: Capsule())
                        .padding(4)
                }
            }
            Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(2)
            HStack(spacing: 3) {
                Text(book.teller ?? book.author ?? SourceRegistry.displayName(src: book.source))
                    .lineLimit(1)
                if let count = book.chapterCount {
                    Text("· \(count)集").lineLimit(1).layoutPriority(1)
                }
            }.font(.caption).foregroundStyle(.secondary)
            if showSource || book.status == 0 || (book.source == SourceRegistry.YTYSXS && (book.playCount ?? 0) > 0) {
                HStack(spacing: 4) {
                    if showSource {
                        Text(SourceRegistry.displayName(src: book.source))
                            .foregroundStyle(Color.accentColor).layoutPriority(1)
                    }
                    if book.status == 0 { Text("完结") }
                    if book.source == SourceRegistry.YTYSXS, let plays = book.playCount, plays > 0 {
                        Text("\(plays)次")
                    }
                }.font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }.contentShape(Rectangle())
    }
}
