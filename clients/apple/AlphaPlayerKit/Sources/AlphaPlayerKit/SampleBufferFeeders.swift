// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-005, 008: packets to sample buffers to the system's renderers.

#if canImport(AVFoundation)
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import PAFFmpeg

/// Feeds one renderer on a queue of its own: asks the demuxer for packets
/// while the renderer wants more. Subclasses turn packets into samples.
class SampleFeeder: @unchecked Sendable {
    enum Event {
        /// Enough is queued to start at the target (or the stream ended).
        case primed
        /// The renderer refused a stream it was given compressed.
        case refused(String)
        case failed(String)
        /// The Dolby Vision of a profile 7 film ended: it is HDR10 now.
        case dolbyVisionLost
    }

    let stream: Int32
    let queue: DispatchQueue
    let demuxer: SampleBufferDemuxer
    let renderer: AVQueuedSampleBufferRendering
    private let onEvent: (Event, Int) -> Void

    // Feeder queue only.
    private(set) var serial = 0
    private(set) var targetUs: Int64 = 0
    private var requesting = false
    private var pending: [CMSampleBuffer] = []
    private var primed = false
    private var drained = false
    private var suspended = false

    private let lock = NSLock()
    private var endUsValue: Int64 = 0
    private var starvedValue = true
    private var finishedValue = false

    init(stream: Int32, renderer: AVQueuedSampleBufferRendering, demuxer: SampleBufferDemuxer, label: String,
         onEvent: @escaping (Event, Int) -> Void) {
        self.stream = stream
        self.renderer = renderer
        self.demuxer = demuxer
        self.onEvent = onEvent
        queue = DispatchQueue(label: "dev.projectalpha.player.\(label)", qos: .userInteractive)
    }

    // MARK: Any thread

    /// End of the last sample given to the renderer.
    var endUs: Int64 { lock.withLock { endUsValue } }
    /// The renderer wants data and there is none yet.
    var starved: Bool { lock.withLock { starvedValue } }
    /// Everything up to the end of the stream is with the renderer.
    var finished: Bool { lock.withLock { finishedValue } }

    /// Throws away what is queued and feeds the packets of `serial`, shown
    /// and heard from `targetUs`.
    func restart(serial: Int, targetUs: Int64) {
        queue.async { [self] in
            stopRequesting()
            renderer.flush()
            pending = []
            primed = false
            drained = false
            self.serial = serial
            self.targetUs = targetUs
            lock.withLock {
                endUsValue = targetUs
                starvedValue = false
                finishedValue = false
            }
            reset()
            // Nothing will be shown: the sound need not wait.
            if suspended { prime() } else { request() }
        }
    }

    /// Gives the renderer nothing more; `discard` keeps the stream moving.
    func suspend() {
        queue.async { [self] in
            suspended = true
            stopRequesting()
            pending = []
            lock.withLock { starvedValue = false }
            if serial > 0 { prime() }
        }
    }

    /// Ready to feed again from the next `restart`.
    func resume() {
        queue.async { [self] in suspended = false }
    }

    /// Suspended: drops the packets up to `untilUs`, so that the demuxer goes
    /// on reading the other streams.
    func discard(untilUs: Int64) {
        queue.async { [self] in
            guard suspended, serial > 0, !drained else { return }
            while endUs < untilUs {
                switch demuxer.pull(stream, serial: serial) {
                case let .packet(packet):
                    guard packet.ptsUs != PAFFNoPTS else { continue }
                    lock.withLock { endUsValue = max(endUsValue, packet.ptsUs + max(0, packet.durationUs)) }
                case .end:
                    drained = true
                    lock.withLock { finishedValue = true }
                    return
                case .empty, .stale:
                    return
                }
            }
        }
    }

    /// The demuxer has news.
    func wake() {
        queue.async { [self] in
            if !finished { request() }
        }
    }

    /// Stops for good; returns when no callback runs any more.
    func stop() {
        queue.sync {
            stopRequesting()
            pending = []
            serial = -1
            close()
        }
        renderer.flush()
    }

