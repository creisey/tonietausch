import Foundation
import CryptoKit

// MARK: - Tonie-Header (Protobuf)

struct TonieHeader {
    var hash: String?
    var dataLength: UInt64?
    var audioId: UInt64?
    var pages: [UInt64] = []
}

enum Proto {
    static func readVarint(_ b: [UInt8], _ i: inout Int) -> UInt64? {
        var r: UInt64 = 0
        var s: UInt64 = 0
        while i < b.count {
            let c = b[i]
            i += 1
            if s < 64 { r |= UInt64(c & 0x7F) << s }
            s += 7
            if c & 0x80 == 0 { return r }
        }
        return nil
    }

    static func varint(_ value: UInt64) -> [UInt8] {
        var v = value
        var out: [UInt8] = []
        repeat {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { byte |= 0x80 }
            out.append(byte)
        } while v != 0
        return out
    }

    static func parse(_ b: [UInt8]) -> TonieHeader {
        var h = TonieHeader()
        var i = 0
        while i < b.count {
            guard let key = readVarint(b, &i) else { break }
            let fld = key >> 3, wt = key & 7
            switch wt {
            case 0:
                guard let v = readVarint(b, &i) else { return h }
                if fld == 2 { h.dataLength = v } else if fld == 3 { h.audioId = v } else if fld == 4 { h.pages.append(v) }
            case 2:
                guard let l = readVarint(b, &i), l < (1 << 20), i + Int(l) <= b.count else { return h }
                let v = Array(b[i..<(i + Int(l))])
                i += Int(l)
                if fld == 1 {
                    h.hash = v.map { String(format: "%02x", $0) }.joined()
                } else if fld == 4 {
                    var j = 0
                    while j < v.count, let c = readVarint(v, &j) { h.pages.append(c) }
                }
            case 5: i += 4
            case 1: i += 8
            default: return h
            }
        }
        return h
    }
}

// MARK: - Ogg

enum OggCRC {
    static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var r = UInt32(i) << 24
        for _ in 0..<8 { r = (r & 0x8000_0000) != 0 ? (r << 1) ^ 0x04C1_1DB7 : r << 1 }
        return r
    }

    static func compute(_ b: [UInt8]) -> UInt32 {
        var c: UInt32 = 0
        for x in b { c = (c << 8) ^ table[Int(((c >> 24) & 0xFF) ^ UInt32(x))] }
        return c
    }
}

enum TAF {
    struct Page {
        let offset: Int
        let seq: UInt32
        let granule: Int64
        let flags: UInt8
        let lacing: [UInt8]
        let dataOffset: Int
    }

    struct AudioInfo {
        let header: TonieHeader
        let pages: [Page]
        let pageStart: [Int64]      // Samples vor der Seite (wie "before" in der Python-Version)
        let chapterStarts: [Double]
        let duration: Double
        let firstAudioPage: Int
    }

    static func readHeader(_ path: String) -> TonieHeader? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        guard let lenData = try? fh.read(upToCount: 4), lenData.count == 4 else { return nil }
        let n = lenData.reduce(0) { ($0 << 8) | Int($1) }
        guard n > 0, n <= 8192, let body = try? fh.read(upToCount: n), body.count == n else { return nil }
        let h = Proto.parse([UInt8](body))
        return h.hash == nil ? nil : h
    }

    static func pages(_ d: Data) -> (header: TonieHeader, pages: [Page]) {
        guard d.count >= 4 else { return (TonieHeader(), []) }
        let b0 = d.startIndex
        let n = Int(d[b0]) << 24 | Int(d[b0 + 1]) << 16 | Int(d[b0 + 2]) << 8 | Int(d[b0 + 3])
        guard n > 0, 4 + n <= d.count else { return (TonieHeader(), []) }
        let header = Proto.parse([UInt8](d[(b0 + 4)..<(b0 + 4 + n)]))
        var off = 4 + n
        var res: [Page] = []
        while off + 27 <= d.count {
            let o = b0 + off
            guard d[o] == 0x4F, d[o + 1] == 0x67, d[o + 2] == 0x67, d[o + 3] == 0x53 else { break }
            let flags = d[o + 5]
            var gran: Int64 = 0
            for k in 0..<8 { gran |= Int64(d[o + 6 + k]) << (8 * k) }
            var seq: UInt32 = 0
            for k in 0..<4 { seq |= UInt32(d[o + 18 + k]) << (8 * k) }
            let ns = Int(d[o + 26])
            guard off + 27 + ns <= d.count else { break }
            let lacing = [UInt8](d[(o + 27)..<(o + 27 + ns)])
            let total = lacing.reduce(0) { $0 + Int($1) }
            guard off + 27 + ns + total <= d.count else { break }
            res.append(Page(offset: off, seq: seq, granule: gran, flags: flags, lacing: lacing, dataOffset: off + 27 + ns))
            off += 27 + ns + total
        }
        return (header, res)
    }

    static func audioInfo(_ d: Data) -> AudioInfo {
        let (h, ps) = pages(d)
        var before: [UInt32: Int64] = [:]
        var pageStart: [Int64] = []
        var last: Int64 = 0
        for p in ps {
            before[p.seq] = last
            pageStart.append(last)
            if p.granule > 0 { last = p.granule }
        }
        let starts = h.pages.isEmpty ? [0] : h.pages.map { Double(before[UInt32(truncatingIfNeeded: $0)] ?? 0) / 48000 }
        let first = ps.firstIndex { $0.granule > 0 } ?? 0
        return AudioInfo(header: h, pages: ps, pageStart: pageStart, chapterStarts: starts,
                         duration: Double(last) / 48000, firstAudioPage: first)
    }
}

