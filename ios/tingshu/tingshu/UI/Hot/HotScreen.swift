import SwiftUI

/// v2.0.11：热播 Tab——独立榜单页。
/// 数据复用听友FM recommend 榜单（DiscoverViewModel.loadRank），
/// 本地按播放量排序，不新增音源接口。与发现页书库互斥由各页独立承担，
/// 本页只负责榜单展示。
struct HotScreen: View {
    @Environment(\.appContainer) private var container
    @State private var viewModel = DiscoverViewModel()
    @State private var ranked: [RecommendationService.Candidate] = []
    @State private var didLoad = false

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        NavigationStack {
            Group {
                if let error = viewModel.loadError, ranked.isEmpty {
                    VStack(spacing: 12) {
                        Text(error).foregroundStyle(.secondary)
                        Button("重试") { Task { await load() } }
                    }
                } else if ranked.isEmpty && !didLoad {
                    ProgressView()
                } else if ranked.isEmpty {
                    ContentUnavailableView(
                        "暂无榜单",
                        systemImage: "flame",
                        description: Text("稍后再试或更换网络")
                    )
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(Array(ranked.enumerated()), id: \.element.id) { idx, c in
                                NavigationLink {
                                    AlbumScreen(album: c.toAlbum())
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        ZStack(alignment: .topLeading) {
                                            CoverImage(url: c.coverUrl, size: 100, source: c.src)
                                            Text("\(idx + 1)")
                                                .font(.caption.bold())
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.orange.opacity(0.9))
                                                .clipShape(Capsule())
                                                .padding(5)
                                        }
                                        Text(c.title)
                                            .font(.subheadline)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)
                                        if let author = c.author, !author.isEmpty {
                                            Text(author)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("热播")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                guard let container else { return }
                viewModel.attach(apiClient: container.apiClient)
                await load()
            }
        }
    }

    private func load() async {
        await viewModel.load(target: .tingyouRank(section: "recommend"))
        ranked = RecommendationService.hotRank(
            viewModel.albums.map { a in
                RecommendationService.Candidate(
                    src: a.source, albumId: a.albumId, title: a.title,
                    author: a.author, teller: a.teller,
                    category: a.category, coverUrl: a.coverUrl,
                    playCount: a.playCount.map { Int($0) })
            }, limit: 30)
        didLoad = true
    }
}
