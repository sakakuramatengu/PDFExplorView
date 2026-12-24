import Foundation
import UIKit
import ImageIO
import Security
import SwiftUI

enum BookFormat {
    static let images = Set(["jpg","jpeg","png","webp"])
    static let archives = Set(["zip","cbz","rar","cbr"])
    static func isImage(_ url: URL) -> Bool { images.contains(url.pathExtension.lowercased()) }
    static func isArchive(_ url: URL) -> Bool { archives.contains(url.pathExtension.lowercased()) }
    static func isFile(_ url: URL) -> Bool { isImage(url) || isArchive(url) || url.pathExtension.lowercased() == "pdf" }
}
enum BookError: LocalizedError, Equatable {
    case password, unsupportedEncryption, noImages, unreadable, tooLarge
    var errorDescription: String? {
        switch self {
        case .password: return "パスワードが必要か、入力したパスワードが正しくありません。"
        case .unsupportedEncryption: return "この圧縮ファイルの暗号化方式には対応していません。"
        case .noImages: return "閲覧できる画像がありません。"
        case .unreadable: return "画像または圧縮ファイルを読み込めません。破損や未対応の圧縮方式を確認してください。"
        case .tooLarge: return "画像またはページ数が安全上の上限を超えています。"
        }
    }
}
struct BookPasswordRequest: Identifiable {
    let id = UUID()
    let relative: String
    let url: URL
    let path: [URL]?
    let next: Bool
    let retry: Bool
}
enum BookPasswords {
    static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "BookExView.archive", kSecAttrAccount as String: key]
    }
    static func get(_ key: String) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func set(_ value: String, key: String) {
        remove(key)
        var q = query(key)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
    static func remove(_ key: String) { SecItemDelete(query(key) as CFDictionary) }
}
struct BookPasswordScreen: View {
    let request: BookPasswordRequest
    let submit: (String, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var save = false
    var body: some View {
        NavigationStack {
            Form {
                Text(request.url.lastPathComponent)
                if request.retry { Text("保存済みまたは入力したパスワードで開けませんでした。").foregroundStyle(.red) }
                SecureField("パスワード", text: $password).textInputAutocapitalization(.never).autocorrectionDisabled()
                Toggle("次回からパスワード入力を省略", isOn: $save)
                Text("パスワードは保存を選んだ場合のみKeychainに保存します。未対応の暗号化方式は閲覧できません。").font(.caption)
            }.navigationTitle("パスワード入力")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("キャンセル") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("閲覧開始") { submit(password, save) }.disabled(password.isEmpty) }
                }
        }
    }
}

