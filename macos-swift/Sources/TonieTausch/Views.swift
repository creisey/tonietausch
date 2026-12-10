import SwiftUI
import AppKit

let statusLabel = ["original": "Original", "eigen": "Eigene Titel", "ueberschrieben": "Original zurück!"]
let statusColor: [String: Color] = ["original": .gray, "eigen": .green, "ueberschrieben": .orange]

// MARK: - Hauptfenster

@MainActor
struct ContentView: View {
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var player: Player
    private let columns = [GridItem(.adaptive(minimum: 210, maximum: 280), spacing: 14, alignment: .top)]

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(m.hint).foregroundStyle(.secondary)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                        ForEach(m.normal) { FigureCard(f: $0) }
                    }
                    if !m.system.isEmpty {
                        DisclosureGroup("System (\(m.system.count))") {
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                                ForEach(m.system) { FigureCard(f: $0) }
                            }.padding(.top, 8)
                        }
                    }
                    if !m.deleted.isEmpty {
                        DisclosureGroup("Gelöscht (\(m.deleted.count))") {
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                                ForEach(m.deleted) { DeletedCard(f: $0) }
                            }.padding(.top, 8)
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if player.active {
                Divider()
                PlayerBar()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                if !m.cards.isEmpty {
                    Picker("Karte", selection: $m.card) {
                        ForEach(m.cards) { Text("💾 " + $0.name).tag($0.path) }
                    }
                    .frame(minWidth: 160)
                    .onChange(of: m.card) { _ in Task { await m.loadFigures() } }
                }
                Button { Task { await m.reloadCards() } } label: { Label("Neu laden", systemImage: "arrow.clockwise") }
                    .help("Neu laden")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if m.hasOverwritten {
                    Button("Alle eigenen Titel wiederherstellen") {
                        guard Dialog.confirm("Alle überschriebenen Figuren wieder mit deinen Titeln bespielen?") else { return }
                        Task { await m.simple("Eigene Titel werden aufgespielt …") { try Core.shared.restoreAll(try Core.shared.checkCard($0)) } }
                    }
                }
                if m.hasLive {
                    Button("Alle LIVE-Flags entfernen") {
                        guard Dialog.confirm("Bei allen Figuren das LIVE-Flag entfernen?") else { return }
                        Task { await m.simple("LIVE-Flags werden entfernt …") { try Core.shared.unhideAll(try Core.shared.checkCard($0)) } }
                    }
                }
                Button("SD-Karte …") { m.sheet = .sd(SDState()) }
                Button("Liste exportieren (CSV)") { Task { await m.exportCSV() } }
                    .disabled(m.card.isEmpty)
            }
        }
        .navigationTitle("🧸 TonieTausch")
        .sheet(item: $m.sheet) { s in
            Group {
                switch s {
                case .apply(let st): ApplySheet(s: st)
                case .transfer(let st): TransferSheet(s: st)
                case .assign(let st): AssignSheet(s: st)
                case .sd(let st): SDSheet(s: st)
                }
            }
            .environmentObject(m)
            .environmentObject(player)
        }
        .overlay { BusyOverlay() }
    }
}

@MainActor
struct BusyOverlay: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        if let b = m.busy {
            ZStack {
                Color.black.opacity(0.35).ignoresSafeArea()
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Bitte warten …").font(.headline)
                    Text(b).multilineTextAlignment(.center).foregroundStyle(.secondary)
                }
                .padding(28)
                .frame(minWidth: 320)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .windowBackgroundColor)))
            }
        }
    }
}

// MARK: - Bausteine

@MainActor
struct FigImage: View {
    let url: String
    var body: some View {
        Group {
            if let u = URL(string: url), !url.isEmpty {
                AsyncImage(url: u) { phase in
                    if let img = phase.image { img.resizable().scaledToFit() } else { placeholder }
                }
            } else {
                placeholder
            }
        }
    }
    private var placeholder: some View { Text("🧸").font(.system(size: 54)) }
}