// MARK: - Opus-Pakete

enum Opus {
    /// Anzahl Samples (48 kHz) eines Opus-Pakets aus dem TOC-Byte.
    static func samples(_ p: [UInt8]) -> Int {
        guard let toc = p.first else { return 0 }
        let config = Int(toc >> 3)
        let frame: Int
        if config < 12 { frame = [480, 960, 1920, 2880][config & 3] }
        else if config < 16 { frame = [480, 960][config & 1] }
        else { frame = [120, 240, 480, 960][config & 3] }
        let count: Int
        switch toc & 3 {
        case 0: count = 1
        case 1, 2: count = 2
        default: count = p.count > 1 ? Int(p[1] & 0x3F) : 0
        }
        return frame * count
    }

    static func lacingCount(_ len: Int) -> Int { len / 255 + 1 }

    static func padLength(_ n: Int) -> [UInt8] {
        var r = n
        var out: [UInt8] = []
        while r > 254 { out.append(255); r -= 254 }
        out.append(UInt8(r))
        return out
    }

    /// Paketlänge nach Auffüllen mit n Bytes (RFC 6716, Code-3-Padding); nil = nicht möglich.
    static func paddedLength(_ p: [UInt8], _ n: Int) -> Int? {
        guard let toc = p.first else { return nil }
        switch toc & 3 {
        case 0, 1, 2: return p.count + 1 + padLength(n).count + n
        default:
            guard p.count >= 2, p[1] & 0x40 == 0 else { return nil }
            return p.count + padLength(n).count + n
        }
    }

    static func pad(_ p: [UInt8], _ n: Int) -> [UInt8] {
        let toc = p[0]
        let enc = padLength(n)
        var out: [UInt8]
        switch toc & 3 {
        case 0: out = [toc | 3, 0x41] + enc + p[1...]
        case 1: out = [toc | 3, 0x42] + enc + p[1...]
        case 2: out = [toc | 3, 0xC2] + enc + p[1...]
        default: out = [toc, p[1] | 0x40] + enc + p[2...]
        }
        out += [UInt8](repeating: 0, count: n)
        return out
    }
}

// MARK: - TAF schreiben

/// Schreibt eine Tonie-Datei: 4096 Byte Header, OpusHead+OpusTags = 0x200 Byte,
/// danach Ogg-Seiten, die jeweils an einer 4-KiB-Grenze enden. Jedes Kapitel beginnt auf einer neuen Seite.
final class TAFWriter {
    private typealias Item = (data: [UInt8], end: Int64)

    let serial: UInt32
    private var audio = Data(count: 0x200)   // Platz für die beiden Kopf-Seiten
    private var pending: [Item] = []
    private var total: Int64 = 0
    private var seq: UInt32 = 2
    private(set) var chapters: [UInt64] = []

    init(serial: UInt32) { self.serial = serial }

    private func target() -> Int {
        let fileOffset = 0x1000 + audio.count
        return 0x1000 - (fileOffset % 0x1000)
    }

    private func size(_ items: [Item]) -> Int {
        27 + items.reduce(0) { $0 + Opus.lacingCount($1.data.count) + $1.data.count }
    }

    private func segments(_ items: [Item]) -> Int {
        items.reduce(0) { $0 + Opus.lacingCount($1.data.count) }
    }

    func beginChapter() throws {
        if !pending.isEmpty { try flush(all: true, eos: false) }
        chapters.append(chapters.isEmpty ? 0 : UInt64(seq))
    }

    func add(_ packet: [UInt8]) throws {
        guard !packet.isEmpty else { return }
        total += Int64(Opus.samples(packet))
        let item: Item = (packet, total)
        let next = pending + [item]
        if !pending.isEmpty && (size(next) > target() || segments(next) > 230) {
            try flush(all: false, eos: false)
        }
        pending.append(item)
    }

    private func flush(all: Bool, eos: Bool) throws {
        repeat {
            var carry: [Item] = []
            var page: [UInt8]? = nil
            while page == nil && !pending.isEmpty {
                page = makePage(pending, target: target(), eos: eos && carry.isEmpty)
                if page == nil { carry.insert(pending.removeLast(), at: 0) }
            }
            guard let p = page else { throw AppError("Ogg-Seite konnte nicht aufgebaut werden.") }
            audio.append(contentsOf: p)
            seq += 1
            pending = carry
        } while all && !pending.isEmpty
    }

