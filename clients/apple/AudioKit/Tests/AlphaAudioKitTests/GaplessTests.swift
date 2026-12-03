// SPDX-License-Identifier: MPL-2.0
//
// MUS-016 "done when": a test album plays through libmpv (our LGPL build,
// MPVLGPL) without pauses at the seams, checked sample by sample with the
// music profile — the same check as pa_player's gapless_libmpv_test.dart.
//
// mpv writes what it would play to a WAV file (`ao=pcm`); the test compares it
// with the uncut signal. One audio output session for the whole album means
// no re-open of the output between tracks; equal samples mean no inserted
// silence, no lost or doubled samples (encoder delay and padding trimmed).
//
// The WAV album always runs. PA_GAPLESS_FFMPEG=<ffmpeg> also encodes it to
// FLAC, MP3, AAC and Opus and enables the ReplayGain tag test.

import AlphaAudioKit
import Foundation
import XCTest

private struct Format {
    let ext: String
    let rate: Int
    let args: [String]
    var lossless = false
    /// Why the format is not gapless on libmpv yet (the test is skipped).
    var knownIssue: String?
}

private let wav = Format(ext: "wav", rate: 44100, args: [], lossless: true)
private let flac = Format(ext: "flac", rate: 44100, args: ["-c:a", "flac"], lossless: true)
private let mp3 = Format(ext: "mp3", rate: 44100, args: ["-c:a", "libmp3lame", "-b:a", "256k"])
private let m4a = Format(
    ext: "m4a", rate: 44100, args: ["-c:a", "aac", "-b:a", "256k"],
    // FFmpeg's MP4 edit list priming is skipped twice by mpv 0.42: every
    // track loses 1024 samples. Sample-exact AAC is MUS-008 (own engine).
    knownIssue: "AAC in MP4 loses 1024 samples per track on libmpv"
)
private let opus = Format(ext: "opus", rate: 48000, args: ["-c:a", "libopus", "-b:a", "192k"])