@MainActor
struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text).font(.caption2.weight(.semibold))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.2)))
            .foregroundStyle(color)
    }
}

@MainActor
struct CardBox<Content: View>: View {
    var highlight = false
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) { content }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(highlight ? Color.accentColor : Color.secondary.opacity(0.2),
                                                               lineWidth: highlight ? 2 : 1))
    }
}

// MARK: - Figur

@MainActor
struct FigureCard: View {
    let f: FigureInfo
    @EnvironmentObject var m: AppModel
    @EnvironmentObject var player: Player

    var body: some View {
        CardBox(highlight: m.dropTarget == f.key) {
            FigImage(url: f.bild).frame(height: 110).frame(maxWidth: .infinity)
            Text(f.name).font(.headline).lineLimit(2)
            Text(f.serie.isEmpty ? f.key : f.serie).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 4) {
                Badge(text: statusLabel[f.status] ?? f.status, color: statusColor[f.status] ?? .gray)
                if f.live { Badge(text: "LIVE", color: .purple) }
            }
            if f.hatEigen && !f.eigenTitel.isEmpty {
                Text(((f.eigenName ?? "").isEmpty ? "Eigene Titel" : f.eigenName!) + (f.status == "eigen" ? "" : " (gesichert)"))
                    .font(.caption).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(f.eigenTitel.enumerated()), id: \.offset) { i, t in
                        Text("\(i + 1). \(t)").font(.caption2).lineLimit(1)
                    }
                }
            }
            Button { m.pickFiles(for: f) } label: {
                Text("MP3s hierher ziehen\noder klicken")
                    .font(.caption).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 8).strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4])).foregroundStyle(.secondary))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            actions
        }
        .dropDestination(for: URL.self) { urls, _ in
            m.openApply(f, urls)
            return true
        } isTargeted: { t in
            if t { m.dropTarget = f.key } else if m.dropTarget == f.key { m.dropTarget = nil }
        }
    }

    @ViewBuilder private var actions: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button("▶︎ Abspielen") { Task { await m.play(f, player: player) } }
            if !f.system {
                Button(f.live ? "LIVE aus" : "LIVE an") {
                    let key = f.key, on = !f.live
                    Task { await m.simple("LIVE-Flag wird geändert …") { try Core.shared.setLiveFlag(try Core.shared.checkCard($0), key, on) } }
                }
                Button("🔍 Figur zuordnen") { m.sheet = .assign(AssignState(f: f)) }
                Button("⇢ Übertragen auf …") { m.sheet = .transfer(TransferState(from: f)) }
                Button("🗑 Löschen") {
                    guard Dialog.confirm("„\(f.name)“ von der Karte löschen?",
                                         "Eine Sicherung bleibt auf dem Computer, du kannst sie wiederherstellen.", ok: "Löschen") else { return }
                    let key = f.key
                    Task { await m.simple("Figur wird gelöscht …") { try Core.shared.deleteFigure(try Core.shared.checkCard($0), key) } }
                }
            }
            if f.status == "ueberschrieben" || (f.status == "original" && f.hatEigen) {
                Button(f.status == "ueberschrieben" ? "Eigene Titel wiederherstellen" : "Eigene Titel aufspielen") {
                    let key = f.key
                    Task { await m.simple("Eigene Titel werden aufgespielt …") { try Core.shared.restoreCustom(try Core.shared.checkCard($0), key) } }
                }
            }
            if f.status == "eigen" && f.hatBackup {
                Button("Original zurück") {
                    guard Dialog.confirm("Original wieder aufspielen?", "Deine Titel bleiben gesichert.") else { return }
                    let key = f.key
                    Task { await m.simple("Original wird aufgespielt …") { try Core.shared.restoreOriginal(try Core.shared.checkCard($0), key) } }
                }
            }
        }
        .controlSize(.small)
    }
}

