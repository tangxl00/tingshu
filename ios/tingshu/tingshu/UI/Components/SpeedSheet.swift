import SwiftUI

struct SpeedSheet: View {
    @Binding var speed: Float
    let onSelect: (Float) -> Void
    @Environment(\.dismiss) private var dismiss
    let presets: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 3.5, 4.0]

    var body: some View {
        NavigationStack {
            ScrollView {
                BookGrid {
                ForEach(presets, id: \.self) { s in
                    let selected = abs(speed - s) < 0.01
                    // build 28 · 倍速整行可点：把对勾并入 Button label 内部，
                    // 替代原 `Button(文本)` + 外部 `.checkmark(selected)` 的组合——
                    // 后者把 Spacer/对勾放在 Button 之外，命中区只剩数字文本。
                    Button {
                        select(s)
                        // build 26（写入确认反馈）：选择后延迟关闭，让底部「当前：Xx」
                        // 的更新可见——面板内值变了而主界面按钮没变 = 视图刷新断裂；
                        // 面板内也不变 = 写入未执行。一层 UI 分辨两种故障。
                        Task {
                            try? await Task.sleep(nanoseconds: 600_000_000)
                            dismiss()
                        }
                    } label: {
                        HStack {
                            Text("\(ListeningLibrary.rate(s))")
                                .foregroundStyle(selected ? Color.accentColor : .primary)
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.horizontal, 10).frame(minHeight: 52)
                        .background(selected ? Color.accentColor.opacity(0.12) : Color(.secondarySystemBackground),
                                    in: RoundedRectangle(cornerRadius: 12))
                        .contentShape(Rectangle())
                    }.buttonStyle(.pressable)
                }
                }.padding()
            }
            // build 26（写入确认反馈）：底部常驻显示当前生效值（Binding 实时读）。
            .safeAreaInset(edge: .bottom) {
                Text("当前：\(ListeningLibrary.rate(speed))")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .navigationTitle("播放速度")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    /// build 22 · P1 修复：原按钮只调 onSelect 从不写 speed——而调用点传的 onSelect 是空闭包，
    /// Binding 的 set 永远不触发，倍速点了没反应。先写 Binding 再回调，双保险。
    /// （internal 供单测 @testable 调用：验证 Binding set 确实被触发；dismiss 留在按钮层，测试不触碰环境。）
    /// build 26：dismiss 从按钮层同步调用改为延迟 0.6s（见上）——写入路径本身不变，
    /// 既有 SpeedSheetBindingTests 语义不受影响。
    func select(_ s: Float) {
        speed = s
        onSelect(s)
    }
}

struct ChapterGrid<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var size
    @ViewBuilder let content: () -> Content

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10),
                                 count: size == .regular ? 4 : 2), spacing: 10) {
            content()
        }
    }
}

struct ChapterListSheet: View {
    /// v2.4.2：章节列表分页——千章书不再一次性全部渲染，默认 60 章，
    /// 滚动到尾部时递增一页（对齐 Android 同构实现）。
    static let pageSize = 60
    let chapters: [Chapter]
    let currentIdx: Int
    let completed: Set<Int64>
    @State private var query = ""
    private var indices: [Int] {
        query.isEmpty ? Array(chapters.indices.prefix(visibleCount)) : ListeningLibrary.matches(chapters, query: query)
    }
    let onSelect: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var visibleCount = pageSize

    var body: some View {
        NavigationStack {
            // 播放器章节面板对齐发现页书籍章节列表：当前播放章居中显示（上下都有章节），
            // 当前章后带音量标志，当前章之前的章节带 ✓。
            ScrollViewReader { proxy in
                ScrollView {
                    ChapterGrid {
                    ForEach(indices, id: \.self) { i in
                    let isCurrent = i == currentIdx
                    let isListened = completed.contains(chapters[i].chapterId)
                    Button {
                        onSelect(i)
                        dismiss()
                    } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(i + 1). \(chapters[i].title)")
                                    .font(.subheadline).lineLimit(2, reservesSpace: true)
                                    .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                                if let dur = chapters[i].durationSec {
                                    Text(Self.formatDuration(dur))
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            Spacer()
                            if isCurrent {
                                // 音量标志：与发现页书籍章节当前播放项一致（speaker.wave.3.fill）
                                Image(systemName: "speaker.wave.3.fill")
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                                    .accessibilityIdentifier("player_chapter_now_playing")
                            } else if isListened {
                                Image(systemName: "checkmark")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .accessibilityIdentifier("player_chapter_done_\(chapters[i].index)")
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, minHeight: 84, alignment: .leading)
                        .background(isCurrent ? Color.accentColor.opacity(0.12) : Color(.secondarySystemBackground),
                                    in: RoundedRectangle(cornerRadius: 12))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                    .id(i)
                    .onAppear {
                        if query.isEmpty && i == visibleCount - 1 && visibleCount < chapters.count {
                            visibleCount = min(chapters.count, visibleCount + Self.pageSize)
                        }
                    }
                    }
                    }.padding()
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu("定位") {
                            Button("当前章") {
                                query = ""
                                visibleCount = min(chapters.count,max(visibleCount,currentIdx + Self.pageSize))
                                DispatchQueue.main.async { proxy.scrollTo(currentIdx, anchor: .center) }
                            }
                            ForEach(Array(stride(from: 0, to: chapters.count, by: 100)), id: \.self) { n in
                                Button("\(n+1)–\(min(chapters.count,n+100))") {
                                    query = ""
                                    visibleCount = min(chapters.count,max(visibleCount,n+100))
                                    DispatchQueue.main.async { proxy.scrollTo(n, anchor: .top) }
                                }
                            }
                        }
                    }
                }
                .onChange(of: query) { _, text in
                    if text.isEmpty { proxy.scrollTo(currentIdx, anchor: .center) }
                }
                .onAppear {
                    if currentIdx >= visibleCount {
                        visibleCount = min(chapters.count, currentIdx + Self.pageSize)
                    }
                    guard chapters.indices.contains(currentIdx) else { return }
                    DispatchQueue.main.async {
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(currentIdx, anchor: .center)
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "输入章号或章节名")
            .navigationTitle("章节列表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private static func formatDuration(_ sec: Int) -> String {
        let m = sec / 60
        let s = sec % 60
        return String(format: "%d:%02d", m, s)
    }
}
