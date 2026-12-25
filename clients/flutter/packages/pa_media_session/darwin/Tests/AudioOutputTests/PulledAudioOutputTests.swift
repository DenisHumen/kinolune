// SPDX-License-Identifier: MPL-2.0
import AVFoundation
import XCTest

@testable import AudioOutput

/// What the C functions below see through the output pointer.
private final class Tone {
    var level: Float = 0.25
    var pulled = 0
    var released = 0
}

private func theTone(_ output: UnsafeMutableRawPointer) -> Tone {
    Unmanaged<Tone>.fromOpaque(output).takeUnretainedValue()
}

private let pull: PullFunction = { output, out, frames in
    let tone = theTone(output)
    tone.pulled += Int(frames)
    // Left at the level, right at its negative.
    for i in 0..<Int(frames) {
        out[2 * i] = tone.level
        out[2 * i + 1] = -tone.level
    }
    return tone.level == 0 ? 0 : frames
}

// Not `release`: inside a test case that is the method of NSObject.
private let giveBack: ReleaseFunction = { theTone($0).released += 1 }

final class PulledAudioOutputTests: XCTestCase {
    private let source = Tone()

    /// An output that renders into memory.
    private func offline() throws -> PulledAudioOutput {
        let output = try PulledAudioOutput(
            source: PulledSource(
                output: Unmanaged.passUnretained(source).toOpaque(),
                pull: pull,
                release: giveBack
            ),
            sampleRate: 48_000,
            channels: 2
        )
        let format = try XCTUnwrap(
            AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        try output.engine.enableManualRenderingMode(
            .offline, format: format, maximumFrameCount: 1024)
        return output
    }

    /// The last frame (left, right) after a quarter of a second.
    private func settled(_ output: PulledAudioOutput) throws -> (Float, Float) {
        let buffer = try XCTUnwrap(
            AVAudioPCMBuffer(
                pcmFormat: output.engine.manualRenderingFormat, frameCapacity: 1024))
        for _ in 0..<12 {
            XCTAssertEqual(try output.engine.renderOffline(1024, to: buffer), .success)
        }
        let data = try XCTUnwrap(buffer.floatChannelData)
        return (data[0][1023], data[1][1023])
    }

    func testTheFramesArriveUnchanged() throws {
        let output = try offline()
        try output.start()
        let (left, right) = try settled(output)
        XCTAssertEqual(left, 0.25, accuracy: 1e-4)
        XCTAssertEqual(right, -0.25, accuracy: 1e-4)
        XCTAssertGreaterThanOrEqual(source.pulled, 12 * 1024)
    }

    func testNothingIsPulledWhileStopped() throws {
        let output = try offline()
        try output.start()
        XCTAssertTrue(output.wanted)
        output.stop()
        XCTAssertFalse(output.wanted)
        XCTAssertFalse(output.engine.isRunning)
        // A changed device does not start what Dart has paused.
        output.recover(fresh: false)
        XCTAssertFalse(output.engine.isRunning)
        try output.start()
        XCTAssertTrue(output.engine.isRunning)
    }

    func testTheGraphStartsAgainAfterTheSystemStoppedIt() throws {
        let output = try offline()
        try output.start()
        output.engine.stop()
        output.recover(fresh: false)
        XCTAssertTrue(output.engine.isRunning)
        XCTAssertTrue(output.wanted)
    }

    func testTheEqualizerIsOffUntilItIsSet() throws {
        let output = try offline()
        XCTAssertTrue(output.equalizer.bypass)
        XCTAssertTrue(output.limiter.bypass)
        output.equalize(
            EqualizerSettings(
                frequencies: [31, 62], gains: [6, 0], preamp: -2, limited: true))
        XCTAssertFalse(output.equalizer.bypass)
        XCTAssertFalse(output.limiter.bypass)
        XCTAssertEqual(output.equalizer.globalGain, -2)
        XCTAssertEqual(output.equalizer.bands[0].gain, 6)
        XCTAssertEqual(output.equalizer.bands[0].frequency, 31)
        XCTAssertFalse(output.equalizer.bands[0].bypass)
        XCTAssertTrue(output.equalizer.bands[1].bypass)
        XCTAssertTrue(output.equalizer.bands[9].bypass)
        output.equalize(.off)
        XCTAssertTrue(output.equalizer.bypass)
    }

    func testThePreampChangesTheLevel() throws {
        let output = try offline()
        output.equalize(EqualizerSettings(preamp: -6))
        try output.start()
        let (left, _) = try settled(output)
        XCTAssertEqual(left, 0.25 * pow(10, -6 / 20), accuracy: 5e-3)
    }

    func testTheOutputIsGivenBackOnce() throws {
        try autoreleasepool {
            let output = try offline()
            try output.start()
            _ = try settled(output)
            output.stop()
            XCTAssertEqual(source.released, 0)
        }
        XCTAssertEqual(source.released, 1)
    }

    func testTheDeviceRateIsUsable() {
        XCTAssertTrue((8_000...192_000).contains(PulledAudioOutput.deviceSampleRate()))
    }
}
