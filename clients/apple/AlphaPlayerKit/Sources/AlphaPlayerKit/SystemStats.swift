// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-011: what the statistics of the engines take from the system: the
// display, the sound output and the frames the renderer dropped.

#if canImport(AVFoundation)
import AVFoundation
import PACore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The display the film is on. Screens are read on the main thread only, the
/// statistics on any: they get the last reading and ask for a new one, so the
/// first statistics of the app come without it.
final class DisplayOutput: @unchecked Sendable {
    struct Mode: Equatable {
        var width: UInt32
        var height: UInt32
        var fps: Double
    }

    static let shared = DisplayOutput()

    private let lock = NSLock()
    private var mode: Mode?

    func current() -> Mode? {
        DispatchQueue.main.async { [self] in
            let read = Self.read()
            lock.withLock { mode = read }
        }
        return lock.withLock { mode }
    }

    @MainActor private static func read() -> Mode? {
        #if canImport(UIKit)
        let screen = UIScreen.main
        let size = screen.nativeBounds.size, fps = screen.maximumFramesPerSecond
        #else
        // With several displays the window decides, which engines do not know.
        guard NSScreen.screens.count == 1, let screen = NSScreen.screens.first else { return nil }
        let size = screen.convertRectToBacking(screen.frame).size, fps = screen.maximumFramesPerSecond
        #endif
        guard size.width >= 1, size.height >= 1, fps > 0 else { return nil }
        // `nativeBounds` is always portrait on iPhone and iPad.
        return Mode(width: UInt32(max(size.width, size.height)), height: UInt32(min(size.width, size.height)),
                    fps: Double(fps))
    }
}

/// Frames the renderer dropped since the item was opened. The system counts
/// for the life of the renderer and answers later: the statistics show the
/// last answer.
final class DroppedFrames: @unchecked Sendable {
    private let lock = NSLock()
    private var item = 0
    private var seen: UInt64 = 0
    private var total: UInt64 = 0
    /// The current item has a reading of its own.
    private var counted = false

    /// A file is being opened: what the renderer dropped before, also while
    /// nobody read the statistics, is not of this file.
    func begin(item: Int, of layer: AVSampleBufferDisplayLayer) {
        if #available(iOS 17.4, tvOS 17.4, macOS 14.4, *) {
            layer.sampleBufferRenderer.loadVideoPerformanceMetrics { [weak self] metrics in
                guard let metrics else { return }
                self?.begin(item: item, at: UInt64(max(metrics.numberOfDroppedFrames, 0)))
            }
        }
    }

    func begin(item: Int, at reading: UInt64) {
        lock.withLock {
            enter(item)
            if item == self.item, !counted { seen = reading }
        }
    }

    /// `item` changes with every opened file.
    func count(of layer: AVSampleBufferDisplayLayer, item: Int) -> UInt64 {
        if #available(iOS 17.4, tvOS 17.4, macOS 14.4, *) {
            layer.sampleBufferRenderer.loadVideoPerformanceMetrics { [weak self] metrics in
                guard let metrics else { return }
                self?.add(UInt64(max(metrics.numberOfDroppedFrames, 0)), item: item)
            }
        }
        return count(item: item)
    }

    func count(item: Int) -> UInt64 {
        lock.withLock {
            enter(item)
            return total
        }
    }

    /// A reading of the system's counter, which may have started again.
    func add(_ reading: UInt64, item: Int) {
        lock.withLock {
            // A late answer for the file before: only the counter moves on.
            let late = item < self.item
            enter(item)
            if !late {
                total += reading >= seen ? reading - seen : reading
                counted = true
            }
            seen = reading
        }
    }

    private func enter(_ item: Int) {
        guard item > self.item else { return }
        self.item = item
        total = 0
        counted = false
    }
}

extension PlaybackStats {
    /// Adds what is the same for every engine that shows a picture. HDR on a
    /// display without HDR goes out in SDR, whatever the engine sent.
    func withDisplay(systemToneMaps: Bool) -> PlaybackStats {
        var stats = self
        guard stats.videoCodec != nil else { return stats }
        if let mode = DisplayOutput.shared.current() {
            stats.outputWidth = mode.width
            stats.outputHeight = mode.height
            stats.outputFps = mode.fps
        }
        if systemToneMaps {
            stats.outputRange = VideoStreamFacts.systemOutput(
                stats.dynamicRange, displayShowsHDR: AVPlayer.eligibleForHDRPlayback
            ) ?? stats.outputRange
        }
        return stats
    }
}

/// What the headers of a video track say.
enum VideoFormatFacts {
    struct Facts {
        var profile: String?
        var bitDepth: UInt8?
        var maxCLL: UInt32?
        var maxFALL: UInt32?
    }

    static func read(_ format: CMFormatDescription, codec: String?) -> Facts {
        let atoms = CMFormatDescriptionGetExtension(
            format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms
        ) as? [String: Any]
        let record = (atoms?["hvcC"] as? Data) ?? (atoms?["avcC"] as? Data)
        let box = VideoStreamFacts.configuration(codec: codec, record: record.map { [UInt8]($0) } ?? [])
        let bits = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? NSNumber
        let light = CMFormatDescriptionGetExtension(
            format, extensionKey: kCMFormatDescriptionExtension_ContentLightLevelInfo
        ) as? Data
        let levels = VideoStreamFacts.lightLevel(light.map { [UInt8]($0) } ?? [])
        return Facts(profile: box.profile, bitDepth: box.bitDepth ?? bits.flatMap { UInt8(exactly: $0.intValue) },
                     maxCLL: levels.maxCLL, maxFALL: levels.maxFALL)
    }

    /// Channels of the sound output; macOS does not say.
    static var outputChannels: UInt32? {
        #if os(iOS) || os(tvOS)
        let channels = AVAudioSession.sharedInstance().outputNumberOfChannels
        return channels > 0 ? UInt32(channels) : nil
        #else
        return nil
        #endif
    }
}
#endif