final class GaplessTests: XCTestCase {
    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pa_gapless_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmp)
    }

    /// Cuts the signal into tracks of `trackLengths` and encodes them as `f`.
    private func album(_ f: Format, ffmpeg: String?) throws -> (files: [String], ref: [Int16], seams: [Int]) {
        let ref = albumSignal(rate: f.rate)
        var files: [String] = []
        var seams: [Int] = []
        var at = 0
        for (i, length) in trackLengths.enumerated() {
            let wavURL = tmp.appendingPathComponent("\(f.ext)-\(i + 1).wav")
            try writeWav(wavURL, ref[(at * channels) ..< ((at + length) * channels)], rate: f.rate)
            at += length
            if i < trackLengths.count - 1 { seams.append(at) }
            if f.ext == "wav" {
                files.append(wavURL.path)
                continue
            }
            let out = tmp.appendingPathComponent("\(f.ext)-\(i + 1).\(f.ext)").path
            try runFFmpeg(ffmpeg!, ["-i", wavURL.path] + f.args + [out])
            files.append(out)
        }
        return (files, ref, seams)
    }

    /// Plays `files` as one queue through libmpv and returns what it output.
    private func play(_ files: [String], rate: Int, profile: AudioProfile) throws -> [Double] {
        let out = tmp.appendingPathComponent("out-\(UUID().uuidString).wav")
        let player = try AudioPlayer(options: [
            "ao": "pcm",
            "ao-pcm-file": out.path,
            "ao-pcm-waveheader": "yes",
            "audio-format": "s16",
            "audio-samplerate": "\(rate)",
            "audio-channels": "stereo",
        ], profile: profile)
        let status: AudioPlayer.Status
        do {
            try player.open(files)
            status = player.waitUntilFinished(timeout: 90)
        } catch {
            player.close()
            throw error
        }
        player.close() // closes the audio output, finalises the WAV
        if let error = status.error { XCTFail("mpv: \(error)") }
        XCTAssertTrue(status.isFinished, "playback did not finish: \(status)")
        XCTAssertEqual(status.currentIndex, files.count - 1)
        return try readWav(out)
    }

    private func checkGapless(_ f: Format) throws {
        if let issue = f.knownIssue { throw XCTSkip(issue) }
        let ffmpeg = f.ext == "wav" ? nil : try ffmpegOrSkip()
        let a = try album(f, ffmpeg: ffmpeg)
        let out = try play(a.files, rate: f.rate, profile: AudioProfile(replayGain: .off))
        let rep = SeamReport(out, a.ref, seams: a.seams)
        print("\(f.ext): \(rep)")
        XCTAssertEqual(rep.lengthDiff, 0, "\(rep)")
        XCTAssertTrue(rep.aligned, "every track on its sample: \(rep)")
        XCTAssertLessThanOrEqual(rep.longestDropout, 2, "\(rep)")
        if f.lossless {
            // Bit-exact up to one LSB of the s16 output.
            XCTAssertLessThanOrEqual(rep.maxError, 1.5 / 32768, "\(rep)")
        } else {
            // Codec noise only (separately encoded tracks ring at the edges).
            XCTAssertLessThan(rep.maxError, 0.15, "\(rep)")
        }
    }

    func testWavAlbumPlaysWithoutGaps() throws { try checkGapless(wav) }

    func testFlacAlbumPlaysWithoutGaps() throws { try checkGapless(flac) }

    func testMp3AlbumPlaysWithoutGaps() throws { try checkGapless(mp3) }

    func testM4aAlbumPlaysWithoutGaps() throws { try checkGapless(m4a) }

    func testOpusAlbumPlaysWithoutGaps() throws { try checkGapless(opus) }

    /// Control: the check catches a non-gapless setup.
    func testCheckCatchesNonGaplessSetup() throws {
        let a = try album(wav, ffmpeg: nil)
        let out = try play(a.files, rate: wav.rate, profile: AudioProfile(gapless: false, replayGain: .off))
        let rep = SeamReport(out, a.ref, seams: a.seams)
        print("gapless off: \(rep)")
        XCTAssertTrue(
            rep.lengthDiff != 0 || rep.maxError > 1.5 / 32768,
            "without gapless-audio the output is re-opened per track: \(rep)"
        )
    }

    func testFallbackGainAppliesToFilesWithoutTags() throws {
        let a = try album(wav, ffmpeg: nil)
        let out = try play(Array(a.files.prefix(1)), rate: wav.rate, profile: AudioProfile(fallbackDb: -6.0206))
        XCTAssertEqual(level(out, a.ref), 0.5, accuracy: 0.005, "-6 dB = ½")
    }

    func testReplayGainTrackAlbumPreampAndClipping() throws {
        let ffmpeg = try ffmpegOrSkip()
        let ref = albumSignal(rate: 44100, frames: 44100)
        let source = tmp.appendingPathComponent("one.wav")
        try writeWav(source, ref[...], rate: 44100)
        func tagged(_ name: String, _ tags: [(String, String)]) throws -> String {
            let out = tmp.appendingPathComponent("\(name).flac").path
            try runFFmpeg(ffmpeg, ["-i", source.path, "-c:a", "flac"]
                + tags.flatMap { ["-metadata", "\($0.0)=\($0.1)"] } + [out])
            return out
        }
        let quiet = try tagged("quiet", [
            ("REPLAYGAIN_TRACK_GAIN", "-6.02 dB"),
            ("REPLAYGAIN_TRACK_PEAK", "0.65"),
            ("REPLAYGAIN_ALBUM_GAIN", "-12.04 dB"),
            ("REPLAYGAIN_ALBUM_PEAK", "0.65"),
        ])
        let loud = try tagged("loud", [
            ("REPLAYGAIN_TRACK_GAIN", "+12 dB"),
            ("REPLAYGAIN_TRACK_PEAK", "0.8"),
        ])
        func gain(_ file: String, _ profile: AudioProfile) throws -> Double {
            level(try play([file], rate: 44100, profile: profile), ref)
        }
        let track = AudioProfile(replayGain: .track)
        var album = track
        album.replayGain = .album
        var preamp = track
        preamp.preampDb = 6.0206
        XCTAssertEqual(try gain(quiet, track), 0.5, accuracy: 0.005)
        XCTAssertEqual(try gain(quiet, album), 0.25, accuracy: 0.005)
        XCTAssertEqual(try gain(quiet, preamp), 1, accuracy: 0.01)
        // +12 dB would clip a 0.8 peak: the gain is capped at 1 / 0.8.
        XCTAssertEqual(try gain(loud, track), 1.25, accuracy: 0.01)
    }

    /// The profile can change on a live core (properties, not options).
    func testProfileAppliesToARunningPlayer() throws {
        let player = try AudioPlayer(options: ["ao": "null"])
        defer { player.close() }
        let profile = AudioProfile(gapless: false, replayGain: .album, preampDb: 2, fallbackDb: -3)
        try player.apply(profile)
        XCTAssertEqual(player.profile, profile)
    }
}
