import Foundation
import AppKit

struct AppError: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

// MARK: - Pfade (kompatibel zur Python-Version: Dokumente/TonieTausch-Daten/daten)

enum Paths {
    static let root = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Documents/TonieTausch-Daten", isDirectory: true)
    static let data = root.appendingPathComponent("daten", isDirectory: true)
    static let originale = data.appendingPathComponent("originale", isDirectory: true)
    static let eigene = data.appendingPathComponent("eigene", isDirectory: true)
    static let arbeit = data.appendingPathComponent("arbeit", isDirectory: true)
    static let kartensicherungen = data.appendingPathComponent("kartensicherungen", isDirectory: true)
    static let geloescht = data.appendingPathComponent("geloescht", isDirectory: true)
    static let bibliothek = data.appendingPathComponent("bibliothek.json")
    static let tonies = data.appendingPathComponent("tonies.json")

    static func ensure() {
        for d in [data, originale, eigene, arbeit, kartensicherungen, geloescht] {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
    }
}

// MARK: - Dateien

enum FileOps {
    static let fm = FileManager.default

    static func exists(_ p: String) -> Bool { fm.fileExists(atPath: p) }

    static func isFile(_ p: String) -> Bool {
        var d: ObjCBool = false
        return fm.fileExists(atPath: p, isDirectory: &d) && !d.boolValue
    }

    static func isDir(_ p: String) -> Bool {
        var d: ObjCBool = false
        return fm.fileExists(atPath: p, isDirectory: &d) && d.boolValue
    }

    static func size(_ p: String) -> Int64 {
        guard let a = try? fm.attributesOfItem(atPath: p), let n = a[.size] as? NSNumber else { return 0 }
        return n.int64Value
    }

    static func list(_ p: String) -> [String] {
        ((try? fm.contentsOfDirectory(atPath: p)) ?? []).sorted()
    }

    /// Kopiert nur den Dateiinhalt (keine erweiterten Attribute, also keine ._-Dateien auf FAT32).
    static func copyData(_ src: String, _ dst: String, sync: Bool = false) throws {
        guard let input = FileHandle(forReadingAtPath: src) else { throw AppError("Datei nicht lesbar: \(src)") }
        defer { try? input.close() }
        if fm.fileExists(atPath: dst) { try fm.removeItem(atPath: dst) }
        guard fm.createFile(atPath: dst, contents: nil), let out = FileHandle(forWritingAtPath: dst) else {
            throw AppError("Datei nicht schreibbar: \(dst)")
        }
        defer { try? out.close() }
        while true {
            let chunk = try input.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            try out.write(contentsOf: chunk)
        }
        if sync { try out.synchronize() }
    }

    static func write(_ data: Data, _ dst: String, sync: Bool = false) throws {
        if fm.fileExists(atPath: dst) { try fm.removeItem(atPath: dst) }
        guard fm.createFile(atPath: dst, contents: nil), let out = FileHandle(forWritingAtPath: dst) else {
            throw AppError("Datei nicht schreibbar: \(dst)")
        }
        defer { try? out.close() }
        try out.write(contentsOf: data)
        if sync { try out.synchronize() }
    }

    /// Atomar ersetzen (rename).
    static func replace(_ tmp: String, _ dst: String) throws {
        if Darwin.rename(tmp, dst) != 0 {
            throw AppError("Umbenennen fehlgeschlagen: \(String(cString: strerror(errno)))")
        }
    }

    @discardableResult
    static func run(_ exe: String, _ args: [String]) throws -> (code: Int32, out: Data, err: Data) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let o = Pipe(), e = Pipe()
        p.standardOutput = o
        p.standardError = e
        try p.run()
        let od = o.fileHandleForReading.readDataToEndOfFile()
        let ed = e.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, od, ed)
    }
}

// MARK: - Dialoge

enum Dialog {
    @MainActor
    static func confirm(_ title: String, _ text: String = "", ok: String = "OK") -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: ok)
        a.addButton(withTitle: "Abbrechen")
        return a.runModal() == .alertFirstButtonReturn
    }

    @MainActor
    static func info(_ title: String, _ text: String = "") {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }

    @MainActor
    static func error(_ e: Error) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Fehler"
        a.informativeText = e.localizedDescription
        a.runModal()
    }

    @MainActor
    static func ask(_ title: String, _ text: String) -> String? {
        let a = NSAlert()
        a.alertStyle = .critical
        a.messageText = title
        a.informativeText = text
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        a.accessoryView = field
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Abbrechen")
        a.window.initialFirstResponder = field
        return a.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }
}

// MARK: - Formatierung

enum Fmt {
    static func gb(_ b: Int64) -> String {
        String(format: "%.1f GB", Double(b) / 1e9).replacingOccurrences(of: ".", with: ",")
    }

    static func time(_ s: Double) -> String {
        let t = max(0, Int(s))
        let h = t / 3600, m = t % 3600 / 60, x = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, x) : String(format: "%d:%02d", m, x)
    }

    static func date(_ f: String) -> String {
        let d = DateFormatter()
        d.locale = Locale(identifier: "de_CH")
        d.dateFormat = f
        return d.string(from: Date())
    }
}
