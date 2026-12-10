import Foundation
import AVFoundation

struct Chapter: Identifiable, Hashable {
    let id: Int
    let titel: String
    let start: Double
    let page: Int
}

/// Liest Opus-Pakete seitenweise aus einer TAF-Datei.
struct PacketReader {
    let data: Data
    let pages: [TAF.Page]
    var index: Int
    private var queue: [[UInt8]] = []
    private var partial: [UInt8] = []
    private var first = true

    init(data: Data, pages: [TAF.Page], index: Int) {
        self.data = data
        self.pages = pages
        self.index = index
    }

    mutating func next() -> [UInt8]? {
        while queue.isEmpty {
            guard index < pages.count else { return nil }
            let pg = pages[index]
            index += 1
            var off = data.startIndex + pg.dataOffset
            var skipping = first && (pg.flags & 0x01) != 0
            first = false
            var cur = skipping ? [] : partial
            partial = []
            for l in pg.lacing {
                let n = Int(l)
                if !skipping { cur.append(contentsOf: data[off..<(off + n)]) }
                off += n
                if l < 255 {
                    if !skipping && !cur.isEmpty { queue.append(cur) }
                    cur = []
                    skipping = false
                }
            }
            partial = cur
        }
        return queue.removeFirst()
    }
}

final class Player: ObservableObject {
    static let shared = Player()

    @Published var active = false
    @Published var dragging = false
    @Published var dragValue: Double = 0
    @Published var name = ""
    @Published var chapters: [Chapter] = []
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var playing = false

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let queue = DispatchQueue(label: "tonietausch.player")
    private let genLock = NSLock()
    private var generation = 0
    private var engineReady = false
    private var data = Data()
    private var info: TAF.AudioInfo?
    private var baseSeconds: Double = 0
    private var timer: Timer?

    var currentChapter: Int {
        var k = 0
        for (i, c) in chapters.enumerated() where position >= c.start { k = i }
        return k
    }

    private func bump() -> Int {
        genLock.lock()
        defer { genLock.unlock() }
        generation += 1
        return generation
    }

    private func isCurrent(_ g: Int) -> Bool {
        genLock.lock()
        defer { genLock.unlock() }
        return generation == g
    }

    func open(name: String, path: String, titel: [String]) throws {
        stopPlayback()
        let d = try Data(contentsOf: URL(fileURLWithPath: path))
        let inf = TAF.audioInfo(d)
        guard inf.pages.count > inf.firstAudioPage else { throw AppError("Diese Datei kann nicht abgespielt werden.") }
        guard OpusCodec.makeDecoder() != nil else { throw AppError("Der Opus-Decoder von macOS ist nicht verfügbar.") }
        data = d
        info = inf
        self.name = name
        duration = inf.duration
        let chapterPages = inf.header.pages.isEmpty ? [0] : inf.header.pages
        chapters = chapterPages.enumerated().map { i, seq in
            var idx = inf.pages.firstIndex { UInt64($0.seq) == seq } ?? inf.firstAudioPage
            idx = max(idx, inf.firstAudioPage)
            let t = i < titel.count && !titel[i].isEmpty ? titel[i] : "Kapitel \(i + 1)"
            return Chapter(id: i, titel: t, start: i < inf.chapterStarts.count ? inf.chapterStarts[i] : 0, page: idx)
        }
        active = true
        start(page: inf.firstAudioPage)
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        }
    }

    private func ensureEngine() throws {
        if !engineReady {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: OpusCodec.pcmFormat)
            engineReady = true
        }
        if !engine.isRunning { try engine.start() }
    }

    private func start(page: Int) {
        guard let inf = info, page < inf.pages.count else { return }
        let gen = bump()
        node.stop()
        do { try ensureEngine() } catch { playing = false; return }
        baseSeconds = Double(inf.pageStart[page]) / 48000
        position = baseSeconds
        node.play()
        playing = true
        let data = self.data, pages = inf.pages, node = self.node
        queue.async { [weak self] in
            guard let dec = OpusCodec.makeDecoder() else { return }
            let sem = DispatchSemaphore(value: 6)
            var reader = PacketReader(data: data, pages: pages, index: page)
            while self?.isCurrent(gen) == true {
                var batch: [[UInt8]] = []
                while batch.count < 50, let p = reader.next() { batch.append(p) }
                if batch.isEmpty { break }
                guard let pcm = OpusCodec.decode(batch, with: dec) else { break }
                if pcm.frameLength == 0 { continue }
                sem.wait()
                if self?.isCurrent(gen) != true { sem.signal(); break }
                node.scheduleBuffer(pcm) { sem.signal() }
            }
            // Ende erkennen: leerer Puffer als Marker
            guard self?.isCurrent(gen) == true,
                  let marker = AVAudioPCMBuffer(pcmFormat: OpusCodec.pcmFormat, frameCapacity: 1) else { return }
            marker.frameLength = 1
            node.scheduleBuffer(marker) {
                DispatchQueue.main.async {
                    guard let self, self.isCurrent(gen) else { return }
                    self.playing = false
                    self.node.stop()
                    self.position = self.duration
                }
            }
        }
    }

    private func tick() {
        guard playing, let nt = node.lastRenderTime, let pt = node.playerTime(forNodeTime: nt), pt.sampleRate > 0 else { return }
        position = min(duration, baseSeconds + Double(pt.sampleTime) / pt.sampleRate)
    }

    func togglePause() {
        guard active else { return }
        if playing {
            node.pause()
            playing = false
        } else if position >= duration - 0.5, let inf = info {
            start(page: inf.firstAudioPage)
        } else {
            do { try ensureEngine() } catch { return }
            node.play()
            playing = true
        }
    }

    func play(chapter: Chapter) { start(page: chapter.page) }

    func seek(to seconds: Double) {
        guard let inf = info else { return }
        let target = Int64(seconds * 48000)
        var idx = inf.firstAudioPage
        for i in inf.firstAudioPage..<inf.pages.count where inf.pageStart[i] <= target { idx = i }
        start(page: idx)
    }

    private func stopPlayback() {
        _ = bump()
        node.stop()
        playing = false
    }

    func close() {
        stopPlayback()
        timer?.invalidate()
        timer = nil
        active = false
        data = Data()
        info = nil
        chapters = []
        position = 0
        if engine.isRunning { engine.stop() }
    }
}
