// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-005: text subtitles of `SampleBufferEngine` on iPhone and Mac,
// where there is no subtitle label of the app over the native picture.

#if canImport(AVFoundation) && (canImport(UIKit) || canImport(AppKit))
import CoreText
import Foundation
import QuartzCore
#if canImport(UIKit)
import UIKit
private typealias SystemFont = UIFont
#else
import AppKit
private typealias SystemFont = NSFont
#endif

/// White text on a dark plate at the bottom of the picture. Main thread.
final class TextSubtitleLayer: CALayer {
    private let text = CATextLayer()
    private(set) var shown: String?
    private var area = CGRect.zero
    private var bottomUp = false

    override init() {
        super.init()
        backgroundColor = CGColor(gray: 0, alpha: 0.55)
        isHidden = true
        text.isWrapped = true
        text.alignmentMode = .center
        addSublayer(text)
    }

    override init(layer: Any) { super.init(layer: layer) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ string: String?) {
        let string = string?.trimmingCharacters(in: .whitespacesAndNewlines)
        shown = string?.isEmpty == false ? string : nil
        place()
    }

    /// `bottomUp`: the y axis of the Mac.
    func layOut(in area: CGRect, scale: CGFloat, bottomUp: Bool) {
        self.area = area
        self.bottomUp = bottomUp
        text.contentsScale = scale
        place()
    }

    private func place() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let shown, area.width > 0, area.height > 0 else {
            isHidden = true
            return
        }
        // 5 % of the short side, as large as a phone needs at least.
        let size = max(16, min(area.width, area.height) * 0.05)
        let font = SystemFont.systemFont(ofSize: size, weight: .semibold)
        let string = NSAttributedString(string: shown, attributes: [
            .font: font, .foregroundColor: CGColor(gray: 1, alpha: 1),
        ])
        let setter = CTFramesetterCreateWithAttributedString(string)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(
            setter, CFRange(), nil, CGSize(width: area.width * 0.8, height: area.height / 3), nil
        )
        let padding = CGSize(width: size * 0.4, height: size * 0.2)
        let plate = CGSize(width: ceil(fit.width) + 2 * padding.width, height: ceil(fit.height) + 2 * padding.height)
        let gap = area.height * 0.07
        text.string = string
        text.frame = CGRect(origin: CGPoint(x: padding.width, y: padding.height),
                            size: CGSize(width: ceil(fit.width), height: ceil(fit.height)))
        cornerRadius = size * 0.25
        frame = CGRect(x: area.midX - plate.width / 2,
                       y: bottomUp ? area.minY + gap : area.maxY - gap - plate.height,
                       width: plate.width, height: plate.height)
        isHidden = false
    }
}
#endif
