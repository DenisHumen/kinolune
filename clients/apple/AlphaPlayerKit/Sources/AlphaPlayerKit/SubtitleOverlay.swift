// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-010: subtitles that are drawn rather than shown as text, over the
// picture of `SampleBufferEngine`: ASS through the libass of our libmpv, PGS
// and VobSub through FFmpeg. They look as in mpv, which desktop uses.

#if canImport(AVFoundation)
import Foundation
import PAFFmpeg
import QuartzCore

/// One drawn picture: `rect` in the pixels of `canvas`, which lies over the
/// film.
struct SubtitlePicture {
    var image: CGImage
    var rect: CGRect
    var canvas: CGSize
    /// The canvas has the shape of the film (ASS, VobSub). Otherwise it keeps
    /// its own: Blu-ray subtitles of a film without its black bars.
    var fills: Bool

    /// Where it goes when the film is shown in `film`, y down.
    func frame(in film: CGRect) -> CGRect {
        guard canvas.width > 0, canvas.height > 0 else { return .zero }
        let y = film.height / canvas.height
        let x = fills ? film.width / canvas.width : y
        let left = film.midX - canvas.width * x / 2
        return CGRect(x: left + rect.minX * x, y: film.minY + rect.minY * y, width: rect.width * x, height: rect.height * y)
    }

    /// Takes over the pixels of `raw`; `nil` for an empty picture.
    init?(_ raw: PAFFSubtitlePicture, canvas: CGSize, fills: Bool) {
        guard let pixels = raw.bgra else { return nil }
        let row = Int(raw.width) * 4
        guard let provider = CGDataProvider(dataInfo: nil, data: pixels, size: row * Int(raw.height), releaseData: { _, data, _ in
            paff_free(UnsafeMutableRawPointer(mutating: data))
        }) else {
            paff_free(pixels)
            return nil
        }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue).union(.byteOrder32Little)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: Int(raw.width), height: Int(raw.height), bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: row, space: space, bitmapInfo: info, provider: provider, decode: nil,
                                  shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        self.image = image
        rect = CGRect(x: Int(raw.x), y: Int(raw.y), width: Int(raw.width), height: Int(raw.height))
        self.canvas = canvas
        self.fills = fills
    }
}

enum SubtitleChange {
    /// What is shown stays.
    case same
    case show(SubtitlePicture?)
}

/// Draws one subtitle track. Used on the queue of the overlay only.
protocol SubtitlePainter: AnyObject {
    /// The picture for `atUs`, for a film shown with `size` pixels.
    func draw(atUs: Int64, size: CGSize) -> SubtitleChange
}

/// ASS and SSA, embedded or from a file.
final class StyledPainter: SubtitlePainter {
    private let styled: OpaquePointer
    private let video: CGSize
    private let source: (demuxer: SampleBufferDemuxer, stream: Int32)?
    private var next = 0

    /// `script`: the header of the stream, or a whole file. `video`: the
    /// stored size of the film.
    init?(script: Data, video: CGSize, bt709: Bool, demuxer: SampleBufferDemuxer?, stream: Int32?, systemFonts: Bool = true) {
        let opened = script.withUnsafeBytes { paff_styled_open($0.bindMemory(to: UInt8.self).baseAddress, Int32($0.count)) }
        guard let opened else { return nil }
        styled = opened
        self.video = video
        source = demuxer.flatMap { demuxer in stream.map { (demuxer, $0) } }
        paff_styled_bt709(styled, bt709)
        paff_styled_system_fonts(styled, systemFonts)
        demuxer?.withFonts { name, data, size in paff_styled_add_font(opened, name, data, size) }
    }

    deinit {
        paff_styled_close(styled)
    }

    func draw(atUs: Int64, size: CGSize) -> SubtitleChange {
        if let source {
            let new = source.demuxer.subtitlePackets(source.stream, from: next, untilUs: .max)
            next = new.next
            for packet in new.packets {
                packet.withPacket { paff_styled_add(styled, $0.pointee.data, $0.pointee.size, packet.ptsUs, packet.durationUs) }
            }
        }
        var raw = PAFFSubtitlePicture()
        guard paff_styled_picture(styled, atUs, Int32(size.width), Int32(size.height), Int32(video.width), Int32(video.height),
                                  &raw) == PAFF_OK
        else { return .same }
        return .show(SubtitlePicture(raw, canvas: size, fills: true))
    }
}

/// PGS, VobSub and DVB.
final class PicturePainter: SubtitlePainter {
    private struct Event {
        var startUs: Int64
        /// `nil`: until the next one.
        var endUs: Int64?
        var picture: SubtitlePicture?
    }

    private let decoder: OpaquePointer
    private let demuxer: SampleBufferDemuxer
    private let stream: Int32
    private let video: CGSize
    private let keepsShape: Bool
    private var next = 0
    private var serial: Int?
    private var events: [Event] = []
    private var readUs: Int64 = 0
    private var shownUs: Int64?

    init(info: PAFFStream, video: CGSize, demuxer: SampleBufferDemuxer) throws {
        decoder = try demuxer.makeDecoder(info.index)
        self.demuxer = demuxer
        stream = info.index
        self.video = video
        keepsShape = String(cString: info.codec) == "hdmv_pgs_subtitle"
    }

    deinit {
        paff_decoder_close(decoder)
    }

