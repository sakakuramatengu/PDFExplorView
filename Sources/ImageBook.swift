import Foundation
import Darwin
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
    case password, unsupportedEncryption, noImages, unreadable, tooLarge, multiVolume
    var errorDescription: String? {
        switch self {
        case .password: return "パスワードが必要か、入力したパスワードが正しくありません。"
        case .unsupportedEncryption: return "この圧縮ファイルの暗号化方式には対応していません。"
        case .noImages: return "閲覧できる画像がありません。"
        case .unreadable: return "画像または圧縮ファイルを読み込めません。破損や未対応の圧縮方式を確認してください。"
        case .tooLarge: return "画像またはページ数が安全上の上限を超えています。"
        case .multiVolume: return "分割されたRAR・CBRには対応していません。"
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
    let restoring: Bool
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
    @discardableResult
    static func remove(_ key: String) -> Bool {
        let status = SecItemDelete(query(key) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
    private static var serviceQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "BookExView.archive"]
    }
    static func contains(_ key: String) -> Bool {
        var q = query(key)
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess
    }
    static func accounts() -> [String]? {
        var q = serviceQuery
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let rows = result as? [[String: Any]] else { return nil }
        return rows.compactMap { $0[kSecAttrAccount as String] as? String }
    }
    static func removeAll() -> Bool {
        let status = SecItemDelete(serviceQuery as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
    static func removePath(_ key: String, folder: Bool) -> Bool {
        if !folder { return remove(key) }
        guard let keys = accounts() else { return false }
        var ok = true
        for account in keys where account == key || account.hasPrefix(key + "/") {
            if !remove(account) { ok = false }
        }
        return ok
    }
    static func relocate(_ old: String, to new: String, folder: Bool) -> Bool {
        guard old != new else { return true }
        let keys: [String]
        if folder {
            guard let all = accounts() else { return false }
            keys = all.filter { $0 == old || $0.hasPrefix(old + "/") }
        } else { keys = [old] }
        var ok = true
        for key in keys {
            var q = query(key)
            q[kSecReturnData as String] = true
            q[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(q as CFDictionary, &result)
            if status == errSecItemNotFound { continue }
            guard status == errSecSuccess, let data = result as? Data else { ok = false; continue }
            let target = new + String(key.dropFirst(old.count))
            var destination = query(target)
            destination[kSecValueData as String] = data
            destination[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let added = SecItemAdd(destination as CFDictionary, nil)
            // Never overwrite an unrelated saved credential. Preserve the old
            // credential if the new account cannot be written.
            if added == errSecSuccess || (added == errSecDuplicateItem && get(target).map { Data($0.utf8) } == data) {
                if !remove(key) { ok = false }
            } else { ok = false }
        }
        return ok
    }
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
    struct Page { let name: String; let index: Int; let url: URL?; var encrypted = false }
    let url: URL
    let isFolder: Bool
    let pages: [Page]
    private let password: String?
    private let usesUnrar: Bool
    private let archiveCharset: String?
    private var indexedZIP: IndexedZIP?
    private let leaseLock = NSLock()
    private var storedLease: ReaderCacheLease?
    var count: Int { pages.count }
    private init(url: URL, folder: Bool, pages: [Page], password: String?, usesUnrar: Bool = false, archiveCharset: String? = nil) {
        self.url = url; isFolder = folder; self.pages = pages; self.password = password; self.usesUnrar = usesUnrar; self.archiveCharset = archiveCharset
    }
    static func open(_ url: URL, password: String?, verify: Bool = true) throws -> ImageBook {
        let isRAR = ["rar", "cbr"].contains(url.pathExtension.lowercased())
        // Keep the previously verified libarchive reader for ordinary archives.
        // If RAR encryption or another RAR-specific decoder issue is detected,
        // retry through the read-only UnRAR decoder.
        do {
            return try openUsingLibarchive(url, password: password, verify: verify)
        } catch {
            guard isRAR, let issue = error as? BookError, issue != .noImages, issue != .tooLarge,
                  (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true else { throw error }
            return try openUsingUnrar(url, password: password, verify: verify)
        }
    }
    static func openIndexed(_ url: URL) throws -> ImageBook {
        let zip = try IndexedZIP.open(url)
        let book = ImageBook(url: url, folder: false, pages: zip.entries.enumerated().map {
            Page(name: $0.element.name, index: $0.offset, url: nil)
        }, password: nil)
        book.indexedZIP = zip
        return book
    }
    var indexedMode: String { indexedZIP?.legacyNames == true ? "ZIP直接アクセス（CP932）" : "ZIP直接アクセス（UTF-8）" }
    var timingID: UUID?
    private var firstPageMeasured = false
    private static func openUsingLibarchive(_ url: URL, password: String?, verify: Bool) throws -> ImageBook {
        let folder = try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
        let pages: [Page]
        var selectedCharset: String?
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
            let isZIP = ["zip", "cbz"].contains(url.pathExtension.lowercased())
            let scanned = try FileReader.coordinated(url) { actual -> ([Page], String?) in
                func scan(_ charset: String?) throws -> ([Page], Int) {
                    try withArchive(actual, password: password, charset: charset) { a in
                    var result: [Page] = []
                    var unnamed = 0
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
                        if archive_entry_filetype(entry) == 0o100000 {
                            if let name = archiveName(entry) {
                                let normalized = name.replacingOccurrences(of: "\\", with: "/")
                                let parts = normalized.split(separator: "/")
                                if !parts.contains(where: { $0.hasPrefix(".") || $0 == "__MACOSX" }), BookFormat.isImage(URL(fileURLWithPath: normalized)) {
                                    result.append(Page(name: normalized, index: index, url: nil))
                                }
                            } else { unnamed += 1 }
                        }
                        index += 1
                        guard index <= 50000, result.count <= 10000 else { throw BookError.tooLarge }
                    }
                    return (result, unnamed)
                    }
                }
                let initial = try scan(nil)
                // Preserve UTF-8 and libarchive's normal ZIP handling first.
                // Retry legacy Windows names only if the normal scan lost names
                // or did not find any images. Keep the same header indices.
                if isZIP && (initial.1 > 0 || initial.0.isEmpty) {
                    let legacy = try scan("CP932")
                    if legacy.1 < initial.1 || (initial.0.isEmpty && !legacy.0.isEmpty) {
                        guard legacy.1 == 0 else { throw BookError.unreadable }
                        return (legacy.0, "CP932")
                    }
                    if initial.1 > 0 { throw BookError.unreadable }
                }
                return (initial.0, nil)
            }
            pages = scanned.0
            selectedCharset = scanned.1
        } else { throw BookError.unreadable }
        guard !pages.isEmpty else { throw BookError.noImages }
        let ordered = pages.sorted { a,b in
            let c = a.name.localizedStandardCompare(b.name)
            return c == .orderedSame ? a.index < b.index : c == .orderedAscending
        }
        let book = ImageBook(url: url, folder: folder, pages: ordered, password: password, archiveCharset: selectedCharset)
        if verify { _ = try book.image(at: 0, maxPixel: 300) }
        return book
    }
    private static func withPassword<T>(_ password: String?, _ body: (UnsafePointer<CChar>?) throws -> T) rethrows -> T {
        if let password { return try password.withCString { try body($0) } }
        return try body(nil)
    }
    private static func rarError(_ status: Int32) -> BookError {
        switch status {
        case Int32(BEV_RAR_PASSWORD): return .password
        case Int32(BEV_RAR_LIMIT): return .tooLarge
        case Int32(BEV_RAR_VOLUME): return .multiVolume
        default: return .unreadable
        }
    }
    private static func openUsingUnrar(_ url: URL, password: String?, verify: Bool) throws -> ImageBook {
        let pages: [Page] = try FileReader.coordinated(url) { actual in
            try actual.path.withCString { path in
                try withPassword(password) { pass in
                    var status: Int32 = 0
                    guard let list = bev_rar_list(path, pass, &status) else { throw rarError(status) }
                    defer { bev_rar_free_list(list) }
                    var pages: [Page] = []
                    for i in 0..<bev_rar_count(list) {
                        guard let raw = bev_rar_name(list, i), let name = String(validatingUTF8: raw), !name.isEmpty else { continue }
                        let normalized = name.replacingOccurrences(of: "\\", with: "/")
                        let parts = normalized.split(separator: "/")
                        guard !parts.contains(where: { $0.hasPrefix(".") || $0 == "__MACOSX" }),
                              BookFormat.isImage(URL(fileURLWithPath: normalized)) else { continue }
                        let encrypted = bev_rar_encrypted(list, i) != 0
                        if encrypted && (password?.isEmpty ?? true) { throw BookError.password }
                        guard bev_rar_size(list, i) <= 64 * 1024 * 1024, pages.count < 10000 else { throw BookError.tooLarge }
                        pages.append(Page(name: name, index: i, url: nil, encrypted: encrypted))
                    }
                    return pages
                }
            }
        }
        guard !pages.isEmpty else { throw BookError.noImages }
        let ordered = pages.sorted { a, b in
            let comparison = a.name.localizedStandardCompare(b.name)
            return comparison == .orderedSame ? a.index < b.index : comparison == .orderedAscending
        }
        let book = ImageBook(url: url, folder: false, pages: ordered, password: password, usesUnrar: true)
        if verify {
            // Validate an encrypted image before allowing password storage,
            // even when a mixed archive's first image is unencrypted.
            if let encrypted = ordered.firstIndex(where: { $0.encrypted }), encrypted != 0 {
                _ = try book.image(at: encrypted, maxPixel: 300)
            }
            _ = try book.image(at: 0, maxPixel: 300)
        }
        return book
    }
    private func rarImageData(_ page: Page, at actual: URL) throws -> Data {
        try actual.path.withCString { path in
            try Self.withPassword(password) { pass in
                try page.name.withCString { name in
                    var status: Int32 = 0
                    guard let decoded = bev_rar_extract(path, pass, page.index, name, &status) else { throw Self.rarError(status) }
                    defer { bev_rar_free_data(decoded) }
                    let count = bev_rar_length(decoded)
                    guard count > 0, count <= 64 * 1024 * 1024, let bytes = bev_rar_bytes(decoded) else { throw BookError.unreadable }
                    return Data(bytes: bytes, count: count)
                }
            }
        }
    }

    private static func archiveError(_ a: OpaquePointer) -> BookError {
        let msg = archive_error_string(a).map { String(cString: $0).lowercased() } ?? ""
        if msg.contains("encrypt") && (msg.contains("support") || msg.contains("not implemented")) { return .unsupportedEncryption }
        if msg.contains("passphrase") || msg.contains("password") || msg.contains("decrypt") { return .password }
        return .unreadable
    }
    private static func archiveName(_ entry: OpaquePointer) -> String? {
        if let raw = archive_entry_pathname_utf8(entry), let name = String(validatingUTF8: raw) { return name }
        guard let raw = archive_entry_pathname(entry) else { return nil }
        if let name = String(validatingUTF8: raw) { return name }
        let bytes = Data(bytes: raw, count: strlen(raw))
        return String(data: bytes, encoding: .shiftJIS)
    }
    private static func withArchive<T>(_ url: URL, password: String?, charset: String? = nil, _ work: (OpaquePointer) throws -> T) throws -> T {
        // libarchive converts header names using the current C locale. Use a
        // UTF-8 locale for this synchronous operation only, never setlocale()
        // globally: thumbnail and reader operations can run concurrently.
        let locale = newlocale(Int32(LC_CTYPE_MASK), "en_US.UTF-8", nil)
            ?? newlocale(Int32(LC_CTYPE_MASK), "UTF-8", nil)
        let previous = locale.flatMap { uselocale($0) }
        defer {
            if let locale {
                if let previous { _ = uselocale(previous) }
                freelocale(locale)
            }
        }
        guard let a = archive_read_new() else { throw BookError.unreadable }
        defer { archive_read_free(a) }
        archive_read_support_filter_none(a)
        archive_read_support_format_zip(a)
        archive_read_support_format_rar(a)
        archive_read_support_format_rar5(a)
        if let charset {
            guard archive_read_set_format_option(a, "zip", "hdrcharset", charset) == ARCHIVE_OK else { throw BookError.unreadable }
        }
        if let password { archive_read_add_passphrase(a, password) }
        guard archive_read_open_filename(a, url.path, 65536) == ARCHIVE_OK else { throw archiveError(a) }
        return try work(a)
    }
    func image(at index: Int, maxPixel: Int = 2400) throws -> UIImage {
        guard pages.indices.contains(index) else { throw BookError.unreadable }
        let page = pages[index]
        let source: CGImageSource?
        if let indexedZIP {
            let lease = cacheLease
            let data = try indexedZIP.data(index, at: lease?.url ?? url)
            source = CGImageSourceCreateWithData(data as CFData, nil)
        } else if let file = page.url {
            return try FileReader.coordinated(file) { actual in
                guard let src = CGImageSourceCreateWithURL(actual as CFURL, nil) else { throw BookError.unreadable }
                return try Self.decode(src, maxPixel: maxPixel)
            }
        } else if usesUnrar {
            let data = try FileReader.coordinated(url) { actual in
                try rarImageData(page, at: actual)
            }
            source = CGImageSourceCreateWithData(data as CFData, nil)
        } else {
            let data = try FileReader.coordinated(url) { actual in
                try Self.withArchive(actual, password: password, charset: archiveCharset) { a in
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
    var cacheLease: ReaderCacheLease? {
        get { leaseLock.lock(); defer { leaseLock.unlock() }; return storedLease }
        set { leaseLock.lock(); storedLease = newValue; leaseLock.unlock() }
    }
    private let pageQueue = DispatchQueue(label: "BookExView.imagePages", qos: .userInitiated)
    private let pageCache: NSCache<NSNumber, UIImage> = {
        let cache = NSCache<NSNumber, UIImage>()
        cache.countLimit = 14
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    private let lifetime = ReaderCacheTicket()
    private let requestLock = NSLock()
    private var foregroundRequests = 0
    private func changeForeground(_ delta: Int) {
        requestLock.lock(); foregroundRequests += delta; requestLock.unlock()
    }
    private var hasForegroundRequests: Bool {
        requestLock.lock(); defer { requestLock.unlock() }; return foregroundRequests > 0
    }
    func releasePages() {
        lifetime.cancel()
        pageCache.removeAllObjects()
        cacheLease = nil
    }
    func load(_ index: Int, speculative: Bool = false) async -> Result<UIImage, Error> {
        // A decoded page must not wait behind a slow NAS read.
        if Task.isCancelled || lifetime.cancelled { return .failure(CancellationError()) }
        if let cached = pageCache.object(forKey: NSNumber(value: index)) { return .success(cached) }
        if !speculative { changeForeground(1) }
        defer { if !speculative { changeForeground(-1) } }
        let ticket = ReaderCacheTicket()
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                pageQueue.async {
                    continuation.resume(returning: Result {
                        try ticket.check()
                        try self.lifetime.check()
                        let key = NSNumber(value: index)
                        if let cached = self.pageCache.object(forKey: key) { return cached }
                        if speculative && self.hasForegroundRequests { throw CancellationError() }
                        let image = try autoreleasepool { try self.image(at: index) }
                        try ticket.check()
                        try self.lifetime.check()
                        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 16 * 1024 * 1024
                        self.pageCache.setObject(image, forKey: key, cost: cost)
                        if !self.firstPageMeasured, let id = self.timingID {
                            self.firstPageMeasured = true
                            ReaderTiming.shared.note(id, "初回画像デコード完了")
                        }
                        return image
                    })
                }
            }
        }, onCancel: { ticket.cancel() })
    }
    func prefetch(around index: Int) async {
        // Fixed, bounded lookahead. Avoid adding speculative I/O to the
        // legacy direct reader, which may need a full sequential scan.
        guard cacheLease != nil || indexedZIP != nil else { return }
        let ahead = 3
        guard index + 1 < count else { return }
        for i in (index + 1)...min(count - 1, index + ahead) {
            guard !Task.isCancelled, !lifetime.cancelled else { return }
            // Submit one page at a time so foreground requests can interleave.
            let result = await load(i, speculative: true)
            if case .failure = result { return }
            await Task.yield()
        }
    }
}

private struct ImagePageView: View {
    let book: ImageBook
    let index: Int
    var onLoaded: (Int) -> Void = { _ in }
    var options: ReaderImageOptions? = nil
    @State private var image: UIImage?
    @State private var failure: String?
    var body: some View {
        Group {
            if let image { if let options { EnhancedImagePage(image: image, options: options) } else { Image(uiImage: image).resizable().scaledToFit() } }
            else if let failure { Text(failure).font(.caption).padding() }
            else { ProgressView().frame(maxWidth: .infinity, minHeight: 240) }
        }.task(id: index) {
            image = nil; failure = nil
            let result = await book.load(index)
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let value): image = value; onLoaded(index)
            case .failure(let error): failure = error.localizedDescription
            }
        }
    }
}
private struct ImagePagePositions: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) { value.merge(nextValue(), uniquingKeysWith: { _, new in new }) }
}
@MainActor
struct ImageBookCanvas: View {
    let book: ImageBook
    let page: Int
    let mode: ReaderMode
    let rtl: Bool
    let paperBlack: Bool
    let jump: PageJump?
    let options: ReaderImageOptions
    let onPage: (Int) -> Void
    let onAdvance: (Int) -> Void
    let onToggle: () -> Void
    let onViewed: ([Int], Int) -> Void
    @State private var ready = false
    @State private var decoded = Set<Int>()

    var body: some View {
        GeometryReader { geometry in
            if mode == .vertical {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(0..<book.count, id: \.self) { i in
                                ImagePageView(book: book, index: i, onLoaded: { index in
                                    decoded.insert(index)
                                    if ready && index == page { onViewed([index], index) }
                                }, options: options)
                                .frame(minHeight: geometry.size.height * 0.65)
                                .id(i)
                                .background { GeometryReader { g in Color.clear.preference(key: ImagePagePositions.self, value: [i: g.frame(in: .named("imageScroll")).minY]) } }
                            }
                        }
                    }.coordinateSpace(name: "imageScroll")
                    .onTapGesture { onToggle() }
                    .task {
                        proxy.scrollTo(page, anchor: .top)
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        guard !Task.isCancelled else { return }
                        ready = true
                        if decoded.contains(page) { onViewed([page], page) }
                    }
                    .onChange(of: jump) { value in
                        if let value {
                            proxy.scrollTo(value.index, anchor: .top)
                            onPage(value.index)
                            if decoded.contains(value.index) { onViewed([value.index], value.index) }
                        }
                    }
                    .onPreferenceChange(ImagePagePositions.self) { positions in
                        guard ready, let best = positions.min(by: { abs($0.value) < abs($1.value) })?.key, best != page else { return }
                        onPage(best)
                        if decoded.contains(best) { onViewed([best], best) }
                    }
                }
            } else {
                ImagePageController(book: book, page: page, spread: mode == .spread,
                                    rtl: rtl, paperBlack: paperBlack, jump: jump, options: options,
                                    onPage: onPage, onEnd: { onAdvance(1) }, onToggle: onToggle, onViewed: onViewed)
            }
        }.background(paperBlack ? Color.black : Color.white)
        .task(id: page) {
            // Give the visible page a chance to enter the queue first.
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            await book.prefetch(around: page)
        }
    }
}

