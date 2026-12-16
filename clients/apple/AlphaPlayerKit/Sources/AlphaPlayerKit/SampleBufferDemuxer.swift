// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-005: reads a file with our FFmpeg on a thread of its own and keeps
// the packets of the chosen streams ready for the feeders.

#if canImport(AVFoundation)
import Foundation
import PAFFmpeg

/// A copy of a demuxed packet.
struct DemuxedPacket {
    var data: Data
    var ptsUs: Int64
    var dtsUs: Int64
    var durationUs: Int64
    var keyframe: Bool

    /// Runs `body` with the packet as the C layer wants it.
    func withPacket<T>(_ body: (UnsafePointer<PAFFPacket>) -> T) -> T {
        data.withUnsafeBytes { bytes in
            var packet = PAFFPacket(stream: 0, pts_us: ptsUs, dts_us: dtsUs, duration_us: durationUs, keyframe: keyframe,
                                    data: bytes.bindMemory(to: UInt8.self).baseAddress, size: Int32(bytes.count))
            return body(&packet)
        }
    }
}

/// A subtitle cue of an embedded text stream.
struct EmbeddedCue: Equatable {
    var startUs: Int64
    var endUs: Int64
    var text: String
}

/// The demuxer thread. All FFmpeg calls on the input happen there; the rest
/// of the engine sees packets, cues and the two callbacks.
final class SampleBufferDemuxer: @unchecked Sendable {
    enum Event {
        /// The headers are read: `streams` can be asked.
        case opened
        case failed(String)
        /// New packets, the end of the file, or both.
        case data
        /// New subtitle cues.
        case cues
    }

    /// Read ahead this much, unless the memory limit comes first.
    static let aheadUs: Int64 = 20_000_000
    #if os(macOS)
    static let memoryLimit = 192 << 20
    #else
    static let memoryLimit = 72 << 20
    #endif

    private let uri: String
    private let resolver: ByteSourceResolver
    private let onEvent: (Event) -> Void
    private let condition = NSCondition()
    private var input: OpaquePointer?
    private var stream: CoreByteStream?
    // Guarded by `condition`.
    private var queues: [Int32: [DemuxedPacket]] = [:]
    private var heads: [Int32: Int] = [:]
    private var lastPts: [Int32: Int64] = [:]
    private var bytes = 0
    private var serial = 0
    private var seekTo: Int64?
    private var wanted: Set<Int32> = []
    private var finished = false
    private var closed = false
    private var readError: String?
    private var cuesByStream: [Int32: [EmbeddedCue]] = [:]
    // Demuxer thread only.
    private var textDecoders: [Int32: OpaquePointer] = [:]

    private(set) var streams: [PAFFStream] = []
    private(set) var container = ""
    private(set) var durationUs: Int64 = 0
    private(set) var bitRate: Int64 = 0