    // MARK: For subclasses, feeder queue

    func send(_ event: Event) { onEvent(event, serial) }

    /// Forgets what is decoded halfway.
    func reset() {}
    func close() {}
    /// Samples of one packet; `nil`: the end of the stream.
    func samples(_ packet: DemuxedPacket?) throws -> [CMSampleBuffer] { [] }
    /// Enough to start: called after every sample given to the renderer.
    func isPrimed(_ sample: CMSampleBuffer) -> Bool { true }

    // MARK: Feeding

    private func request() {
        guard !requesting, !suspended, serial > 0 else { return }
        requesting = true
        renderer.requestMediaDataWhenReady(on: queue) { [weak self] in self?.feed() }
    }

    private func stopRequesting() {
        guard requesting else { return }
        requesting = false
        renderer.stopRequestingMediaData()
    }

    private func feed() {
        guard requesting else { return }
        if checkRenderer() { return }
        while renderer.isReadyForMoreMediaData {
            if !pending.isEmpty {
                enqueue(pending.removeFirst())
                continue
            }
            if drained {
                stopRequesting()
                lock.withLock { finishedValue = true }
                prime()
                return
            }
            do {
                switch demuxer.pull(stream, serial: serial) {
                case let .packet(packet):
                    pending = try samples(packet)
                case .end:
                    pending = try samples(nil)
                    drained = true
                case .empty:
                    stopRequesting()
                    lock.withLock { starvedValue = true }
                    return
                case .stale:
                    stopRequesting()
                    return
                }
            } catch {
                stopRequesting()
                onEvent(.failed("\(error)"), serial)
                return
            }
        }
    }

    private func enqueue(_ sample: CMSampleBuffer) {
        renderer.enqueue(sample)
        let end = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
            + max(0, { $0.isFinite ? $0 : 0 }(CMTimeGetSeconds(CMSampleBufferGetDuration(sample))))
        lock.withLock {
            if end.isFinite { endUsValue = max(endUsValue, Int64(end * 1_000_000)) }
            starvedValue = false
        }
        if !primed, isPrimed(sample) { prime() }
    }

    private func prime() {
        guard !primed else { return }
        primed = true
        onEvent(.primed, serial)
    }

    /// A renderer that failed is asked why; `true` when feeding must stop.
    private func checkRenderer() -> Bool {
        let error: Error?
        switch renderer {
        case let layer as AVSampleBufferDisplayLayer where layer.status == .failed: error = layer.error
        case let audio as AVSampleBufferAudioRenderer where audio.status == .failed: error = audio.error
        default: return false
        }
        stopRequesting()
        onEvent(.refused(error.map { ($0 as NSError).localizedDescription } ?? "the renderer failed"), serial)
        return true
    }
}

// MARK: - Video

final class VideoFeeder: SampleFeeder, @unchecked Sendable {
    let path: VideoPath
    private let format: CMVideoFormatDescription?
    /// A Dolby Vision profile 7 film: `format` is for its converted pictures,
    /// `baseFormat` for those without Dolby Vision.
    private let converter: DolbyVisionConverter?
    private let baseFormat: CMVideoFormatDescription?
    private let info: PAFFStream
    private let annexB: Bool
    private var decoder: OpaquePointer?
    private var pool: CVPixelBufferPool?
    private var poolKey: (Int32, Int32, Bool, Bool)?
    private var frameUs: Int64

    init(info: PAFFStream, path: VideoPath, layer: AVSampleBufferDisplayLayer, demuxer: SampleBufferDemuxer,
         onEvent: @escaping (Event, Int) -> Void) throws {
        self.info = info
        frameUs = info.fps > 0 ? Int64(1_000_000 / info.fps) : 41_708
        annexB = info.extradata.map { paff_is_annexb($0, info.extradata_size) } ?? false
        format = path == .hardware ? SampleBufferFormats.video(info) : nil
        // Headers the chip cannot start with: FFmpeg gets the stream.
        self.path = format == nil ? .software : .hardware
        let converts = self.path == .hardware && SampleBufferFormats.needsConversion(info)
        converter = converts ? DolbyVisionConverter(lengthSize: DolbyVisionConverter.lengthSize(info)) : nil
        baseFormat = converts ? SampleBufferFormats.video(info, baseLayer: true) : nil
        if self.path == .software { decoder = try demuxer.makeDecoder(info.index) }
        super.init(stream: info.index, renderer: layer, demuxer: demuxer, label: "video", onEvent: onEvent)
    }

