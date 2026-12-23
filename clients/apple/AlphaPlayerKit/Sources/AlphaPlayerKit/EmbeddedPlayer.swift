// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-014: our own engine under the interface of the Flutter app. The
// app keeps its one player screen, Now Playing and the audio commands; here
// are only the film, its view and picture in picture.

#if canImport(AVKit) && canImport(MediaPlayer) && !os(tvOS)
import AVFoundation
import Foundation
import PACore
#if canImport(UIKit)
import UIKit

public typealias EmbeddedPlayerView = UIView
#else
import AppKit

public typealias EmbeddedPlayerView = NSView
#endif

/// One film for an interface that talks in messages. Main thread only.
///
/// `send` gets, on the main thread and never after `close()`:
/// - `["type": "position", "position_ms", "buffered_ms"]` while it plays;
/// - `["type": "state", "state": JSON]` after every other event (the
///   `EngineState` of the core);
/// - `["type": "opened", "stats": JSON object, "chapters": [...]]` once the
///   film is open;
/// - `["type": "subtitle", "text": String or nil]`: plain text, drawn by the
///   app. ASS, PGS and VobSub are drawn into the film.
///
/// Each has the `film` of the `open` it belongs to: a message of the film
/// before may still be on its way when the next one is opened.
public final class EmbeddedPlayer {
    public let engine: SampleBufferEngine
    /// Black, and the film in it where `place` puts it; the film may be
    /// larger (zoom) and is cut.
    public let view: EmbeddedPlayerView
    /// `nil` where the app has a mini window of its own (macOS).
    public let pictureInPicture: PictureInPicture?

    private let picture: SampleBufferVideoView
    private let hub = EngineEventHub()
    private var send: (([String: Any]) -> Void)?
    private let log: ((String) -> Void)?
    private let film = FilmNumber()

    public init(muted: Bool = false, pictureInPicture: Bool = false, log: ((String) -> Void)? = nil, send: @escaping ([String: Any]) -> Void) {
        // The proxy of the app runs in its own copy of the core, so no URL
        // can belong to this one.
        let engine = SampleBufferEngine(configuration: SampleBufferEngineConfiguration(muted: muted, resolver: .disabled, log: log))
        self.engine = engine
        self.send = send
        self.log = log
        picture = SampleBufferVideoView(engine: engine)
        view = EmbeddedHostView(frame: .zero)
        #if !canImport(UIKit)
        // On the way to full screen or the mini window the film grows with
        // the window at once, not a moment later, when the app has placed it.
        picture.autoresizingMask = [.width, .height]
        #endif
        view.addSubview(picture)
        self.pictureInPicture = !pictureInPicture ? nil : PictureInPicture(engine: engine) { command in
            // The app sees the change as an event and tells the system.
            switch command {
            case .play: try? engine.play()
            case .pause: try? engine.pause()
            case let .skip(seconds):
                let target = Double(engine.state().positionMs) + seconds * 1000
                try? engine.seek(positionMs: UInt64(max(0, target)))
            default: break
            }
        }
        engine.setListener(listener: hub)
        // Not through `self`, which must not end on the engine queue.
        hub.add { [weak self, number = film] event, state in
            if case .loading = event { number.current = number.asked }
            let film = number.current
            DispatchQueue.main.async { [weak self] in self?.receive(event, state, film) }
        }
        engine.setSubtitleTextHandler { [weak self, number = film] text in
            let film = number.current
            DispatchQueue.main.async { [weak self] in
                self?.send?(["type": "subtitle", "film": film, "text": text.map { $0 as Any } ?? NSNull()])
            }
        }
    }

    private func receive(_ event: EngineEvent, _ state: EngineState, _ film: Int) {
        guard let send else { return }
        pictureInPicture?.update(event: event, state: state)
        switch event {
        case let .position(position, buffered):
            send(["type": "position", "film": film, "position_ms": position, "buffered_ms": buffered])
        case .loaded:
            // First what the film is: the state makes the app look at it.
            send([
                "type": "opened",
                "film": film,
                "stats": (try? engine.stats().jsonObject) ?? [:],
                "chapters": engine.chapters.map { chapter -> [String: Any] in
                    var map: [String: Any] = ["start_ms": chapter.startMs]
                    map["end_ms"] = chapter.endMs
                    map["title"] = chapter.title
                    return map
                },
            ])
            fallthrough
        default:
            send(["type": "state", "film": film, "state": engineStateToJson(state: state)])
        }
    }

