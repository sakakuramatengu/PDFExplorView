import Foundation
import UIKit
import CoreGraphics

private final class ScanTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.lock(); stopped = true; lock.unlock() }
    var cancelled: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
}

enum BrowserAssets {
    private static let images: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 360
        c.totalCostLimit = 48 * 1024 * 1024
        return c
    }()
    private static let emptyImages: NSCache<NSString, NSNumber> = {
        let c = NSCache<NSString, NSNumber>(); c.countLimit = 2000; return c
    }()
    private static let counts: NSCache<NSString, NSNumber> = {
        let c = NSCache<NSString, NSNumber>(); c.countLimit = 20000; return c
    }()
    private static let imageCounts: NSCache<NSString, NSNumber> = {
        let c = NSCache<NSString, NSNumber>(); c.countLimit = 20000; return c
    }()
    // One background asset operation at a time in lightweight mode. Foreground
    // directory and reader requests use the independent user-initiated queue.
    private static let nasAssetQueue = DispatchQueue(label: "BookExView.nasAssets", qos: .utility)
    private static let imageCountQueue = DispatchQueue(label: "BookExView.imageCounts", qos: .utility)
    // PDFKit is reserved for the foreground reader. Thumbnail drawing uses
    // CoreGraphics, with a small bitmap and a single serial worker.
    private static let renderQueue = DispatchQueue(label: "PDFExplorView.thumbnails", qos: .utility)
    private static let countQueue = DispatchQueue(label: "PDFExplorView.counts", qos: .background)
    private static let searchQueue = DispatchQueue(label: "PDFExplorView.search", qos: .utility)

    static func clear() { images.removeAllObjects(); emptyImages.removeAllObjects(); counts.removeAllObjects(); imageCounts.removeAllObjects() }

    private static func cacheKey(_ url: URL, _ revision: UUID) -> String {
        revision.uuidString + "|" + url.standardizedFileURL.path
    }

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

    static func thumbnail(entry: FolderEntry, root: FolderAccess, components: [String], revision: UUID, lightweight: Bool = false) async -> UIImage? {
        let key = cacheKey(entry.url, revision)
        if let image = images.object(forKey: key as NSString) { return image }
        if emptyImages.object(forKey: key as NSString) != nil { return nil }
        let ticket = ScanTicket()
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
                (lightweight ? nasAssetQueue : renderQueue).async {
                    defer { withExtendedLifetime(root) {} }
                    guard !ticket.cancelled else { continuation.resume(returning: nil); return }
                    if let cached = images.object(forKey: key as NSString) { continuation.resume(returning: cached); return }
                    if emptyImages.object(forKey: key as NSString) != nil { continuation.resume(returning: nil); return }
                    let image: UIImage? = autoreleasepool {
                        guard let url = try? checkedURL(root: root, components: components) else { return nil }
                        let file: URL
                        if entry.isFolder {
                            guard let items = try? FileReader.entries(at: url),
                                  let first = items.first(where: { !$0.isFolder })?.url else { return nil }
                            file = first
                        } else { file = url }
                        guard !ticket.cancelled else { return nil }
                        return renderThumbnail(file, ticket: ticket)
                    }
                    if !ticket.cancelled {
                        if let image, let cg = image.cgImage {
                            images.setObject(image, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
                        } else if !lightweight { emptyImages.setObject(NSNumber(value: true), forKey: key as NSString) }
                    }
                    continuation.resume(returning: ticket.cancelled ? nil : image)
                }
            }
        }, onCancel: { ticket.cancel() })
    }

    private static func renderThumbnail(_ file: URL, ticket: ScanTicket) -> UIImage? {
        if file.pathExtension.lowercased() != "pdf" {
            guard !ticket.cancelled else { return nil }
            return try? ImageBook.open(file, password: nil, verify: false).image(at: 0, maxPixel: 240)
        }
        return try? FileReader.coordinated(file) { actualURL -> UIImage? in
            guard !ticket.cancelled,
                  let document = CGPDFDocument(actualURL as CFURL),
                  let page = document.page(at: 1) else { return nil }
            let box = page.getBoxRect(.mediaBox)
            guard box.width.isFinite, box.height.isFinite, box.width > 0, box.height > 0 else { return nil }
            let rotated = abs(page.rotationAngle % 180) == 90
            let w: CGFloat = rotated ? box.height : box.width
            let h: CGFloat = rotated ? box.width : box.height
            let scale: CGFloat = min(160 / w, 240 / h)
            let width = max(1, Int((w * scale).rounded()))
            let height = max(1, Int((h * scale).rounded()))
            guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            let rect = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(rect)
            let transform = page.getDrawingTransform(.mediaBox, rect: rect, rotate: 0, preserveAspectRatio: true)
            ctx.concatenate(transform)
            ctx.drawPDFPage(page)
            guard let cg = ctx.makeImage() else { return nil }
            return UIImage(cgImage: cg)
        }
    }

    private static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey, .fileSizeKey]
    // Hold file-provider coordination only for one directory at a time, not
    // for an entire deep subtree. This lets foreground navigation interleave.
    private static func children(_ folder: URL, ticket: ScanTicket, includeSize: Bool) throws -> [FolderEntry] {
        try FileReader.coordinated(folder) { actual in
            let requested = includeSize ? keys : keys.subtracting([.fileSizeKey])
            let urls = try FileManager.default.contentsOfDirectory(at: actual, includingPropertiesForKeys: Array(requested), options: [.skipsHiddenFiles])
            var entries: [FolderEntry] = []
            entries.reserveCapacity(urls.count)
            for url in urls {
                if ticket.cancelled { throw CancellationError() }
                let info = try url.resourceValues(forKeys: requested)
                if info.isSymbolicLink == true || info.isPackage == true { continue }
                let mapped = folder.appendingPathComponent(url.lastPathComponent, isDirectory: info.isDirectory == true)
                if info.isDirectory == true { entries.append(FolderEntry(url: mapped, isFolder: true)) }
                else if BookFormat.isFile(url) && info.isRegularFile != false {
                    entries.append(FolderEntry(url: mapped, isFolder: false, byteSize: includeSize ? info.fileSize : nil))
                }
            }
            return entries
        }
    }

    private struct CountFrame {
        let url: URL
        let folders: [URL]
        var next = 0
        var subtotal: Int
    }

    private static func countTree(_ folder: URL, ticket: ScanTicket, revision: UUID) throws -> Int {
        func frame(_ url: URL) throws -> CountFrame {
            let entries = try autoreleasepool { try children(url, ticket: ticket, includeSize: false) }
            return CountFrame(url: url, folders: entries.filter { $0.isFolder }.map { $0.url },
                              subtotal: entries.filter { !$0.isFolder && !BookFormat.isImage($0.url) }.count + (entries.contains { !$0.isFolder && BookFormat.isImage($0.url) } ? 1 : 0))
        }
        var stack = [try frame(folder)]
        while !stack.isEmpty {
            if ticket.cancelled { throw CancellationError() }
            let i = stack.count - 1
            if stack[i].next < stack[i].folders.count {
                let child = stack[i].folders[stack[i].next]
                stack[i].next += 1
                if let cached = counts.object(forKey: cacheKey(child, revision) as NSString) {
                    stack[i].subtotal += cached.intValue
                } else {
                    stack.append(try frame(child))
                }
            } else {
                let completed = stack.removeLast()
                counts.setObject(NSNumber(value: completed.subtotal), forKey: cacheKey(completed.url, revision) as NSString)
                if stack.isEmpty { return completed.subtotal }
                stack[stack.count - 1].subtotal += completed.subtotal
            }
        }
        return 0
    }

    static func imagePageCount(entry: FolderEntry, root: FolderAccess, components: [String], revision: UUID, lightweight: Bool = false) async -> Int? {
        let key = cacheKey(entry.url, revision) as NSString
        if let cached = imageCounts.object(forKey: key) { return cached.intValue }
        let ticket = ScanTicket()
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { (continuation: CheckedContinuation<Int?, Never>) in
                (lightweight ? nasAssetQueue : imageCountQueue).async {
                    defer { withExtendedLifetime(root) {} }
                    guard !ticket.cancelled, let folder = try? checkedURL(root: root, components: components),
                          let entries = try? children(folder, ticket: ticket, includeSize: false) else {
                        continuation.resume(returning: nil); return
                    }
                    let count = entries.filter { !$0.isFolder && BookFormat.isImage($0.url) }.count
                    if !ticket.cancelled { imageCounts.setObject(NSNumber(value: count), forKey: key) }
                    continuation.resume(returning: ticket.cancelled ? nil : count)
                }
            }
        }, onCancel: { ticket.cancel() })
    }

    static func count(entry: FolderEntry, root: FolderAccess, components: [String], revision: UUID, lightweight: Bool = false) async -> Int? {
        let key = cacheKey(entry.url, revision)
        if let count = counts.object(forKey: key as NSString) { return count.intValue }
        let ticket = ScanTicket()
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { (continuation: CheckedContinuation<Int?, Never>) in
                (lightweight ? nasAssetQueue : countQueue).async {
                    defer { withExtendedLifetime(root) {} }
                    guard !ticket.cancelled else { continuation.resume(returning: nil); return }
                    if let cached = counts.object(forKey: key as NSString) { continuation.resume(returning: cached.intValue); return }
                    guard let folder = try? checkedURL(root: root, components: components) else {
                        continuation.resume(returning: nil); return
                    }
                    let result = try? countTree(folder, ticket: ticket, revision: revision)
                    continuation.resume(returning: ticket.cancelled ? nil : result)
                }
            }
        }, onCancel: { ticket.cancel() })
    }

    static func filterInventory(root: FolderAccess, folder: URL) async -> FilterInventory {
        let ticket = ScanTicket()
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { (continuation: CheckedContinuation<FilterInventory, Never>) in
                searchQueue.async {
                    var result: [FolderEntry] = []
                    var incomplete = false
                    withExtendedLifetime(root) {
                        var pending = [folder]
                        while let next = pending.popLast(), !ticket.cancelled {
                            do {
                                let items = try autoreleasepool { try children(next, ticket: ticket, includeSize: true) }
                                result.append(contentsOf: items)
                                pending.append(contentsOf: items.filter { $0.isFolder }.map { $0.url })
                            } catch { incomplete = true }
                        }
                    }
                    continuation.resume(returning: FilterInventory(entries: ticket.cancelled ? [] : result, incomplete: incomplete || ticket.cancelled))
                }
            }
        }, onCancel: { ticket.cancel() })
    }

    static func search(query: String, root: FolderAccess, folder: URL) async -> [FolderEntry] {
        let ticket = ScanTicket()
        return await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { (continuation: CheckedContinuation<[FolderEntry], Never>) in
                searchQueue.async {
                    var result: [FolderEntry] = []
                    withExtendedLifetime(root) {
                        var pending = [folder]
                        while let next = pending.popLast(), !ticket.cancelled {
                            guard let items = try? autoreleasepool(invoking: { try children(next, ticket: ticket, includeSize: true) }) else { continue }
                            for item in items {
                                if ticket.cancelled { break }
                                if item.isFolder { pending.append(item.url) }
                                let text = item.name + " " + item.url.deletingLastPathComponent().lastPathComponent
                                if BrowserSearch.matches(query, in: text) { result.append(item) }
                            }
                        }
                    }
                    continuation.resume(returning: ticket.cancelled ? [] : result)
                }
            }
        }, onCancel: { ticket.cancel() })
    }
}

