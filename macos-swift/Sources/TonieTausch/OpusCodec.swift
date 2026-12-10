import Foundation
import AVFoundation

/// Opus-Kodierung und -Dekodierung mit den Bordmitteln von macOS (AudioToolbox).
enum OpusCodec {
    static let pcmFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 2, interleaved: false)!

    static func opusFormat() -> AVAudioFormat? {
        var d = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatOpus, mFormatFlags: 0,
                                            mBytesPerPacket: 0, mFramesPerPacket: 960, mBytesPerFrame: 0,
                                            mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        return AVAudioFormat(streamDescription: &d)
    }

    static let audioExtensions: Set<String> = ["mp3", "m4a", "m4b", "aac", "mp4", "wav", "aif", "aiff", "aifc", "caf", "flac"]

    /// Wandelt Audiodateien in eine Tonie-Datei um. Jede Datei wird ein Kapitel.
    static func makeTAF(files: [URL], audioId: UInt32, progress: (String) -> Void) throws -> Data {
        let writer = TAFWriter(serial: audioId)
        var preSkip: UInt16 = 312
        for (i, url) in files.enumerated() {
            progress("Titel \(i + 1) von \(files.count) wird umgewandelt …\n\(url.lastPathComponent)")
            try writer.beginChapter()
            let lead = try encode(url) { try writer.add($0) }
            if i == 0 && lead > 0 && lead < 10000 { preSkip = UInt16(lead) }
        }
        progress("Datei wird abgeschlossen …")
        return try writer.finish(preSkip: preSkip)
    }

    /// Kodiert eine Datei; liefert die Encoder-Verzögerung (Pre-Skip) in Samples.
    static func encode(_ url: URL, packet: ([UInt8]) throws -> Void) throws -> Int {
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch {
            throw AppError("Datei kann nicht gelesen werden: \(url.lastPathComponent)")
        }
        let inFmt = file.processingFormat
        guard let opusFmt = opusFormat() else { throw AppError("Opus-Format wird von macOS nicht unterstützt.") }
        guard let resampler = AVAudioConverter(from: inFmt, to: pcmFormat) else {
            throw AppError("Audioformat wird nicht unterstützt: \(url.lastPathComponent)")
        }
        if inFmt.channelCount == 1 { resampler.channelMap = [0, 0] }
        guard let enc = AVAudioConverter(from: pcmFormat, to: opusFmt) else {
            throw AppError("Der Opus-Encoder von macOS ist nicht verfügbar.")
        }
        if let rates = enc.applicableEncodeBitRates?.map({ $0.intValue }), let best = rates.min(by: { abs($0 - 96000) < abs($1 - 96000) }) {
            enc.bitRate = best
        } else {
            enc.bitRate = 96000
        }

        let readFrames: AVAudioFrameCount = 16384
        var fileDone = false
        let fileInput: AVAudioConverterInputBlock = { _, status in
            if fileDone { status.pointee = .endOfStream; return nil }
            guard let buf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: readFrames) else {
                fileDone = true; status.pointee = .endOfStream; return nil
            }
            do { try file.read(into: buf, frameCount: readFrames) } catch { fileDone = true }
            if buf.frameLength == 0 { fileDone = true; status.pointee = .endOfStream; return nil }
            status.pointee = .haveData
            return buf
        }

        var pcmDone = false
        var pcmError: NSError?
        let pcmInput: AVAudioConverterInputBlock = { _, status in
            if pcmDone { status.pointee = .endOfStream; return nil }
            guard let buf = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: 19200) else {
                pcmDone = true; status.pointee = .endOfStream; return nil
            }
            var err: NSError?
            let st = resampler.convert(to: buf, error: &err, withInputFrom: fileInput)
            if st == .error { pcmError = err; pcmDone = true; status.pointee = .endOfStream; return nil }
            if st == .endOfStream { pcmDone = true }
            if buf.frameLength == 0 { pcmDone = true; status.pointee = .endOfStream; return nil }
            status.pointee = .haveData
            return buf
        }

        let maxPacket = max(enc.maximumOutputPacketSize, 4000)
        let out = AVAudioCompressedBuffer(format: opusFmt, packetCapacity: 64, maximumPacketSize: maxPacket)
        while true {
            out.packetCount = 0
            out.byteLength = 0
            var err: NSError?
            let st = enc.convert(to: out, error: &err, withInputFrom: pcmInput)
            if st == .error {
                throw AppError("Opus-Umwandlung fehlgeschlagen: \(err?.localizedDescription ?? "unbekannt")")
            }
            if let e = pcmError { throw AppError("Audio konnte nicht gelesen werden: \(e.localizedDescription)") }
            if let descs = out.packetDescriptions {
                for k in 0..<Int(out.packetCount) {
                    let d = descs[k]
                    guard d.mDataByteSize > 0 else { continue }
                    let start = out.data.advanced(by: Int(d.mStartOffset))
                    try packet([UInt8](UnsafeRawBufferPointer(start: start, count: Int(d.mDataByteSize))))
                }
            }
            if st == .endOfStream { break }
            if st == .inputRanDry && out.packetCount == 0 { break }
        }
        return Int(enc.primeInfo.leadingFrames)
    }

    // MARK: Dekodieren (Abspielen)

    static func makeDecoder() -> AVAudioConverter? {
        guard let f = opusFormat() else { return nil }
        return AVAudioConverter(from: f, to: pcmFormat)
    }

    static func decode(_ packets: [[UInt8]], with dec: AVAudioConverter) -> AVAudioPCMBuffer? {
        guard let fmt = opusFormat(), !packets.isEmpty else { return nil }
        let maxSize = max(packets.map { $0.count }.max() ?? 1, 1)
        let cb = AVAudioCompressedBuffer(format: fmt, packetCapacity: AVAudioPacketCount(packets.count), maximumPacketSize: maxSize)
        var off = 0
        for (i, p) in packets.enumerated() {
            p.withUnsafeBytes { raw in
                if let base = raw.baseAddress { cb.data.advanced(by: off).copyMemory(from: base, byteCount: p.count) }
            }
            cb.packetDescriptions?[i] = AudioStreamPacketDescription(mStartOffset: Int64(off), mVariableFramesInPacket: 0,
                                                                     mDataByteSize: UInt32(p.count))
            off += p.count
        }
        cb.packetCount = AVAudioPacketCount(packets.count)
        cb.byteLength = UInt32(off)
        let frames = packets.reduce(0) { $0 + Opus.samples($1) } + 4800
        guard let out = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        var given = false
        var err: NSError?
        let st = dec.convert(to: out, error: &err) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return cb
        }
        if st == .error { return nil }
        return out
    }
}
