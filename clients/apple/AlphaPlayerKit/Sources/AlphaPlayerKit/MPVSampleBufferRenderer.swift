// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-004: mpv frames as CMSampleBuffers in an AVSampleBufferDisplayLayer,
// the only layer picture in picture accepts besides AVPlayerLayer.

#if canImport(AVFoundation) && canImport(QuartzCore)
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Libmpv
import PACore
import QuartzCore

/// Draws the video of an `MPVEngine` into an `AVSampleBufferDisplayLayer`
/// with the libmpv software renderer (`vo=libmpv`, `MPV_RENDER_API_TYPE_SW`).
///
/// While it runs, the engine's own output (the Metal layer) is idle; `stop()`
/// gives the video back to it. Picture in picture uses this: the system only
/// takes an `AVPlayerLayer` or an `AVSampleBufferDisplayLayer` into the PiP
/// window. Frames are scaled into `renderBox` (the PiP window size), so the
/// CPU cost stays small. The renderer never calls into the engine queue from
/// its own queue, so engine listeners may start and stop it.
public final class MPVSampleBufferRenderer: MPVRenderContextOwner, @unchecked Sendable {
    public let displayLayer: AVSampleBufferDisplayLayer

    private let engine: MPVEngine
    private let queue = DispatchQueue(label: "dev.projectalpha.player.mpv-render", qos: .userInteractive)
    private let onRenderQueue = DispatchSpecificKey<Bool>()
    // Render queue only.
    private var context: OpaquePointer?
    private var handle: MPVHandle?
    private var callbackBox: Unmanaged<WakeupTarget>?
    private var pool: CVPixelBufferPool?
    private var poolSize = (width: 0, height: 0)
    private var box = CGSize(width: 1280, height: 720)
    private var rendered = 0
    private var running = false

    /// `displayLayer` is created when not given; add it to a view's layer.
    public init(engine: MPVEngine, displayLayer: AVSampleBufferDisplayLayer = AVSampleBufferDisplayLayer()) {
        self.engine = engine
        self.displayLayer = displayLayer
        displayLayer.videoGravity = .resizeAspect
        queue.setSpecific(key: onRenderQueue, value: true)
    }

    deinit {
        stop()
    }

    /// Frames drawn since `start()`; for tests and the stats overlay.
    public var framesRendered: Int {
        renderSync { rendered }
    }

    public var isRunning: Bool {
        renderSync { running }
    }

    /// Runs `body` on the render queue; inline if already there.
    private func renderSync<T>(_ body: () -> T) -> T {
        DispatchQueue.getSpecific(key: onRenderQueue) == true ? body() : queue.sync(execute: body)
    }

    /// Largest frame size in pixels; frames keep the video's aspect ratio.
    /// Picture in picture sets it to the size of its window.
    public var renderBox: CGSize {
        get { renderSync { box } }
        set {
            let size = CGSize(width: max(newValue.width, 16), height: max(newValue.height, 16))
            queue.async { self.box = size }
        }
    }

    /// Creates the render context and moves the video to it. Throws
    /// `EngineError.Closed` after the engine closed.
    public func start() throws {
        if isRunning { return }
        // Lock order is always engine queue, then render queue (as in close).
        let created = engine.attachRenderContext(self) { mpv in renderSync { createContext(mpv) } }
        guard let created else { throw EngineError.Closed }
        if created < 0 {
            throw EngineError.Internal(details: "mpv_render_context_create: \(MPVHandle.describe(created))")
        }
        let code = engine.setSampleBufferOutput(true)
        if code < 0 {
            releaseRenderContext()
            throw EngineError.Internal(details: "vo=libmpv: \(MPVHandle.describe(code))")
        }
    }

    /// Gives the video back to the engine's own output and frees the
    /// context. Safe to call more than once.
    public func stop() {
        guard isRunning else { return }
        // The output first, so no video output uses the context when it is freed.
        engine.setSampleBufferOutput(false)
        releaseRenderContext()
        engine.detachRenderContext(self)
    }

    // MARK: - Render queue

