// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-005, 006, 008: streams of our FFmpeg demuxer as Core Media format
// descriptions, so that VideoToolbox decodes them and the system shows HDR10,
// HLG and Dolby Vision for what they are.

#if canImport(AVFoundation)
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import PACore
import PAFFmpeg
import VideoToolbox

/// How the engine plays a video stream.
enum VideoPath: Equatable {
    /// Compressed samples go to the display layer: the chip decodes.
    case hardware
    /// FFmpeg decodes, the layer gets pictures.
    case software
}

enum SampleBufferFormats {
    // MARK: Video

    /// What the chip can take: H.264 4:2:0 8 bit, HEVC 4:2:0 up to 10 bit,
    /// AV1 where there is a decoder for it. Everything else is FFmpeg's.
    static func path(_ stream: PAFFStream, hardwareAV1: Bool = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)) -> VideoPath {
        guard stream.extradata != nil, stream.extradata_size > 0 else { return .software }
        // Unknown chroma or depth: the usual 4:2:0, 8 bit.
        let chroma = stream.chroma == 0 ? 420 : stream.chroma
        let depth = stream.bit_depth == 0 ? 8 : stream.bit_depth
        switch String(cString: stream.codec) {
        case "h264": return chroma == 420 && depth == 8 ? .hardware : .software
        case "hevc": return chroma == 420 && depth <= 10 ? .hardware : .software
        case "av1": return hardwareAV1 && chroma == 420 && depth <= 10 ? .hardware : .software
        default: return .software
        }
    }

    /// Why libmpv has to show a stream (BUG-265); `nil`: the engine can. The
    /// layer takes frames as they are stored, turned or in half-frames.
    static func unshown(_ stream: PAFFStream) -> String? {
        if stream.rotation % 360 != 0 { return "rotated picture" }
        // libmpv joins only half-frames that FFmpeg has decoded: with those
        // of the chip the change of engine would win nothing.
        if stream.interlaced, path(stream) == .software { return "interlaced picture" }
        return nil
    }

    /// The Dolby Vision profile of a stream; `nil`: it is not Dolby Vision.
    static func dolbyVisionProfile(_ stream: PAFFStream) -> UInt8? {
        stream.has_dovi ? UInt8(clamping: stream.dovi_profile) : nil
    }

    /// Profile 7 has an enhancement layer Apple does not decode: it plays as
    /// profile 8.1 (`DolbyVisionConverter`), all others as they are.
    static func needsConversion(_ stream: PAFFStream) -> Bool {
        dolbyVisionProfile(stream) == 7 && String(cString: stream.codec) == "hevc"
    }

    /// Dynamic range of the film.
    static func dynamicRange(_ stream: PAFFStream) -> DynamicRange {
        let record = stream.has_dovi ? DolbyVisionConfiguration(record: withUnsafeBytes(of: stream.dovi) { Array($0) }) : nil
        let transfer: VideoTransfer
        switch stream.color_transfer {
        case 16: transfer = .pq
        case 18: transfer = .hlg
        default: transfer = .sdr
        }
        return AVDynamicRange.classify(transfer: transfer, dolbyVision: record, dolbyVisionSampleEntry: false)
    }

    /// The format description of a stream the chip decodes; `nil` when its
    /// headers are not usable (the caller decodes with FFmpeg then).
    /// `baseLayer`: a profile 7 film without its Dolby Vision, as HDR10.
    static func video(_ stream: PAFFStream, baseLayer: Bool = false) -> CMVideoFormatDescription? {
        guard let bytes = stream.extradata, stream.extradata_size > 0 else { return nil }
        let extradata = Data(bytes: bytes, count: Int(stream.extradata_size))
        var atoms: [String: Any]
        var codec: CMVideoCodecType
        switch String(cString: stream.codec) {
        case "h264":
            codec = kCMVideoCodecType_H264
            guard let record = decoderRecord(extradata, hevc: false) else { return nil }
            atoms = ["avcC": record]
        case "hevc":
            codec = kCMVideoCodecType_HEVC
            guard let record = decoderRecord(extradata, hevc: true) else { return nil }
            atoms = ["hvcC": record]
        case "av1":
            codec = kCMVideoCodecType_AV1
            atoms = ["av1C": extradata]
        default:
            return nil
        }
        let converted = needsConversion(stream)
        if converted {
            if !baseLayer { atoms["dvvC"] = DolbyVisionConfiguration.profile81(stream) }
        } else if let profile = dolbyVisionProfile(stream) {
            let record = withUnsafeBytes(of: stream.dovi) { Data($0) }
            atoms[profile > 7 ? "dvvC" : "dvcC"] = record
            // Profile 5 has no picture an ordinary HEVC decoder could show.
            if profile == 5 { codec = kCMVideoCodecType_DolbyVisionHEVC }
        }
        // The base layer of profile 7 is always HDR10, also when the file
        // does not say so.
        func color(_ code: Int32, _ hdr10: Int32) -> Int32 { converted && (code <= 0 || code == 2) ? hdr10 : code }
        var extensions = colorExtensions(primaries: color(stream.color_primaries, 9), transfer: color(stream.color_transfer, 16),
                                         matrix: color(stream.color_matrix, 9), fullRange: stream.full_range)
        extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] = atoms
        if stream.has_mastering {
            extensions[kCMFormatDescriptionExtension_MasteringDisplayColorVolume] = withUnsafeBytes(of: stream.mastering) { Data($0) }
        }
        if stream.has_light_level {
            extensions[kCMFormatDescriptionExtension_ContentLightLevelInfo] = withUnsafeBytes(of: stream.light_level) { Data($0) }
        }
        if stream.sar_num != stream.sar_den {
            extensions[kCMFormatDescriptionExtension_PixelAspectRatio] = [
                kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing: stream.sar_num,
                kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing: stream.sar_den,
            ]
        }
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: kCFAllocatorDefault, codecType: codec, width: stream.width,
                                       height: stream.height, extensions: extensions as CFDictionary, formatDescriptionOut: &format)
        return format
    }

    /// Core Media names of ISO/IEC 23091-2 code points; 2 (unspecified) and
    /// unknown ones are left out, so the system decides.
    static func colorExtensions(primaries: Int32, transfer: Int32, matrix: Int32, fullRange: Bool) -> [CFString: Any] {
        var out: [CFString: Any] = [kCMFormatDescriptionExtension_FullRangeVideo: fullRange]
        if let name = colorName(primaries, CVColorPrimariesGetStringForIntegerCodePoint) {
            out[kCMFormatDescriptionExtension_ColorPrimaries] = name
        }
        if let name = colorName(transfer, CVTransferFunctionGetStringForIntegerCodePoint) {
            out[kCMFormatDescriptionExtension_TransferFunction] = name
        }
        if let name = colorName(matrix, CVYCbCrMatrixGetStringForIntegerCodePoint) {
            out[kCMFormatDescriptionExtension_YCbCrMatrix] = name
        }
        return out
    }

    private static func colorName(_ code: Int32, _ name: (Int32) -> Unmanaged<CFString>?) -> CFString? {
        // 0 is reserved, 2 unspecified; Core Video invents names for both.
        guard code > 0, code != 2 else { return nil }
        return name(code)?.takeUnretainedValue()
    }

    /// `avcC`/`hvcC` from the extradata: as it is from MP4 and Matroska,
    /// built from the parameter sets for Annex B (MPEG-TS).
    static func decoderRecord(_ extradata: Data, hevc: Bool) -> Data? {
        let bytes = [UInt8](extradata)
        guard paff_is_annexb(bytes, Int32(bytes.count)) else {
            // An hvcC without parameter sets (they come in the stream) cannot
            // start the decoder; 23 bytes of header, the last one counts them.
            if hevc { return bytes.count > 23 && bytes[22] > 0 ? extradata : nil }
            return bytes.count >= 7 && bytes[0] == 1 ? extradata : nil
        }
        var sets: [[UInt8]] = []
        for unit in nalUnits(annexB: bytes) {
            guard let first = unit.first else { continue }
            let type = hevc ? (first >> 1) & 0x3F : first & 0x1F
            if hevc ? (32 ... 34).contains(type) : (type == 7 || type == 8) { sets.append(unit) }
        }
        guard sets.count >= (hevc ? 3 : 2) else { return nil }
        let sizes = sets.map(\.count)
        let flat = sets.flatMap { $0 }
        var format: CMFormatDescription?
        flat.withUnsafeBufferPointer { base in
            var offset = 0
            let pointers = sizes.map { size -> UnsafePointer<UInt8> in
                defer { offset += size }
                return base.baseAddress! + offset
            }
            if hevc {
                CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &format
                )
            } else {
                CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: sets.count, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &format
                )
            }
        }
        guard let format,
              let atoms = CMFormatDescriptionGetExtension(
                  format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms
              ) as? [String: Any]
        else { return nil }
        return atoms[hevc ? "hvcC" : "avcC"] as? Data
    }

    /// The NAL units of an Annex B buffer, without start codes.
    static func nalUnits(annexB bytes: [UInt8]) -> [[UInt8]] {
        var out = [UInt8](repeating: 0, count: bytes.count * 2 + 8)
        let count = Int(paff_annexb_to_lengths(bytes, Int32(bytes.count), &out, Int32(out.count)))
        var units: [[UInt8]] = []
        var at = 0
        while at + 4 <= count {
            let size = Int(out[at]) << 24 | Int(out[at + 1]) << 16 | Int(out[at + 2]) << 8 | Int(out[at + 3])
            guard size > 0, at + 4 + size <= count else { break }
            units.append(Array(out[(at + 4) ..< (at + 4 + size)]))
            at += 4 + size
        }
        return units
    }

    // MARK: Audio

    /// What happens to the sound objects of a stream (Dolby Atmos, DTS:X).
    static func objects(_ stream: PAFFStream, passthrough: Bool, channelsOut: Int32) -> SoundObjects? {
        if stream.atmos, passthrough { return .kept }
        guard stream.atmos || stream.lossless_objects else { return nil }
        let dts = String(cString: stream.codec) == "dts"
        let channels = channelsOut > 0 ? channelsOut : stream.channels
        return .lost(format: dts ? "DTS:X" : "Dolby Atmos", channels: Int(channels))
    }

    /// E-AC-3 with Dolby Atmos goes to the system as it is: it is the only
    /// way the objects survive. `nil` for every other stream — FFmpeg decodes
    /// them to PCM with all their channels.
    static func compressedAudio(_ stream: PAFFStream) -> CMAudioFormatDescription? {
        guard stream.atmos, stream.sample_rate > 0, stream.channels > 0 else { return nil }
        var basic = AudioStreamBasicDescription(
            mSampleRate: Float64(stream.sample_rate), mFormatID: kAudioFormatEnhancedAC3, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: 1536, mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(stream.channels), mBitsPerChannel: 0, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &basic, layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        return format
    }

    /// Interleaved 32-bit float PCM with named speakers.
    static func pcm(sampleRate: Int32, channels: Int32, mask: UInt32) -> CMAudioFormatDescription? {
        let frame = UInt32(channels) * 4
        var basic = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: frame,
            mFramesPerPacket: 1, mBytesPerFrame: frame, mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0
        )
        var layout = AudioChannelLayout()
        // The decoder's speaker bits are Core Audio's (paffmpeg.c).
        if mask.nonzeroBitCount == Int(channels) {
            layout.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelBitmap
            layout.mChannelBitmap = AudioChannelBitmap(rawValue: mask)
        } else {
            layout.mChannelLayoutTag = kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)
        }
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault, asbd: &basic, layoutSize: MemoryLayout<AudioChannelLayout>.size, layout: &layout,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format
        )
        return format
    }

    // MARK: Samples

    static func time(_ us: Int64) -> CMTime {
        us == PAFFNoPTS ? .invalid : CMTime(value: us, timescale: 1_000_000)
    }

    /// A block buffer that owns a copy of `data`.
    static func block(_ data: UnsafeRawBufferPointer) -> CMBlockBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count, blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil, offsetToData: 0, dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block
        ) == noErr, let block, let base = data.baseAddress,
            CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count) == noErr
        else { return nil }
        return block
    }

    /// One compressed access unit.
    static func sample(_ data: Data, format: CMFormatDescription, ptsUs: Int64, dtsUs: Int64, durationUs: Int64,
                       keyframe: Bool, hidden: Bool) -> CMSampleBuffer? {
        guard let block = data.withUnsafeBytes({ block($0) }) else { return nil }
        var timing = CMSampleTimingInfo(duration: durationUs > 0 ? time(durationUs) : .invalid,
                                        presentationTimeStamp: time(ptsUs), decodeTimeStamp: time(dtsUs))
        var size = data.count
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
            sampleBufferOut: &sample
        )
        guard let sample else { return nil }
        if !keyframe { set(kCMSampleAttachmentKey_NotSync, on: sample) }
        if hidden { set(kCMSampleAttachmentKey_DoNotDisplay, on: sample) }
        return sample
    }

    private static func set(_ key: CFString, on sample: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
              CFArrayGetCount(attachments) > 0
        else { return }
        let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(dictionary, Unmanaged.passUnretained(key).toOpaque(),
                             Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    }
}

/// `PAFF_NOPTS`: the macro does not reach Swift.
let PAFFNoPTS = Int64.min
#endif