@MainActor
struct DeletedCard: View {
    let f: DeletedInfo
    @EnvironmentObject var m: AppModel
    var body: some View {
        CardBox {
            FigImage(url: f.bild).frame(height: 90).frame(maxWidth: .infinity).opacity(0.6)
            Text(f.name).font(.headline).lineLimit(2)
            Text(f.inhalt).font(.caption).foregroundStyle(.secondary)
            Button("↺ Wiederherstellen") {
                let key = f.key
                Task { await m.simple("Figur wird wiederhergestellt …") { try Core.shared.undelete(try Core.shared.checkCard($0), key) } }
            }
            .controlSize(.small)
        }
    }
}

// MARK: - Player

@MainActor
struct PlayerBar: View {
    @EnvironmentObject var player: Player

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { player.togglePause() } label: {
                    Image(systemName: player.playing ? "pause.fill" : "play.fill").frame(width: 20)
                }
                Text(player.name).font(.headline).lineLimit(1)
                Spacer()
                Button("✕ Schliessen") { player.close() }
            }
            HStack {
                Text(Fmt.time(player.dragging ? player.dragValue : player.position)).monospacedDigit().font(.caption)
                Slider(value: Binding(get: { player.dragging ? player.dragValue : player.position },
                                      set: { player.dragValue = $0 }),
                       in: 0...max(player.duration, 1)) { editing in
                    if editing {
                        player.dragValue = player.position
                        player.dragging = true
                    } else {
                        player.dragging = false
                        player.seek(to: player.dragValue)
                    }
                }
                Text(Fmt.time(player.duration)).monospacedDigit().font(.caption)
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                          alignment: .leading, spacing: 2) {
                    ForEach(player.chapters) { c in
                        Button { player.play(chapter: c) } label: {
                            Text("\(c.id + 1). \(c.titel) (\(Fmt.time(c.start)))")
                                .font(.callout.weight(c.id == player.currentChapter ? .semibold : .regular))
                                .foregroundStyle(c.id == player.currentChapter ? Color.accentColor : Color.primary)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 120)
        }
        .padding(12)
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}

// MARK: - Titel aufspielen

@MainActor
struct ApplySheet: View {
    @ObservedObject var s: ApplyState
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Neue Titel für „\(s.f.name)“").font(.title3.bold())
            TextField("Name des Inhalts, z. B. Lieblingslieder", text: $s.name)
            Text("Reihenfolge per Ziehen oder mit ↑ ↓ festlegen. Jeder Titel wird ein Kapitel. Weitere Dateien kannst du hier hineinziehen.")
                .font(.caption).foregroundStyle(.secondary)
            List {
                ForEach(Array(s.files.enumerated()), id: \.element) { i, u in
                    HStack {
                        Text("\(i + 1).").monospacedDigit().foregroundStyle(.secondary)
                        Text(u.lastPathComponent).lineLimit(1)
                        Spacer()
                        Button("↑") { move(i, i - 1) }.disabled(i == 0)
                        Button("↓") { move(i, i + 1) }.disabled(i == s.files.count - 1)
                        Button("✕") { s.files.remove(at: i) }
                    }
                    .buttonStyle(.borderless)
                }
                .onMove { s.files.move(fromOffsets: $0, toOffset: $1) }
            }
            .frame(minHeight: 220)
            .dropDestination(for: URL.self) { urls, _ in
                for u in m.audioFiles(urls) where !s.files.contains(u) { s.files.append(u) }
                return true
            }
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Auf die Figur laden") {
                    let f = s.f, list = s.files, n = s.name.trimmingCharacters(in: .whitespaces)
                    dismiss()
                    Task { await m.apply(f, files: list, name: n) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(s.files.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560, height: 480)
    }

    private func move(_ a: Int, _ b: Int) {
        guard b >= 0, b < s.files.count else { return }
        let x = s.files.remove(at: a)
        s.files.insert(x, at: b)
    }
}