// PDFKit's horizontal mode also uses UIKit's scroll-style page controller.
// Native interactive swipes follow the finger and cancel without committing.
private struct ImageSpread: View {
    let book: ImageBook
    let index: Int
    let spread: Bool
    let rtl: Bool
    let paperBlack: Bool
    let onLoaded: (Int) -> Void
    let options: ReaderImageOptions
    var body: some View {
        HStack(spacing: 2) {
            if spread && index > 0 && rtl && index + 1 < book.count {
                ImagePageView(book: book, index: index + 1, onLoaded: onLoaded, options: options)
            }
            ImagePageView(book: book, index: index, onLoaded: onLoaded, options: options)
            if spread && index > 0 && !rtl && index + 1 < book.count {
                ImagePageView(book: book, index: index + 1, onLoaded: onLoaded, options: options)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(paperBlack ? Color.black : Color.white)
    }
}

@MainActor
private final class ImagePageHost: UIHostingController<ImageSpread> {
    let index: Int
    var decoded = Set<Int>()
    init(index: Int, root: ImageSpread) {
        self.index = index
        super.init(rootView: root)
    }
    @MainActor required dynamic init?(coder aDecoder: NSCoder) { fatalError("init(coder:) is not supported") }
}

@MainActor
private struct ImagePageController: UIViewControllerRepresentable {
    let book: ImageBook
    let page: Int
    let spread: Bool
    let rtl: Bool
    let paperBlack: Bool
    let jump: PageJump?
    let options: ReaderImageOptions
    let onPage: (Int) -> Void
    let onEnd: () -> Void
    let onToggle: () -> Void
    let onViewed: ([Int], Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
        controller.view.backgroundColor = paperBlack ? .black : .white
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        context.coordinator.attach(controller)
        controller.setViewControllers([context.coordinator.host(page)], direction: .forward, animated: false)
        return controller
    }
    func updateUIViewController(_ controller: UIPageViewController, context: Context) {
        context.coordinator.parent = self
        context.coordinator.request(jump)
    }
    static func dismantleUIViewController(_ controller: UIPageViewController, coordinator: Coordinator) {
        controller.dataSource = nil
        controller.delegate = nil
        coordinator.controller = nil
    }

    @MainActor
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
        var parent: ImagePageController
        weak var controller: UIPageViewController?
        private var selected: Int
        private var lastPublished = Set<Int>()
        private var transitioning = false
        private var lastJump: UUID?
        private var pending: PageJump?
        private var endStart = false
        private var step: Int { parent.spread && selected > 0 ? 2 : 1 }
        private var atEnd: Bool { selected >= parent.book.count - step }

        init(_ parent: ImagePageController) { self.parent = parent; selected = parent.page }

        func attach(_ viewController: UIPageViewController) {
            controller = viewController
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            tap.delegate = self
            tap.cancelsTouchesInView = false
            viewController.view.addGestureRecognizer(tap)
            let end = UIPanGestureRecognizer(target: self, action: #selector(endPanned(_:)))
            end.delegate = self
            end.maximumNumberOfTouches = 1
            end.cancelsTouchesInView = false
            viewController.view.addGestureRecognizer(end)
        }

        func host(_ index: Int) -> ImagePageHost {
            let root = ImageSpread(book: parent.book, index: index, spread: parent.spread,
                                   rtl: parent.rtl, paperBlack: parent.paperBlack, onLoaded: { _ in }, options: parent.options)
            let host = ImagePageHost(index: index, root: root)
            host.rootView = ImageSpread(book: parent.book, index: index, spread: parent.spread,
                                       rtl: parent.rtl, paperBlack: parent.paperBlack, onLoaded: { [weak self, weak host] index in
                guard let self, let host else { return }
                host.decoded.insert(index)
                self.publishVisible()
            }, options: parent.options)
            host.view.backgroundColor = parent.paperBlack ? .black : .white
            return host
        }

        private func publishVisible() {
            guard !transitioning, let host = controller?.viewControllers?.first as? ImagePageHost,
                  host.index == selected, host.decoded.contains(selected) else { return }
            let visible = Set((selected..<min(parent.book.count, selected + step)).filter { host.decoded.contains($0) })
            guard visible != lastPublished else { return }
            lastPublished = visible
            parent.onViewed(visible.sorted(), selected)
        }

        private func neighbor(_ viewController: UIViewController, before: Bool) -> UIViewController? {
            guard let current = viewController as? ImagePageHost else { return nil }
            let forward = before == parent.rtl
            let stride = parent.spread && current.index > 0 && (forward || current.index > 1) ? 2 : 1
            let delta = forward ? stride : -stride
            let raw = current.index + delta
            guard raw < parent.book.count, !(current.index == 0 && raw < 0) else { return nil }
            return host(max(0, raw))
        }
        func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
            neighbor(viewController, before: true)
        }
        func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
            neighbor(viewController, before: false)
        }
        func pageViewController(_ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
            transitioning = true
        }
        func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
                                previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            transitioning = false
            if completed, let host = pageViewController.viewControllers?.first as? ImagePageHost { commit(host.index) }
            else { publishVisible() }
            drain()
        }

