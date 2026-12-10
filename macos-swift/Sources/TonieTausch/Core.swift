import Foundation

/// Alle Karten- und Bibliotheksoperationen (Port von server.py).
final class Core: @unchecked Sendable {
    static let shared = Core()
    private let lock = NSRecursiveLock()
    private let skip: Set<String> = [".Spotlight-V100", ".Trashes", ".fseventsd", ".DS_Store", ".TemporaryItems",
                                     "System Volume Information", "$RECYCLE.BIN"]

    private func locked<T>(_ f: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try f()
    }

    private var now: Int64 { Int64(Date().timeIntervalSince1970) }

    // MARK: Bibliothek

    func loadLib() throws -> [String: Entry] {
        let p = Paths.bibliothek
        guard FileManager.default.fileExists(atPath: p.path) else { return [:] }
        let d = try Data(contentsOf: p)
        do {
            return try JSONDecoder().decode([String: Entry].self, from: d)
        } catch {
            throw AppError("bibliothek.json kann nicht gelesen werden und wird nicht überschrieben:\n\(error.localizedDescription)")
        }
    }

    func saveLib(_ lib: [String: Entry]) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(lib).write(to: Paths.bibliothek, options: .atomic)
    }

    /// Findet Dateien wieder, wenn der Datenordner verschoben wurde.
    func fixPath(_ p: String?) -> String {
        guard let p, !p.isEmpty else { return "" }
        if FileOps.isFile(p) { return p }
        let q = p.replacingOccurrences(of: "\\", with: "/")
        if let r = q.range(of: "/daten/", options: .backwards) {
            let cand = Paths.data.appendingPathComponent(String(q[r.upperBound...])).path
            if FileOps.isFile(cand) { return cand }
        }
        return p
    }

    // MARK: Hilfen

    func isHex8(_ s: String) -> Bool {
        s.utf8.count == 8 && s.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
    }

    func contentFile(_ card: String, _ key: String) throws -> String {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, parts.allSatisfy(isHex8) else { throw AppError("Ungültige Figur") }
        return card + "/CONTENT/" + parts[0] + "/" + parts[1]
    }

    func isSystem(_ lk: String, _ e: Entry?) -> Bool {
        (lk.split(separator: "/").first.map { $0.hasPrefix("0000000") } ?? false) ||
            (e?.figur?.serie ?? "").lowercased().hasPrefix("system")
    }

    private func flat(_ lk: String) -> String { lk.replacingOccurrences(of: "/", with: "_") }

    // MARK: Karten

    func cards() -> [CardInfo] {
        FileOps.list("/Volumes").compactMap { v in
            let p = "/Volumes/" + v
            return FileOps.isDir(p + "/CONTENT") ? CardInfo(name: v, path: p) : nil
        }
    }

    func checkCard(_ p: String) throws -> String {
        guard cards().contains(where: { $0.path == p }) else {
            throw AppError("SD-Karte nicht gefunden. Bitte „Neu laden“ klicken.")
        }
        return p
    }

    func cardLabel(_ p: String) -> String { cards().first { $0.path == p }?.name ?? "Karte" }

    // MARK: LIVE-Flag (versteckt)

    func isLive(_ p: String) -> Bool {
        var st = stat()
        guard stat(p, &st) == 0 else { return false }
        return st.st_flags & UInt32(UF_HIDDEN) != 0
    }

    func setLive(_ p: String, _ on: Bool) throws {
        var st = stat()
        guard stat(p, &st) == 0 else { throw AppError("Dateiattribute nicht lesbar: \(p)") }
        let fl = on ? (st.st_flags | UInt32(UF_HIDDEN)) : (st.st_flags & ~UInt32(UF_HIDDEN))
        if fl != st.st_flags && chflags(p, fl) != 0 { throw AppError("Dateiattribute nicht änderbar: \(p)") }
    }

    func writeToCard(_ src: String, _ dst: String) throws {
        let live = FileOps.exists(dst) && isLive(dst)
        if live { try setLive(dst, false) }
        let tmp = dst + ".tmp"
        try FileOps.copyData(src, tmp, sync: true)
        try FileOps.replace(tmp, dst)
        if live { try setLive(dst, true) }
    }

    private func backupCurrent(_ src: String, _ lk: String, _ e: inout Entry) throws {
        guard let h = TAF.readHeader(src), let hash = h.hash else { return }
        if let c = e.eigen, c.hash == hash { return }
        var backups = e.backups ?? []
        if backups.contains(where: { $0.hash == hash && FileOps.isFile(fixPath($0.datei)) }) { return }
        let aid = h.audioId.map { String($0) } ?? "None"
        let dst = Paths.originale.appendingPathComponent("\(flat(lk))_\(aid).taf").path
        try FileOps.copyData(src, dst)
        backups.append(Backup(hash: hash, audio_id: h.audioId.map { Int64(truncatingIfNeeded: $0) }, datei: dst, zeit: now))
        e.backups = backups
    }

    // MARK: Figuren

    func scan(_ card: String) throws -> [FigureInfo] {
        try locked {
            var lib = try loadLib()
            var changed = false
            var out: [FigureInfo] = []
            let root = card + "/CONTENT"
            for d in FileOps.list(root) where isHex8(d) && FileOps.isDir(root + "/" + d) {
                for f in FileOps.list(root + "/" + d) where isHex8(f) && FileOps.isFile(root + "/" + d + "/" + f) {
                    let fp = root + "/" + d + "/" + f
                    let key = d + "/" + f
                    let lk = key.uppercased()
                    let h = TAF.readHeader(fp)
                    var e = lib[lk] ?? Entry()
                    if e.figur == nil, let a = h?.audioId, let t = TonieDB.shared.figur(audioId: a) {
                        e.figur = t
                        lib[lk] = e
                        changed = true
                    }
                    let status: String
                    if let c = e.eigen, let hh = h?.hash, c.hash == hh {
                        status = "eigen"
                    } else if e.eigen != nil && e.aktiv == "eigen" {
                        status = "ueberschrieben"
                    } else {
                        status = "original"
                    }
                    let fig = e.figur
                    out.append(FigureInfo(
                        key: key, status: status,
                        name: (fig?.name).flatMap { $0.isEmpty ? nil : $0 } ?? "Unbekannte Figur",
                        serie: fig?.serie ?? "", bild: fig?.bild ?? "",
                        originalTitel: fig?.titel ?? [],
                        eigenName: e.eigen?.name, eigenTitel: e.eigen?.titel ?? [],
                        hatEigen: e.eigen != nil,
                        hatBackup: !(e.backups ?? []).isEmpty,
                        system: isSystem(lk, e),
                        live: isLive(fp)))
                }
            }
            if changed { try saveLib(lib) }
            return out
        }
    }

    func apply(_ card: String, _ key: String, files: [URL], name: String, progress: (String) -> Void) throws {
        let src = try contentFile(card, key)
        guard FileOps.isFile(src) else { throw AppError("Figur nicht auf der Karte gefunden.") }
        guard !files.isEmpty else { throw AppError("Keine Dateien ausgewählt.") }
        let lk = key.uppercased()
        let audioId = UInt32(truncatingIfNeeded: Int(Date().timeIntervalSince1970) - 0x5000_0000)
        let data = try OpusCodec.makeTAF(files: files, audioId: audioId, progress: progress)
        let tmp = Paths.arbeit.appendingPathComponent("neu.taf").path
        try FileOps.write(data, tmp)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        guard let nh = TAF.readHeader(tmp), let nhash = nh.hash else { throw AppError("Die erzeugte Datei ist ungültig.") }
        progress("Wird auf die Karte geschrieben …")
        try locked {
            var lib = try loadLib()
            var e = lib[lk] ?? Entry()
            try backupCurrent(src, lk, &e)
            let keep = Paths.eigene.appendingPathComponent(flat(lk) + ".taf").path
            try FileOps.copyData(tmp, keep)
            try writeToCard(keep, src)
            e.eigen = Eigen(hash: nhash, audio_id: Int64(audioId), datei: keep, name: name,
                            titel: files.map { $0.deletingPathExtension().lastPathComponent })
            e.aktiv = "eigen"
            lib[lk] = e
            try saveLib(lib)
        }
    }

    func restoreOriginal(_ card: String, _ key: String) throws {
        let src = try contentFile(card, key)
        let lk = key.uppercased()
        try locked {
            var lib = try loadLib()
            var e = lib[lk] ?? Entry()
            let custHash = e.eigen?.hash
            let backups = (e.backups ?? []).filter { $0.hash != custHash && FileOps.isFile(fixPath($0.datei)) }
            guard let last = backups.last else { throw AppError("Für diese Figur ist kein Original gesichert.") }
            try backupCurrent(src, lk, &e)
            try writeToCard(fixPath(last.datei), src)
            e.aktiv = "original"
            lib[lk] = e
            try saveLib(lib)
        }
    }

    func restoreCustom(_ card: String, _ key: String) throws {
        let src = try contentFile(card, key)
        let lk = key.uppercased()
        try locked {
            var lib = try loadLib()
            var e = lib[lk] ?? Entry()
            guard let c = e.eigen, FileOps.isFile(fixPath(c.datei)) else {
                throw AppError("Für diese Figur sind keine eigenen Titel gesichert.")
            }
            try backupCurrent(src, lk, &e)
            try writeToCard(fixPath(c.datei), src)
            e.aktiv = "eigen"
            lib[lk] = e
            try saveLib(lib)
        }
    }

    func restoreAll(_ card: String) throws {
        for f in try scan(card) where f.status == "ueberschrieben" {
            try restoreCustom(card, f.key)
        }
    }

    func setLiveFlag(_ card: String, _ key: String, _ on: Bool) throws {
        let p = try contentFile(card, key)
        guard FileOps.isFile(p) else { throw AppError("Figur nicht auf der Karte gefunden.") }
        try setLive(p, on)
    }

    func unhideAll(_ card: String) throws {
        for f in try scan(card) where f.live {
            try setLive(try contentFile(card, f.key), false)
        }
    }

    // MARK: CSV

    func exportCSV(_ card: String) throws -> Data {
        let label = ["original": "Original", "eigen": "Eigene Titel",
                     "ueberschrieben": "Original zurück (eigene Titel gesichert)"]
        func q(_ s: String) -> String {
            s.contains(where: { $0 == ";" || $0 == "\"" || $0 == "\n" || $0 == "\r" })
                ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
        }
        var lines = [["Figur", "Serie", "Ordner", "Status", "Inhalt", "Nr", "Titel"]]
        for f in try scan(card) {
            let inhalt: String
            let titel: [String]
            if f.status == "eigen" {
                inhalt = (f.eigenName ?? "").isEmpty ? "Eigener Inhalt" : f.eigenName!
                titel = f.eigenTitel
            } else {
                inhalt = "Original"
                titel = f.originalTitel
            }
            let base = [f.name, f.serie, f.key, (f.system ? "System – " : "") + (label[f.status] ?? f.status), inhalt]
            if titel.isEmpty { lines.append(base + ["", ""]) }
            for (i, t) in titel.enumerated() { lines.append(base + [String(i + 1), t]) }
        }
        let text = "\u{FEFF}" + lines.map { $0.map(q).joined(separator: ";") }.joined(separator: "\r\n") + "\r\n"
        return Data(text.utf8)
    }

    // MARK: Abspielen

    /// Pfad und Kapiteltitel für die Wiedergabe.
    func playInfo(_ card: String, _ key: String) throws -> (path: String, titel: [String]) {
        let src = try contentFile(card, key)
        guard let h = TAF.readHeader(src) else { throw AppError("Diese Datei kann nicht abgespielt werden.") }
        let e = try loadLib()[key.uppercased()]
        let titel: [String]
        if let c = e?.eigen, c.hash == h.hash { titel = c.titel ?? [] } else { titel = e?.figur?.titel ?? [] }
        return (src, titel)
    }

    // MARK: Löschen & Übertragen

    func deleteFigure(_ card: String, _ key: String) throws {
        let src = try contentFile(card, key)
        let lk = key.uppercased()
        guard FileOps.isFile(src) else { throw AppError("Figur nicht auf der Karte gefunden.") }
        try locked {
            var lib = try loadLib()
            var e = lib[lk] ?? Entry()
            if isSystem(lk, e) { throw AppError("Systemklänge können nicht gelöscht werden.") }
            let h = TAF.readHeader(src)
            let wasLive = isLive(src)
            let dst = Paths.geloescht.appendingPathComponent("\(flat(lk))_\(now).taf").path
            try FileOps.copyData(src, dst)
            if wasLive { try setLive(src, false) }
            try FileManager.default.removeItem(atPath: src)
            let folder = (src as NSString).deletingLastPathComponent
            let rest = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? ["x"]
            if rest.allSatisfy({ $0.hasPrefix(".") }) {
                for n in rest { try? FileManager.default.removeItem(atPath: folder + "/" + n) }
                try? FileManager.default.removeItem(atPath: folder)
            }
            e.geloescht = Geloescht(datei: dst, hash: h?.hash, zeit: now, live: wasLive)
            lib[lk] = e
            try saveLib(lib)
        }
    }

    func undelete(_ card: String, _ key: String) throws {
        let lk = key.uppercased()
        let dst = try contentFile(card, lk)
        try locked {
            var lib = try loadLib()
            guard var e = lib[lk], let g = e.geloescht, FileOps.isFile(fixPath(g.datei)) else {
                throw AppError("Keine Sicherung dieser Figur gefunden.")
            }
            if FileOps.exists(dst) { throw AppError("Auf der Karte liegt bereits ein Inhalt für diese Figur.") }
            try FileManager.default.createDirectory(atPath: (dst as NSString).deletingLastPathComponent,
                                                    withIntermediateDirectories: true)
            let gd = fixPath(g.datei)
            try writeToCard(gd, dst)
            if g.live == true { try setLive(dst, true) }
            e.geloescht = nil
            lib[lk] = e
            try saveLib(lib)
            try? FileManager.default.removeItem(atPath: gd)
        }
    }

    func deletedList(_ card: String) throws -> [DeletedInfo] {
        var res: [DeletedInfo] = []
        for (lk, e) in try loadLib().sorted(by: { $0.key < $1.key }) {
            guard let g = e.geloescht, FileOps.isFile(fixPath(g.datei)) else { continue }
            guard let cf = try? contentFile(card, lk), !FileOps.isFile(cf) else { continue }
            let inhalt = (e.eigen?.hash != nil && e.eigen?.hash == g.hash)
                ? ((e.eigen?.name ?? "").isEmpty ? "Eigene Titel" : e.eigen!.name!) : "Original"
            res.append(DeletedInfo(key: lk, name: (e.figur?.name).flatMap { $0.isEmpty ? nil : $0 } ?? "Unbekannte Figur",
                                   bild: e.figur?.bild ?? "", inhalt: inhalt))
        }
        return res
    }

    func transfer(_ card: String, from von: String, to nach: String) throws {
        let src = try contentFile(card, von), dst = try contentFile(card, nach)
        let lks = von.uppercased(), lkd = nach.uppercased()
        if lks == lkd { throw AppError("Quelle und Ziel sind dieselbe Figur.") }
        guard FileOps.isFile(src), FileOps.isFile(dst) else { throw AppError("Figur nicht auf der Karte gefunden.") }
        guard let hs = TAF.readHeader(src), let shash = hs.hash else { throw AppError("Der Inhalt der Quellfigur ist nicht lesbar.") }
        try locked {
            var lib = try loadLib()
            let es = lib[lks] ?? Entry()
            var ed = lib[lkd] ?? Entry()
            if isSystem(lks, es) || isSystem(lkd, ed) { throw AppError("Systemklänge können nicht übertragen werden.") }
            try backupCurrent(dst, lkd, &ed)
            let keep = Paths.eigene.appendingPathComponent(flat(lkd) + ".taf").path
            try FileOps.copyData(src, keep)
            try writeToCard(keep, dst)
            let name: String
            let titel: [String]
            if let c = es.eigen, c.hash == shash {
                name = c.name ?? ""
                titel = c.titel ?? []
            } else {
                let fn = es.figur?.name ?? ""
                name = fn.isEmpty ? "Übertragen" : "Von: " + fn
                titel = es.figur?.titel ?? []
            }
            ed.eigen = Eigen(hash: shash, audio_id: hs.audioId.map { Int64(truncatingIfNeeded: $0) }, datei: keep,
                             name: name, titel: titel)
            ed.aktiv = "eigen"
            lib[lkd] = ed
            try saveLib(lib)
        }
    }

    // MARK: Figur zuordnen

    func assign(_ key: String, _ hit: SearchHit) throws {
        let lk = key.uppercased()
        let parts = lk.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, parts.allSatisfy(isHex8) else { throw AppError("Ungültige Figur") }
        let bild = (hit.bild.hasPrefix("http://") || hit.bild.hasPrefix("https://")) ? String(hit.bild.prefix(500)) : ""
        try locked {
            var lib = try loadLib()
            var e = lib[lk] ?? Entry()
            e.figur = Figur(name: String(hit.name.prefix(200)), serie: String(hit.serie.prefix(200)), bild: bild,
                            titel: Array(hit.titel.prefix(200)), manuell: true)
            lib[lk] = e
            try saveLib(lib)
        }
    }

    // MARK: Kartensicherung

    func copyTree(_ src: String, _ dst: String) throws -> (count: Int, size: Int64) {
        var count = 0
        var size: Int64 = 0
        try FileManager.default.createDirectory(atPath: dst, withIntermediateDirectories: true)
        for n in FileOps.list(src) {
            if skip.contains(n) || n.hasPrefix("._") { continue }
            let s = src + "/" + n, t = dst + "/" + n
            if FileOps.isDir(s) {
                let r = try copyTree(s, t)
                count += r.count
                size += r.size
            } else if FileOps.isFile(s) {
                try FileOps.copyData(s, t)
                count += 1
                size += FileOps.size(s)
            }
        }
        return (count, size)
    }

    func backupCard(_ card: String) throws -> (dateien: Int, groesse: Int64) {
        let label = cardLabel(card)
        let safe = String(label.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") ? $0 : "_" })
        let name = "\(safe)_\(Fmt.date("yyyy-MM-dd_HH-mm-ss"))"
        let dst = Paths.kartensicherungen.appendingPathComponent(name).path
        let tmp = dst + ".unfertig"
        try? FileManager.default.removeItem(atPath: tmp)
        let r = try copyTree(card, tmp + "/inhalt")
        let info: [String: Any] = ["karte": label, "datum": Fmt.date("dd.MM.yyyy HH:mm"),
                                   "dateien": r.count, "groesse": r.size]
        try JSONSerialization.data(withJSONObject: info).write(to: URL(fileURLWithPath: tmp + "/info.json"))
        try FileOps.replace(tmp, dst)
        return (r.count, r.size)
    }

    func cardBackups() -> [BackupInfo] {
        FileOps.list(Paths.kartensicherungen.path).reversed().compactMap { n in
            let p = Paths.kartensicherungen.appendingPathComponent(n).appendingPathComponent("info.json")
            guard !n.hasSuffix(".unfertig"), let d = try? Data(contentsOf: p),
                  let i = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return nil }
            return BackupInfo(name: n, karte: i["karte"] as? String ?? "", datum: i["datum"] as? String ?? "",
                              dateien: (i["dateien"] as? NSNumber)?.intValue ?? 0,
                              groesse: (i["groesse"] as? NSNumber)?.int64Value ?? 0)
        }
    }

    // MARK: Laufwerke & Formatieren

    private func du(_ args: [String]) throws -> [String: Any] {
        let r = try FileOps.run("/usr/sbin/diskutil", args)
        guard r.code == 0 else {
            let msg = String(decoding: r.err.isEmpty ? r.out : r.err, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw AppError(msg.isEmpty ? "diskutil-Fehler" : msg)
        }
        guard let pl = try PropertyListSerialization.propertyList(from: r.out, format: nil) as? [String: Any] else {
            throw AppError("diskutil-Ausgabe nicht lesbar")
        }
        return pl
    }

    private func partitions(_ dev: String) -> [[String: Any]] {
        guard let l = try? du(["list", "-plist", dev]),
              let e = (l["AllDisksAndPartitions"] as? [[String: Any]])?.first else { return [] }
        if let p = e["Partitions"] as? [[String: Any]], !p.isEmpty { return p }
        return [e]
    }

    func drives() throws -> [DriveInfo] {
        let boot = (try? du(["info", "-plist", "/"]))?["ParentWholeDisk"] as? String ?? ""
        let whole = try du(["list", "-plist", "physical"])
        var res: [DriveInfo] = []
        for dev in (whole["WholeDisks"] as? [String]) ?? [] where dev != boot {
            guard let i = try? du(["info", "-plist", dev]) else { continue }
            let removable = (i["RemovableMedia"] as? Bool ?? false) || (i["Removable"] as? Bool ?? false)
                || (i["Internal"] as? Bool) == false
            guard removable else { continue }
            let vols = partitions(dev).compactMap { $0["VolumeName"] as? String }.filter { !$0.isEmpty }
            let media = (i["MediaName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (i["IORegistryEntryName"] as? String) ?? dev
            let size = ((i["TotalSize"] as? NSNumber) ?? (i["Size"] as? NSNumber))?.int64Value ?? 0
            res.append(DriveInfo(dev: dev, name: media, groesse: size, volumes: vols))
        }
        return res
    }

    private func formatMac(_ dev: String) throws -> String {
        guard dev.range(of: "^disk[0-9]+$", options: .regularExpression) != nil else { throw AppError("Ungültiges Laufwerk.") }
        let r = try FileOps.run("/usr/sbin/diskutil", ["eraseDisk", "FAT32", "TONIEBOX", "MBRFormat", "/dev/" + dev])
        guard r.code == 0 else {
            throw AppError("Formatieren fehlgeschlagen:\n" + String(String(decoding: r.err.isEmpty ? r.out : r.err, as: UTF8.self).suffix(800)))
        }
        for _ in 0..<30 {
            if let m = partitions(dev).compactMap({ $0["MountPoint"] as? String }).first(where: { !$0.isEmpty }) { return m }
            Thread.sleep(forTimeInterval: 1)
        }
        throw AppError("Die neue Karte wurde nicht eingebunden. Bitte neu einstecken.")
    }

    func prepareCard(backup: String, dev: String) throws -> Int {
        let name = (backup as NSString).lastPathComponent
        let src = Paths.kartensicherungen.appendingPathComponent(name).appendingPathComponent("inhalt").path
        guard !name.isEmpty, FileOps.isDir(src) else { throw AppError("Sicherung nicht gefunden.") }
        guard let drv = try drives().first(where: { $0.dev == dev }) else {
            throw AppError("Dieses Laufwerk darf nicht formatiert werden.")
        }
        let mount = try formatMac(drv.dev)
        let r = try copyTree(src, mount)
        _ = try? FileOps.run("/bin/sync", [])
        return r.count
    }
}
