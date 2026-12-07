#import "../../YTKACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static IMP OriginalFrostedLayout;
static IMP OriginalFrostedMoveToWindow;
static const void *YTKACEPlayerGlassAssociation = &YTKACEPlayerGlassAssociation;
static const void *YTKACEPlayerGlassStyleAssociation = &YTKACEPlayerGlassStyleAssociation;

static BOOL YTKACEInPlayerControls(UIView *view) {
    NSUInteger depth = 0;
    for (UIView *current = view.superview; current != nil && depth < 10; current = current.superview, depth++) {
        NSString *name = NSStringFromClass(current.class);
        if ([name containsString:@"Overlay"] || [name containsString:@"Player"] ||
            [name containsString:@"Fullscreen"] || [name containsString:@"Watch"]) return YES;
    }
    return NO;
}

static NSArray<UIView *> *YTKACEFrostedLayers(UIView *frosted) {
    NSMutableArray<UIView *> *views = [NSMutableArray array];
    for (NSString *key in @[@"_blurEffectView", @"_overlayView"]) {
        id view = nil;
        @try { view = [frosted valueForKey:key]; } @catch (__unused NSException *exception) {}
        if ([view isKindOfClass:UIView.class]) [views addObject:view];
    }
    return views;
}

static void YTKACEApplyFrostedGlass(UIView *receiver) {
    UIVisualEffectView *glass = objc_getAssociatedObject(receiver, YTKACEPlayerGlassAssociation);
    const NSInteger style = YTKACEPlayerGlassStyle();
    BOOL enabled = YTKACELiquidGlassAvailable() && YTKACEFeatureEnabled(@"YTKACE.Preference.Glass.Player");
    BOOL wanted = enabled && YTKACEInPlayerControls(receiver);
    if (!wanted) {
        if (glass != nil) {
            [glass removeFromSuperview];
            objc_setAssociatedObject(receiver, YTKACEPlayerGlassAssociation, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            for (UIView *layer in YTKACEFrostedLayers(receiver)) layer.alpha = 1.0;
        }
        return;
    }
    NSNumber *usedStyle = objc_getAssociatedObject(receiver, YTKACEPlayerGlassStyleAssociation);
    if (glass != nil && usedStyle.integerValue != style) {
        [glass removeFromSuperview];
        glass = nil;
        objc_setAssociatedObject(receiver, YTKACEPlayerGlassAssociation, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (glass == nil) {
        Class effectClass = NSClassFromString(@"UIGlassEffect");
        SEL styleSelector = NSSelectorFromString(@"effectWithStyle:");
        // 0 is the regular material, 1 is Apple's clear glass. The setting
        // picks which one the player surfaces use; fall back to regular on a
        // build that does not have the clear style.
        UIVisualEffect *effect = [effectClass respondsToSelector:styleSelector]
            ? ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, style)
            : [effectClass new];
        if (effect == nil && style != 0 && [effectClass respondsToSelector:styleSelector]) {
            effect = ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, 0);
        }
        if (effect == nil) return;
        glass = [[UIVisualEffectView alloc] initWithEffect:effect];
        glass.userInteractionEnabled = NO;
        glass.layer.cornerCurve = kCACornerCurveContinuous;
        glass.clipsToBounds = YES;
        objc_setAssociatedObject(receiver, YTKACEPlayerGlassAssociation, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(receiver, YTKACEPlayerGlassStyleAssociation, @(style),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    for (UIView *layer in YTKACEFrostedLayers(receiver)) layer.alpha = 0.0;
    if (glass.superview != receiver) [receiver insertSubview:glass atIndex:0];
    glass.frame = receiver.bounds;
    CGFloat radius = receiver.layer.cornerRadius;
    CGFloat capsule = MIN(CGRectGetWidth(receiver.bounds), CGRectGetHeight(receiver.bounds)) * 0.5;
    glass.layer.cornerRadius = radius > 0.0 ? MIN(radius, capsule) : capsule;
    receiver.backgroundColor = UIColor.clearColor;
}

static void YTKACEFrostedLayout(UIView *receiver, SEL selector) {
    if (OriginalFrostedLayout != NULL) ((void (*)(id, SEL))OriginalFrostedLayout)(receiver, selector);
    YTKACEApplyFrostedGlass(receiver);
}

static void YTKACEFrostedMoveToWindow(UIView *receiver, SEL selector) {
    if (OriginalFrostedMoveToWindow != NULL) ((void (*)(id, SEL))OriginalFrostedMoveToWindow)(receiver, selector);
    if (receiver.window != nil) [receiver setNeedsLayout];
}

__attribute__((constructor)) static void YTKACEInstallPlayerGlass(void) {
    if (!YTKACELiquidGlassAvailable()) return;
    YTKACEInstallInstanceHook(@"YTFrostedGlassView", @"layoutSubviews",
                              (IMP)YTKACEFrostedLayout, &OriginalFrostedLayout);
    YTKACEInstallInstanceHook(@"YTFrostedGlassView", @"didMoveToWindow",
                              (IMP)YTKACEFrostedMoveToWindow, &OriginalFrostedMoveToWindow);
}