        private func commit(_ index: Int) {
            if selected != index {
                selected = index
                lastPublished = []
                parent.onPage(index)
            }
            publishVisible()
        }

        func request(_ jump: PageJump?) {
            guard let jump, jump.id != lastJump else { return }
            lastJump = jump.id
            pending = jump
            drain()
        }
        private func drain() {
            guard !transitioning, let request = pending else { return }
            pending = nil
            move(to: request.index)
        }
        private func move(to index: Int) {
            guard !transitioning, let controller else { return }
            let target = min(max(0, index), parent.book.count - 1)
            guard target != selected else { return }
            transitioning = true
            let forward = (target > selected) != parent.rtl
            controller.setViewControllers([host(target)], direction: forward ? .forward : .reverse, animated: true) { [weak self] _ in
                guard let self else { return }
                self.transitioning = false
                if let actual = self.controller?.viewControllers?.first as? ImagePageHost { self.commit(actual.index) }
                self.drain()
            }
        }
        @objc private func tapped(_ tap: UITapGestureRecognizer) {
            guard !transitioning, let view = controller?.view, view.bounds.width > 0 else { return }
            let fraction = tap.location(in: view).x / view.bounds.width
            if fraction >= 0.30 && fraction <= 0.70 { parent.onToggle(); return }
            let forward = (fraction < 0.30) == parent.rtl
            if forward && atEnd { parent.onEnd(); return }
            move(to: selected + (forward ? step : -(parent.spread && selected > 1 ? 2 : 1)))
        }
        @objc private func endPanned(_ pan: UIPanGestureRecognizer) {
            guard let view = controller?.view else { return }
            if pan.state == .began { endStart = atEnd }
            if pan.state == .ended {
                let delta = pan.translation(in: view)
                if endStart && atEnd && abs(delta.x) > 65 && abs(delta.x) > abs(delta.y) * 1.5 &&
                    (parent.rtl ? delta.x > 0 : delta.x < 0) { parent.onEnd() }
                endStart = false
            } else if pan.state == .cancelled || pan.state == .failed { endStart = false }
        }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer is UIPanGestureRecognizer { return atEnd && !transitioning }
            return !transitioning
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            gestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer is UIPanGestureRecognizer
        }
    }
}

