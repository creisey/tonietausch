import Foundation
import AppKit
import UniformTypeIdentifiers

enum Sheet: Identifiable {
    case apply(ApplyState)
    case transfer(TransferState)
    case assign(AssignState)
    case sd(SDState)

    var id: String {
        switch self {
        case .apply(let s): return "apply-" + s.f.key
        case .transfer(let s): return "transfer-" + s.from.key
        case .assign(let s): return "assign-" + s.f.key
        case .sd: return "sd"
        }
    }
}

// Fensterzustand als ObservableObject (statt @State, das ohne Xcode nicht baut)

final class ApplyState: ObservableObject {
    let f: FigureInfo
    @Published var files: [URL]
    @Published var name: String
    init(f: FigureInfo, files: [URL]) {
        self.f = f
        self.files = files
        self.name = f.eigenName ?? ""
    }
}

final class TransferState: ObservableObject {
    let from: FigureInfo
    @Published var target: FigureInfo?
    init(from: FigureInfo) { self.from = from }
}

final class AssignState: ObservableObject {
    let f: FigureInfo
    @Published var query = ""
    @Published var hits: [SearchHit] = []
    @Published var message = "Suchbegriff eingeben …"
    @Published var selected: SearchHit?
    init(f: FigureInfo) { self.f = f }
}

final class SDState: ObservableObject {
    @Published var backups: [BackupInfo] = []
    @Published var drives: [DriveInfo] = []
    @Published var source = ""
    @Published var target = ""
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var cards: [CardInfo] = []
    @Published var card: String = ""
    @Published var figures: [FigureInfo] = []
    @Published var deleted: [DeletedInfo] = []
    @Published var hint = ""
    @Published var busy: String? = nil
    @Published var sheet: Sheet? = nil
    @Published var dropTarget: String? = nil

    private let core = Core.shared
    private var started = false

    var normal: [FigureInfo] { figures.filter { !$0.system } }
    var system: [FigureInfo] { figures.filter { $0.system } }
    var hasOverwritten: Bool { figures.contains { $0.status == "ueberschrieben" } }
    var hasLive: Bool { figures.contains { $0.live } }

    func start() async {
        guard !started else { return }
        started = true
        Paths.ensure()
        try? FileManager.default.removeItem(at: Paths.arbeit)
        Paths.ensure()
        TonieDB.shared.load()
        await reloadCards()
        if await TonieDB.shared.refreshIfNeeded() { await loadFigures() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.reloadCards() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.reloadCards() }
        }
    }

    func reloadCards() async {
        let keep = card
        cards = core.cards()
        card = cards.contains(where: { $0.path == keep }) ? keep : (cards.first?.path ?? "")
        await loadFigures()
    }

    func loadFigures() async {
        figures = []
        deleted = []
        guard !card.isEmpty else {
            hint = "Keine Toniebox-SD-Karte gefunden. Karte einstecken und „Neu laden“ klicken."
            return
        }
        hint = "Lese Karte …"
        let c = card
        do {
            let r = try await Task.detached { () throws -> ([FigureInfo], [DeletedInfo]) in
                let k = try Core.shared.checkCard(c)
                return (try Core.shared.scan(k), try Core.shared.deletedList(k))
            }.value
            guard c == card else { return }
            figures = r.0
            deleted = r.1
            hint = figures.isEmpty
                ? "Keine Figuren auf der Karte. Jede Figur muss einmal auf der Box gespielt haben."
                : "Ziehe MP3s auf eine Figur, um ihren Inhalt zu ersetzen."
        } catch {
            hint = "Fehler: " + error.localizedDescription
        }
    }

    /// Führt eine Operation im Hintergrund aus, zeigt „Bitte warten“ und lädt danach die Figuren neu.
    func run(_ msg: String, reload: Bool = true, _ op: @escaping @Sendable () throws -> Void) async {
        busy = msg
        do { try await Task.detached { try op() }.value } catch { Dialog.error(error) }
        busy = nil
        if reload { await loadFigures() }
    }

    // MARK: Aktionen

    func pickFiles(for f: FigureInfo) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        p.allowedContentTypes = [.audio]
        p.message = "Audiodateien für „\(f.name)“ wählen"
        if p.runModal() == .OK { openApply(f, p.urls) }
    }

    func audioFiles(_ urls: [URL]) -> [URL] {
        urls.filter { OpusCodec.audioExtensions.contains($0.pathExtension.lowercased()) && FileOps.isFile($0.path) }
    }

    func openApply(_ f: FigureInfo, _ urls: [URL]) {
        let list = audioFiles(urls).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !list.isEmpty else {
            Dialog.info("Keine passenden Audiodateien", "Unterstützt: MP3, M4A, AAC, WAV, AIFF, FLAC.")
            return
        }
        sheet = .apply(ApplyState(f: f, files: list))
    }

    func apply(_ f: FigureInfo, files: [URL], name: String) async {
        let c = card, key = f.key
        await run("Wird umgewandelt und auf die Karte geschrieben …") { [weak self] in
            try Core.shared.apply(c, key, files: files, name: name) { msg in
                Task { @MainActor in self?.busy = msg }
            }
        }
    }

    func simple(_ msg: String, _ op: @escaping @Sendable (String) throws -> Void) async {
        let c = card
        await run(msg) { try op(c) }
    }

    func play(_ f: FigureInfo, player: Player) async {
        let c = card, key = f.key
        busy = "Wiedergabe wird vorbereitet …"
        do {
            let r = try await Task.detached { try Core.shared.playInfo(try Core.shared.checkCard(c), key) }.value
            try player.open(name: f.name, path: r.path, titel: r.titel)
        } catch {
            Dialog.error(error)
        }
        busy = nil
    }

    func exportCSV() async {
        let c = card
        let p = NSSavePanel()
        p.nameFieldStringValue = "tonie-liste-\(Fmt.date("yyyy-MM-dd")).csv"
        p.allowedContentTypes = [.commaSeparatedText]
        guard p.runModal() == .OK, let url = p.url else { return }
        do {
            let d = try await Task.detached { try Core.shared.exportCSV(try Core.shared.checkCard(c)) }.value
            try d.write(to: url, options: .atomic)
        } catch {
            Dialog.error(error)
        }
    }
}
