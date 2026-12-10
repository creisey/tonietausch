import Foundation

// MARK: - bibliothek.json (gleiches Format wie die Python-Version)

struct Figur: Codable {
    var name: String?
    var serie: String?
    var bild: String?
    var titel: [String]?
    var manuell: Bool?
}

struct Eigen: Codable {
    var hash: String?
    var audio_id: Int64?
    var datei: String?
    var name: String?
    var titel: [String]?
}

struct Backup: Codable {
    var hash: String
    var audio_id: Int64?
    var datei: String
    var zeit: Int64?
}

struct Geloescht: Codable {
    var datei: String?
    var hash: String?
    var zeit: Int64?
    var live: Bool?
}

struct Entry: Codable {
    var figur: Figur?
    var eigen: Eigen?
    var aktiv: String?
    var backups: [Backup]?
    var geloescht: Geloescht?
}

// MARK: - Datentypen für die Oberfläche

struct CardInfo: Identifiable, Hashable {
    let name: String
    let path: String
    var id: String { path }
}

struct FigureInfo: Identifiable, Hashable {
    let key: String
    let status: String           // original | eigen | ueberschrieben
    let name: String
    let serie: String
    let bild: String
    let originalTitel: [String]
    let eigenName: String?
    let eigenTitel: [String]
    let hatEigen: Bool
    let hatBackup: Bool
    let system: Bool
    let live: Bool
    var id: String { key }
}

struct DeletedInfo: Identifiable, Hashable {
    let key: String
    let name: String
    let bild: String
    let inhalt: String
    var id: String { key }
}

struct BackupInfo: Identifiable, Hashable {
    let name: String
    let karte: String
    let datum: String
    let dateien: Int
    let groesse: Int64
    var id: String { name }
}

struct DriveInfo: Identifiable, Hashable {
    let dev: String
    let name: String
    let groesse: Int64
    let volumes: [String]
    var id: String { dev }
}

struct SearchHit: Identifiable, Hashable {
    let id = UUID()
    let name: String
    let serie: String
    let bild: String
    let titel: [String]
    let sprache: String
}

// MARK: - tonies.json (Community-Liste)

final class TonieDB: @unchecked Sendable {
    static let shared = TonieDB()
    static let url = URL(string: "https://raw.githubusercontent.com/toniebox-reverse-engineering/tonies-json/release/tonies.json")!

    private let lock = NSLock()
    private var list: [[String: Any]] = []
    private var byAudio: [String: [String: Any]] = [:]

    private static func str(_ v: Any?) -> String {
        switch v {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return ""
        }
    }

    private static func episode(_ t: [String: Any]) -> String {
        let ep = str(t["episodes"])
        return (ep.isEmpty || ep == "None") ? str(t["title"]) : ep
    }

    var isLoaded: Bool { lock.lock(); defer { lock.unlock() }; return !list.isEmpty }

    func load() {
        guard let d = try? Data(contentsOf: Paths.tonies),
              let arr = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] else { return }
        var idx: [String: [String: Any]] = [:]
        for t in arr {
            for a in (t["audio_id"] as? [Any]) ?? [] {
                let s = TonieDB.str(a)
                if !s.isEmpty { idx[s] = t }
            }
        }
        lock.lock()
        list = arr
        byAudio = idx
        lock.unlock()
    }

    /// Lädt die Liste neu, wenn sie älter als 7 Tage ist. Liefert true, wenn neu geladen wurde.
    func refreshIfNeeded() async -> Bool {
        if let a = try? FileManager.default.attributesOfItem(atPath: Paths.tonies.path),
           let m = a[.modificationDate] as? Date, Date().timeIntervalSince(m) < 7 * 86400 {
            return false
        }
        do {
            let (data, _) = try await URLSession.shared.data(from: TonieDB.url)
            _ = try JSONSerialization.jsonObject(with: data)
            try data.write(to: Paths.tonies, options: .atomic)
            load()
            return true
        } catch {
            print("tonies.json konnte nicht geladen werden:", error)
            return false
        }
    }

    func figur(audioId: UInt64) -> Figur? {
        lock.lock()
        let t = byAudio[String(audioId)]
        lock.unlock()
        guard let t else { return nil }
        return Figur(name: TonieDB.episode(t), serie: TonieDB.str(t["series"]), bild: TonieDB.str(t["pic"]),
                     titel: ((t["tracks"] as? [Any]) ?? []).map { TonieDB.str($0) }, manuell: nil)
    }

    func search(_ q: String) throws -> [SearchHit] {
        lock.lock()
        let all = list
        lock.unlock()
        if all.isEmpty {
            throw AppError("Die Figurenliste ist noch nicht geladen. Internetverbindung prüfen und TonieTausch neu starten.")
        }
        let words = q.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if words.isEmpty { return [] }
        var res: [SearchHit] = []
        var seen = Set<String>()
        for t in all {
            let hay = ["title", "series", "episodes", "model"].map { TonieDB.str(t[$0]) }.joined(separator: " ").lowercased()
            guard words.allSatisfy({ hay.contains($0) }) else { continue }
            let pic = TonieDB.str(t["pic"])
            let ident = TonieDB.str(t["title"]) + "\u{1}" + pic
            if seen.contains(ident) { continue }
            seen.insert(ident)
            res.append(SearchHit(name: TonieDB.episode(t), serie: TonieDB.str(t["series"]), bild: pic,
                                 titel: ((t["tracks"] as? [Any]) ?? []).map { TonieDB.str($0) },
                                 sprache: TonieDB.str(t["language"])))
        }
        res.sort { a, b in
            let ka = (a.sprache.lowercased().hasPrefix("de") ? 0 : 1, a.bild.isEmpty ? 1 : 0)
            let kb = (b.sprache.lowercased().hasPrefix("de") ? 0 : 1, b.bild.isEmpty ? 1 : 0)
            if ka != kb { return ka < kb }
            if a.serie != b.serie { return a.serie < b.serie }
            return a.name < b.name
        }
        return Array(res.prefix(60))
    }
}
