import SwiftUI

/// v2.0.12：热播 Tab——独立榜单页，四个榜单分段切换。
/// 数据全部复用听友FM现有 rank section，不新增音源接口：
/// - 热播榜 hot（服务端按播放量排序）
/// - 上升榜 new（服务端按最新上架排序）
/// - 完本榜 hot + 本地 status==0 过滤（filters 接口实测 0=已完结 / 1=连载中）
/// - 追更榜 serial（服务端连载榜）
/// 排版对齐发现页 AlbumRow（封面 70 + 标题 + 作者 + 集数），仅保留排名角标。
struct HotScreen: View {
    @Environment(\.appContainer) private var container
    @State private var viewModel = DiscoverViewModel()
    @State private var selectedRank: RecommendationService.RankTab = .hot
    @State private var didLoad = false

    /// 当前榜单展示数据：完本榜走本地过滤，其余直接用服务端排序结果。
    private var displayedAlbums: [Album] {
        selectedRank.filtersFinished
            ? RecommendationService.finishedOnly(viewModel.albums)
            : viewModel.albums
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("榜单", selection: $selectedRank) {
                    ForEach(RecommendationService.RankTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                content
            }
            .navigationTitle("热播")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                guard let container else { return }
                viewModel.attach(apiClient: container.apiClient)
                await load()
            }
            .onChange(of: selectedRank) { _, _ in
                Task { await load() }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let error = viewModel.loadError, displayedAlbums.isEmpty {
            VStack(spacing: 12) {
                Spacer()
                Text(error).foregroundStyle(.secondary)
                Button("重试") { Task { await load() } }
                Spacer()
            }
        } else if displayedAlbums.isEmpty && !didLoad {
            ProgressView()
        } else if displayedAlbums.isEmpty {
            ContentUnavailableView(
                "暂无榜单",
                systemImage: "flame",
                description: Text("稍后再试或更换网络")
            )
        } else {
            List {
                ForEach(Array(displayedAlbums.enumerated()), id: \.element.id) { idx, album in
                    NavigationLink {
                        AlbumScreen(album: album)
                    } label: {
                        HStack(spacing: 12) {
                            // 排名角标叠在封面上（保持发现页 AlbumRow 的 70pt 封面规格）
                            ZStack(alignment: .topLeading) {
                                CoverImage(url: album.coverUrl, size: 70, source: album.source)
                                Text("\(idx + 1)")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.orange.opacity(0.9))
                                    .clipShape(Capsule())
                                    .padding(3)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(album.title).lineLimit(2).font(.subheadline)
                                if let author = album.author, !author.isEmpty {
                                    Text(author).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                                }
                                if let count = album.chapterCount {
                                    Text("\(count)集").font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private func load() async {
        didLoad = false
        await viewModel.load(target: .tingyouRank(section: selectedRank.section))
        didLoad = true
    }
}
