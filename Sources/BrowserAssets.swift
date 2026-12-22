import Foundation
import UIKit
import PDFKit

private final class ScanTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
}

enum BrowserAssets {
    private static let images: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 240
        c.totalCostLimit = 48 * 1024 * 1024
        return c
    }()
    private static let counts = NSCache<NSString, NSNumber>()
    private static let renderQueue = DispatchQueue(label: "PDFExplorView.thumbnails", qos: .utility)
    private static let countQueue = DispatchQueue(label: "PDFExplorView.counts", qos: .utility)
    private static let searchQueue = DispatchQueue(label: "PDFExplorView.search", qos: .userInitiated)

    static func clear() { images.removeAllObjects(); counts.removeAllObjects() }

    private static func checkedURL(root: FolderAccess, components: [String]) throws -> URL {
        var current = root.url
        for part in components {
            guard !part.isEmpty, part != ".", part != "..", !part.contains("/") else { throw FolderError.invalidPath }
            current = current.appendingPathComponent(part)
            let values = try current.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw FolderError.invalidPath }
        }
        return current
    }

    static func thumbnail(entry: FolderEntry, root: FolderAccess, components: [String]) async -> UIImage? {
        let cacheKey = entry.url.standardizedFileURL.path as NSString
        if let image = images.object(forKey: cacheKey) { return image }
        let ticket = ScanTicket()
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                renderQueue.async {
                    defer { withExtendedLifetime(root) {} }
                    guard !ticket.cancelled else { continuation.resume(returning: nil); return }
                    let image: UIImage? = autoreleasepool {
                        guard let url = try? checkedURL(root: root, components: components) else { return nil }
                        let file: URL
                        if entry.isFolder {
                            guard let items = try? FileReader.entries(at: url),
                                  let first = items.first(where: { !$0.isFolder })?.url else { return nil }
                            file = first
                        } else { file = url }
                        return try? FileReader.coordinated(file) { actualURL in
                            guard let document = PDFDocument(url: actualURL), !document.isLocked,
                                  let page = document.page(at: 0) else { return nil as UIImage? }
                            let size = page.bounds(for: .mediaBox).size
                            guard size.width > 0, size.height > 0 else { return nil as UIImage? }
                            let scale = min(200 / size.width, 300 / size.height)
                            return page.thumbnail(of: CGSize(width: size.width * scale, height: size.height * scale), for: .mediaBox)
                        }
                    }
                    if let image, !ticket.cancelled { images.setObject(image, forKey: cacheKey, cost: Int(image.size.width * image.size.height * 4)) }
                    continuation.resume(returning: ticket.cancelled ? nil : image)
                }
            }
        }, onCancel: { ticket.cancel() })
    }

    private static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
    private static func scan(folder: URL, ticket: ScanTicket, visit: (FolderEntry) -> Void) throws {
        try FileReader.coordinated(folder) { actual in
            guard let enumerator = FileManager.default.enumerator(at: actual, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { throw FolderError.noResult }
            for case let url as URL in enumerator {
                if ticket.cancelled { break }
                guard let info = try? url.resourceValues(forKeys: keys) else { continue }
                if info.isSymbolicLink == true { enumerator.skipDescendants(); continue }
                if info.isDirectory == true {
                    visit(FolderEntry(url: url, isFolder: true))
                } else if url.pathExtension.lowercased() == "pdf" && info.isRegularFile != false {
                    visit(FolderEntry(url: url, isFolder: false, byteSize: info.fileSize))
                }
            }
        }
    }

    static func count(entry: FolderEntry, root: FolderAccess, components: [String]) async -> Int? {
        let key = entry.url.standardizedFileURL.path as NSString
        if let count = counts.object(forKey: key) { return count.intValue }
        let ticket = ScanTicket()
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                countQueue.async {
                    defer { withExtendedLifetime(root) {} }
                    guard !ticket.cancelled, let folder = try? checkedURL(root: root, components: components) else {
                        continuation.resume(returning: nil); return
                    }
                    var count = 0
                    do {
                        try scan(folder: folder, ticket: ticket) { if !$0.isFolder { count += 1 } }
                        if ticket.cancelled { continuation.resume(returning: nil); return }
                        counts.setObject(NSNumber(value: count), forKey: key)
                        continuation.resume(returning: count)
                    } catch { continuation.resume(returning: nil) }
                }
            }
        }, onCancel: { ticket.cancel() })
    }

    static func search(query: String, root: FolderAccess, folder: URL) async -> [FolderEntry] {
        let ticket = ScanTicket()
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                searchQueue.async {
                    var result: [FolderEntry] = []
                    withExtendedLifetime(root) {
                        try? scan(folder: folder, ticket: ticket) { entry in
                            let text = entry.name + " " + entry.url.deletingLastPathComponent().lastPathComponent
                            if text.localizedCaseInsensitiveContains(query) { result.append(entry) }
                        }
                    }
                    continuation.resume(returning: ticket.cancelled ? [] : result)
                }
            }
        }, onCancel: { ticket.cancel() })
    }
}