    private func makePage(_ items: [Item], target: Int, eos: Bool) -> [UInt8]? {
        let base = size(items)
        let gap = target - base
        if gap < 0 { return nil }
        var datas = items.map { $0.data }
        if gap > 0 {
            let last = datas[datas.count - 1]
            let oldCost = Opus.lacingCount(last.count) + last.count
            var found: Int? = nil
            var n = gap
            while n >= 0 {
                guard let nl = Opus.paddedLength(last, n) else { break }
                let newSize = base - oldCost + Opus.lacingCount(nl) + nl
                if newSize == target { found = n; break }
                if newSize < target { break }
                n -= 1
            }
            guard let pn = found else { return nil }
            datas[datas.count - 1] = Opus.pad(last, pn)
        }
        let page = TAFWriter.rawPage(datas, granule: items[items.count - 1].end, serial: serial, seq: seq,
                                     flags: eos ? 0x04 : 0x00)
        guard let pg = page, pg.count == target else { return nil }
        return pg
    }

    static func rawPage(_ packets: [[UInt8]], granule: Int64, serial: UInt32, seq: UInt32, flags: UInt8) -> [UInt8]? {
        var lacing: [UInt8] = []
        for d in packets {
            var l = d.count
            while l >= 255 { lacing.append(255); l -= 255 }
            lacing.append(UInt8(l))
        }
        guard lacing.count <= 255 else { return nil }
        var p: [UInt8] = [0x4F, 0x67, 0x67, 0x53, 0, flags]
        for k in 0..<8 { p.append(UInt8(truncatingIfNeeded: UInt64(bitPattern: granule) >> (8 * UInt64(k)))) }
        for k in 0..<4 { p.append(UInt8(truncatingIfNeeded: serial >> (8 * UInt32(k)))) }
        for k in 0..<4 { p.append(UInt8(truncatingIfNeeded: seq >> (8 * UInt32(k)))) }
        p += [0, 0, 0, 0]
        p.append(UInt8(lacing.count))
        p += lacing
        for d in packets { p += d }
        let crc = OggCRC.compute(p)
        for k in 0..<4 { p[22 + k] = UInt8(truncatingIfNeeded: crc >> (8 * UInt32(k))) }
        return p
    }

    private static func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
    private static func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * UInt32($0))) } }

    private func headPages(preSkip: UInt16) throws -> [UInt8] {
        let head: [UInt8] = Array("OpusHead".utf8) + [1, 2] + TAFWriter.le16(preSkip) + TAFWriter.le32(48000) + [0, 0, 0]
        guard let p0 = TAFWriter.rawPage([head], granule: 0, serial: serial, seq: 0, flags: 0x02) else {
            throw AppError("OpusHead fehlerhaft")
        }
        let want = 0x200 - p0.count
        let vendor = Array("TonieTausch".utf8)
        let c1 = Array("encoder=TonieTausch".utf8)
        let fixed = 8 + 4 + vendor.count + 4 + 4 + c1.count + 4 + 4   // + "pad=" + k
        var len = want - 28
        while len > 0 && 27 + Opus.lacingCount(len) + len != want { len -= 1 }
        let k = len - fixed
        guard k >= 0 else { throw AppError("OpusTags passen nicht") }
        let c2 = Array("pad=".utf8) + [UInt8](repeating: 0x30, count: k)
        var tags: [UInt8] = Array("OpusTags".utf8)
        tags += TAFWriter.le32(UInt32(vendor.count)) + vendor
        tags += TAFWriter.le32(2)
        tags += TAFWriter.le32(UInt32(c1.count)) + c1
        tags += TAFWriter.le32(UInt32(c2.count)) + c2
        guard let p1 = TAFWriter.rawPage([tags], granule: 0, serial: serial, seq: 1, flags: 0),
              p0.count + p1.count == 0x200 else { throw AppError("OpusTags fehlerhaft") }
        return p0 + p1
    }

    /// Schliesst die Datei ab und liefert den kompletten Inhalt (Header + Audio).
    func finish(preSkip: UInt16) throws -> Data {
        guard !pending.isEmpty else { throw AppError("Keine Audiodaten erzeugt.") }
        try flush(all: true, eos: true)
        audio.replaceSubrange(0..<0x200, with: try headPages(preSkip: preSkip))

        let hash = Array(Insecure.SHA1.hash(data: audio))
        var pb: [UInt8] = [0x0A, UInt8(hash.count)] + hash
        pb += [0x10] + Proto.varint(UInt64(audio.count))
        pb += [0x18] + Proto.varint(UInt64(serial))
        let packed = chapters.flatMap { Proto.varint($0) }
        pb += [0x22] + Proto.varint(UInt64(packed.count)) + packed
        let remaining = 0x1000 - 4 - pb.count
        var n = remaining - 1
        while n > 0 && 1 + Proto.varint(UInt64(n)).count + n != remaining { n -= 1 }
        pb += [0x2A] + Proto.varint(UInt64(n)) + [UInt8](repeating: 0, count: n)
        guard pb.count == 0x1000 - 4 else { throw AppError("Tonie-Header fehlerhaft") }

        var file = Data([0x00, 0x00, 0x0F, 0xFC])
        file.append(contentsOf: pb)
        file.append(audio)
        return file
    }
}
