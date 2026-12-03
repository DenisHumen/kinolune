// SPDX-License-Identifier: MPL-2.0
// MUS-016: test album, WAV I/O and the sample-level seam check, ported from
// pa_player's gapless_libmpv_test.dart (MUS-002).

import Foundation
import XCTest

let channels = 2

/// Track lengths in frames, deliberately not multiples of codec frame sizes
/// (1024 AAC, 1152 MP3, 960 Opus, 4096 FLAC).
let trackLengths = [52919, 30871, 66187, 11028, 44100]

/// The uncut album: two sines per channel, 16-bit quantised, interleaved.
func albumSignal(rate: Int, frames: Int = trackLengths.reduce(0, +)) -> [Int16] {
    var out = [Int16](repeating: 0, count: frames * channels)
    for i in 0 ..< frames {
        let t = Double(i) / Double(rate)
        let l = 0.45 * sin(2 * .pi * 440 * t) + 0.2 * sin(2 * .pi * 1234.5 * t)
        let r = 0.5 * sin(2 * .pi * 660 * t + 1)
        out[i * 2] = Int16((l * 32767).rounded())
        out[i * 2 + 1] = Int16((r * 32767).rounded())
    }
    return out
}

func writeWav(_ url: URL, _ samples: ArraySlice<Int16>, rate: Int) throws {
    var data = Data()
    func u32(_ v: Int) { var x = UInt32(v).littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
    func u16(_ v: Int) { var x = UInt16(v).littleEndian; withUnsafeBytes(of: &x) { data.append(contentsOf: $0) } }
    let bytes = samples.count * 2
    data.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes)
    data.append(contentsOf: Array("WAVE".utf8))
    data.append(contentsOf: Array("fmt ".utf8)); u32(16)
    u16(1) // PCM
    u16(channels); u32(rate); u32(rate * channels * 2); u16(channels * 2); u16(16)
    data.append(contentsOf: Array("data".utf8)); u32(bytes)
    for s in samples {
        u16(Int(UInt16(bitPattern: s)))
    }
    try data.write(to: url)
}

/// Reads 16-bit PCM or 32-bit float WAV as interleaved samples in -1...1.
/// The data size may be unset when the writer did not finalise the header.
func readWav(_ url: URL) throws -> [Double] {
    let b = [UInt8](try Data(contentsOf: url))
    func u16(_ at: Int) -> Int { Int(b[at]) | Int(b[at + 1]) << 8 }
    func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }
    var at = 12
    var format = 1
    var bits = 16
    while at + 8 <= b.count {
        let id = String(decoding: b[at ..< at + 4], as: UTF8.self)
        var size = u32(at + 4)
        if id == "fmt " {
            format = u16(at + 8)
            bits = u16(at + 22)
            if format == 0xFFFE { format = u16(at + 32) }
        } else if id == "data" {
            let start = at + 8
            if size == 0 || start + size > b.count { size = b.count - start }
            let n = size / (bits / 8)
            var out = [Double](repeating: 0, count: n)
            for i in 0 ..< n {
                if format == 3, bits == 32 {
                    out[i] = Double(Float(bitPattern: UInt32(u32(start + i * 4))))
                } else {
                    out[i] = Double(Int16(bitPattern: UInt16(u16(start + i * 2)))) / 32768
                }
            }
            return out
        }
        at += 8 + size + (size & 1)
    }
    throw NSError(domain: "readWav", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(url.path): no data chunk"])
}

/// Sample-level comparison of the played album with the uncut signal.
struct SeamReport: CustomStringConvertible {
    let lengthDiff: Int
    var maxError = 0.0
    var longestDropout = 0
    /// Per track: offset in frames of the output against the source, measured
    /// just after the track start (0 = the track starts at the right sample).
    var lags: [Int?] = []

    init(_ out: [Double], _ ref: [Int16], seams: [Int]) {
        lengthDiff = (out.count - ref.count) / channels
        let n = min(out.count, ref.count)
        var run = 0
        for i in 0 ..< n {
            let r = Double(ref[i]) / 32768
            maxError = max(maxError, abs(out[i] - r))
            // A pause: output near silence where the source is loud.
            if i % channels == 0 {
                run = (abs(r) > 0.1 && abs(out[i]) < 0.01) ? run + 1 : 0
                longestDropout = max(longestDropout, run)
            }
        }
        for start in [0] + seams {
            lags.append(Self.lag(out, ref, frame: start + 2048))
        }
    }

    /// The offset in -2048...2048 frames that best matches 4096 frames of the
    /// left channel from `frame`, or nil if the output is too short. Lag 0 is
    /// tried first so the other candidates stop early.
    static func lag(_ out: [Double], _ ref: [Int16], frame: Int) -> Int? {
        let w = 4096, range = 2048
        if (frame + w) * channels > ref.count { return nil }
        var best: Int?
        var bestErr = Double.infinity
        for lag in [0] + Array(-range ... range).filter({ $0 != 0 }) {
            let from = frame + lag
            if from < 0 || (from + w) * channels > out.count { continue }
            var err = 0.0
            var i = 0
            while i < w, err < bestErr {
                err += abs(out[(from + i) * channels] - Double(ref[(frame + i) * channels]) / 32768)
                i += 1
            }
            if err < bestErr {
                bestErr = err
                best = lag
            }
        }
        return best
    }

    var aligned: Bool { lags.allSatisfy { $0 == 0 } }

    var description: String {
        let offsets = lags.map { $0.map(String.init) ?? "nil" }.joined(separator: ", ")
        return "length diff \(lengthDiff) frames, track offsets [\(offsets)], "
            + "max error \(String(format: "%.5f", maxError)), longest dropout \(longestDropout) frames"
    }
}

/// Output level relative to the source, measured on loud samples.
func level(_ out: [Double], _ ref: [Int16]) -> Double {
    var sum = 0.0
    var n = 0
    for i in 0 ..< min(out.count, ref.count) {
        let r = Double(ref[i]) / 32768
        if abs(r) > 0.3 {
            sum += out[i] / r
            n += 1
        }
    }
    return n == 0 ? 0 : sum / Double(n)
}

/// `PA_GAPLESS_FFMPEG`: an ffmpeg that encodes the album to FLAC, MP3, AAC
/// and Opus and writes ReplayGain tags. `PA_REQUIRE_MEDIA=1` (CI) turns a
/// missing ffmpeg into a failure instead of a skip.
func ffmpegOrSkip() throws -> String {
    let env = ProcessInfo.processInfo.environment
    #if os(macOS) || os(Linux)
        if let path = env["PA_GAPLESS_FFMPEG"], !path.isEmpty { return path }
    #endif
    if env["PA_REQUIRE_MEDIA"] == "1" {
        XCTFail("PA_REQUIRE_MEDIA=1 but PA_GAPLESS_FFMPEG is not set")
    }
    throw XCTSkip("needs PA_GAPLESS_FFMPEG=<ffmpeg>")
}

func runFFmpeg(_ ffmpeg: String, _ args: [String]) throws {
    #if os(macOS) || os(Linux)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: ffmpeg)
    process.arguments = ["-v", "error", "-y"] + args
    let errors = Pipe()
    process.standardError = errors
    try process.run()
    let message = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    if process.terminationStatus != 0 {
        throw NSError(domain: "ffmpeg", code: Int(process.terminationStatus), userInfo: [
            NSLocalizedDescriptionKey: "ffmpeg \(args.joined(separator: " ")): \(String(decoding: message, as: UTF8.self))",
        ])
    }
    #else
        throw XCTSkip("ffmpeg runs only on macOS and Linux")
    #endif
}
