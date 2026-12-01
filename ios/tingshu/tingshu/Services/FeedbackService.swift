import Foundation

/// v2.0.7：建议反馈通道。
/// 用户输入经 Telegram Bot API 直发固定 Chat ID，双端共用同一 Bot / Chat。
enum FeedbackService {
    private static let token = "9207609550:AAGnlsQZD34_KdEwcnro7j26Zd9dLuUiiEw"
    private static let chatID = "5832294036"

    static func send(_ text: String) async throws {
        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        guard let url = URL(string: "https://api.telegram.org/bot\(token)/sendMessage") else {
            throw FeedbackError.invalidEndpoint
        }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        let payload = "【听书 iOS \(version)(\(build))】\n\(content)"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8",
                         forHTTPHeaderField: "Content-Type")
        request.httpBody = "chat_id=\(formEncode(chatID))&text=\(formEncode(payload))"
            .data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw FeedbackError.badStatus
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           json["ok"] as? Bool == true {
            return
        }
        throw FeedbackError.rejected
    }

    private static func formEncode(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    enum FeedbackError: LocalizedError {
        case invalidEndpoint, badStatus, rejected
        var errorDescription: String? {
            switch self {
            case .invalidEndpoint: return "反馈地址无效"
            case .badStatus: return "网络状态码异常"
            case .rejected: return "Telegram 未接收反馈"
            }
        }
    }
}
