#import "Notice.h"
#import "../YTKACE.h"
#import "../Runtime/Preferences.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static const void *YTKACENoticeGlassAssociation = &YTKACENoticeGlassAssociation;

BOOL YTKACEApplyGlassBackground(UIView *view, BOOL dark) {
    UIVisualEffectView *glass = objc_getAssociatedObject(view, YTKACENoticeGlassAssociation);
    BOOL wanted = view != nil && YTKACELiquidGlassAvailable() &&
        YTKACEFeatureEnabled(@"YTKACE.Preference.Glass.Notices");
    if (!wanted) {
        [glass removeFromSuperview];
        return NO;
    }
    if (glass == nil) {
        UIVisualEffect *effect = YTKACEGlassEffect();
        if (effect == nil) return NO;
        glass = [[UIVisualEffectView alloc] initWithEffect:effect];
        glass.userInteractionEnabled = NO;
        glass.translatesAutoresizingMaskIntoConstraints = NO;
        glass.layer.cornerCurve = kCACornerCurveContinuous;
        objc_setAssociatedObject(view, YTKACENoticeGlassAssociation, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (glass.superview != view) {
        [view insertSubview:glass atIndex:0];
        [NSLayoutConstraint activateConstraints:@[
            [glass.topAnchor constraintEqualToAnchor:view.topAnchor],
            [glass.bottomAnchor constraintEqualToAnchor:view.bottomAnchor],
            [glass.leadingAnchor constraintEqualToAnchor:view.leadingAnchor],
            [glass.trailingAnchor constraintEqualToAnchor:view.trailingAnchor]
        ]];
    } else {
        glass.effect = YTKACEGlassEffect();
        [view sendSubviewToBack:glass];
    }
    // Frost keeps the frosted material of the Settings toast. Clear is Apple's
    // thin glass and Dark is the tinted glass, so neither paints a material or
    // a separate scrim on top of the effect.
    static const NSInteger materialTag = 0x594D4154;
    static const NSInteger scrimTag = 0x59544B;
    [[view viewWithTag:scrimTag] removeFromSuperview];
    UIVisualEffectView *material = (UIVisualEffectView *)[view viewWithTag:materialTag];
    const CGFloat materialAlpha = YTKACEGlassMaterialAlpha();
    if (materialAlpha > 0.0) {
        if (material == nil) {
            material = [[UIVisualEffectView alloc] initWithEffect:
                [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
            material.tag = materialTag;
            material.userInteractionEnabled = NO;
            material.translatesAutoresizingMaskIntoConstraints = NO;
            material.layer.cornerCurve = kCACornerCurveContinuous;
            [view insertSubview:material atIndex:0];
            [NSLayoutConstraint activateConstraints:@[
                [material.topAnchor constraintEqualToAnchor:view.topAnchor],
                [material.bottomAnchor constraintEqualToAnchor:view.bottomAnchor],
                [material.leadingAnchor constraintEqualToAnchor:view.leadingAnchor],
                [material.trailingAnchor constraintEqualToAnchor:view.trailingAnchor]
            ]];
        }
        material.alpha = materialAlpha;
        [view insertSubview:glass aboveSubview:material];
        material.layer.cornerRadius = view.layer.cornerRadius;
        material.layer.maskedCorners = glass.layer.maskedCorners;
        material.clipsToBounds = YES;
    } else {
        [material removeFromSuperview];
        material = nil;
    }
    glass.layer.cornerRadius = view.layer.cornerRadius;
    // Dark is glass without the frosted material. The panel itself carries the
    // black tone (never a blur), so toasts and popups look like the Dark
    // sheets instead of a light blurred card.
    if (YTKACEPlayerGlassStyle() == 2) {
        view.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.34];
        view.layer.backgroundColor = NULL;
    } else {
        view.backgroundColor = UIColor.clearColor;
    }
    view.layer.shadowOpacity = 0.0;
    if (dark) view.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    return YES;
}

BOOL YTKACEShowYouTubeDialog(NSString *title, NSString *message) {
    Class alertClass = NSClassFromString(@"YTAlertView");
    SEL infoSelector = NSSelectorFromString(@"infoDialog");
    if (alertClass == Nil || ![alertClass respondsToSelector:infoSelector]) {
        return NO;
    }
    @try {
        id alert = ((id (*)(id, SEL))objc_msgSend)(alertClass, infoSelector);
        SEL titleSelector = NSSelectorFromString(@"setTitle:");
        SEL subtitleSelector = NSSelectorFromString(@"setSubtitle:");
        SEL showSelector = NSSelectorFromString(@"show");
        if (alert == nil || ![alert respondsToSelector:titleSelector] ||
            ![alert respondsToSelector:subtitleSelector] ||
            ![alert respondsToSelector:showSelector]) {
            return NO;
        }
        ((void (*)(id, SEL, id))objc_msgSend)(alert, titleSelector, title ?: @"");
        ((void (*)(id, SEL, id))objc_msgSend)(alert, subtitleSelector, message ?: @"");
        ((void (*)(id, SEL))objc_msgSend)(alert, showSelector);
        return YES;
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

BOOL YTKACEShowYouTubeConfirmation(NSString *title,
                                    NSString *message,
                                    NSString *actionTitle,
                                    dispatch_block_t action) {
    Class alertClass = NSClassFromString(@"YTAlertView");
    SEL dialogSelector =
        NSSelectorFromString(@"confirmationDialogWithAction:actionTitle:");
    if (alertClass == Nil || ![alertClass respondsToSelector:dialogSelector]) {
        return NO;
    }
    @try {
        id alert = ((id (*)(id, SEL, id, id))objc_msgSend)(
            alertClass,
            dialogSelector,
            [action copy],
            actionTitle ?: @"Continue"
        );
        SEL titleSelector = NSSelectorFromString(@"setTitle:");
        SEL subtitleSelector = NSSelectorFromString(@"setSubtitle:");
        SEL showSelector = NSSelectorFromString(@"show");
        if (alert == nil || ![alert respondsToSelector:titleSelector] ||
            ![alert respondsToSelector:subtitleSelector] ||
            ![alert respondsToSelector:showSelector]) {
            return NO;
        }
        ((void (*)(id, SEL, id))objc_msgSend)(alert, titleSelector, title ?: @"");
        ((void (*)(id, SEL, id))objc_msgSend)(alert, subtitleSelector, message ?: @"");
        ((void (*)(id, SEL))objc_msgSend)(alert, showSelector);
        return YES;
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

// A glass popup inside the app's own window. YouTube's YTAlertView lives in a
// separate transparent window, so a UIGlassEffect there has nothing behind it
// to blur and the dialog looks like clear text over live video. Drawing it in
// the key window gives it the same frosted backdrop as the reference menus.
BOOL YTKACEShowGlassPanel(NSString *title,
                          NSString *message,
                          NSString *actionTitle,
                          dispatch_block_t action) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            YTKACEShowGlassPanel(title, message, actionTitle, action);
        });
        return YES;
    }
    UIWindow *window = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState != UISceneActivationStateForegroundActive ||
            ![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *candidate in ((UIWindowScene *)scene).windows) {
            if (candidate.isKeyWindow) { window = candidate; break; }
        }
        if (window != nil) break;
    }
    if (window == nil) return NO;

    const NSInteger tag = 0x594B5750;
    [[window viewWithTag:tag] removeFromSuperview];

    UIView *overlay = [UIView new];
    overlay.tag = tag;
    overlay.frame = window.bounds;
    overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    // Same as the player settings sheet: the glass blurs the app behind it.
    // A heavy dim turned the popup into a flat dark card instead of glass.
    overlay.backgroundColor = [UIColor colorWithWhite:0.0 alpha:YTKACEPlayerGlassStyle() == 2 ? 0.5 : 0.16];
    [window addSubview:overlay];

    const CGFloat width = MIN(360.0, CGRectGetWidth(window.bounds) - 36.0);
    const CGFloat textWidth = width - 48.0;
    UIFont *bodyFont = [UIFont systemFontOfSize:14.5 weight:UIFontWeightRegular];
    NSAttributedString *body = [[NSAttributedString alloc] initWithString:message ?: @""
        attributes:@{NSFontAttributeName: bodyFont,
                     NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.92]}];
    const CGFloat fullBodyHeight = ceil([body boundingRectWithSize:CGSizeMake(textWidth, CGFLOAT_MAX)
                                                           options:NSStringDrawingUsesLineFragmentOrigin
                                                           context:nil].size.height);
    const CGFloat maxBody = floor(CGRectGetHeight(window.bounds) * 0.46);
    const BOOL scrolls = fullBodyHeight > maxBody;
    const CGFloat bodyHeight = MIN(fullBodyHeight, maxBody);
    const CGFloat titleHeight = 28.0;
    const CGFloat panelHeight = 24.0 + titleHeight + 12.0 + bodyHeight + 18.0 + 46.0 + 22.0;

    UIView *panel = [UIView new];
    panel.backgroundColor = [UIColor colorWithWhite:0.10 alpha:0.62];
    panel.layer.cornerRadius = 30.0;
    panel.layer.cornerCurve = kCACornerCurveContinuous;
    panel.layer.masksToBounds = YES;
    panel.frame = CGRectMake(round((CGRectGetWidth(window.bounds) - width) * 0.5),
                             round((CGRectGetHeight(window.bounds) - panelHeight) * 0.5),
                             width, panelHeight);
    panel.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin |
        UIViewAutoresizingFlexibleRightMargin |
        UIViewAutoresizingFlexibleTopMargin |
        UIViewAutoresizingFlexibleBottomMargin;
    [overlay addSubview:panel];
    YTKACEApplyGlassBackground(panel, YES);
    // Dark and Custom add their dark tint as a layer under the labels, so the
    // What's New panel follows the selected glass style like the other popups.
    const NSInteger whatsNewStyle = YTKACEPlayerGlassStyle();
    if (whatsNewStyle == 2 || whatsNewStyle == 3) {
        id stored = YTKACEPreferenceObject(@"YTKACE.Preference.Glass.CustomTint");
        double look = [stored isKindOfClass:NSNumber.class] ? [stored doubleValue] : 0.5;
        if (!isfinite(look)) look = 0.5;
        look = MIN(1.0, MAX(0.0, look));
        const CGFloat alpha = whatsNewStyle == 2 ? 0.34 : MIN(0.30, (CGFloat)look * 0.30);
        if (alpha > 0.0) {
            static const NSInteger tintTag = 0x59544E;
            [[panel viewWithTag:tintTag] removeFromSuperview];
            UIView *tint = [UIView new];
            tint.tag = tintTag;
            tint.userInteractionEnabled = NO;
            tint.frame = panel.bounds;
            tint.autoresizingMask = UIViewAutoresizingFlexibleWidth |
                UIViewAutoresizingFlexibleHeight;
            tint.backgroundColor = [UIColor colorWithWhite:0.0 alpha:alpha];
            tint.layer.cornerRadius = panel.layer.cornerRadius;
            tint.layer.cornerCurve = kCACornerCurveContinuous;
            tint.layer.masksToBounds = YES;
            [panel addSubview:tint];
        }
    }

    UILabel *titleLabel = [UILabel new];
    titleLabel.text = title;
    titleLabel.font = [UIFont systemFontOfSize:22.0 weight:UIFontWeightBold];
    titleLabel.textColor = UIColor.whiteColor;
    titleLabel.frame = CGRectMake(24.0, 24.0, textWidth, titleHeight);
    [panel addSubview:titleLabel];

    UIScrollView *scroll = [UIScrollView new];
    scroll.frame = CGRectMake(24.0, 24.0 + titleHeight + 12.0, textWidth, bodyHeight);
    scroll.showsVerticalScrollIndicator = scrolls;
    scroll.scrollEnabled = scrolls;
    scroll.alwaysBounceVertical = scrolls;
    [panel addSubview:scroll];

    UILabel *bodyLabel = [UILabel new];
    bodyLabel.numberOfLines = 0;
    bodyLabel.attributedText = body;
    bodyLabel.frame = CGRectMake(0.0, 0.0, textWidth, fullBodyHeight);
    [scroll addSubview:bodyLabel];
    scroll.contentSize = CGSizeMake(textWidth, fullBodyHeight);

    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.frame = CGRectMake(24.0, panelHeight - 22.0 - 46.0, textWidth, 46.0);
    button.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.16];
    button.layer.cornerRadius = 23.0;
    button.layer.cornerCurve = kCACornerCurveContinuous;
    button.titleLabel.font = [UIFont systemFontOfSize:16.0 weight:UIFontWeightSemibold];
    [button setTitle:actionTitle.length != 0 ? actionTitle : @"OK" forState:UIControlStateNormal];
    [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [button addAction:[UIAction actionWithHandler:^(__unused UIAction *sender) {
        [UIView animateWithDuration:0.18 animations:^{ overlay.alpha = 0.0; }
                         completion:^(__unused BOOL finished) {
            [overlay removeFromSuperview];
            if (action != nil) action();
        }];
    }] forControlEvents:UIControlEventTouchUpInside];
    [panel addSubview:button];

    overlay.alpha = 0.0;
    panel.transform = CGAffineTransformMakeScale(0.94, 0.94);
    [UIView animateWithDuration:0.24 delay:0.0 usingSpringWithDamping:0.86
          initialSpringVelocity:0.3 options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        overlay.alpha = 1.0;
        panel.transform = CGAffineTransformIdentity;
    } completion:nil];
    return YES;
}