    /// Runs a command of the app; the answer goes back to it. `nil` when the
    /// command is unknown.
    public func handle(_ method: String, _ args: [String: Any]) throws -> Any?? {
        func number(_ key: String) throws -> Double {
            guard let value = (args[key] as? NSNumber)?.doubleValue, value.isFinite else {
                throw EngineError.InvalidArgument(details: "\(method): no \(key)")
            }
            return value
        }
        func text(_ key: String) throws -> String {
            guard let value = args[key] as? String, !value.isEmpty else {
                throw EngineError.InvalidArgument(details: "\(method): no \(key)")
            }
            return value
        }
        switch method {
        case "open":
            let uri = try text("uri")
            try choose(AppleEngines.facts(args["facts"], uri: uri))
            film.asked = (args["film"] as? NSNumber)?.intValue ?? 0
            try engine.openMedia(request: OpenRequest(
                items: [MediaSource(uri: uri, title: nil)], index: 0,
                startPositionMs: UInt64(max(0, number("start_ms"))), play: args["play"] as? Bool ?? true
            ))
        case "play": try engine.play()
        case "pause": try engine.pause()
        case "seek": try engine.seek(positionMs: UInt64(max(0, number("position_ms"))))
        case "setRate": try engine.setRate(rate: number("rate"))
        case "setVolume": try engine.setVolume(volume: number("volume"))
        case "setRepeat": try engine.setRepeat(repeat: args["one"] as? Bool == true ? .one : .off)
        case "setAudioTrack": try engine.setAudioTrack(id: args["track"] as? String)
        case "setSubtitleTrack": try engine.setSubtitleTrack(id: args["track"] as? String)
        case "addSubtitle":
            if args["select"] as? Bool == true {
                try engine.addExternalSubtitle(uri: text("uri"), title: args["title"] as? String)
            } else {
                try engine.addSidecarSubtitle(uri: text("uri"), title: text("title"), language: args["language"] as? String)
            }
        case "setSubtitleDelay": engine.setSubtitleDelay(milliseconds: Int64(try number("delay_ms")))
        case "stats": return .some(try engine.stats().jsonObject)
        default: return nil
        }
        return .some(nil)
    }

    /// The rules of the core (PLAY-APL-011) say whether this film is for our
    /// engine. The app asks here only with its switch on, and has libmpv for
    /// what is refused.
    private func choose(_ facts: AppleMediaFacts) throws {
        let choice = AppleEngines.choose(facts, hosted: [.videoToolbox, .mpv], ownEngine: true)
        log?("choice: \(choice.reason), \(choice.details)")
        guard choice.engines.first == .videoToolbox else {
            throw EngineError.Unsupported(details: "\(choice.reason)")
        }
    }

    /// Puts the film at `rect`, in points from the top left corner of `view`.
    /// `fit`: `contain`, `cover` or `fill`.
    public func place(_ rect: CGRect, fit: String) {
        let gravity: AVLayerVideoGravity
        switch fit {
        case "cover": gravity = .resizeAspectFill
        case "fill": gravity = .resize
        default: gravity = .resizeAspect
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if engine.displayLayer.videoGravity != gravity { engine.displayLayer.videoGravity = gravity }
        if !rect.isEmpty { picture.frame = rect }
        CATransaction.commit()
    }

    /// Stops everything. Nothing is sent from here on, not even what was on
    /// its way: the interface may be gone already (BUG-253).
    public func close() {
        guard send != nil else { return }
        send = nil
        pictureInPicture?.onWillStart = nil
        pictureInPicture?.onActiveChanged = nil
        pictureInPicture?.onRestore = nil
        pictureInPicture?.onFailure = nil
        pictureInPicture?.stop()
        try? engine.closeEngine()
        picture.attach(nil)
        view.removeFromSuperview()
    }

    deinit { try? engine.closeEngine() }
}

/// Which film the events of the engine are about.
private final class FilmNumber: @unchecked Sendable {
    /// Of the last `open`. Main thread; the engine queue reads it while `open`
    /// waits for that queue.
    var asked = 0
    /// Of the event being sent. Engine queue only.
    var current = 0
}

/// Black behind the film, which it cuts at its edges. Never in the way of a
/// touch or a click: those are the app's.
private final class EmbeddedHostView: EmbeddedPlayerView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        #if canImport(UIKit)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backgroundColor = .black
        clipsToBounds = true
        isUserInteractionEnabled = false
        #else
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.backgroundColor = CGColor(gray: 0, alpha: 1)
        layer?.masksToBounds = true
        #endif
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }

    #if !canImport(UIKit)
    /// As the app counts: from the top.
    override var isFlipped: Bool { true }

    override func hitTest(_: NSPoint) -> NSView? { nil }
    #endif
}
#endif
