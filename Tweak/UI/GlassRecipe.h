#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

@class UIColor;
@class UIVisualEffect;

NS_ASSUME_NONNULL_BEGIN

// Glass styles shared by every surface. The raw values are stored in
// YTKACE.Preference.Glass.PlayerStyle and must not be reordered.
typedef NS_ENUM(NSInteger, YTKACEGlassStyle) {
    YTKACEGlassStyleFrost = 0,
    YTKACEGlassStyleClear = 1,
    YTKACEGlassStyleDark = 2,
    YTKACEGlassStyleCustom = 3,
};

NS_ASSUME_NONNULL_END

#ifdef __cplusplus
extern "C" {
#endif

// Tags that identify YTKACE's own layers during hierarchy walks.
FOUNDATION_EXPORT const NSInteger YTKACEGlassViewTag;
FOUNDATION_EXPORT const NSInteger YTKACEMaterialViewTag;
FOUNDATION_EXPORT const NSInteger YTKACEBackdropScrimTag;
FOUNDATION_EXPORT const NSInteger YTKACETintViewTag;
FOUNDATION_EXPORT const NSInteger YTKACEContrastScrimTag;

// One source of truth for the panel/popover recipe.
FOUNDATION_EXPORT const CGFloat YTKACEDarkGlassTintAlpha;
FOUNDATION_EXPORT const CGFloat YTKACECustomTintStrength;
FOUNDATION_EXPORT const CGFloat YTKACEDarkGlassBackgroundAlpha;
FOUNDATION_EXPORT const CGFloat YTKACEPopoverDarkOverlayAlpha;

FOUNDATION_EXPORT CGFloat YTKACECustomGlassLook(void);
FOUNDATION_EXPORT CGFloat YTKACECustomTintAlpha(void);
FOUNDATION_EXPORT CGFloat YTKACEGlassTintAlphaForStyle(NSInteger style);
FOUNDATION_EXPORT CGFloat YTKACEGlassMaterialAlphaForStyle(NSInteger style);
FOUNDATION_EXPORT CGFloat YTKACEGlassMaterialAlpha(void);
FOUNDATION_EXPORT UIVisualEffect * _Nullable YTKACEGlassEffectForStyle(NSInteger style);
FOUNDATION_EXPORT UIVisualEffect * _Nullable YTKACEGlassEffect(void);
FOUNDATION_EXPORT UIVisualEffect * _Nullable YTKACEPlayerControlGlassEffect(void);
FOUNDATION_EXPORT UIVisualEffect * _Nonnull YTKACEPanelMaterialEffect(void);
FOUNDATION_EXPORT CGFloat YTKACEPopoverOverlayAlphaForStyle(NSInteger style);
FOUNDATION_EXPORT CGFloat YTKACEPanelContrastScrimAlphaForStyle(NSInteger style);
FOUNDATION_EXPORT CGFloat YTKACEDensePanelContrastScrimAlphaForStyle(NSInteger style);
FOUNDATION_EXPORT UIColor * _Nonnull YTKACEPanelBackgroundColorForStyle(NSInteger style);

#ifdef __cplusplus
}
#endif
