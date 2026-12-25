// SPDX-License-Identifier: MPL-2.0
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// UI-080: an empty view over the whole Flutter view that asks UIKit where the
/// fold of a half-open iPhone Duo is (`UIView` reserved regions, iOS 27.1).
/// Objective-C, because only the preprocessor can leave the call out under an
/// SDK that does not know it yet (`.config/xcode-version`).
@interface FoldProbeView : UIView

/// The strip of the fold in this view's coordinates (a `CGRect`), or nil while
/// the device is flat, closed or has no fold. Called on every change of the
/// fold and of the size.
@property(nonatomic, copy, nullable) void (^onChange)(NSValue *_Nullable fold, CGSize size);

@end

NS_ASSUME_NONNULL_END
