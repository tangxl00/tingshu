import SwiftUI
import UIKit

/// 封面图（增强 5.2）：改为经 CoverImageCache（内存 + 20MB 磁盘 URLCache）加载，
/// 替代 AsyncImage 默认无磁盘缓存的行为。
struct CoverImage: View {
    let url: String?
    let size: CGFloat
    /// build 20 必修 1：封面所属专辑的音源（防盗链 Referer 按源取值；nil 走旧全局查找）。
    var source: String? = nil

    private let tint: Binding<Color>?
    @State private var image: UIImage?

    init(url: String?, size: CGFloat, source: String? = nil, tint: Binding<Color>? = nil) {
        self.tint = tint
        self.url = url
        self.size = size
        self.source = source
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "book.closed")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(size * 0.2)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: url) {
            image = nil
            tint?.wrappedValue = .accentColor
            guard let url, let u = URL(string: url) else { return }
            let loaded = await CoverImageCache.shared.image(for: u, source: source)
            guard !Task.isCancelled else { return }
            image = loaded
            if let tint, let cg = loaded?.cgImage {
                var rgba = [UInt8](repeating: 0, count: 4)
                rgba.withUnsafeMutableBytes { bytes in
                    let ctx = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                        bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                    ctx?.interpolationQuality = .high
                    ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                }
                if rgba[3] > 0 {
                    tint.wrappedValue = Color(red: Double(rgba[0])/255, green: Double(rgba[1])/255, blue: Double(rgba[2])/255)
                }
            }
        }
        .frame(width: size, height: size)
        .background(Color(.systemGray5))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