    /// `onEvent` runs on the demuxer thread.
    init(uri: String, resolver: ByteSourceResolver, onEvent: @escaping (Event) -> Void) {
        self.uri = uri
        self.resolver = resolver
        self.onEvent = onEvent
    }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "kinolune.demuxer"
        thread.qualityOfService = .userInitiated
        thread.start()
    }

    // MARK: Engine side

    /// Reads from `positionUs` with these audio and video streams; returns
    /// the serial the new packets belong to.
    @discardableResult
    func restart(at positionUs: Int64, streams: Set<Int32>) -> Int {
        condition.lock()
        defer { condition.unlock() }
        serial += 1
        queues = [:]
        heads = [:]
        lastPts = [:]
        bytes = 0
        finished = false
        readError = nil
        wanted = streams
        seekTo = positionUs
        condition.signal()
        return serial
    }

    enum Pulled {
        case packet(DemuxedPacket)
        case empty
        case end
        /// A restart happened: the packets of `serial` are gone.
        case stale
    }

    func pull(_ stream: Int32, serial: Int) -> Pulled {
        condition.lock()
        defer { condition.unlock() }
        guard serial == self.serial, !closed else { return .stale }
        let head = heads[stream] ?? 0
        guard let queue = queues[stream], head < queue.count else {
            return finished && seekTo == nil ? .end : .empty
        }
        let packet = queue[head]
        bytes -= packet.data.count
        // An array used as a queue: compacted now and then.
        if head > 256 {
            queues[stream]!.removeFirst(head + 1)
            heads[stream] = 0
        } else {
            heads[stream] = head + 1
        }
        condition.signal()
        return .packet(packet)
    }

    /// Until when everything wanted is read, in microseconds.
    var bufferedUs: Int64? {
        condition.lock()
        defer { condition.unlock() }
        if finished { return durationUs > 0 ? durationUs : lastPts.values.max() }
        guard !wanted.isEmpty, lastPts.count == wanted.count else { return nil }
        return lastPts.values.min()
    }

    /// The reason reading stopped before the end, if it did.
    var failure: String? {
        condition.lock()
        defer { condition.unlock() }
        return readError
    }

    /// The text to show from an embedded stream at `us`.
    func text(_ stream: Int32, at us: Int64) -> String? {
        condition.lock()
        defer { condition.unlock() }
        let active = (cuesByStream[stream] ?? []).filter { $0.startUs <= us && us < $0.endUs }.map(\.text)
        return active.isEmpty ? nil : active.joined(separator: "\n")
    }

    func close() {
        condition.lock()
        closed = true
        condition.signal()
        // A slow read of a share gives up at once.
        stream?.cancel()
        if let input { paff_interrupt(input) }
        condition.unlock()
    }

    // MARK: Thread

    private func run() {
        defer { release() }
        guard open() else { return }
        onEvent(.opened)
        while true {
            condition.lock()
            while !closed, seekTo == nil, wanted.isEmpty || finished || enough() { condition.wait() }
            if closed {
                condition.unlock()
                return
            }
            let target = seekTo
            let current = serial
            let chosen = wanted
            seekTo = nil
            condition.unlock()
            if let target {
                for stream in streams {
                    paff_enable(input, stream.index, chosen.contains(stream.index) || textDecoders[stream.index] != nil)
                }
                let code = paff_seek(input, target)
                // From the start nothing has to move; a stream that cannot
                // seek plays from there.
                if code < 0, target > 0 { finish(current, error: "seek failed (\(code))") }
            }
            var packet = PAFFPacket()
            let code = paff_read(input, &packet)
            if code == PAFF_OK {
                take(packet, serial: current)
            } else {
                finish(current, error: code == PAFF_EOF ? nil : "read failed (\(code))")
            }
        }
    }

    /// Whether to stop reading for now. Under the lock.
    private func enough() -> Bool {
        if bytes >= Self.memoryLimit { return true }
        guard lastPts.count == wanted.count else { return false }
        return wanted.allSatisfy { stream in
            guard let queue = queues[stream], let last = lastPts[stream] else { return false }
            let head = heads[stream] ?? 0
            return head < queue.count && last - queue[head].ptsUs >= Self.aheadUs
        }
    }

    private func finish(_ current: Int, error: String?) {
        condition.lock()
        let valid = current == serial
        if valid {
            finished = true
            readError = closed ? nil : error
        }
        condition.unlock()
        if valid { onEvent(.data) }
    }

    private func take(_ packet: PAFFPacket, serial current: Int) {
        if let decoder = textDecoders[packet.stream] {
            takeText(packet, decoder)
            return
        }
        var pts = packet.pts_us
        if pts == PAFFNoPTS { pts = packet.dts_us }
        let copy = DemuxedPacket(data: Data(bytes: packet.data, count: Int(packet.size)), ptsUs: pts, dtsUs: packet.dts_us,
                                 durationUs: packet.duration_us, keyframe: packet.keyframe)
        condition.lock()
        let valid = current == serial && wanted.contains(packet.stream)
        if valid {
            queues[packet.stream, default: []].append(copy)
            bytes += copy.data.count
            if pts != PAFFNoPTS { lastPts[packet.stream] = max(lastPts[packet.stream] ?? pts, pts) }
        }
        condition.unlock()
        if valid { onEvent(.data) }
    }

    private func takeText(_ packet: PAFFPacket, _ decoder: OpaquePointer) {
        var packet = packet
        var durationUs: Int64 = 0
        guard packet.pts_us != PAFFNoPTS, let text = paff_decoder_text(decoder, &packet, &durationUs) else { return }
        defer { paff_free(text) }
        let cue = EmbeddedCue(startUs: packet.pts_us, endUs: packet.pts_us + (durationUs > 0 ? durationUs : 5_000_000),
                              text: String(cString: text))
        condition.lock()
        // The same cue comes again after a seek back.
        let known = cuesByStream[packet.stream]?.contains(cue) ?? false
        if !known { cuesByStream[packet.stream, default: []].append(cue) }
        condition.unlock()
        if !known { onEvent(.cues) }
    }

    private func open() -> Bool {
        var reason = [CChar](repeating: 0, count: 256)
        var opened: OpaquePointer?
        if resolver.isLocal(uri) {
            do {
                let stream = CoreByteStream(source: try resolver.open(uri))
                condition.lock()
                self.stream = stream
                let gone = closed
                condition.unlock()
                if gone { return false }
                // Kept until `release`.
                opaque = CoreAVIO.retain(stream)
                opened = paff_open(uri, opaque, CoreAVIO.readPacket, CoreAVIO.seek, &reason, reason.count)
            } catch {
                onEvent(.failed("\(error)"))
                return false
            }
        } else {
            let url = URL(string: uri)
            opened = paff_open(url?.isFileURL == true ? url!.path : uri, nil, nil, nil, &reason, reason.count)
        }
        guard let opened else {
            onEvent(.failed(String(cString: reason)))
            return false
        }
        condition.lock()
        input = opened
        condition.unlock()
        container = String(cString: paff_container(opened))
        durationUs = paff_duration_us(opened)
        bitRate = paff_bit_rate(opened)
        for index in 0 ..< paff_stream_count(opened) {
            var stream = PAFFStream()
            guard paff_stream(opened, index, &stream) else { continue }
            streams.append(stream)
            // Text subtitles are tiny: read all of them, so that choosing one
            // later shows the line that is already running.
            if stream.kind == PAFF_SUBTITLE, !stream.bitmap {
                textDecoders[index] = paff_decoder_open(opened, index, nil, 0)
            }
        }
        return true
    }

    private var opaque: UnsafeMutableRawPointer?

    private func release() {
        textDecoders.values.forEach { paff_decoder_close($0) }
        textDecoders = [:]
        condition.lock()
        let input = self.input
        self.input = nil
        condition.unlock()
        if let input { paff_close(input) }
        if let opaque { CoreAVIO.release(opaque) }
        opaque = nil
    }

    /// A decoder for a stream, for the feeders; they own it. The input must
    /// be open.
    func makeDecoder(_ stream: Int32) throws -> OpaquePointer {
        condition.lock()
        defer { condition.unlock() }
        var reason = [CChar](repeating: 0, count: 256)
        guard let input, let decoder = paff_decoder_open(input, stream, &reason, reason.count) else {
            throw SampleBufferFailure.decoder(String(cString: reason))
        }
        return decoder
    }
}

enum SampleBufferFailure: Error {
    case decoder(String)
}
#endif
