import Foundation
import Observation
import SwiftUI

/// 外观模式唯一数据源。
/// 修复（Bug 3）：原实现是普通类 + MineScreen 里另有一份 @AppStorage("theme_mode") 双入口，
/// 且全工程无任何 .preferredColorScheme 消费——设置只存不用，切换外观无效果。
/// 现改为 @Observable，UI 在根视图读取 themeMode 驱动 .preferredColorScheme，切换即时生效。
@Observable
@MainActor
final class ThemeStore {
    static let MODE_LIGHT = 0
    static let MODE_DARK = 1
    static let MODE_FOLLOW_SYSTEM = 2

    static let storageKey = "theme_mode"

    private let defaults: UserDefaults

    /// 当前模式（0 浅色 / 1 深色 / 2 跟随系统）
    var themeMode: Int {
        didSet {
            guard oldValue != themeMode else { return }
            defaults.set(themeMode, forKey: Self.storageKey)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // 未设置时默认跟随系统（与原 @AppStorage 默认值 2 一致）
        themeMode = defaults.object(forKey: Self.storageKey) == nil
            ? Self.MODE_FOLLOW_SYSTEM
            : defaults.integer(forKey: Self.storageKey)
    }

    func setMode(_ mode: Int) {
        themeMode = min(max(mode, Self.MODE_LIGHT), Self.MODE_FOLLOW_SYSTEM)
    }

    /// 0/1/2 → ColorScheme 映射（nil = 跟随系统）；纯函数，根视图与单测共用
    static func colorScheme(for mode: Int) -> ColorScheme? {
        switch mode {
        case MODE_LIGHT: return .light
        case MODE_DARK: return .dark
        default: return nil
        }
    }
}

final class ListeningTimeStore {
    private let kTotal = "listening_total_ms"
    private let kToday = "listening_today_ms"
    private let kDay = "listening_day"
    // v2.0.10：连续听书天数（纯本地，无账号、无云同步）
    private let kStreak = "listening_streak_days"
    private let kLastListenDay = "listening_last_day"
    /// 优化·数据卡详情：按天收听时长（yyyy-MM-dd → 毫秒），用于近 7 天趋势。
    private let kDaily = "listening_daily_ms"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var totalMs: Int64 {
        get { Int64(defaults.integer(forKey: kTotal)) }
        set { defaults.set(Int(newValue), forKey: kTotal) }
    }

    var todayMs: Int64 {
        get {
            let storedDay = defaults.string(forKey: kDay) ?? ""
            let today = Self.todayKey()
            if storedDay != today {
                defaults.set(today, forKey: kDay)
                defaults.set(0, forKey: kToday)
                return 0
            }
            return Int64(defaults.integer(forKey: kToday))
        }
        set {
            defaults.set(Self.todayKey(), forKey: kDay)
            defaults.set(Int(newValue), forKey: kToday)
        }
    }

    /// 当前连续天数：上次收听日 = 今天或昨天则延续，否则重新计。
    var streakDays: Int {
        get {
            let last = defaults.string(forKey: kLastListenDay) ?? ""
            guard !last.isEmpty else { return 0 }
            let today = Self.todayKey()
            if last == today || last == Self.previousDayKey(after: today) {
                // 昨天听过 → 延续；今天已听过 → 当前 streak 已含今天
                return defaults.integer(forKey: kStreak)
            }
            return 0
        }
    }

    static func todayKey() -> String {
        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd"
        return fmt.string(from: Date())
    }

    /// 纯函数：给定某日 yyyy-MM-dd，返回前一日。供连续天数判定与单测共用。
    static func previousDayKey(after day: String) -> String {
        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd"
        guard let d = fmt.date(from: day) else { return "" }
        let prev = Calendar.current.date(byAdding: .day, value: -1, to: d) ?? d
        return fmt.string(from: prev)
    }

    /// 纯函数：依据「上次收听日 / 本次收听日 / 既有连续天数」算出新连续天数。
    /// - last == today：同一天，不变
    /// - last == yesterday：+1
    /// - 其它（首次、断签、无效日期）：重置为 1
    static func nextStreak(lastDay: String, today: String, current: Int) -> Int {
        if lastDay == today { return max(1, current) }
        if lastDay == previousDayKey(after: today) { return current + 1 }
        return 1
    }

    func addSession(_ ms: Int64) {
        guard ms > 0 else { return }
        totalMs += ms
        todayMs += ms
        let today = Self.todayKey()
        let last = defaults.string(forKey: kLastListenDay) ?? ""
        let next = Self.nextStreak(lastDay: last, today: today,
                                   current: defaults.integer(forKey: kStreak))
        defaults.set(next, forKey: kStreak)
        defaults.set(today, forKey: kLastListenDay)
        // 优化·数据卡详情：累计到当天
        var daily = defaults.dictionary(forKey: kDaily) as? [String: NSNumber] ?? [:]
        let dayMs = daily[today]?.int64Value ?? 0
        daily[today] = NSNumber(value: dayMs + ms)
        defaults.set(daily, forKey: kDaily)
    }