static UIViewController *YTKACENoticeController(void) {
    UIWindow *window = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState != UISceneActivationStateForegroundActive ||
            ![scene isKindOfClass:UIWindowScene.class]) {
            continue;
        }
        for (UIWindow *candidate in ((UIWindowScene *)scene).windows) {
            if (candidate.isKeyWindow) {
                window = candidate;
                break;
            }
        }
    }
    UIViewController *controller = window.rootViewController;
    while (controller.presentedViewController != nil) {
        controller = controller.presentedViewController;
    }
    if ([controller isKindOfClass:UINavigationController.class]) {
        controller = ((UINavigationController *)controller).visibleViewController;
    }
    if ([controller isKindOfClass:UITabBarController.class]) {
        controller = ((UITabBarController *)controller).selectedViewController;
    }
    return controller;
}

void YTKACEShowNotice(NSString *message) {
    if (message.length == 0) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *host = YTKACENoticeController().view;
        if (host.window == nil) return;
        UIView *old = [host viewWithTag:0x594B4E54];
        [old removeFromSuperview];
        UIView *banner = [UIView new];
        banner.tag = 0x594B4E54;
        banner.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.94];
        banner.layer.cornerRadius = 12.0;
        banner.layer.masksToBounds = YES;
        banner.translatesAutoresizingMaskIntoConstraints = NO;
        UILabel *label = [UILabel new];
        label.text = message;
        label.textColor = UIColor.whiteColor;
        label.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
        label.textAlignment = NSTextAlignmentCenter;
        label.numberOfLines = 0;
        label.translatesAutoresizingMaskIntoConstraints = NO;
        [banner addSubview:label];
        YTKACEApplyGlassBackground(banner, YES);
        [host addSubview:banner];
        UILayoutGuide *safe = host.safeAreaLayoutGuide;
        [NSLayoutConstraint activateConstraints:@[
            [banner.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
            [banner.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-54.0],
            [banner.widthAnchor constraintGreaterThanOrEqualToConstant:160.0],
            [banner.widthAnchor constraintLessThanOrEqualToAnchor:safe.widthAnchor constant:-32.0],
            [label.topAnchor constraintEqualToAnchor:banner.topAnchor constant:12.0],
            [label.bottomAnchor constraintEqualToAnchor:banner.bottomAnchor constant:-12.0],
            [label.leadingAnchor constraintEqualToAnchor:banner.leadingAnchor constant:16.0],
            [label.trailingAnchor constraintEqualToAnchor:banner.trailingAnchor constant:-16.0]
        ]];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
                if (banner.superview != nil) {
                    [UIView animateWithDuration:0.2 animations:^{ banner.alpha = 0.0; }
                        completion:^(__unused BOOL finished) { [banner removeFromSuperview]; }];
                }
            });
    });
}
