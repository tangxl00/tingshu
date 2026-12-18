import Foundation
import UIKit

/// v2.4.3：App 内下载 IPA，替代跳 Safari（iOS Safari 对 application/octet-stream
/// 的 IPA 直链不弹下载提示，用户看不到任何反馈）。
///
/// 逐个尝试镜像候选 + 原直链：首个 HTTP 200 且体积正常（>100KB，过滤镜像错误页）
/// 的下载落盘到缓存目录，随后由 MineScreen 调系统分享面板交「文件」App / 自签工具。
/// 全部失败时保留错误信息，UI 提供「复制下载链接」兜底。
@MainActor
final class IPADownloadManager: ObservableObject {
    enum Phase: Equatable {
        case idle
        case downloading(Int, Int)   // 当前候选序号 / 总数（1-based）
        case ready(URL)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle

    private let session: URLSession = .shared

    /// 落盘路径：缓存目录，文件名带版本，重复下载覆盖。
    static func destination(version: String) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let safe = version.filter { $0.isNumber || $0 == "." }
        return dir.appendingPathComponent("TingYou-\(safe).ipa")
    }

    /// 把用户选中的镜像排到首位，其余保序跟随——保留手动切换能力。
    static func reorder(_ candidates: [String], preferred: Int) -> [String] {
        guard candidates.indices.contains(preferred) else { return candidates }
        var result = [candidates[preferred]]
        result.append(contentsOf: candidates.enumerated()
            .filter { $0.offset != preferred }
            .map { $0.element })
        return result
    }

    /// 依次尝试所有候选链接；首个成功即落盘并返回。
    func download(candidates: [String], version: String) async {
        guard !candidates.isEmpty else {
            phase = .failed("没有可用的下载链接")
            return
        }
        let dest = Self.destination(version: version)
        for (idx, raw) in candidates.enumerated() {
            guard let url = URL(string: raw) else { continue }
            phase = .downloading(idx + 1, candidates.count)
            do {
                let (temp, response) = try await session.download(from: url)
                guard let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode) else { continue }
                let attrs = try FileManager.default.attributesOfItem(atPath: temp.path)
                let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
                guard size > 100_000 else { continue }
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: temp, to: dest)
                phase = .ready(dest)
                return
            } catch {
                continue
            }
        }
        phase = .failed("所有下载源均失败，请复制下载链接后用自签工具下载")
    }

    func reset() { phase = .idle }
}