// MARK: - Übertragen

@MainActor
struct TransferSheet: View {
    @ObservedObject var s: TransferState
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let others = m.figures.filter { !$0.system && $0.key != s.from.key }
        VStack(alignment: .leading, spacing: 10) {
            Text("„\(s.from.name)“ übertragen auf …").font(.title3.bold())
            Text("Zielfigur wählen. Ihr Avatar bleibt, ihr bisheriger Inhalt wird gesichert.").font(.caption).foregroundStyle(.secondary)
            ScrollView {
                if others.isEmpty {
                    Text("Keine andere Figur auf der Karte.").foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 10)], spacing: 10) {
                    ForEach(others) { x in
                        VStack {
                            FigImage(url: x.bild).frame(height: 70)
                            Text(x.name).font(.caption).lineLimit(2).multilineTextAlignment(.center)
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity)
                        .background(RoundedRectangle(cornerRadius: 8).stroke(s.target?.key == x.key ? Color.accentColor : .clear, lineWidth: 2))
                        .contentShape(Rectangle())
                        .onTapGesture { s.target = x }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Übertragen") {
                    guard let t = s.target,
                          Dialog.confirm("Inhalt von „\(s.from.name)“ auf „\(t.name)“ übertragen?",
                                         "Der bisherige Inhalt von „\(t.name)“ wird gesichert.") else { return }
                    let von = s.from.key, nach = t.key
                    dismiss()
                    Task { await m.simple("Inhalt wird übertragen …") { try Core.shared.transfer(try Core.shared.checkCard($0), from: von, to: nach) } }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(s.target == nil)
            }
        }
        .padding(20)
        .frame(width: 600, height: 480)
    }
}

// MARK: - Figur zuordnen

@MainActor
struct AssignSheet: View {
    @ObservedObject var s: AssignState
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Figur zuordnen: \(s.f.name)").font(.title3.bold())
            TextField("Name oder Serie suchen, z. B. Bobo Siebenschläfer", text: $s.query)
            ScrollView {
                if s.hits.isEmpty { Text(s.message).foregroundStyle(.secondary) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
                    ForEach(s.hits) { t in
                        VStack(spacing: 2) {
                            FigImage(url: t.bild).frame(height: 70)
                            Text(t.name).font(.caption.bold()).lineLimit(2).multilineTextAlignment(.center)
                            Text(t.serie + (t.sprache.isEmpty ? "" : " · " + t.sprache)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity)
                        .background(RoundedRectangle(cornerRadius: 8).stroke(s.selected?.id == t.id ? Color.accentColor : .clear, lineWidth: 2))
                        .contentShape(Rectangle())
                        .onTapGesture { s.selected = t }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Abbrechen") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Übernehmen") {
                    guard let sel = s.selected else { return }
                    let key = s.f.key
                    dismiss()
                    Task { await m.run("Figur wird zugeordnet …") { try Core.shared.assign(key, sel) } }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(s.selected == nil)
            }
        }
        .padding(20)
        .frame(width: 620, height: 520)
        .task(id: s.query) {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if Task.isCancelled { return }
            s.selected = nil
            let q = s.query.trimmingCharacters(in: .whitespaces)
            guard q.count >= 2 else { s.hits = []; s.message = "Suchbegriff eingeben …"; return }
            do {
                s.hits = try TonieDB.shared.search(q)
                s.message = s.hits.isEmpty ? "Nichts gefunden. Anderen Begriff versuchen." : ""
            } catch {
                s.hits = []
                s.message = error.localizedDescription
            }
        }
    }
}

// MARK: - SD-Karte

@MainActor
struct SDSheet: View {
    @ObservedObject var s: SDState
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("SD-Karte").font(.title3.bold())

