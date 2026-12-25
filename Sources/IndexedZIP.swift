import Foundation
import CoreFoundation

// Conservative ZIP32 fast path. Unsupported flags, ZIP64, encryption,
// ambiguous names and unusual layouts fall back to the established reader.
struct IndexedZIP {
    struct Entry {
        let name: String
        let offset: UInt64
        let packed: Int
        let size: Int
        let method: UInt16
        let crc: UInt32
        let rawName: Data
        let flags: UInt16
    }
    let entries: [Entry]
    let legacyNames: Bool
    private static func u16(_ d: Data, _ i: Int) -> UInt16 {
        UInt16(d[i]) | (UInt16(d[i+1]) << 8)
    }
    private static func u32(_ d: Data, _ i: Int) -> UInt32 {
        UInt32(u16(d,i)) | (UInt32(u16(d,i+2)) << 16)
    }
    private static func read(_ h: FileHandle, _ offset: UInt64, _ n: Int) throws -> Data {
        try h.seek(toOffset: offset)
        var d = Data()
        while d.count < n {
            guard let part = try h.read(upToCount: n - d.count), !part.isEmpty else { throw BookError.unreadable }
            d.append(part)
        }
        return d
    }
    static func open(_ url: URL) throws -> IndexedZIP {
        try FileReader.coordinated(url) { actual in
            let h = try FileHandle(forReadingFrom: actual)
            defer { try? h.close() }
            let length = try h.seekToEnd()
            guard length >= 22 else { throw BookError.unreadable }
            let tailSize = Int(min(length, 65557))
            let tail = try read(h, length - UInt64(tailSize), tailSize)
            guard let end = stride(from: tail.count - 22, through: 0, by: -1).first(where: {
                u32(tail,$0) == 0x06054b50 && $0 + 22 + Int(u16(tail,$0+20)) == tail.count
            }) else { throw BookError.unreadable }
            let count = Int(u16(tail,end+10))
            let size = Int(u32(tail,end+12))
            let offset = UInt64(u32(tail,end+16))
            guard u16(tail,end+4) == 0, u16(tail,end+6) == 0, Int(u16(tail,end+8)) == count,
                  count > 0, count <= 50000, size <= 16*1024*1024,
                  offset + UInt64(size) == length - UInt64(tailSize) + UInt64(end) else { throw BookError.unreadable }
            let tailStart = length - UInt64(tailSize)
            let cd = offset >= tailStart ? Data(tail[Int(offset-tailStart)..<Int(offset-tailStart)+size]) : try read(h, offset, size)
            var pos = 0
            var entries: [Entry] = []
            var names = Set<String>()
            var legacyNames = false
            for _ in 0..<count {
                guard pos + 46 <= cd.count, u32(cd,pos) == 0x02014b50 else { throw BookError.unreadable }
                let flags = u16(cd,pos+8), method = u16(cd,pos+10)
                let crc = u32(cd,pos+16), packed = Int(u32(cd,pos+20)), unpacked = Int(u32(cd,pos+24))
                let n = Int(u16(cd,pos+28)), extra = Int(u16(cd,pos+30)), comment = Int(u16(cd,pos+32))
                let local = UInt64(u32(cd,pos+42))
                let next = pos + 46 + n + extra + comment
                guard next <= cd.count, n > 0, u16(cd,pos+34) == 0, flags & 0x2041 == 0,
                      packed != Int(UInt32.max), unpacked != Int(UInt32.max), local < offset else { throw BookError.unreadable }
                let raw = Data(cd[(pos+46)..<(pos+46+n)])
                let cp932 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)))
                let name: String
                if let utf8 = String(data: raw, encoding: .utf8) {
                    name = utf8
                } else if flags & 0x0800 == 0, let legacy = String(data: raw, encoding: cp932) {
                    name = legacy
                    legacyNames = true
                } else { throw BookError.unreadable }
                guard !name.contains("\0") else { throw BookError.unreadable }
                let normalized = name.replacingOccurrences(of: "\\", with: "/")
                let parts = normalized.split(separator: "/")
                let unixMode = u32(cd,pos+38) >> 16
                if !normalized.hasSuffix("/"), !parts.contains(where: { $0.hasPrefix(".") || $0 == "__MACOSX" }),
                   BookFormat.isImage(URL(fileURLWithPath: normalized)) {
                    guard (unixMode & 0xf000 == 0 || unixMode & 0xf000 == 0x8000),
                          method == 0 || method == 8, packed > 0, unpacked > 0,
                          packed <= 64*1024*1024, unpacked <= 64*1024*1024,
                          names.insert(normalized).inserted, entries.count < 10000 else { throw BookError.unreadable }
                    entries.append(Entry(name: normalized, offset: local, packed: packed, size: unpacked, method: method, crc: crc, rawName: raw, flags: flags))
                }
                pos = next
            }
            guard pos == cd.count, !entries.isEmpty else { throw BookError.unreadable }
            return IndexedZIP(entries: entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, legacyNames: legacyNames)
        }
    }
    func data(_ index: Int, at url: URL) throws -> Data {
        let e = entries[index]
        return try FileReader.coordinated(url) { actual in
            let h = try FileHandle(forReadingFrom: actual)
            defer { try? h.close() }
            let header = try Self.read(h, e.offset, 30)
            guard Self.u32(header,0) == 0x04034b50, Self.u16(header,6) == e.flags,
                  Self.u16(header,8) == e.method else { throw BookError.unreadable }
            let n = Int(Self.u16(header,26)), extra = Int(Self.u16(header,28))
            guard n == e.rawName.count else { throw BookError.unreadable }
            let block = try Self.read(h, e.offset + 30, n + extra + e.packed)
            guard Data(block.prefix(n)) == e.rawName else { throw BookError.unreadable }
            let packed = Data(block.dropFirst(n + extra))
            var output = Data(count: e.size)
            let ok = packed.withUnsafeBytes { src in
                output.withUnsafeMutableBytes { dst in
                    bev_zip_decode(src.bindMemory(to: UInt8.self).baseAddress, UInt32(e.packed),
                                   dst.bindMemory(to: UInt8.self).baseAddress, UInt32(e.size), Int32(e.method), e.crc)
                }
            }
            guard ok == 1 else { throw BookError.unreadable }
            return output
        }
    }
}