    /// What becomes of the Dolby Vision of a profile 7 film. Any thread.
    var dolbyVision: DolbyVisionPicture? { converter?.picture }
    /// The kind of its enhancement layer, once an RPU was read. Any thread.
    var enhancement: PAFFEnhancement { converter?.enhancement ?? PAFF_EL_NONE }

    override func reset() {
        if let decoder { paff_decoder_flush(decoder) }
    }

    override func close() {
        paff_decoder_close(decoder)
        decoder = nil
        pool = nil
    }

    /// A picture that is shown at the target, not only decoded on the way.
    override func isPrimed(_ sample: CMSampleBuffer) -> Bool {
        let pts = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
        return !pts.isFinite || Int64(pts * 1_000_000) + frameUs > targetUs
    }

    override func samples(_ packet: DemuxedPacket?) throws -> [CMSampleBuffer] {
        guard var format else { return try decode(packet) }
        guard let packet else { return [] }
        var data = packet.data
        if annexB { data = Self.lengthPrefixed(data) }
        if let converter, let baseFormat {
            let output = converter.convert(data, rpu: packet.rpu, keyframe: packet.keyframe)
            data = output.data
            if !output.dolbyVision { format = baseFormat }
            if output.gaveUp { send(.dolbyVisionLost) }
        }
        let duration = packet.durationUs > 0 ? packet.durationUs : frameUs
        let hidden = packet.ptsUs != PAFFNoPTS && packet.ptsUs + duration <= targetUs
        let sample = SampleBufferFormats.sample(data, format: format, ptsUs: packet.ptsUs, dtsUs: packet.dtsUs,
                                                durationUs: duration, keyframe: packet.keyframe, hidden: hidden)
        return sample.map { [$0] } ?? []
    }

    static func lengthPrefixed(_ data: Data) -> Data {
        var out = Data(count: data.count * 2 + 8)
        let count = data.withUnsafeBytes { input in
            out.withUnsafeMutableBytes { output in
                paff_annexb_to_lengths(input.bindMemory(to: UInt8.self).baseAddress, Int32(input.count),
                                       output.bindMemory(to: UInt8.self).baseAddress, Int32(output.count))
            }
        }
        out.count = max(0, Int(count))
        return out
    }

    private func decode(_ packet: DemuxedPacket?) throws -> [CMSampleBuffer] {
        guard let decoder else { return [] }
        // A damaged packet costs its picture, not the film.
        _ = packet.map { $0.withPacket { paff_decoder_send(decoder, $0) } } ?? paff_decoder_send(decoder, nil)
        var out: [CMSampleBuffer] = []
        var picture = PAFFPicture()
        while paff_decoder_picture(decoder, &picture) == PAFF_OK {
            guard picture.pts_us == PAFFNoPTS || picture.pts_us + frameUs > targetUs,
                  let buffer = pixelBuffer(picture), let sample = sample(buffer, picture)
            else { continue }
            out.append(sample)
        }
        return out
    }

