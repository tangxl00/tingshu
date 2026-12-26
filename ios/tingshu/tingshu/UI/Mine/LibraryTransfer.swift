import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct LibraryArchive: Codable {
    struct Favorite: Codable {
        let source: String
        let albumId: Int64
        let title: String
        let author, teller, coverUrl: String?
        let chapterCount: Int?
        let detailPath: String?
        let createdAt: Int64
        var key: String { "\(source):\(albumId)" }
    }
    struct History: Codable {
        let source: String
        let albumId: Int64
        let albumTitle: String
        let coverUrl: String?
        let chapterIdx: Int
        let chapterTitle: String
        let positionMs, durationMs: Int64
        let detailPath: String?
        let updatedAt: Int64
        let hiddenFromHistory: Bool?
        var key: String { "\(source):\(albumId)" }
    }
    struct Book: Codable {
        let key, group: String
        let pinned: Bool
        let rate: Float
        let done: [String]
        let marks: [ListeningMark]
    }
    var version: Int
    let favorites: [Favorite]
    let histories: [History]
    let books: [Book]

    @MainActor static func snapshot(_ context: ModelContext) throws -> Self {
        let favorites = try context.fetch(FetchDescriptor<FavoriteModel>()).filter { $0.src != "import" }.map {
            Favorite(source: $0.src, albumId: $0.albumId, title: $0.title, author: $0.author, teller: $0.teller, coverUrl: $0.coverUrl, chapterCount: $0.chapterCount, detailPath: $0.detailPath, createdAt: $0.createdAt)
        }
        let histories = try context.fetch(FetchDescriptor<HistoryModel>()).filter { $0.src != "import" }.map {
            History(source: $0.src, albumId: $0.albumId, albumTitle: $0.albumTitle, coverUrl: $0.coverUrl, chapterIdx: $0.chapterIdx, chapterTitle: $0.chapterTitle, positionMs: $0.positionMs, durationMs: $0.durationMs, detailPath: $0.detailPath, updatedAt: $0.updatedAt, hiddenFromHistory: $0.hiddenFromHistory)
        }
        let defaults = UserDefaults.standard
        let library = ListeningLibrary.shared
        let keys = Set(favorites.map(\.key)).union(histories.map(\.key)).union(library.keys)
        let books = keys.filter { !$0.hasPrefix("import:") }.map { key in
            let rate = defaults.float(forKey: "speed_"+key)
            return Book(key: key, group: defaults.string(forKey: "group_"+key) ?? "", pinned: defaults.bool(forKey: "pin_"+key),
                        rate: (0.5...4).contains(rate) ? rate : 1, done: library.completed(key).map { String($0) }, marks: library.bookmarks(key))
        }
        return Self(version: 1, favorites: favorites, histories: histories, books: books)
    }

    @MainActor func merge(_ context: ModelContext) throws {
        func valid(_ key: String) -> Bool {
            !key.hasPrefix("import:") && key.range(of: #"^[\w.-]+:-?\d+$"#,options: .regularExpression) != nil
        }
        guard version == 1,
              favorites.allSatisfy({ valid($0.key) && !$0.title.isEmpty }),
              histories.allSatisfy({ valid($0.key) && !$0.albumTitle.isEmpty && $0.positionMs >= 0 && $0.positionMs <= 31536000000 && $0.durationMs >= 0 && $0.updatedAt >= 0 }),
              books.allSatisfy({ valid($0.key) && (0.5...4).contains($0.rate) && $0.done.allSatisfy { Int64($0) != nil } && $0.marks.allSatisfy { (0...31536000000).contains($0.position) } })
        else { throw CocoaError(.fileReadCorruptFile) }
        var seen = Set(try context.fetch(FetchDescriptor<FavoriteModel>()).map { $0.toAlbum().listeningKey })
        for f in favorites where seen.insert(f.key).inserted {
            context.insert(FavoriteModel(src: f.source, albumId: f.albumId, title: f.title, author: f.author, teller: f.teller, coverUrl: f.coverUrl, chapterCount: f.chapterCount, detailPath: f.detailPath, createdAt: f.createdAt))
        }
        var local = [String: HistoryModel]()
        for h in try context.fetch(FetchDescriptor<HistoryModel>()) { local[h.toAlbum().listeningKey] = h }
        for h in histories {
            if let item = local[h.key] {
                if item.updatedAt == h.updatedAt && h.hiddenFromHistory == true {
                    item.hiddenFromHistory = true
                }
                if item.updatedAt >= h.updatedAt { continue }
                item.hiddenFromHistory = h.hiddenFromHistory
                item.chapterIdx = h.chapterIdx
                item.chapterTitle = h.chapterTitle
                item.positionMs = h.positionMs
                item.durationMs = h.durationMs
                item.updatedAt = h.updatedAt
                item.detailPath = h.detailPath
                item.coverUrl = h.coverUrl
                item.albumTitle = h.albumTitle
            } else {
                let row = HistoryModel(src: h.source, albumId: h.albumId, albumTitle: h.albumTitle, coverUrl: h.coverUrl, chapterIdx: h.chapterIdx, chapterTitle: h.chapterTitle, positionMs: h.positionMs, durationMs: h.durationMs, detailPath: h.detailPath, updatedAt: h.updatedAt)
                row.hiddenFromHistory = h.hiddenFromHistory
                context.insert(row)
                local[h.key] = row
            }
        }
        try context.save()
        let library = ListeningLibrary.shared
        let defaults = UserDefaults.standard
        for b in books {
            defaults.set(b.group, forKey: "group_"+b.key)
            defaults.set(b.pinned, forKey: "pin_"+b.key)
            defaults.set(b.rate, forKey: "speed_"+b.key)
            library.setFinished(b.done.compactMap { Int64($0) }, key: b.key, value: true)
            var ids = Set(library.bookmarks(b.key).map(\.id))
            for mark in b.marks where ids.insert(mark.id).inserted { library.toggle(mark, in: b.key) }
        }
        library.revision += 1
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct BackupFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct LibraryTransfer: View {
    @Environment(\.modelContext) private var context
    @State private var address = ""
    @State private var login = ""
    @State private var password = ""
    @State private var message = ""
    @State private var busy = false
    @State private var action = ""
    @State private var confirm = false
    @State private var importing = false
    @State private var exporting = false
    @State private var file = BackupFile(data: Data())
    private let limit = 8 * 1024 * 1024
    var body: some View {
        Form {
            Section("WebDAV") {
                TextField("HTTPS 目录地址", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("账号", text: $login).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("应用密码", text: $password)
                ForEach(["下载合并","上传备份"],id:\.self) { name in
                    Button(name) { action = name; confirm = true }
                }
            }
            Section("本地文件") {
                Button("导出 JSON") {
                    do { file = BackupFile(data: try snapshot()); exporting = true }
                    catch { message = "无法生成备份" }
                }
                Button("导入 JSON") { action = "导入 JSON"; confirm = true }
            }
            if busy { ProgressView() }
            if !message.isEmpty { Text(message) }
            Text("手动同步收藏、历史、已听章节、书签、分组、置顶和倍速。备份为明文，不包含账号、密码或本地导入的书籍。仅使用可信服务器。").font(.footnote)
        }
        .disabled(busy)
        .navigationTitle("备份与同步")
        .confirmationDialog(action, isPresented: $confirm, titleVisibility: .visible) {
            Button("继续") {
                if action == "导入 JSON" { importing = true }
                else { Task { await connect(upload: action == "上传备份") } }
            }
        } message: { Text(action == "上传备份" ? "将覆盖远端 tingshu-v1.json，建议先下载合并。" : "保留较新的进度，合并收藏与书签，分组和倍速采用备份值。") }
        .fileExporter(isPresented: $exporting, document: file, contentType: .json, defaultFilename: "tingshu-v1") { result in
            if case .failure = result { message = "未能导出文件" }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let bytes = try handle.read(upToCount: limit + 1) ?? Data()
                try merge(bytes)
                message = "已合并"
            } catch { message = "请检查文件格式及大小（最多 8 MB）" }
        }
    }
    @MainActor private func snapshot() throws -> Data {
        let bytes = try JSONEncoder().encode(LibraryArchive.snapshot(context))
        guard bytes.count <= limit else { throw CocoaError(.fileReadTooLarge) }
        return bytes
    }
    @MainActor private func merge(_ data: Data) throws {
        guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
        try JSONDecoder().decode(LibraryArchive.self, from: data).merge(context)
    }
    @MainActor private func connect(upload: Bool) async {
        guard let url = URL(string: address), url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            message = "请输入 HTTPS 目录地址"; return
        }
        busy = true
        defer { busy = false }
        do {
            var request = URLRequest(url: url.appendingPathComponent("tingshu-v1.json"), timeoutInterval: 30)
            request.httpMethod = upload ? "PUT" : "GET"
            if !login.isEmpty { request.setValue("Basic " + Data("\(login):\(password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization") }
            if upload {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try snapshot()
            }
            let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let (stream,response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                message = "请检查服务器地址和应用密码"; return
            }
            if !upload {
                var data = Data()
                for try await byte in stream {
                    guard data.count < limit else { throw CocoaError(.fileReadTooLarge) }
                    data.append(byte)
                }
                try merge(data)
            }
            message = upload ? "上传成功" : "已合并"
        } catch { message = "操作未完成，请检查连接、文件格式及大小（最多 8 MB）" }
    }
}
