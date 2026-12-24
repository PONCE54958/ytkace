#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "GlassRecipe.h"

NS_ASSUME_NONNULL_BEGIN

@class UIView;
@class UIVisualEffect;

FOUNDATION_EXPORT void YTKACEShowNotice(NSString *message);
FOUNDATION_EXPORT BOOL YTKACEApplyGlassBackground(UIView *view, BOOL dark);
// Same panel recipe, but ignores the generic toasts/popups toggle. Used by
// surfaces that must always follow the selected glass style when iOS 26+
// Liquid Glass is available (for example the What's New sheet).
FOUNDATION_EXPORT BOOL YTKACEApplyGlassBackgroundAlways(UIView *view, BOOL dark);
FOUNDATION_EXPORT BOOL YTKACEShowYouTubeDialog(NSString *title,
                                                NSString *message);
FOUNDATION_EXPORT BOOL YTKACEShowYouTubeConfirmation(
    NSString *title,
    NSString *message,
    NSString *actionTitle,
    dispatch_block_t action
);
FOUNDATION_EXPORT BOOL YTKACEShowGlassPanel(
    NSString *title,
    NSString *message,
    NSString *actionTitle,
    dispatch_block_t action
);

NS_ASSUME_NONNULL_END
