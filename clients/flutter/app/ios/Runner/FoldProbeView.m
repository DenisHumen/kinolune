// SPDX-License-Identifier: MPL-2.0
#import "FoldProbeView.h"

#if __has_include(<UIKit/UIViewReservedRegion.h>)
#import <UIKit/UIViewReservedRegion.h>
#define KINOLUNE_RESERVED_REGIONS 1
#else
#define KINOLUNE_RESERVED_REGIONS 0
#endif

@implementation FoldProbeView {
  CGSize _asked;
}

- (instancetype)initWithFrame:(CGRect)frame {
  self = [super initWithFrame:frame];
  if (self) {
    self.userInteractionEnabled = NO;
    self.opaque = NO;
    self.accessibilityElementsHidden = YES;
  }
  return self;
}

// Without constraints of its own a view gets no `updateConstraints`.
+ (BOOL)requiresConstraintBasedLayout {
  return YES;
}

- (void)layoutSubviews {
  [super layoutSubviews];
  if (!CGSizeEqualToSize(_asked, self.bounds.size)) {
    [self setNeedsUpdateConstraints];
  }
}

// UIKit follows the regions read here and calls this again when they change.
- (void)updateConstraints {
  _asked = self.bounds.size;
  if (self.onChange != nil) {
    self.onChange([self fold], _asked);
  }
  [super updateConstraints];
}

- (nullable NSValue *)fold {
#if KINOLUNE_RESERVED_REGIONS
  if (@available(iOS 27.1, *)) {
    NSArray<UIViewReservedRegion *> *regions =
        [self reservedRegionsOfKind:[UIViewReservedRegionKind divisionRegionKind]];
    for (UIViewReservedRegion *region in regions) {
      if (region.isActive) {
        return [NSValue valueWithCGRect:region.frame];
      }
    }
  }
#endif
  return nil;
}

@end