    private func pixelBuffer(_ picture: PAFFPicture) -> CVPixelBuffer? {
        guard let decoder else { return nil }
        let key = (picture.width, picture.height, picture.deep, picture.full_range)
        if pool == nil || poolKey.map({ $0 != key }) ?? true {
            let type: OSType
            switch (picture.deep, picture.full_range) {
            case (false, false): type = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            case (false, true): type = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            case (true, false): type = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            case (true, true): type = kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
            }
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: type,
                kCVPixelBufferWidthKey: picture.width,
                kCVPixelBufferHeightKey: picture.height,
                kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            ]
            pool = nil
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
            poolKey = key
        }
        guard let pool else { return nil }
        var created: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &created)
        guard let buffer = created else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0), let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1),
              paff_decoder_copy_picture(
                  decoder, luma.assumingMemoryBound(to: UInt8.self), Int32(CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)),
                  chroma.assumingMemoryBound(to: UInt8.self), Int32(CVPixelBufferGetBytesPerRowOfPlane(buffer, 1))
              ) == 0
        else { return nil }
        // What the frame does not say, the container may.
        func either(_ frame: Int32, _ stream: Int32) -> Int32 { frame > 0 && frame != 2 ? frame : stream }
        var attachments = SampleBufferFormats.colorExtensions(
            primaries: either(picture.color_primaries, info.color_primaries),
            transfer: either(picture.color_transfer, info.color_transfer),
            matrix: either(picture.color_matrix, info.color_matrix), fullRange: picture.full_range
        )
        attachments[kCMFormatDescriptionExtension_FullRangeVideo] = nil
        if info.has_mastering {
            attachments[kCVImageBufferMasteringDisplayColorVolumeKey] = withUnsafeBytes(of: info.mastering) { Data($0) }
        }
        if info.has_light_level {
            attachments[kCVImageBufferContentLightLevelInfoKey] = withUnsafeBytes(of: info.light_level) { Data($0) }
        }
        if info.sar_num != info.sar_den {
            attachments[kCVImageBufferPixelAspectRatioKey] = [
                kCVImageBufferPixelAspectRatioHorizontalSpacingKey: info.sar_num,
                kCVImageBufferPixelAspectRatioVerticalSpacingKey: info.sar_den,
            ]
        }
        CVBufferSetAttachments(buffer, attachments as CFDictionary, .shouldPropagate)
        return buffer
    }

    private func sample(_ buffer: CVPixelBuffer, _ picture: PAFFPicture) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: SampleBufferFormats.time(frameUs),
                                        presentationTimeStamp: SampleBufferFormats.time(picture.pts_us), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        return sample
    }
}

// MARK: - Audio

final class AudioFeeder: SampleFeeder, @unchecked Sendable {
    /// The stream goes to the system compressed (Dolby Atmos).
    let passthrough: Bool
    private let compressed: CMAudioFormatDescription?
    private var decoder: OpaquePointer?
    private var pcm: CMAudioFormatDescription?
    private var pcmKey: (Int32, Int32, UInt32)?
    // Decoded sound not yet long enough for a sample.
    private var samplesBuffer: [Float] = []
    private var bufferStartUs: Int64 = PAFFNoPTS
    /// Channels of the decoded sound, written on the feeder's queue.
    var channelsOut: Int32 {
        channelsLock.lock()
        defer { channelsLock.unlock() }
        return channelsValue
    }
    private let channelsLock = NSLock()
    private var channelsValue: Int32 = 0

    init(info: PAFFStream, allowPassthrough: Bool, renderer: AVSampleBufferAudioRenderer, demuxer: SampleBufferDemuxer,
         onEvent: @escaping (Event, Int) -> Void) throws {
        compressed = allowPassthrough ? SampleBufferFormats.compressedAudio(info) : nil
        passthrough = compressed != nil
        if compressed == nil { decoder = try demuxer.makeDecoder(info.index) }
        super.init(stream: info.index, renderer: renderer, demuxer: demuxer, label: "audio", onEvent: onEvent)
    }

    override func reset() {
        if let decoder { paff_decoder_flush(decoder) }
        samplesBuffer.removeAll(keepingCapacity: true)
        bufferStartUs = PAFFNoPTS
    }

    override func close() {
        paff_decoder_close(decoder)
        decoder = nil
    }

    /// A fifth of a second is enough to start without a click.
    override func isPrimed(_ sample: CMSampleBuffer) -> Bool {
        endUs >= targetUs + 200_000
    }

