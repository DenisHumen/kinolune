// SPDX-License-Identifier: MPL-2.0
//
// PLAY-023: the curve of the vibration with the film, cut into the pieces
// Core Haptics takes. No engine here, only arithmetic.
import Foundation

/// The vibration at a moment; `time` in seconds of the caller's clock.
struct FilmHapticsPoint: Equatable {
    var time: TimeInterval
    var intensity: Float
    var sharpness: Float
}

enum FilmHapticsCurve {
    /// Core Haptics takes no more control points in one curve.
    static let maxPoints = 16

    /// Triples of time, intensity and sharpness, as Dart packs them.
    static func unpack(_ values: [Double]) -> [FilmHapticsPoint] {
        stride(from: 0, to: values.count - values.count % 3, by: 3).map {
            FilmHapticsPoint(
                time: values[$0],
                intensity: Float(min(1, max(0, values[$0 + 1]))),
                sharpness: Float(min(1, max(0, values[$0 + 2])))
            )
        }
    }

    /// Leaves out what is before `start`: the curve then begins at `start`
    /// with the value it has there.
    static func clip(_ points: [FilmHapticsPoint], from start: TimeInterval) -> [FilmHapticsPoint] {
        guard let next = points.firstIndex(where: { $0.time >= start }) else { return [] }
        guard next > 0 else { return points }
        let a = points[next - 1]
        let b = points[next]
        let share = b.time > a.time ? Float((start - a.time) / (b.time - a.time)) : 1
        let first = FilmHapticsPoint(
            time: start,
            intensity: a.intensity + (b.intensity - a.intensity) * share,
            sharpness: a.sharpness + (b.sharpness - a.sharpness) * share
        )
        return [first] + points[next...].drop { $0.time <= start }
    }

    /// Pieces of at most `maxPoints`; each begins where the last one ended.
    static func pieces(_ points: [FilmHapticsPoint]) -> [[FilmHapticsPoint]] {
        guard points.count > 1 else { return points.isEmpty ? [] : [points] }
        var out: [[FilmHapticsPoint]] = []
        var i = 0
        while i < points.count - 1 {
            let end = min(i + maxPoints, points.count)
            out.append(Array(points[i..<end]))
            i = end - 1
        }
        return out
    }
}
