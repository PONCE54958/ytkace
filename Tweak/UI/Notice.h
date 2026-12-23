#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "GlassRecipe.h"

NS_ASSUME_NONNULL_BEGIN

@class UIView;
@class UIVisualEffect;

FOUNDATION_EXPORT void YTKACEShowNotice(NSString *message);
FOUNDATION_EXPORT BOOL YTKACEApplyGlassBackground(UIView *view, BOOL dark);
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