            Text("1. Komplettsicherung").font(.headline)
            Text("Kopiert alle Dateien der oben ausgewählten Karte auf den Computer.").font(.caption).foregroundStyle(.secondary)
            Button("Aktuelle Karte sichern") { backup() }.disabled(m.card.isEmpty)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if s.backups.isEmpty { Text("Noch keine Sicherung.").foregroundStyle(.secondary) }
                    ForEach(s.backups) { b in
                        Text("💾 \(b.karte) – \(b.datum) – \(b.dateien) Dateien, \(Fmt.gb(b.groesse))").font(.callout)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 110)

            Divider()
            Text("2. Neue Karte vorbereiten").font(.headline)
            Text("Die Ziel-Karte wird komplett gelöscht, als FAT32 „TONIEBOX“ formatiert und mit der Sicherung befüllt. Nur für dieselbe Box verwenden.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Sicherung", selection: $s.source) {
                ForEach(s.backups) { Text("\($0.karte) – \($0.datum)").tag($0.name) }
            }
            Picker("Ziel-Karte", selection: $s.target) {
                if s.drives.isEmpty { Text("Keine Wechselmedien gefunden").tag("") }
                ForEach(s.drives) { Text(label($0)).tag($0.dev) }
            }
            HStack {
                Button("Laufwerke neu laden") { loadDrives() }
                Spacer()
                Button("Karte vorbereiten") { prepare() }
                    .disabled(s.source.isEmpty || s.target.isEmpty)
            }
            Divider()
            HStack { Spacer(); Button("Schliessen") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(20)
        .frame(width: 620)
        .overlay { BusyOverlay() }
        .task { loadBackups(); loadDrives() }
    }

    private func label(_ d: DriveInfo) -> String {
        let vol = (m.card as NSString).lastPathComponent
        let current = !m.card.isEmpty && d.volumes.contains(vol)
        return d.name + " – " + Fmt.gb(d.groesse) + (d.volumes.isEmpty ? "" : " – " + d.volumes.joined(separator: ", "))
            + (current ? " ⚠️ aktuelle Karte" : "")
    }

    private func loadBackups() {
        s.backups = Core.shared.cardBackups()
        if !s.backups.contains(where: { $0.name == s.source }) { s.source = s.backups.first?.name ?? "" }
    }

    private func loadDrives() {
        Task {
            do {
                s.drives = try await Task.detached { try Core.shared.drives() }.value
            } catch {
                s.drives = []
                Dialog.error(error)
            }
            if !s.drives.contains(where: { $0.dev == s.target }) { s.target = s.drives.first?.dev ?? "" }
        }
    }

    private func backup() {
        let c = m.card
        Task {
            m.busy = "Karte wird komplett gesichert …\nDas kann einige Minuten dauern."
            do {
                let r = try await Task.detached { try Core.shared.backupCard(try Core.shared.checkCard(c)) }.value
                m.busy = nil
                Dialog.info("Gesichert: \(r.dateien) Dateien, \(Fmt.gb(r.groesse)).")
            } catch {
                m.busy = nil
                Dialog.error(error)
            }
            loadBackups()
        }
    }

    private func prepare() {
        guard let d = s.drives.first(where: { $0.dev == s.target }) else { return }
        guard Dialog.ask("ACHTUNG: Alle Daten werden gelöscht",
                         "\(label(d))\n\nZum Bestätigen LÖSCHEN eingeben:") == "LÖSCHEN" else { return }
        let src = s.source, dev = s.target
        Task {
            m.busy = "Karte wird formatiert und befüllt …\nDas kann einige Minuten dauern."
            do {
                let n = try await Task.detached { try Core.shared.prepareCard(backup: src, dev: dev) }.value
                m.busy = nil
                Dialog.info("Fertig: \(n) Dateien auf die neue Karte kopiert.")
            } catch {
                m.busy = nil
                Dialog.error(error)
            }
            loadBackups()
            loadDrives()
            await m.reloadCards()
        }
    }
}
