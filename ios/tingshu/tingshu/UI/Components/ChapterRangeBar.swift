import SwiftUI

/// 只切分展示范围，所有下标始终对应原始播放队列。
enum ChapterRanges {
    static let size = 50

    static func enabled(_ total: Int) -> Bool { total > 100 }

    static func count(_ total: Int) -> Int { (total + size - 1) / size }

    static func group(of index: Int, total: Int) -> Int {
        enabled(total) && (0..<total).contains(index) ? index / size : 0
    }

    static func bounds(total: Int, group: Int) -> Range<Int> {
        guard enabled(total) else { return 0..<total }
        let start = max(0, min(group, count(total) - 1)) * size
        return start..<min(start + size, total)
    }

    static func label(total: Int, group: Int) -> String {
        let range = bounds(total: total, group: group)
        return "\(range.lowerBound + 1)-\(range.upperBound)"
    }
}

struct ChapterRangeBar: View {
    let total: Int
    let selected: Int
    var reversed = false
    let select: (Int) -> Void

    // 与外层章节列表的整数滚动标识隔离，避免定位到分段按钮。
    private struct RangeID: Hashable { let group: Int }

    private var groups: [Int] {
        let values = 0..<ChapterRanges.count(total)
        return reversed ? Array(values.reversed()) : Array(values)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(groups, id: \.self) { group in
                        let active = selected == group
                        Button {
                            select(group)
                        } label: {
                            Text(ChapterRanges.label(total: total, group: group))
                                .font(.subheadline.weight(.medium)).monospacedDigit()
                                .fixedSize()
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .foregroundStyle(active ? Color.white : Color.primary)
                                .background(active ? Color.accentColor : Color(.secondarySystemFill), in: Capsule())
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .id(RangeID(group: group))
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .onChange(of: selected, initial: true) { _, group in
                proxy.scrollTo(RangeID(group: group), anchor: .center)
            }
            .onChange(of: reversed) { _, _ in
                proxy.scrollTo(RangeID(group: selected), anchor: .center)
            }
        }
    }
}