final class ImageBook: @unchecked Sendable {
    struct Page { let name: String; let index: Int; let url: URL? }
    let url: URL
    let isFolder: Bool
    let pages: [Page]
    private let password: String?
    var count: Int { pages.count }
    private init(url: URL, folder: Bool, pages: [Page], password: String?) {
        self.url = url; isFolder = folder; self.pages = pages; self.password = password
    }
    static func open(_ url: URL, password: String?, verify: Bool = true) throws -> ImageBook {
        let folder = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        let pages: [Page]
        if folder {
            pages = try FileReader.coordinated(url) { actual in
                try FileManager.default.contentsOfDirectory(at: actual, includingPropertiesForKeys: [.isRegularFileKey,.isSymbolicLinkKey], options: [.skipsHiddenFiles]).compactMap { file in
                    let v = try file.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey])
                    guard v.isRegularFile == true, v.isSymbolicLink != true, BookFormat.isImage(file) else { return nil }
                    return Page(name: file.lastPathComponent, index: 0, url: url.appendingPathComponent(file.lastPathComponent))
                }
            }
        } else if BookFormat.isImage(url) {
            pages = [Page(name: url.lastPathComponent, index: 0, url: url)]
        } else if BookFormat.isArchive(url) {
            pages = try FileReader.coordinated(url) { actual in
                try withArchive(actual, password: password) { a in
                    var result: [Page] = []
                    var entry: OpaquePointer?
                    var index = 0
                    while true {
                        let code = archive_read_next_header(a, &entry)
                        if code == ARCHIVE_EOF { break }
                        guard code >= ARCHIVE_WARN, let entry else { throw archiveError(a) }
                        if archive_entry_is_encrypted(entry) == 1 {
                            if ["rar","cbr"].contains(url.pathExtension.lowercased()) { throw BookError.unsupportedEncryption }
                            if password == nil { throw BookError.password }
                        }
                        if archive_entry_filetype(entry) == 0o100000,
                           let raw = archive_entry_pathname_utf8(entry) ?? archive_entry_pathname(entry) {
                            let name = String(cString: raw)
                            let parts = name.split(separator: "/")
                            if !parts.contains(where: { $0.hasPrefix(".") || $0 == "__MACOSX" }), BookFormat.isImage(URL(fileURLWithPath: name)) {
                                result.append(Page(name: name, index: index, url: nil))
                            }
                        }
                        index += 1
                        guard index <= 50000, result.count <= 10000 else { throw BookError.tooLarge }
                    }
                    return result
                }
            }
        } else { throw BookError.unreadable }
        guard !pages.isEmpty else { throw BookError.noImages }
        let ordered = pages.sorted { a,b in
            let c = a.name.localizedStandardCompare(b.name)
            return c == .orderedSame ? a.index < b.index : c == .orderedAscending
        }
        let book = ImageBook(url: url, folder: folder, pages: ordered, password: password)
        if verify { _ = try book.image(at: 0, maxPixel: 300) }
        return book
    }
    private static func archiveError(_ a: OpaquePointer) -> BookError {
        let msg = archive_error_string(a).map { String(cString: $0).lowercased() } ?? ""
        if msg.contains("encrypt") && (msg.contains("support") || msg.contains("not implemented")) { return .unsupportedEncryption }
        if msg.contains("passphrase") || msg.contains("password") || msg.contains("decrypt") { return .password }
        return .unreadable
    }
    private static func withArchive<T>(_ url: URL, password: String?, _ work: (OpaquePointer) throws -> T) throws -> T {
        guard let a = archive_read_new() else { throw BookError.unreadable }
        defer { archive_read_free(a) }
        archive_read_support_filter_none(a)
        archive_read_support_format_zip(a)
        archive_read_support_format_rar(a)
        archive_read_support_format_rar5(a)
        if let password { archive_read_add_passphrase(a, password) }
        guard archive_read_open_filename(a, url.path, 65536) == ARCHIVE_OK else { throw archiveError(a) }
        return try work(a)
    }
    func image(at index: Int, maxPixel: Int = 2400) throws -> UIImage {
        guard pages.indices.contains(index) else { throw BookError.unreadable }
        let page = pages[index]
        let source: CGImageSource?
        if let file = page.url {
            return try FileReader.coordinated(file) { actual in
                guard let src = CGImageSourceCreateWithURL(actual as CFURL, nil) else { throw BookError.unreadable }
                return try Self.decode(src, maxPixel: maxPixel)
            }
        } else {
            let data = try FileReader.coordinated(url) { actual in
                try Self.withArchive(actual, password: password) { a in
                    var entry: OpaquePointer?
                    for _ in 0...page.index {
                        let code = archive_read_next_header(a, &entry)
                        guard code >= ARCHIVE_WARN, code != ARCHIVE_EOF else { throw Self.archiveError(a) }
                    }
                    var data = Data()
                    var buffer = [UInt8](repeating: 0, count: 65536)
                    while true {
                        let n = buffer.withUnsafeMutableBytes { archive_read_data(a, $0.baseAddress, $0.count) }
                        if n == 0 { break }
                        guard n > 0 else { throw Self.archiveError(a) }
                        guard data.count + n <= 64 * 1024 * 1024 else { throw BookError.tooLarge }
                        data.append(contentsOf: buffer.prefix(n))
                    }
                    return data
                }
            }
            source = CGImageSourceCreateWithData(data as CFData, nil)
        }
        guard let source else { throw BookError.unreadable }
        return try Self.decode(source, maxPixel: maxPixel)
    }
    private static func decode(_ source: CGImageSource, maxPixel: Int) throws -> UIImage {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { throw BookError.unreadable }
        return UIImage(cgImage: image)
    }
    private static let queue = DispatchQueue(label: "BookExView.imagePages", qos: .userInitiated)
    func load(_ index: Int) async -> Result<UIImage, Error> {
        await withCheckedContinuation { continuation in
            Self.queue.async { continuation.resume(returning: Result { try self.image(at: index) }) }
        }
    }
}