    /// 优化·数据卡详情：近 N 天（含今天）的收听时长，按日期升序返回。
    /// - Parameter days: 天数，默认 7
    /// - Returns: 数组元素为 (yyyy-MM-dd, 毫秒)，缺失的日期补 0。
    func lastNDays(_ days: Int = 7) -> [(day: String, ms: Int64)] {
        let daily = defaults.dictionary(forKey: kDaily) as? [String: NSNumber] ?? [:]
        let today = Self.todayKey()
        var result: [(day: String, ms: Int64)] = []
        var cursor = today
        for _ in 0..<max(0, days) {
            result.insert((day: cursor, ms: daily[cursor]?.int64Value ?? 0), at: 0)
            cursor = Self.previousDayKey(after: cursor)
        }
        return result
    }
}

final class SkipSettingsStore {
    private let kIntro = "skip_intro_"
    private let kOutro = "skip_outro_"
    /// build 25：defaults 可注入（单测用 UserDefaults(suiteName:) 隔离，不污染真实跳过设置）。
    private let defaults: UserDefaults

    /// 对齐安卓 SkipSettingsStore.MAX_SECONDS：最多跳过 10 分钟。
    static let maxSeconds = 600

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func intro(for src: String, albumId: Int64) -> Int {
        defaults.integer(forKey: "\(kIntro)\(src)_\(albumId)")
    }
    func setIntro(_ sec: Int, src: String, albumId: Int64) {
        defaults.set(min(max(sec, 0), Self.maxSeconds), forKey: "\(kIntro)\(src)_\(albumId)")
    }
    func outro(for src: String, albumId: Int64) -> Int {
        defaults.integer(forKey: "\(kOutro)\(src)_\(albumId)")
    }
    func setOutro(_ sec: Int, src: String, albumId: Int64) {
        defaults.set(min(max(sec, 0), Self.maxSeconds), forKey: "\(kOutro)\(src)_\(albumId)")
    }
}

final class SourceEnabledStore {
    private let kPrefix = "source_enabled_"
    /// build 22：defaults 可注入（单测用 UserDefaults(suiteName:) 隔离，不污染真实开关状态）
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// build 22 · 对齐安卓 SEARCH_SOURCES：参与搜索聚合的音源（固定顺序）。
    /// 「导入」（IMPORT）不在其列——不参与搜索聚合。
    /// build 37 · 反馈 1：听十五（ting15）/ 书音FM（mekui）下架，6 → 4 源。
    /// build 38 · 反馈 1：59听书网（ting59）下架，4 → 3 源。
    /// build 45 · 反馈 3：悦听有声书（ytysxs）下架（用户点名），3 → 2 源。
    /// build 50 · 任务 2（音源对齐 PC）：补入易听书（yitingshu），2 → 3 源
    ///（与 PC 端 v1.1.13 音源清单对齐：tingyou / bili / yitingshu）。
    /// v2.0.2 · 悦听（ytysxs）重新接入，2 → 3 源（本地索引搜索，参与聚合）。
    /// v2.2.4 · 喜马拉雅 + 唔语蜻蜓接入，旧 QINGTING 仅保留存量书架兼容，
    /// 不进入搜索/发现/音源管理可选清单。
    static let searchSources: [String] = [
        SourceRegistry.TINGYOU,
        SourceRegistry.BILI,
        SourceRegistry.YTYSXS,
        SourceRegistry.TINGYOU_WEB,
        SourceRegistry.CHILDREN,
        SourceRegistry.QINGTING,
    ]

    func isEnabled(_ src: String) -> Bool {
        defaults.object(forKey: "\(kPrefix)\(src)") == nil
            ? true
            : defaults.bool(forKey: "\(kPrefix)\(src)")
    }
    func setEnabled(_ src: String, _ enabled: Bool) {
        defaults.set(enabled, forKey: "\(kPrefix)\(src)")
    }

    /// 参与搜索聚合的启用音源（按 searchSources 固定顺序，过滤启用集）。
    /// v2.2.6：再经 SourceRegistry.visible 按启动授权快照剔除未授权的
    /// 喜马拉雅 / 蜻蜓FM（静态 searchSources 清单本身保持不变，供旧守卫校验）。
    func enabledSearchSources() -> [String] {
        SourceRegistry.visible(Self.searchSources).filter { isEnabled($0) }
    }

