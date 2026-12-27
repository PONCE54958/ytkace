#import "GlassRecipe.h"
#import "../Runtime/Preferences.h"

#import <UIKit/UIKit.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>

extern "C" {
extern const NSInteger YTKACEGlassViewTag;
extern const NSInteger YTKACEMaterialViewTag;
extern const NSInteger YTKACEBackdropScrimTag;
extern const NSInteger YTKACETintViewTag;
extern const NSInteger YTKACEContrastScrimTag;
const NSInteger YTKACEGlassViewTag = 0x59474C53;
const NSInteger YTKACEMaterialViewTag = 0x594D4154;
const NSInteger YTKACEBackdropScrimTag = 0x59544B;
const NSInteger YTKACETintViewTag = 0x59544E;
const NSInteger YTKACEContrastScrimTag = 0x594E5343;

extern const CGFloat YTKACEDarkGlassTintAlpha;
extern const CGFloat YTKACECustomTintStrength;
extern const CGFloat YTKACEDarkGlassBackgroundAlpha;
extern const CGFloat YTKACEPopoverDarkOverlayAlpha;
const CGFloat YTKACEDarkGlassTintAlpha = 0.45;
const CGFloat YTKACECustomTintStrength = 0.30;
const CGFloat YTKACEDarkGlassBackgroundAlpha = 0.34;
const CGFloat YTKACEPopoverDarkOverlayAlpha = 0.34;
}

static UIVisualEffect *YTKACEMakeGlassEffect(NSInteger effectStyle, NSInteger style) {
    Class effectClass = NSClassFromString(@"UIGlassEffect");
    if (effectClass == Nil) return nil;
    SEL styleSelector = NSSelectorFromString(@"effectWithStyle:");
    UIVisualEffect *effect = [effectClass respondsToSelector:styleSelector]
        ? ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, effectStyle)
        : [effectClass new];
    // Player controls ask for style 1 on Clear/Dark/Custom and Clear panels
    // also use style 1; fall back to the default glass if that style is
    // unavailable. The remaining panels pass 0.
    if (effect == nil && effectStyle != 0 && [effectClass respondsToSelector:styleSelector]) {
        effect = ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, 0);
    }
    const CGFloat tintAlpha = YTKACEGlassTintAlphaForStyle(style);
    if (tintAlpha > 0.0 && effect != nil) {
        SEL tintSelector = NSSelectorFromString(@"setTintColor:");
        if ([effect respondsToSelector:tintSelector]) {
            effect = [effect copy];
            ((void (*)(id, SEL, id))objc_msgSend)(effect, tintSelector,
                                                  [UIColor colorWithWhite:0.0 alpha:tintAlpha]);
        }
    }
    return effect;
}

extern "C" CGFloat YTKACECustomGlassLook(void) {
    id stored = YTKACEPreferenceObject(@"YTKACE.Preference.Glass.CustomTint");
    double value = [stored isKindOfClass:NSNumber.class] ? [stored doubleValue] : 0.5;
    if (!isfinite(value)) value = 0.5;
    return (CGFloat)MIN(1.0, MAX(0.0, value));
}

// The Custom style follows SimpMusic's Liquid glass look slider: 0 is the
// clearest glass, 0.5 the regular frosted glass, and 1 the most tinted glass.
extern "C" CGFloat YTKACECustomTintAlpha(void) {
    // A free 0–1 tint that grows with the slider instead of switching on at
    // the middle, so Custom never looks like Frost + Dark mixed together.
    return YTKACECustomGlassLook() * YTKACECustomTintStrength;
}

extern "C" CGFloat YTKACEGlassTintAlphaForStyle(NSInteger style) {
    if (style == YTKACEGlassStyleDark) return YTKACEDarkGlassTintAlpha;
    if (style == YTKACEGlassStyleCustom) return YTKACECustomTintAlpha();
    return 0.0;
}

extern "C" CGFloat YTKACEGlassMaterialAlphaForStyle(NSInteger style) {
    // Frost and Custom use the frosted material under the glass. Clear is
    // Apple's thin clear glass and Dark is tinted glass, so neither paints a
    // material; a dark material under Clear turned it into a black card.
    if (style == YTKACEGlassStyleFrost || style == YTKACEGlassStyleCustom) {
        return 1.0;
    }
    return 0.0;
}