private struct ImagePageView: View {
    let book: ImageBook
    let index: Int
    @State private var image: UIImage?
    @State private var failure: String?
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else if let failure { Text(failure).font(.caption).padding() }
            else { ProgressView().frame(maxWidth: .infinity, minHeight: 240) }
        }.task(id: index) {
            image = nil; failure = nil
            let result = await book.load(index)
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let value): image = value
            case .failure(let error): failure = error.localizedDescription
            }
        }
    }
}
private struct ImagePagePositions: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) { value.merge(nextValue(), uniquingKeysWith: { _, new in new }) }
}
struct ImageBookCanvas: View {
    let book: ImageBook
    let page: Int
    let mode: ReaderMode
    let rtl: Bool
    let paperBlack: Bool
    let jump: PageJump?
    let onPage: (Int) -> Void
    let onAdvance: (Int) -> Void
    let onToggle: () -> Void
    @State private var ready = false
    var body: some View {
        GeometryReader { geometry in
            if mode == .vertical {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(0..<book.count, id: \.self) { i in
                                ImagePageView(book: book, index: i)
                                    .frame(minHeight: geometry.size.height * 0.65)
                                    .id(i)
                                    .background { GeometryReader { g in Color.clear.preference(key: ImagePagePositions.self, value: [i: g.frame(in: .named("imageScroll")).minY]) } }
                            }
                        }
                    }.coordinateSpace(name: "imageScroll")
                    .onTapGesture { onToggle() }
                    .task { proxy.scrollTo(page, anchor: .top); try? await Task.sleep(nanoseconds: 350_000_000); ready = true }
                    .onChange(of: jump) { value in if let value { proxy.scrollTo(value.index, anchor: .top); onPage(value.index) } }
                    .onPreferenceChange(ImagePagePositions.self) { positions in
                        guard ready, let best = positions.min(by: { abs($0.value) < abs($1.value) })?.key, best != page else { return }
                        onPage(best)
                    }
                }
            } else {
                HStack(spacing: 2) {
                    if mode == .spread && rtl && page + 1 < book.count { ImagePageView(book: book, index: page + 1).id(page + 1) }
                    ImagePageView(book: book, index: page).id(page)
                    if mode == .spread && !rtl && page + 1 < book.count { ImagePageView(book: book, index: page + 1).id(page + 1) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .overlay {
                        HStack(spacing: 0) {
                            Color.clear.contentShape(Rectangle()).onTapGesture { onAdvance(rtl ? 1 : -1) }.frame(width: geometry.size.width * 0.3)
                            Color.clear.contentShape(Rectangle()).onTapGesture { onToggle() }
                            Color.clear.contentShape(Rectangle()).onTapGesture { onAdvance(rtl ? -1 : 1) }.frame(width: geometry.size.width * 0.3)
                        }.allowsHitTesting(true)
                    }
                    .simultaneousGesture(DragGesture(minimumDistance: 35).onEnded { v in
                        guard abs(v.translation.width) > abs(v.translation.height) else { return }
                        let forward = rtl ? v.translation.width > 0 : v.translation.width < 0
                        if mode == .spread && forward && page + 1 < book.count { onAdvance(2) }
                        else { onAdvance(forward ? 1 : -1) }
                    })
                    .onChange(of: jump) { value in if let value { onPage(value.index) } }
            }
        }.background(paperBlack ? Color.black : Color.white)
    }
}