    func draw(atUs: Int64, size _: CGSize) -> SubtitleChange {
        read(atUs)
        let event = events.last { $0.startUs <= atUs }.flatMap { event in
            event.picture != nil && atUs < event.endUs ?? .max ? event : nil
        }
        guard event?.startUs != shownUs else { return .same }
        shownUs = event?.startUs
        return .show(event?.picture)
    }

    private func read(_ atUs: Int64) {
        let untilUs = atUs + 1_000_000
        let new = demuxer.subtitlePackets(stream, from: next, untilUs: untilUs)
        next = new.next
        if new.serial != serial {
            serial = new.serial
            paff_decoder_flush(decoder)
            // After a short jump, or another audio track, the pictures known
            // stay: the running one may be older than where reading began.
            if let first = events.first, !(first.startUs ... readUs).contains(atUs) { events = [] }
            readUs = 0
        }
        readUs = max(readUs, untilUs)
        for packet in new.packets { decode(packet) }
        while events.count > 16, events[1].startUs < atUs - 10_000_000 { events.removeFirst() }
    }

    private func decode(_ packet: DemuxedPacket) {
        var raw = PAFFSubtitlePicture()
        guard packet.withPacket({ paff_decoder_subtitle_picture(decoder, $0, &raw) }) == PAFF_OK else { return }
        let named = CGSize(width: Int(raw.canvas_width), height: Int(raw.canvas_height))
        // A VobSub without its index does not say its size.
        let canvas = named.width > 0 && named.height > 0 ? named : video
        let event = Event(startUs: raw.start_us, endUs: raw.end_us == PAFFNoPTS ? nil : raw.end_us,
                          picture: SubtitlePicture(raw, canvas: canvas, fills: !keepsShape))
        events.removeAll { $0.startUs == event.startUs }
        events.insert(event, at: events.firstIndex { $0.startUs > event.startUs } ?? events.count)
    }
}

/// The layer over the film and the queue its pictures are drawn on.
final class SubtitleOverlay: @unchecked Sendable {
    /// Goes over the display layer; the view lays it out.
    let layer = CALayer()

    private let queue = DispatchQueue(label: "dev.projectalpha.player.subtitles", qos: .userInitiated)
    private let lock = NSLock()
    // Guarded by `lock`.
    private var painter: SubtitlePainter?
    private var wantedUs: Int64?
    private var drawing = false
    private var pixels = CGSize.zero
    // Main thread.
    private let pictureLayer = CALayer()
    private var bounds = CGRect.zero
    private var scale: CGFloat = 1
    private var bottomUp = false
    private var filmSize = CGSize.zero
    private(set) var shown: SubtitlePicture?

    init() {
        layer.masksToBounds = true
        pictureLayer.contentsGravity = .resize
        layer.addSublayer(pictureLayer)
    }

    /// Another track, or none: what the old one showed goes away.
    func use(_ painter: SubtitlePainter?) {
        lock.lock()
        let had = self.painter != nil
        self.painter = painter
        wantedUs = nil
        lock.unlock()
        if had { DispatchQueue.main.async { [self] in apply(nil, from: nil) } }
    }

    /// Shows the subtitles of `atUs`. Skips a time that is over before the
    /// one before it is drawn.
    func update(atUs: Int64) {
        lock.lock()
        defer { lock.unlock() }
        guard painter != nil else { return }
        wantedUs = atUs
        guard !drawing else { return }
        drawing = true
        queue.async { [self] in drawWanted() }
    }

    private func drawWanted() {
        while true {
            lock.lock()
            guard let painter, let atUs = wantedUs else {
                drawing = false
                lock.unlock()
                return
            }
            wantedUs = nil
            let size = pixels
            lock.unlock()
            if case let .show(picture) = painter.draw(atUs: atUs, size: size) {
                DispatchQueue.main.async { [self] in apply(picture, from: painter) }
            }
        }
    }

    // MARK: Main thread

    /// The size the film is shown at, with its pixel shape.
    func setFilm(_ size: CGSize) {
        filmSize = size
        layOut()
    }

    /// `bottomUp`: the y axis of the parent layer (macOS).
    func layOut(in bounds: CGRect, scale: CGFloat, bottomUp: Bool) {
        self.bounds = bounds
        self.scale = scale
        self.bottomUp = bottomUp
        layOut()
    }

    /// The film in the layer, as `resizeAspect` puts it.
    private var film: CGRect {
        guard filmSize.width > 0, filmSize.height > 0 else { return CGRect(origin: .zero, size: bounds.size) }
        let fit = min(bounds.width / filmSize.width, bounds.height / filmSize.height)
        let size = CGSize(width: filmSize.width * fit, height: filmSize.height * fit)
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    private func layOut() {
        let film = film
        // Text is sharp enough at this size on any screen, and a 4K one would
        // cost four times as much for every frame of an animated sign.
        let most = 2560 / max(film.width * scale, film.height * scale, 1)
        let factor = scale * min(1, most)
        lock.lock()
        pixels = CGSize(width: (film.width * factor).rounded(), height: (film.height * factor).rounded())
        lock.unlock()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = bounds
        place()
        CATransaction.commit()
    }

    private func place() {
        guard let shown else { return }
        var frame = shown.frame(in: film)
        if bottomUp { frame.origin.y = bounds.height - frame.maxY }
        pictureLayer.frame = frame
    }

    private func apply(_ picture: SubtitlePicture?, from painter: SubtitlePainter?) {
        lock.lock()
        let current = painter === self.painter || painter == nil
        lock.unlock()
        guard current else { return }
        shown = picture
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictureLayer.contents = picture?.image
        place()
        CATransaction.commit()
    }
}
#endif