extern "C" CGFloat YTKACEGlassMaterialAlpha(void) {
    return YTKACEGlassMaterialAlphaForStyle(YTKACEPlayerGlassStyle());
}

// Builds the panel glass for one style. Kept separate so the Custom preview in
// Settings shows the exact glass the Custom style paints, instead of a separate
// approximation that drifts from the real thing.
extern "C" UIVisualEffect *YTKACEGlassEffectForStyle(NSInteger style) {
    // Every style builds its own effect. Reusing the effect captured from a
    // system sheet let one style leak into another, so the styles stay
    // independent. Clear uses Apple's thin clear glass (style 1) so panels
    // stay see-through instead of turning into the regular dark glass; Frost,
    // Dark and Custom use the regular glass (style 0) and vary only by
    // material (Frost/Custom) and tint (Dark/Custom).
    const NSInteger effectStyle = style == YTKACEGlassStyleClear ? 1 : 0;
    return YTKACEMakeGlassEffect(effectStyle, style);
}

extern "C" UIVisualEffect *YTKACEGlassEffect(void) {
    return YTKACEGlassEffectForStyle(YTKACEPlayerGlassStyle());
}

// Player buttons, rows, bars and the other controls keep Apple's true Clear
// glass for the Clear style; only panels, toasts, popups and sheets use the
// frosted panel look above.
extern "C" UIVisualEffect *YTKACEPlayerControlGlassEffect(void) {
    const NSInteger style = YTKACEPlayerGlassStyle();
    // Dark shares Clear's base glass and only adds the black tint, so the
    // player buttons, timestamps, fullscreen and the fullscreen side bar show
    // the same liquid glass as the bars instead of disappearing on dark video.
    const NSInteger effectStyle = style == YTKACEGlassStyleFrost ? 0 : 1;
    return YTKACEMakeGlassEffect(effectStyle, style);
}

extern "C" UIVisualEffect *YTKACEPanelMaterialEffect(void) {
    return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial];
}

extern "C" CGFloat YTKACEPopoverOverlayAlphaForStyle(NSInteger style) {
    if (style == YTKACEGlassStyleDark) return YTKACEPopoverDarkOverlayAlpha;
    if (style == YTKACEGlassStyleCustom) {
        return MIN(YTKACECustomTintStrength, YTKACECustomTintAlpha());
    }
    return 0.0;
}

// Contrast layer above the panel glass and below white text. Frost, Clear and
// Custom can sit over bright video or a white page, so they keep the same 0.40
// scrim as the glass popup. Dark already carries its black panel tone and glass
// tint, so another scrim would turn it into a flat dark card.
extern "C" CGFloat YTKACEPanelContrastScrimAlphaForStyle(NSInteger style) {
    if (style == YTKACEGlassStyleDark) return 0.0;
    return 0.40;
}

// Reading surfaces (What's New) show dense body copy over the glass and need a
// darker contrast layer than a short popup. Frost and Custom darken the glass
// under the text; Custom needs progressively less as its tint grows. Clear is
// the thin clear glass with no material, so a heavy scrim would turn it black;
// it keeps a light 0.22 scrim over the dimmed backdrop instead. Dark already
// carries the black panel tone and the 0.45 glass tint, so its scrim is lighter
// to keep the liquid glass visible without flattening it into a card.
extern "C" CGFloat YTKACEDensePanelContrastScrimAlphaForStyle(NSInteger style) {
    if (style == YTKACEGlassStyleDark) return 0.28;
    if (style == YTKACEGlassStyleClear) return 0.22;
    if (style == YTKACEGlassStyleCustom) {
        return 0.56 - 0.20 * YTKACECustomGlassLook();
    }
    return 0.56;
}

extern "C" UIColor *YTKACEPanelBackgroundColorForStyle(NSInteger style) {
    if (style == YTKACEGlassStyleDark) {
        return [UIColor colorWithWhite:0.0 alpha:YTKACEDarkGlassBackgroundAlpha];
    }
    return UIColor.clearColor;
}
