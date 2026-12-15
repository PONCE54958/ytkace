#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

@class UIView;
@class UIVisualEffect;

FOUNDATION_EXPORT void YTKACEShowNotice(NSString *message);
FOUNDATION_EXPORT BOOL YTKACEApplyGlassBackground(UIView *view, BOOL dark);
// The exact glass iOS uses on its own sheets (Settings, Sleep Timer, Share).
#ifdef __cplusplus
extern "C" {
#endif
FOUNDATION_EXPORT UIVisualEffect *YTKACESheetGlassEffect(void);
FOUNDATION_EXPORT UIVisualEffect *YTKACEGlassEffect(void);
FOUNDATION_EXPORT UIVisualEffect *YTKACEGlassEffectForStyle(NSInteger style);
FOUNDATION_EXPORT BOOL YTKACEGlassWantsMaterial(void);
FOUNDATION_EXPORT CGFloat YTKACEGlassMaterialAlpha(void);
FOUNDATION_EXPORT UIVisualEffect *YTKACEPlayerControlGlassEffect(void);
#ifdef __cplusplus
}
#endif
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