    override func samples(_ packet: DemuxedPacket?) throws -> [CMSampleBuffer] {
        if let compressed {
            guard let packet, packet.ptsUs == PAFFNoPTS || packet.ptsUs + packet.durationUs > targetUs else { return [] }
            return packetSample(packet, compressed).map { [$0] } ?? []
        }
        guard let decoder else { return [] }
        _ = packet.map { $0.withPacket { paff_decoder_send(decoder, $0) } } ?? paff_decoder_send(decoder, nil)
        var out: [CMSampleBuffer] = []
        var sound = PAFFSound()
        while paff_decoder_sound(decoder, &sound) == PAFF_OK {
            append(sound, &out)
        }
        if packet == nil { flushBuffer(&out) }
        return out
    }

    /// Collects short frames (TrueHD has 0.8 ms ones) into samples of 20 ms
    /// and more, on a continuous clock: Matroska rounds times to 1 ms.
    private func append(_ sound: PAFFSound, _ out: inout [CMSampleBuffer]) {
        guard sound.frames > 0, sound.channels > 0, let samples = sound.samples else { return }
        let key = (sound.sample_rate, sound.channels, sound.channel_mask)
        if pcm == nil || pcmKey.map({ $0 != key }) ?? true {
            flushBuffer(&out)
            pcm = SampleBufferFormats.pcm(sampleRate: sound.sample_rate, channels: sound.channels, mask: sound.channel_mask)
            pcmKey = key
            channelsLock.lock()
            channelsValue = sound.channels
            channelsLock.unlock()
        }
        let channels = Int(sound.channels)
        let rate = Int64(sound.sample_rate)
        var start = sound.pts_us
        if bufferStartUs != PAFFNoPTS {
            let expected = bufferStartUs + Int64(samplesBuffer.count / channels) * 1_000_000 / rate
            if start == PAFFNoPTS || abs(start - expected) < 40_000 {
                start = expected
            } else {
                // A real gap or overlap in the file.
                flushBuffer(&out)
                bufferStartUs = PAFFNoPTS
            }
        }
        if start == PAFFNoPTS { start = targetUs }
        // Nothing before the target is heard.
        var skip = 0
        if start < targetUs {
            skip = min(Int(sound.frames), Int((targetUs - start) * rate / 1_000_000))
            start += Int64(skip) * 1_000_000 / rate
        }
        guard skip < Int(sound.frames) else { return }
        if bufferStartUs == PAFFNoPTS { bufferStartUs = start }
        samplesBuffer.append(contentsOf: UnsafeBufferPointer(start: samples + skip * channels,
                                                             count: (Int(sound.frames) - skip) * channels))
        if samplesBuffer.count / channels >= Int(rate / 50) { flushBuffer(&out) }
    }

    private func flushBuffer(_ out: inout [CMSampleBuffer]) {
        guard let pcm, let key = pcmKey, !samplesBuffer.isEmpty, bufferStartUs != PAFFNoPTS else { return }
        let frames = samplesBuffer.count / Int(key.1)
        let start = bufferStartUs
        guard let block = samplesBuffer.withUnsafeBytes({ SampleBufferFormats.block($0) }) else { return }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: pcm, sampleCount: frames,
            presentationTimeStamp: SampleBufferFormats.time(start), packetDescriptions: nil, sampleBufferOut: &sample
        )
        if let sample { out.append(sample) }
        samplesBuffer.removeAll(keepingCapacity: true)
        bufferStartUs = start + Int64(frames) * 1_000_000 / Int64(key.0)
    }

    private func packetSample(_ packet: DemuxedPacket, _ format: CMAudioFormatDescription) -> CMSampleBuffer? {
        guard let block = packet.data.withUnsafeBytes({ SampleBufferFormats.block($0) }) else { return nil }
        var description = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0,
                                                       mDataByteSize: UInt32(packet.data.count))
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
            presentationTimeStamp: SampleBufferFormats.time(packet.ptsUs), packetDescriptions: &description,
            sampleBufferOut: &sample
        )
        return sample
    }
}
#endif
