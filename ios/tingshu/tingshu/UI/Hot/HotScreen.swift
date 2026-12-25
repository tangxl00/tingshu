import SwiftUI

/// v2.0.12：热榜 Tab——独立榜单页，四个榜单分段切换。
/// 数据全部复用听友FM现有 rank section，不新增音源接口：
/// - 热播榜 hot（服务端按播放量排序）
/// - 上升榜 new（服务端按最新上架排序）
/// - 完本榜 hot + 本地 status==0 过滤（filters 接口实测 0=已完结 / 1=连载中）
/// - 追更榜 serial（服务端连载榜）
/// 保留原榜单和排名角标，与其他音源共用宫格。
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
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("热榜").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                }
            }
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
            ScrollView {
                BookGrid {
                    ForEach(Array(displayedAlbums.enumerated()), id: \.element.id) { idx, album in
                        NavigationLink { AlbumScreen(album: album) } label: {
                            BookTile(book: album, rank: idx + 1)
                        }
                    }
                }.padding(.horizontal).padding(.bottom, 84)
            }.refreshable { await load() }
        }
    }

    private func load() async {
        didLoad = false
        await viewModel.load(target: .tingyouRank(section: selectedRank.section))
        didLoad = true
    }
}