    /// build 22 · 对齐安卓 toggleSource：带「至少保留一个」保护的定向设置。
    /// 关闭最后一个启用的搜索源时拒绝（返回 false，状态不变）；「导入」不受此保护。
    @discardableResult
    func setEnabledGuarded(_ src: String, _ enabled: Bool) -> Bool {
        if !enabled && Self.searchSources.contains(src) {
            let otherEnabled = Self.searchSources.contains { $0 != src && isEnabled($0) }
            if !otherEnabled { return false } // 最后一个启用源，禁止关闭
        }
        setEnabled(src, enabled)
        return true
    }

    /// 翻转语义的切换（对齐安卓 toggleSource 按钮行为）。
    @discardableResult
    func toggleSource(_ src: String) -> Bool {
        setEnabledGuarded(src, !isEnabled(src))
    }
}

final class ShelfLayoutStore {
    static let LAYOUT_LIST = 0
    static let LAYOUT_GRID = 1

    var layout: Int {
        get { max(0, min(1, UserDefaults.standard.integer(forKey: "shelf_layout"))) }
        set { UserDefaults.standard.set(newValue, forKey: "shelf_layout") }
    }
}


/// 优化·章节书签：按 (src, albumId, chapterIdx) 记录进度，供快速回听。
/// 纯本地，无账号无云同步。key 参数化避开特殊字符。
final class BookmarkStore {
    static let storageKey = "chapter_bookmarks"

    struct Bookmark: Codable, Hashable, Sendable {
        let src: String
        let albumId: Int64
        let chapterIdx: Int
        let positionMs: Int64
        let title: String
        let createdAt: Double
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    static func key(src: String, albumId: Int64, chapterIdx: Int) -> String {
        "\(src)|\(albumId)|\(chapterIdx)"
    }

    private var all: [Bookmark] {
        guard let data = defaults.data(forKey: Self.storageKey),
              let arr = try? JSONDecoder().decode([Bookmark].self, from: data) else { return [] }
        return arr
    }

    func bookmarks() -> [Bookmark] {
        all.sorted { $0.createdAt > $1.createdAt }
    }

    func isBookmarked(src: String, albumId: Int64, chapterIdx: Int) -> Bool {
        let key = Self.key(src: src, albumId: albumId, chapterIdx: chapterIdx)
        return all.contains { Self.key(src: $0.src, albumId: $0.albumId, chapterIdx: $0.chapterIdx) == key }
    }

    func toggle(src: String, albumId: Int64, chapterIdx: Int, positionMs: Int64, title: String) -> Bool {
        let key = Self.key(src: src, albumId: albumId, chapterIdx: chapterIdx)
        var arr = all
        let idx = arr.firstIndex { Self.key(src: $0.src, albumId: $0.albumId, chapterIdx: $0.chapterIdx) == key }
        if let i = idx {
            arr.remove(at: i)
            save(arr)
            return false
        }
        arr.append(Bookmark(src: src, albumId: albumId, chapterIdx: chapterIdx,
                            positionMs: positionMs, title: title,
                            createdAt: Date().timeIntervalSince1970))
        save(arr)
        return true
    }

    func remove(src: String, albumId: Int64, chapterIdx: Int) {
        let key = Self.key(src: src, albumId: albumId, chapterIdx: chapterIdx)
        let arr = all.filter { Self.key(src: $0.src, albumId: $0.albumId, chapterIdx: $0.chapterIdx) != key }
        save(arr)
    }

    private func save(_ arr: [Bookmark]) {
        if let data = try? JSONEncoder().encode(arr) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}


/// 优化·跨源音量均衡：每个音源一个音量补偿系数，默认 1.0。
/// 各源音频响度差异大，用户可为响度偏高/偏低的源单独调整。
final class VolumeBalanceStore {
    static let storageKey = "source_volume_balance"
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// 补偿系数范围 0.5 ~ 2.0
    static func clamp(_ v: Float) -> Float { min(max(v, 0.5), 2.0) }

    func factor(for src: String) -> Float {
        guard let dict = defaults.dictionary(forKey: Self.storageKey) as? [String: NSNumber],
              let n = dict[src] else { return 1.0 }
        return Self.clamp(n.floatValue)
    }

    func setFactor(_ v: Float, for src: String) {
        var dict = defaults.dictionary(forKey: Self.storageKey) as? [String: NSNumber] ?? [:]
        dict[src] = NSNumber(value: Self.clamp(v))
        defaults.set(dict, forKey: Self.storageKey)
    }

    func reset(_ src: String) {
        var dict = defaults.dictionary(forKey: Self.storageKey) as? [String: NSNumber] ?? [:]
        dict.removeValue(forKey: src)
        defaults.set(dict, forKey: Self.storageKey)
    }
}
