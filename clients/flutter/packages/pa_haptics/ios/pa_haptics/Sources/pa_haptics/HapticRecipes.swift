// SPDX-License-Identifier: MPL-2.0
//
// UI-062: what each Dart HapticEvent plays on an iPhone. Plain UI feedback
// (taps, switches, selection, success/warning/error) goes through
// UIFeedbackGenerator: tuned by Apple for the Taptic Engine and silenced by
// «Системная тактильная отдача». Richer moments (long press, refresh, swipe,
// play and pause, chapters) are Core Haptics patterns: transients and
// continuous events with intensity and sharpness and an intensity ramp.
import CoreHaptics
import UIKit

enum HapticIntensity {
    case light, medium, strong

    init(name: String?) {
        switch name {
        case "light": self = .light
        case "strong": self = .strong
        default: self = .medium
        }
    }

    var factor: Float {
        switch self {
        case .light: return 0.6
        case .medium: return 1.0
        case .strong: return 1.35
        }
    }

    func scale(_ value: Float) -> Float { min(1, max(0.05, value * factor)) }
}

/// One event of a Core Haptics pattern; times in seconds.
enum HapticPiece {
    case transient(at: TimeInterval, intensity: Float, sharpness: Float)
    /// A continuous event whose intensity ramps from `from` to `to`.
    case continuous(at: TimeInterval, duration: TimeInterval, intensity: Float, sharpness: Float,
                    from: Float, to: Float)
}

enum UIKitFeedback {
    case impact(UIImpactFeedbackGenerator.FeedbackStyle, Float)
    case selection
    case notification(UINotificationFeedbackGenerator.FeedbackType)
}

struct HapticRecipe {
    /// The Core Haptics pattern; nil: UIKit is the right tool.
    let pieces: [HapticPiece]?
    /// Without Core Haptics (or when its engine fails).
    let uikit: UIKitFeedback
}

enum HapticRecipes {
    static let table: [String: HapticRecipe] = [
        "tap": HapticRecipe(pieces: nil, uikit: .impact(.light, 0.8)),
        "cardTap": HapticRecipe(pieces: nil, uikit: .impact(.soft, 0.7)),
        "toggleOn": HapticRecipe(pieces: nil, uikit: .impact(.rigid, 0.8)),
        "toggleOff": HapticRecipe(pieces: nil, uikit: .impact(.soft, 0.6)),
        "selection": HapticRecipe(pieces: nil, uikit: .selection),
        "pickerTick": HapticRecipe(pieces: nil, uikit: .selection),
        "scrubTick": HapticRecipe(pieces: nil, uikit: .selection),
        "success": HapticRecipe(pieces: nil, uikit: .notification(.success)),
        "warning": HapticRecipe(pieces: nil, uikit: .notification(.warning)),
        "error": HapticRecipe(pieces: nil, uikit: .notification(.error)),
        // A soft, dull touch: the page settles.
        "pageChange": HapticRecipe(
            pieces: [.transient(at: 0, intensity: 0.35, sharpness: 0.15)],
            uikit: .impact(.soft, 0.5)
        ),
        // A short fading swoosh, then a crisp tick as the item leaves.
        "swipe": HapticRecipe(
            pieces: [
                .continuous(at: 0, duration: 0.12, intensity: 0.5, sharpness: 0.3, from: 1, to: 0.2),
                .transient(at: 0.12, intensity: 0.55, sharpness: 0.7),
            ],
            uikit: .impact(.light, 0.6)
        ),
        // Pressure builds, then a deep knock.
        "longPress": HapticRecipe(
            pieces: [
                .continuous(at: 0, duration: 0.08, intensity: 0.6, sharpness: 0.1, from: 0.2, to: 1),
                .transient(at: 0.08, intensity: 1.0, sharpness: 0.3),
            ],
            uikit: .impact(.heavy, 1.0)
        ),
        // Tension, then a sharp release.
        "refresh": HapticRecipe(
            pieces: [
                .continuous(at: 0, duration: 0.15, intensity: 0.4, sharpness: 0.2, from: 0.3, to: 1),
                .transient(at: 0.15, intensity: 0.9, sharpness: 0.8),
            ],
            uikit: .impact(.medium, 0.9)
        ),
        "scrubChapter": HapticRecipe(
            pieces: [.transient(at: 0, intensity: 0.75, sharpness: 0.9)],
            uikit: .impact(.rigid, 0.8)
        ),
        // Play: soft then firm (rising); pause: firm then soft (falling).
        "play": HapticRecipe(
            pieces: [
                .transient(at: 0, intensity: 0.5, sharpness: 0.3),
                .transient(at: 0.06, intensity: 0.8, sharpness: 0.7),
            ],
            uikit: .impact(.medium, 0.7)
        ),
        "pause": HapticRecipe(
            pieces: [
                .transient(at: 0, intensity: 0.8, sharpness: 0.7),
                .transient(at: 0.06, intensity: 0.4, sharpness: 0.2),
            ],
            uikit: .impact(.light, 0.7)
        ),
    ]

    static func pattern(_ pieces: [HapticPiece], _ k: HapticIntensity) throws -> CHHapticPattern {
        var events: [CHHapticEvent] = []
        var curves: [CHHapticParameterCurve] = []
        for piece in pieces {
            switch piece {
            case let .transient(at, intensity, sharpness):
                events.append(CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: k.scale(intensity)),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
                    ],
                    relativeTime: at
                ))
            case let .continuous(at, duration, intensity, sharpness, from, to):
                events.append(CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: k.scale(intensity)),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
                    ],
                    relativeTime: at,
                    duration: duration
                ))
                curves.append(CHHapticParameterCurve(
                    parameterID: .hapticIntensityControl,
                    controlPoints: [
                        CHHapticParameterCurve.ControlPoint(relativeTime: at, value: from),
                        CHHapticParameterCurve.ControlPoint(relativeTime: at + duration, value: to),
                    ],
                    relativeTime: 0
                ))
            }
        }
        return try CHHapticPattern(events: events, parameterCurves: curves)
    }
}