    /// Render queue.
    private func createContext(_ mpv: MPVHandle) -> Int32 {
        let api = strdup("sw")
        defer { free(api) }
        var params = [
            mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: UnsafeMutableRawPointer(api)),
            mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
        ]
        var created: OpaquePointer?
        let code = params.withUnsafeMutableBufferPointer { mpv_render_context_create(&created, mpv.raw, $0.baseAddress) }
        guard code >= 0, let created else { return code < 0 ? code : -1 }
        context = created
        handle = mpv
        rendered = 0
        running = true
        let wakeup = WakeupTarget { [weak self] in
            self?.queue.async { [weak self] in self?.renderIfNeeded() }
        }
        let box = Unmanaged.passRetained(wakeup)
        callbackBox = box
        mpv_render_context_set_update_callback(created, { context in
            guard let context else { return }
            Unmanaged<WakeupTarget>.fromOpaque(context).takeUnretainedValue().fire()
        }, box.toOpaque())
        return 0
    }

    func releaseRenderContext() {
        renderSync {
            guard let context else { return }
            mpv_render_context_set_update_callback(context, nil, nil)
            mpv_render_context_free(context)
            self.context = nil
            handle = nil
            callbackBox?.release()
            callbackBox = nil
            pool = nil
            running = false
        }
    }

    private func renderIfNeeded() {
        guard let context else { return }
        let flags = mpv_render_context_update(context)
        guard flags & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0 else { return }
        let size = frameSize()
        guard let buffer = pixelBuffer(width: size.width, height: size.height) else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = CVPixelBufferGetBaseAddress(buffer)
        var stride = CVPixelBufferGetBytesPerRow(buffer)
        var dimensions: [Int32] = [Int32(size.width), Int32(size.height)]
        let format = strdup("bgr0")
        let code: Int32 = dimensions.withUnsafeMutableBufferPointer { dims in
            withUnsafeMutablePointer(to: &stride) { stridePointer in
                var params = [
                    mpv_render_param(type: MPV_RENDER_PARAM_SW_SIZE, data: UnsafeMutableRawPointer(dims.baseAddress)),
                    mpv_render_param(type: MPV_RENDER_PARAM_SW_FORMAT, data: UnsafeMutableRawPointer(format)),
                    mpv_render_param(type: MPV_RENDER_PARAM_SW_STRIDE, data: UnsafeMutableRawPointer(stridePointer)),
                    mpv_render_param(type: MPV_RENDER_PARAM_SW_POINTER, data: base),
                    mpv_render_param(type: MPV_RENDER_PARAM_INVALID, data: nil),
                ]
                return params.withUnsafeMutableBufferPointer { mpv_render_context_render(context, $0.baseAddress) }
            }
        }
        free(format)
        if code >= 0, let base {
            Self.makeOpaque(base, rows: size.height, width: size.width, stride: stride)
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        guard code >= 0, let sample = sampleBuffer(buffer) else { return }
        rendered += 1
        let layer = displayLayer
        DispatchQueue.main.async {
            if layer.status == .failed { layer.flush() }
            if #available(iOS 17.0, tvOS 17.0, macOS 14.0, *) {
                layer.sampleBufferRenderer.enqueue(sample)
            } else {
                layer.enqueue(sample)
            }
        }
    }

    /// The `0` byte of `bgr0` is undefined; the layer would read it as alpha.
    private static func makeOpaque(_ base: UnsafeMutableRawPointer, rows: Int, width: Int, stride: Int) {
        for row in 0 ..< rows {
            let line = (base + row * stride).bindMemory(to: UInt32.self, capacity: width)
            for x in 0 ..< width {
                line[x] |= 0xFF00_0000
            }
        }
    }

    /// The video's display size fitted into `box`, even numbers.
    private func frameSize() -> (width: Int, height: Int) {
        var width = Double(handle?.int("dwidth") ?? 0)
        var height = Double(handle?.int("dheight") ?? 0)
        if width <= 0 || height <= 0 {
            width = 16
            height = 9
        }
        let scale = min(Double(box.width) / width, Double(box.height) / height)
        let fitted = (width: Int(width * scale) & ~1, height: Int(height * scale) & ~1)
        return (max(fitted.width, 16), max(fitted.height, 16))
    }

    private func pixelBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        if pool == nil || poolSize.width != width || poolSize.height != height {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: width,
                kCVPixelBufferHeightKey: height,
                kCVPixelBufferBytesPerRowAlignmentKey: 64,
                kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            ]
            var created: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &created)
            pool = created
            poolSize = (width, height)
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        return buffer
    }

    private func sampleBuffer(_ buffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format)
        guard let format else { return nil }
        // Shown at once: mpv already paced the frame.
        let now = displayLayer.controlTimebase.map { CMTimebaseGetTime($0) } ?? CMClockGetTime(CMClockGetHostTimeClock())
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: now, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: buffer,
            formatDescription: format,
            sampleTiming: &timing,
            sampleBufferOut: &sample
        )
        guard let sample else { return nil }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sample
    }
}
#endif
