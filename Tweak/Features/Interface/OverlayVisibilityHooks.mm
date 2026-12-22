#import "../../YTKACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/OverlayButtonHost.h"

#import <objc/message.h>
#import "../Downloads/DownloadLog.h"
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>
extern "C" NSArray<NSString *> *YTKACEFullscreenBarNames(void);
#import <math.h>

static const void *YTKACEOverlayHiddenAssociation = &YTKACEOverlayHiddenAssociation;
// YouTube hides overlay buttons itself while the controls fade out. Remember
// that case separately: restoring it to "hidden" would pin the button hidden
// after the option is turned off.
static const NSInteger YTKACEOverlayHiddenByApp = -1;
static const void *YTKACEOverlayForcedAssociation = &YTKACEOverlayForcedAssociation;
static const void *YTKACEOverlayEnabledAssociation = &YTKACEOverlayEnabledAssociation;
static const void *YTKACEOverlayTransformAssociation = &YTKACEOverlayTransformAssociation;
static const void *YTKACEDoubleTapAssociation = &YTKACEDoubleTapAssociation;
static const void *YTKACEPrevNextParentAssociation = &YTKACEPrevNextParentAssociation;
static const void *YTKACEProductHiddenAssociation = &YTKACEProductHiddenAssociation;
static const void *YTKACETimelyShelfProductAssociation = &YTKACETimelyShelfProductAssociation;
static const NSInteger YTKACETimelyShelfStateHidden = 2;
static IMP OriginalVideoOverlayLayout;
static IMP OriginalShouldHidePreviousButton;
static IMP OriginalShouldHideNextButton;
static IMP OriginalSetPreviousButtonEnabled;
static IMP OriginalSetNextButtonEnabled;
static IMP OriginalDidUpdatePlayerOverlayContent;
static IMP OriginalHasProductsInVideoOverlay;
static IMP OriginalProductsInVideoOverlay;
static IMP OriginalProductPillOverlayDidAddSubview;
static IMP OriginalProductPillControlsDidAddSubview;
static IMP OriginalTimelyShelfDidInsert;
static IMP OriginalTimelyShelfDidUpdate;
static IMP OriginalUpdateTimelyShelfOverlay;
static IMP OriginalUpdateTimelyShelfStateWith;
static IMP OriginalTimelyShelfFrame;
static IMP OriginalTimelyShelfHeightVC;
static IMP OriginalTimelyShelfHeightBar;
static IMP OriginalTimelyShelfHeightInput;
static IMP OriginalPlayerBarShouldShow;
static IMP OriginalAutonavShowEndscreen;
static IMP OriginalWatermarkNodeApply;
static const void *YTKACEWatermarkNodeAssociation = &YTKACEWatermarkNodeAssociation;

static NSUInteger YTKACEProductHiddenCount = 0;

static void YTKACESweepProductViews(UIView *root, BOOL hide);
static void YTKACEApplyProductVisibility(UIView *root);

static BOOL YTKACEOverlayPreference(NSString *key) {
    return YTKACEFeatureEnabled(key);
}

static NSString *YTKACEOverlayToken(UIView *view) {
    return [[NSString stringWithFormat:@"%@ %@ %@",
             NSStringFromClass(view.class),
             view.accessibilityIdentifier ?: @"",
             view.accessibilityLabel ?: @""] lowercaseString];
}

static BOOL YTKACEOverlayTokenMatches(NSString *token,
                                      NSArray<NSString *> *needles) {
    for (NSString *needle in needles) {
        if ([token containsString:needle]) {
            return YES;
        }
    }
    return NO;
}

static NSArray<NSString *> *YTKACEPreviousNextTokens(void) {
    return @[
        @"id.player.previous.button", @"id.player.next.button",
        @"previous.button", @"next.button",
        @"previousbutton", @"nextbutton", @"previous_button", @"next_button",
        @"previous button", @"next button", @"skipprevious", @"skipnext",
        @"replaynextbutton", @"replay_next_button"
    ];
}

static void YTKACESetPreviousNextContainerEnabled(UIView *view, BOOL enabled) {
    if (view == nil) return;
    NSDictionary *baseline = objc_getAssociatedObject(view,
                                                       YTKACEPrevNextParentAssociation);
    if (!enabled) {
        if (baseline == nil) {
            baseline = @{@"interaction": @(view.userInteractionEnabled),
                         @"alpha": @(view.alpha)};
            objc_setAssociatedObject(view, YTKACEPrevNextParentAssociation,
                                     baseline, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.userInteractionEnabled = NO;
        view.alpha = 0.35;
    } else if (baseline != nil) {
        view.userInteractionEnabled = [baseline[@"interaction"] boolValue];
        view.alpha = [baseline[@"alpha"] doubleValue];
        objc_setAssociatedObject(view, YTKACEPrevNextParentAssociation, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void YTKACESetOverlayHidden(UIView *view, BOOL hidden) {
    if (view == nil ||
        [view.accessibilityIdentifier hasPrefix:@"YTKACE"]) {
        return;
    }

    NSNumber *baseline = objc_getAssociatedObject(
        view,
        YTKACEOverlayHiddenAssociation
    );
    if (hidden) {
        if (baseline == nil) {
            objc_setAssociatedObject(
                view,
                YTKACEOverlayHiddenAssociation,
                view.hidden ? @(YTKACEOverlayHiddenByApp) : @(NO),
                OBJC_ASSOCIATION_RETAIN_NONATOMIC
            );
        }
        view.hidden = YES;
        view.userInteractionEnabled = NO;
    } else if (baseline != nil) {
        view.hidden = baseline.integerValue == YTKACEOverlayHiddenByApp
            ? NO
            : baseline.boolValue;
        view.userInteractionEnabled = YES;
        objc_setAssociatedObject(view,
                                 YTKACEOverlayHiddenAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static UIView *YTKACEOverlayIvarView(id owner, const char *ivarName) {
    Ivar ivar = class_getInstanceVariable(object_getClass(owner), ivarName);
    return object_getIvar(owner, ivar);
}

static void YTKACEApplyPreviousNextVisibility(id controlsOverlay, BOOL hidden) {
    YTKACESetOverlayHidden(
        YTKACEOverlayIvarView(controlsOverlay, "_previousButtonView"), hidden);
    YTKACESetOverlayHidden(
        YTKACEOverlayIvarView(controlsOverlay, "_nextButtonView"), hidden);
    YTKACESetOverlayHidden(
        YTKACEOverlayIvarView(controlsOverlay, "_previousButtonViewFrostedGlassView"),
        hidden);
    YTKACESetOverlayHidden(
        YTKACEOverlayIvarView(controlsOverlay, "_nextButtonViewFrostedGlassView"),
        hidden);
}

static BOOL YTKACEIsDarkOverlayView(UIView *view) {
    UIView *root = view.superview;
    if (view.class != UIView.class ||
        ![NSStringFromClass(root.class)
            isEqualToString:@"YTMainAppVideoPlayerOverlayView"] ||
        fabs(CGRectGetWidth(view.bounds) - CGRectGetWidth(root.bounds)) >= 2.0 ||
        fabs(CGRectGetHeight(view.bounds) - CGRectGetHeight(root.bounds)) >= 2.0) {
        return NO;
    }
    NSUInteger index = [root.subviews indexOfObjectIdenticalTo:view];
    if (index == NSNotFound || index + 1 >= root.subviews.count) return NO;
    return [NSStringFromClass(root.subviews[index + 1].class)
        isEqualToString:@"YTMainAppVideoOverlayAccessibilityGlassContainerView"];
}

static BOOL YTKACEMatchesAncestorButton(UIView *view, NSString *accessor) {
    SEL selector = NSSelectorFromString(accessor);
    for (UIView *ancestor = view.superview; ancestor != nil;
         ancestor = ancestor.superview) {
        if (![ancestor respondsToSelector:selector]) continue;
        UIView *button = ((id (*)(id, SEL))objc_msgSend)(ancestor, selector);
        if (![button isKindOfClass:UIView.class]) return NO;
        return button == view || [view isDescendantOfView:button];
    }
    return NO;
}

static BOOL YTKACEOverlayShouldHide(UIView *view) {
    NSString *token = YTKACEOverlayToken(view);
    if (YTKACEOverlayPreference(@"YTKACE.Preference.Overlay.DimmingRemoved") &&
        YTKACEIsDarkOverlayView(view)) {
        return YES;
    }
    if (YTKACEOverlayPreference(@"YTKACE.Preference.Overlay.QuickActionsHidden") &&
        YTKACEOverlayTokenMatches(token, @[
            @"quickaction", @"quick_action", @"actionbar", @"action_bar"
        ])) {
        return YES;
    }
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.ContinueWatchingDisabled") &&
        YTKACEOverlayTokenMatches(token, @[
            @"continuewatching", @"continue_watching"
        ])) {
        return YES;
    }
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.AutoplayHidden") &&
        YTKACEOverlayTokenMatches(token, @[@"autoplay", @"autonav"])) {
        return YES;
    }
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.CaptionsButtonHidden") &&
        YTKACEOverlayTokenMatches(token, @[@"caption", @"subtitle", @"closedcaption"])) {
        return YES;
    }
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.CastHidden") &&
        (YTKACEOverlayTokenMatches(token, @[@"cast", @"airplay", @"routebutton"]) ||
         YTKACEMatchesAncestorButton(view, @"playbackRouteButton"))) {
        return YES;
    }
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.WatermarkHidden") &&
        YTKACEOverlayTokenMatches(token, @[@"watermark", @"branding"])) {
        return YES;
    }
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.InfoCardsHidden") &&
        YTKACEOverlayTokenMatches(token, @[@"infocard", @"info_card", @"cardsbutton"])) {
        return YES;
    }
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.EndScreenHidden") &&
        YTKACEOverlayTokenMatches(token, @[@"endscreen", @"end_screen"])) {
        return YES;
    }
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.PlayPauseHidden") &&
        YTKACEOverlayTokenMatches(token, @[@"playpause", @"play_pause"])) {
        return YES;
    }
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.MoreButtonHidden") &&
        YTKACEOverlayTokenMatches(token, @[@"overflowbutton", @"settingsbutton", @"morebutton"])) {
        return YES;
    }
    return NO;
}

static id YTKACEProductOverlayModelValue(id object, NSString *key) {
    if (object == nil || key.length == 0) return nil;
    @try {
        SEL selector = NSSelectorFromString(key);
        if ([object respondsToSelector:selector]) {
            return ((id (*)(id, SEL))objc_msgSend)(object, selector);
        }
        return [object valueForKey:key];
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static BOOL YTKACEProductOverlayBoolValue(id object, NSString *key) {
    if (object == nil || key.length == 0) return NO;
    @try {
        return [[object valueForKey:key] boolValue];
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

static BOOL YTKACEIsProductOverlayIdentifier(NSString *identifier) {
    if (identifier.length == 0) return NO;
    NSString *token = [identifier lowercaseString];
    if ([token isEqualToString:@"player_overlay_product_in_video"]) return YES;
    if ([token containsString:@"player_overlay"] &&
        [token containsString:@"product"]) {
        return YES;
    }
    return NO;
}

static BOOL YTKACEIsTimelyShelfOverlayIdentifier(NSString *identifier) {
    if (identifier.length == 0) return NO;
    NSString *token = [identifier lowercaseString];
    if ([token isEqualToString:@"player_overlay_timely_shelf"]) return YES;
    if ([token containsString:@"player_overlay"] &&
        [token containsString:@"timely_shelf"]) {
        return YES;
    }
    return NO;
}

static BOOL YTKACEProductPayloadMatches(id object) {
    if (object == nil || [object isKindOfClass:UIView.class]) return NO;
    for (NSString *key in @[@"productsInVideoOverlayRenderer",
                            @"productsInVideoEntity",
                            @"productsInVideoEntityModel",
                            @"productCard",
                            @"shoppingAdInfoCardContentRenderer",
                            @"infoCardProduct"]) {
        if (YTKACEProductOverlayModelValue(object, key) != nil) return YES;
    }
    if (YTKACEProductOverlayBoolValue(object, @"hasProductCard")) {
        return YES;
    }
    if (YTKACEProductOverlayBoolValue(
            object, @"hasShoppingAdInfoCardContentRenderer")) {
        return YES;
    }
    NSString *classToken = [NSStringFromClass([object class]) lowercaseString];
    if (classToken.length != 0 &&
        ([classToken containsString:@"productsinvideo"] ||
         [classToken containsString:@"productinvideo"] ||
         [classToken containsString:@"infocardproduct"] ||
         [classToken containsString:@"shoppingadinfocard"])) {
        return YES;
    }
    return NO;
}

static BOOL YTKACETimelyShelfShoppingPayloadMatches(id object) {
    if (object == nil || [object isKindOfClass:UIView.class]) return NO;
    if (YTKACEProductPayloadMatches(object)) return YES;
    for (NSString *key in @[@"taggedProducts",
                            @"creatorProduct",
                            @"shoppingData"]) {
        if (YTKACEProductOverlayModelValue(object, key) != nil) return YES;
    }
    if (YTKACEProductOverlayBoolValue(object, @"hasTaggedProducts")) {
        return YES;
    }
    NSString *classToken = [NSStringFromClass([object class]) lowercaseString];
    if (classToken.length != 0 &&
        ([classToken containsString:@"shopping"] ||
         [classToken containsString:@"taggedproduct"] ||
         [classToken containsString:@"creatorproduct"] ||
         [classToken containsString:@"merchandise"])) {
        return YES;
    }
    for (NSString *key in @[@"overlayIdentifier", @"elementIdentifier"]) {
        id raw = YTKACEProductOverlayModelValue(object, key);
        if ([raw isKindOfClass:NSString.class] &&
            [[raw lowercaseString] containsString:@"shopping"]) {
            return YES;
        }
    }
    return NO;
}

static id YTKACETimelyShelfElementsRenderer(id overlay) {
    id controller =
        YTKACEProductOverlayModelValue(overlay, @"elementsOverlayViewController");
    return YTKACEProductOverlayModelValue(controller, @"renderer");
}

static BOOL YTKACETimelyShelfElementsShopping(id overlay) {
    NSData *data = YTKACEProductOverlayModelValue(
        YTKACETimelyShelfElementsRenderer(overlay), @"data");
    if (![data isKindOfClass:NSData.class] || data.length == 0) return NO;
    NSData *marker =
        [@"shopping_timely_shelf" dataUsingEncoding:NSASCIIStringEncoding];
    return [data rangeOfData:marker
                     options:0
                       range:NSMakeRange(0, data.length)].location != NSNotFound;
}

BOOL YTKACEProductOverlayMatches(id overlay) {
    if (overlay == nil) return NO;
    NSString *identifier =
        YTKACEProductOverlayModelValue(overlay, @"overlayIdentifier");
    if ([identifier isKindOfClass:NSString.class] &&
        YTKACEIsProductOverlayIdentifier(identifier)) {
        return YES;
    }
    if (YTKACEProductPayloadMatches(overlay)) return YES;
    id renderer = YTKACEProductOverlayModelValue(overlay, @"renderer");
    if (renderer == overlay) renderer = nil;
    NSString *rendererIdentifier = nil;
    if (renderer != nil) {
        rendererIdentifier =
            YTKACEProductOverlayModelValue(renderer, @"overlayIdentifier");
        if ([rendererIdentifier isKindOfClass:NSString.class] &&
            YTKACEIsProductOverlayIdentifier(rendererIdentifier)) {
            return YES;
        }
        if (YTKACEProductPayloadMatches(renderer)) return YES;
    }
    BOOL timely =
        ([identifier isKindOfClass:NSString.class] &&
         YTKACEIsTimelyShelfOverlayIdentifier(identifier)) ||
        ([rendererIdentifier isKindOfClass:NSString.class] &&
         YTKACEIsTimelyShelfOverlayIdentifier(rendererIdentifier));
    if (timely &&
        (YTKACETimelyShelfShoppingPayloadMatches(overlay) ||
         (renderer != nil && YTKACETimelyShelfShoppingPayloadMatches(renderer)) ||
         YTKACETimelyShelfElementsShopping(overlay))) {
        return YES;
    }
    return NO;
}

static BOOL YTKACEShouldDropProductOverlay(id overlay) {
    return YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.ProductsHidden") &&
        YTKACEProductOverlayMatches(overlay);
}

static void YTKACEForwardProductOverlay(id receiver, SEL selector,
                                         id provider, id overlay,
                                         IMP original) {
    if (YTKACEShouldDropProductOverlay(overlay)) return;
    if (original != NULL) {
        ((void (*)(id, SEL, id, id))original)(
            receiver, selector, provider, overlay);
    }
}

static void YTKACEProductPillDidAddSubviewHook(UIView *receiver, SEL selector,
                                                UIView *subview) {
    static Class controlsClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        controlsClass = NSClassFromString(@"YTMainAppControlsOverlayView");
    });
    IMP original = (controlsClass != Nil &&
                    [receiver isKindOfClass:controlsClass])
        ? OriginalProductPillControlsDidAddSubview
        : OriginalProductPillOverlayDidAddSubview;
    if (original != NULL) {
        ((void (*)(id, SEL, id))original)(receiver, selector, subview);
    }
    YTKACEApplyProductVisibility(subview);
}

static NSArray<NSString *> *YTKACEProductPillTokens(void) {
    static NSArray<NSString *> *tokens;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        tokens = @[
            @"product_in_video", @"products_in_video",
            @"tagged_product", @"creator_product",
            @"shopping", @"merchandise",
            @"products", @"tagged"
        ];
    });
    return tokens;
}

// "product" only as the start of a word: labels are localized, and Spanish
// "reproductor" (the player's gear is "Configuración del reproductor")
// would otherwise hide it.
static BOOL YTKACEProductTokenHasBareProduct(NSString *token) {
    NSUInteger start = 0;
    while (start < token.length) {
        const NSRange found = [token rangeOfString:@"product" options:0
                                             range:NSMakeRange(start, token.length - start)];
        if (found.location == NSNotFound) return NO;
        start = NSMaxRange(found);
        if (found.location > 0 &&
            [NSCharacterSet.letterCharacterSet characterIsMember:[token characterAtIndex:found.location - 1]]) {
            continue;
        }
        NSString *rest = [token substringFromIndex:found.location];
        if ([rest hasPrefix:@"production"] || [rest hasPrefix:@"producer"] || [rest hasPrefix:@"productivity"]) continue;
        return YES;
    }
    return NO;
}

static BOOL YTKACEViewLooksLikeProductPill(UIView *view) {
    if (view == nil) return NO;
    // YouTube's own player buttons are never product pills.
    NSString *identifier = view.accessibilityIdentifier;
    if ([identifier hasPrefix:@"id.player."] || [identifier hasPrefix:@"id.autoplay."] ||
        [identifier hasPrefix:@"id.mdx."]) {
        return NO;
    }
    NSString *token = YTKACEOverlayToken(view);
    return YTKACEOverlayTokenMatches(token, YTKACEProductPillTokens()) ||
        YTKACEProductTokenHasBareProduct(token);
}

static void YTKACEProductHiddenCounted(UIView *view, BOOL willHide) {
    NSNumber *baseline = objc_getAssociatedObject(
        view, YTKACEProductHiddenAssociation);
    if (willHide) {
        if (baseline == nil && !view.hidden) YTKACEProductHiddenCount++;
    } else if (baseline != nil) {
        if (YTKACEProductHiddenCount > 0) YTKACEProductHiddenCount--;
    }
}

static BOOL YTKACEProductTokenInString(NSString *string) {
    if (string.length == 0) return NO;
    NSString *token = [string lowercaseString];
    return YTKACEOverlayTokenMatches(token, YTKACEProductPillTokens()) ||
        YTKACEProductTokenHasBareProduct(token);
}

static void YTKACEProductSetHidden(UIView *view, BOOL hidden) {
    if (view == nil ||
        [view.accessibilityIdentifier hasPrefix:@"YTKACE"]) {
        return;
    }

    NSNumber *baseline = objc_getAssociatedObject(
        view,
        YTKACEProductHiddenAssociation
    );
    if (hidden) {
        if (baseline == nil) {
            objc_setAssociatedObject(view,
                                     YTKACEProductHiddenAssociation,
                                     @(view.hidden),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.hidden = YES;
        view.userInteractionEnabled = NO;
    } else if (baseline != nil) {
        view.hidden = baseline.boolValue;
        view.userInteractionEnabled = YES;
        objc_setAssociatedObject(view,
                                 YTKACEProductHiddenAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static UIView *YTKACEFindForeignTextExcept(UIView *view, UIView *skip,
                                               NSUInteger depth) {
    if (view == nil || view == skip || depth > 4) return nil;
    if (view.hidden) return nil;
    if (depth == 0) {
        if (!YTKACEProductTokenInString(view.accessibilityLabel) &&
            view.accessibilityLabel.length > 1) {
            return view;
        }
    } else {
        if (YTKACEProductTokenInString(view.accessibilityLabel)) {
            return nil;
        }
        if (view.accessibilityLabel.length > 1) return view;
    }
    if (depth > 0) {
        if ([view isKindOfClass:UILabel.class]) {
            if (!YTKACEProductTokenInString(((UILabel *)view).text) &&
                ((UILabel *)view).text.length > 1) {
                return view;
            }
        } else if ([view isKindOfClass:UIButton.class]) {
            UIButton *button = (UIButton *)view;
            if (!YTKACEProductTokenInString(button.currentTitle) &&
                button.currentTitle.length > 1) {
                return view;
            }
            if (!YTKACEProductTokenInString(button.accessibilityIdentifier) &&
                button.accessibilityIdentifier.length > 1) {
                return view;
            }
        } else if ([view isKindOfClass:UIControl.class]) {
            if (!YTKACEProductTokenInString(view.accessibilityIdentifier) &&
                view.accessibilityIdentifier.length > 1) {
                return view;
            }
        }
    }
    for (UIView *subview in view.subviews) {
        UIView *found = YTKACEFindForeignTextExcept(subview, skip, depth + 1);
        if (found != nil) return found;
    }
    return nil;
}

static void YTKACEHideProductPill(UIView *pill, BOOL hide) {
    YTKACEProductHiddenCounted(pill, hide);
    YTKACEProductSetHidden(pill, hide);
    if (!hide) return;
    UIView *child = pill;
    for (NSUInteger level = 0; level < 4; level++) {
        UIView *parent = child.superview;
        if (parent == nil || parent == child) break;
        NSString *parentClass = NSStringFromClass(parent.class);
        if ([parentClass containsString:@"VideoPlayerOverlay"] ||
            [parentClass containsString:@"ControlsOverlay"]) {
            break;
        }
        CGFloat h = CGRectGetHeight(parent.bounds);
        if (h <= 0.5 || h > 320.0) {
            if (!YTKACEViewLooksLikeProductPill(parent)) break;
        }
        if (YTKACEFindForeignTextExcept(parent, child, 0) != nil) break;
        YTKACEProductHiddenCounted(parent, YES);
        YTKACEProductSetHidden(parent, YES);
        child = parent;
    }
    if (child.superview != nil) {
        [child.superview setNeedsLayout];
    }
}

static void YTKACESetOverlayForcedVisible(UIView *view, BOOL forced) {
    NSDictionary *baseline = objc_getAssociatedObject(
        view,
        YTKACEOverlayForcedAssociation
    );
    if (forced) {
        if (baseline == nil) {
            baseline = @{@"hidden": @(view.hidden), @"alpha": @(view.alpha)};
            objc_setAssociatedObject(view,
                                     YTKACEOverlayForcedAssociation,
                                     baseline,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.hidden = NO;
        view.alpha = 1.0;
    } else if (baseline != nil) {
        view.hidden = [baseline[@"hidden"] boolValue];
        view.alpha = [baseline[@"alpha"] doubleValue];
        objc_setAssociatedObject(view,
                                 YTKACEOverlayForcedAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void YTKACEApplyOverlayBehavior(UIView *view) {
    NSString *token = YTKACEOverlayToken(view);
    BOOL playPause = YTKACEOverlayTokenMatches(token, @[
        @"playpause", @"play_pause", @"playbackbutton"
    ]);
    BOOL control = [view isKindOfClass:UIControl.class] ||
        YTKACEOverlayTokenMatches(token, @[@"control", @"button"]);
    BOOL force = (YTKACEOverlayPreference(@"YTKACE.Preference.Overlay.AlwaysShowPlayPause") && playPause) ||
        (YTKACEOverlayPreference(@"YTKACE.Preference.Overlay.AlwaysShowControls") && control);
    YTKACESetOverlayForcedVisible(view, force);

    BOOL previousNext = YTKACEOverlayTokenMatches(
        token, YTKACEPreviousNextTokens());
    BOOL disablePreviousNext = YTKACEOverlayPreference(
        @"YTKACE.Preference.Overlay.PreviousNextDisabled");
    if ([view isKindOfClass:UIControl.class]) {
        UIControl *controlView = (UIControl *)view;
        NSNumber *baseline = objc_getAssociatedObject(
            view,
            YTKACEOverlayEnabledAssociation
        );
        if (disablePreviousNext && previousNext) {
            if (baseline == nil) {
                objc_setAssociatedObject(view,
                                         YTKACEOverlayEnabledAssociation,
                                         @(controlView.enabled),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            controlView.enabled = NO;
            controlView.alpha = 0.35;
        } else if (baseline != nil) {
            controlView.enabled = baseline.boolValue;
            controlView.alpha = 1.0;
            objc_setAssociatedObject(view,
                                     YTKACEOverlayEnabledAssociation,
                                     nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    if (previousNext) {
        UIView *container = view.superview;
        if ([NSStringFromClass(container.class)
                containsString:@"TransportControlsButtonView"]) {
            YTKACESetPreviousNextContainerEnabled(container,
                                                   !disablePreviousNext);
        }
    }

    NSValue *transform = objc_getAssociatedObject(
        view,
        YTKACEOverlayTransformAssociation
    );
    if (YTKACEOverlayPreference(@"YTKACE.Preference.Overlay.CompactPreviousNext") && previousNext) {
        if (transform == nil) {
            objc_setAssociatedObject(view,
                                     YTKACEOverlayTransformAssociation,
                                     [NSValue valueWithCGAffineTransform:view.transform],
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.transform = CGAffineTransformScale(
            transform != nil ? transform.CGAffineTransformValue : view.transform,
            0.78,
            0.78
        );
    } else if (transform != nil) {
        view.transform = transform.CGAffineTransformValue;
        objc_setAssociatedObject(view,
                                 YTKACEOverlayTransformAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    for (UIGestureRecognizer *recognizer in view.gestureRecognizers) {
        if (![recognizer isKindOfClass:UITapGestureRecognizer.class] ||
            ((UITapGestureRecognizer *)recognizer).numberOfTapsRequired < 2) {
            continue;
        }
        NSNumber *baseline = objc_getAssociatedObject(
            recognizer,
            YTKACEDoubleTapAssociation
        );
        if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.DoubleTapDisabled")) {
            if (baseline == nil) {
                objc_setAssociatedObject(recognizer,
                                         YTKACEDoubleTapAssociation,
                                         @(recognizer.enabled),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            recognizer.enabled = NO;
        } else if (baseline != nil) {
            recognizer.enabled = baseline.boolValue;
            objc_setAssociatedObject(recognizer,
                                     YTKACEDoubleTapAssociation,
                                     nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

static void YTKACEApplyOverlayTree(UIView *view) {
    YTKACEApplyOverlayBehavior(view);
    YTKACESetOverlayHidden(view, YTKACEOverlayShouldHide(view));
    for (UIView *subview in view.subviews) {
        YTKACEApplyOverlayTree(subview);
    }
}

static void YTKACEApplyOverlaySelectors(id overlay) {
    NSDictionary<NSString *, NSString *> *selectors = @{
        @"autoplaySwitch": @"YTKACE.Preference.Overlay.AutoplayHidden",
        @"autoplayButton": @"YTKACE.Preference.Overlay.AutoplayHidden",
        @"captionsButton": @"YTKACE.Preference.Overlay.CaptionsButtonHidden",
        @"closedCaptionsButton": @"YTKACE.Preference.Overlay.CaptionsButtonHidden",
        @"castButton": @"YTKACE.Preference.Overlay.CastHidden",
        @"playbackRouteButton": @"YTKACE.Preference.Overlay.CastHidden",
        @"closedCaptionsOrSubtitlesButton": @"YTKACE.Preference.Overlay.CaptionsButtonHidden",
        @"infoCardButton": @"YTKACE.Preference.Overlay.InfoCardsHidden",
        @"watermarkView": @"YTKACE.Preference.Overlay.WatermarkHidden",
        @"featuredChannelWatermarkImageView": @"YTKACE.Preference.Overlay.WatermarkHidden",
        @"endscreenView": @"YTKACE.Preference.Overlay.EndScreenHidden",
        @"creatorEndscreenView": @"YTKACE.Preference.Overlay.EndScreenHidden",
        @"playPauseButton": @"YTKACE.Preference.Overlay.PlayPauseHidden",
        @"overflowButton": @"YTKACE.Preference.Overlay.MoreButtonHidden",
        @"settingsButton": @"YTKACE.Preference.Overlay.MoreButtonHidden"
    };
    for (NSString *name in selectors) {
        SEL selector = NSSelectorFromString(name);
        if (![overlay respondsToSelector:selector]) {
            continue;
        }
        id value = ((id (*)(id, SEL))objc_msgSend)(overlay, selector);
        if ([value isKindOfClass:UIView.class]) {
            YTKACESetOverlayHidden(value,
                                   YTKACEFeatureEnabled(selectors[name]));
        }
    }
}

static void YTKACESweepProductViews(UIView *root, BOOL hide) {
    if (root == nil) return;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    while (stack.count != 0) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        if (view.hidden &&
            objc_getAssociatedObject(view,
                                     YTKACEProductHiddenAssociation) != nil) {
            if (!hide) {
                YTKACEProductHiddenCounted(view, NO);
                YTKACEProductSetHidden(view, NO);
            } else {
                continue;
            }
        }
        if (hide && YTKACEViewLooksLikeProductPill(view)) {
            YTKACEHideProductPill(view, YES);
            continue;
        }
        if (!hide &&
            objc_getAssociatedObject(view,
                                     YTKACEProductHiddenAssociation) != nil) {
            YTKACEProductHiddenCounted(view, NO);
            YTKACEProductSetHidden(view, NO);
        }
        [stack addObjectsFromArray:view.subviews];
    }
}

static void YTKACEApplyProductVisibility(UIView *root) {
    if (root == nil) return;
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.ProductsHidden")) {
        YTKACESweepProductViews(root, YES);
    } else if (YTKACEProductHiddenCount > 0) {
        YTKACESweepProductViews(root, NO);
        if (YTKACEProductHiddenCount > 0) {
            YTKACEProductHiddenCount = 0;
        }
    }
}

BOOL YTKACEProductIdentifierMatches(NSString *identifier) {
    if (identifier.length == 0) return NO;
    return YTKACEProductTokenInString(identifier);
}

static id YTKACEElementsValue(id object, NSString *selectorName) {
    SEL selector = NSSelectorFromString(selectorName);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL YTKACENodeIsInVideoSubtitle(id node) {
    id controller = YTKACEElementsValue(node, @"nodeController");
    for (NSUInteger depth = 0; controller != nil && depth < 8; depth++) {
        id component = YTKACEElementsValue(controller, @"owningComponent");
        if (component != nil) {
            NSString *uri = [YTKACEElementsValue(component, @"templateURI") description];
            return [uri hasPrefix:@"video_subtitle.eml"];
        }
        controller = YTKACEElementsValue(controller, @"parent");
    }
    return NO;
}

static BOOL YTKACESubtitleSeparatorCharacter(unichar character, BOOL *bullet) {
    if (character == 0x2022 || character == 0x00B7) {
        *bullet = YES;
        return YES;
    }
    return [NSCharacterSet.whitespaceCharacterSet characterIsMember:character];
}

static NSArray<NSValue *> *YTKACESubtitleSeparators(NSString *string) {
    NSMutableArray<NSValue *> *separators = [NSMutableArray array];
    NSUInteger length = string.length;
    for (NSUInteger index = 0; index < length;) {
        BOOL bullet = NO;
        NSUInteger start = index;
        while (index < length &&
               YTKACESubtitleSeparatorCharacter([string characterAtIndex:index], &bullet)) {
            index++;
        }
        if (index == start) {
            index++;
            continue;
        }
        if (index - start >= 2 || bullet) {
            [separators addObject:[NSValue valueWithRange:NSMakeRange(start, index - start)]];
        }
    }
    return separators;
}

static BOOL YTKACEIsProductCount(NSString *segment) {
    NSString *text = [segment lowercaseString];
    if (text.length == 0 ||
        ![NSCharacterSet.decimalDigitCharacterSet characterIsMember:[text characterAtIndex:0]] ||
        !YTKACEProductTokenHasBareProduct(text)) {
        return NO;
    }
    NSArray<NSString *> *words = [text componentsSeparatedByCharactersInSet:
        NSCharacterSet.whitespaceCharacterSet];
    return words.count <= 2;
}

NSAttributedString *YTKACESubtitleWithoutProductCount(id node, NSAttributedString *text) {
    if (![text isKindOfClass:NSAttributedString.class] || text.length == 0 ||
        [text.string rangeOfString:@"product"
                           options:NSCaseInsensitiveSearch].location == NSNotFound ||
        !YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.ProductsHidden")) {
        return text;
    }
    NSString *string = text.string;
    NSArray<NSValue *> *separators = YTKACESubtitleSeparators(string);
    NSMutableArray<NSValue *> *pieces = [NSMutableArray array];
    NSMutableIndexSet *counts = [NSMutableIndexSet indexSet];
    NSMutableIndexSet *gaps = [NSMutableIndexSet indexSet];
    NSUInteger start = 0;
    for (NSUInteger slot = 0; slot <= separators.count; slot++) {
        NSRange separator = slot < separators.count ? separators[slot].rangeValue
                                                    : NSMakeRange(string.length, 0);
        NSRange segment = NSMakeRange(start, separator.location - start);
        if (segment.length != 0) {
            if (YTKACEIsProductCount([string substringWithRange:segment])) {
                [counts addIndex:pieces.count];
            }
            [pieces addObject:[NSValue valueWithRange:segment]];
        }
        if (separator.length != 0) {
            [gaps addIndex:pieces.count];
            [pieces addObject:[NSValue valueWithRange:separator]];
        }
        start = NSMaxRange(separator);
    }
    if (counts.count == 0 || !YTKACENodeIsInVideoSubtitle(node)) return text;

    NSMutableAttributedString *filtered = [NSMutableAttributedString new];
    BOOL leading = separators.count != 0 && separators.firstObject.rangeValue.location == 0;
    BOOL kept = NO;
    NSRange pending = NSMakeRange(NSNotFound, 0);
    for (NSUInteger index = 0; index < pieces.count; index++) {
        NSRange range = pieces[index].rangeValue;
        if ([gaps containsIndex:index]) {
            pending = range;
            continue;
        }
        if ([counts containsIndex:index]) continue;
        if (pending.location != NSNotFound && (kept || leading)) {
            [filtered appendAttributedString:[text attributedSubstringFromRange:pending]];
        }
        [filtered appendAttributedString:[text attributedSubstringFromRange:range]];
        kept = YES;
        pending = NSMakeRange(NSNotFound, 0);
    }
    BOOL trailing = separators.count != 0 &&
        NSMaxRange(separators.lastObject.rangeValue) == string.length;
    if (trailing && pending.location != NSNotFound && (kept || leading)) {
        [filtered appendAttributedString:[text attributedSubstringFromRange:pending]];
    }
    return filtered;
}

static IMP OriginalTextNodeSetNodeController;

static void YTKACETextNodeSetNodeController(id receiver, SEL selector, id controller) {
    if (OriginalTextNodeSetNodeController != NULL) {
        ((void (*)(id, SEL, id))OriginalTextNodeSetNodeController)(receiver, selector,
                                                                   controller);
    }
    NSAttributedString *text = YTKACEElementsValue(receiver, @"attributedText");
    NSAttributedString *filtered = YTKACESubtitleWithoutProductCount(receiver, text);
    if (filtered != text) {
        ((void (*)(id, SEL, id))objc_msgSend)(
            receiver, NSSelectorFromString(@"setAttributedText:"), filtered);
    }
}

BOOL YTKACEViewIsInsidePlayerOverlay(UIView *view) {
    NSUInteger depth = 0;
    for (UIView *node = view; node != nil && depth < 12;
         node = node.superview, depth++) {
        NSString *className = NSStringFromClass(node.class);
        if ([className isEqualToString:@"YTMainAppVideoPlayerOverlayView"] ||
            [className isEqualToString:@"YTMainAppControlsOverlayView"]) {
            return YES;
        }
    }
    return NO;
}

void YTKACEHideProductSubtree(UIView *root) {
    if (root == nil || !YTKACEViewIsInsidePlayerOverlay(root)) return;
    YTKACESweepProductViews(root, YES);
}

static void YTKACESweepFullscreenButtons(UIView *root, UIView *overlay);

static void YTKACEVideoOverlayLayout(UIView *receiver, SEL selector) {
    if (OriginalVideoOverlayLayout != NULL) {
        ((void (*)(id, SEL))OriginalVideoOverlayLayout)(receiver, selector);
    }
    YTKACEApplyOverlaySelectors(receiver);
    YTKACEApplyProductVisibility(receiver);
    // The fullscreen bottom-left bar can be rebuilt without its own layout
    // hook running; this pass reaches it from the player overlay.
    YTKACESweepFullscreenButtons(receiver.window ?: receiver, receiver);
    if (YTKACEOverlayPreference(@"YTKACE.Preference.Overlay.DimmingRemoved")) {
        for (UIView *subview in receiver.subviews) {
            if (YTKACEIsDarkOverlayView(subview)) {
                YTKACESetOverlayHidden(subview, YES);
            }
        }
    }
}

static void YTKACEDidUpdatePlayerOverlayContent(id receiver, SEL selector,
                                                 id provider, id overlay) {
    YTKACEForwardProductOverlay(receiver, selector, provider, overlay,
                                 OriginalDidUpdatePlayerOverlayContent);
}

static BOOL YTKACEHasProductsInVideoOverlay(id receiver, SEL selector) {
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.ProductsHidden")) return NO;
    return OriginalHasProductsInVideoOverlay != NULL &&
        ((BOOL (*)(id, SEL))OriginalHasProductsInVideoOverlay)(receiver, selector);
}

static id YTKACEProductsInVideoOverlay(id receiver, SEL selector) {
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.ProductsHidden")) return nil;
    return OriginalProductsInVideoOverlay == NULL ? nil :
        ((id (*)(id, SEL))OriginalProductsInVideoOverlay)(receiver, selector);
}

static void YTKACETimelyShelfDidInsert(id receiver, SEL selector,
                                         id provider, id overlay) {
    YTKACEForwardProductOverlay(receiver, selector, provider, overlay,
                                 OriginalTimelyShelfDidInsert);
}

static void YTKACETimelyShelfDidUpdate(id receiver, SEL selector,
                                        id provider, id overlay) {
    YTKACEForwardProductOverlay(receiver, selector, provider, overlay,
                                 OriginalTimelyShelfDidUpdate);
}

static void YTKACEUpdateTimelyShelfOverlay(id receiver, SEL selector,
                                            id overlay) {
    if (YTKACEShouldDropProductOverlay(overlay)) {
        return;
    }
    if (OriginalUpdateTimelyShelfOverlay != NULL) {
        ((void (*)(id, SEL, id))OriginalUpdateTimelyShelfOverlay)(
            receiver, selector, overlay);
    }
}

static BOOL YTKACETimelyShelfOverlayIsProduct(id overlay) {
    if (overlay == nil) return NO;
    id renderer = YTKACETimelyShelfElementsRenderer(overlay);
    if (renderer == nil) return YTKACEProductOverlayMatches(overlay);
    NSNumber *cached =
        objc_getAssociatedObject(renderer, YTKACETimelyShelfProductAssociation);
    if (cached == nil) {
        cached = @(YTKACEProductOverlayMatches(overlay));
        objc_setAssociatedObject(renderer, YTKACETimelyShelfProductAssociation,
                                 cached, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return cached.boolValue;
}

static BOOL YTKACETimelyShelfShowsProduct(id manager) {
    if (manager == nil) return NO;
    id active =
        YTKACEProductOverlayModelValue(manager, @"activeTimelyShelfOverlay");
    if (active != nil) return YTKACETimelyShelfOverlayIsProduct(active);
    if (YTKACEProductOverlayBoolValue(manager,
                                      @"isIosMultipleTimelyShelvesEnabled")) {
        return NO;
    }
    NSDictionary *shelves =
        YTKACEProductOverlayModelValue(manager, @"timelyShelfDictionary");
    if (![shelves isKindOfClass:NSDictionary.class]) return NO;
    for (id overlay in shelves.allValues) {
        if (YTKACETimelyShelfOverlayIsProduct(overlay)) return YES;
    }
    return NO;
}

static id YTKACETimelyShelfManagerForOwner(id owner) {
    SEL managerSelector = NSSelectorFromString(@"timelyShelfStateManager");
    if (![owner respondsToSelector:managerSelector] &&
        [owner respondsToSelector:@selector(delegate)]) {
        owner = ((id (*)(id, SEL))objc_msgSend)(owner, @selector(delegate));
    }
    if (![owner respondsToSelector:managerSelector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(owner, managerSelector);
}

static void YTKACEUpdateTimelyShelfStateWith(id receiver, SEL selector,
                                              NSInteger state) {
    if (state != YTKACETimelyShelfStateHidden &&
        YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.ProductsHidden") &&
        YTKACETimelyShelfShowsProduct(receiver)) {
        state = YTKACETimelyShelfStateHidden;
    }
    if (OriginalUpdateTimelyShelfStateWith != NULL) {
        ((void (*)(id, SEL, NSInteger))OriginalUpdateTimelyShelfStateWith)(
            receiver, selector, state);
    }
}

static void YTKACETimelyShelfFrame(id receiver, SEL selector,
                                    id shelf, CGRect overlayBounds) {
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.ProductsHidden") &&
        YTKACETimelyShelfOverlayIsProduct(shelf)) {
        id view = YTKACEProductOverlayModelValue(shelf, @"overlayView");
        if ([view isKindOfClass:UIView.class]) {
            UIView *shelfView = (UIView *)view;
            YTKACEProductHiddenCounted(shelfView, YES);
            YTKACEProductSetHidden(shelfView, YES);
            shelfView.frame = CGRectZero;
        }
        return;
    }
    if (OriginalTimelyShelfFrame != NULL) {
        ((void (*)(id, SEL, id, CGRect))OriginalTimelyShelfFrame)(
            receiver, selector, shelf, overlayBounds);
    }
}

static CGFloat YTKACETimelyShelfHeightHook(id receiver, SEL selector) {
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.ProductsHidden") &&
        YTKACETimelyShelfShowsProduct(
            YTKACETimelyShelfManagerForOwner(receiver))) {
        return 0.0;
    }
    static Class barClass;
    static Class inputClass;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        barClass = NSClassFromString(@"YTPlayerBarController");
        inputClass = NSClassFromString(@"YTPlayerBarLayoutInput");
    });
    IMP original = OriginalTimelyShelfHeightVC;
    if (barClass != Nil && [receiver isKindOfClass:barClass]) {
        original = OriginalTimelyShelfHeightBar;
    } else if (inputClass != Nil && [receiver isKindOfClass:inputClass]) {
        original = OriginalTimelyShelfHeightInput;
    }
    return original == NULL ? 0.0 :
        ((CGFloat (*)(id, SEL))original)(receiver, selector);
}

static BOOL YTKACEShouldHidePreviousButton(id receiver, SEL selector) {
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.PreviousNextHidden")) return YES;
    // seeking works without a previous video
    if (YTKACEPreviousNextSeekSeconds() > 0) return NO;
    return OriginalShouldHidePreviousButton == NULL
        ? NO
        : ((BOOL (*)(id, SEL))OriginalShouldHidePreviousButton)(
            receiver, selector);
}

static BOOL YTKACEShouldHideNextButton(id receiver, SEL selector) {
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.PreviousNextHidden")) return YES;
    if (YTKACEPreviousNextSeekSeconds() > 0) return NO;
    return OriginalShouldHideNextButton == NULL
        ? NO
        : ((BOOL (*)(id, SEL))OriginalShouldHideNextButton)(
            receiver, selector);
}

static void YTKACESetPreviousButtonEnabled(id receiver, SEL selector, BOOL enabled) {
    ((void (*)(id, SEL, BOOL))OriginalSetPreviousButtonEnabled)(
        receiver, selector, enabled || YTKACEPreviousNextSeekSeconds() > 0);
    YTKACEApplyPreviousNextVisibility(
        receiver,
        YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.PreviousNextHidden"));
}

static void YTKACESetNextButtonEnabled(id receiver, SEL selector, BOOL enabled) {
    ((void (*)(id, SEL, BOOL))OriginalSetNextButtonEnabled)(
        receiver, selector, enabled || YTKACEPreviousNextSeekSeconds() > 0);
    YTKACEApplyPreviousNextVisibility(
        receiver,
        YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.PreviousNextHidden"));
}

static BOOL YTKACEPlayerBarShouldShow(id receiver, SEL selector, id controller) {
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.ProgressAlwaysVisible")) {
        return YES;
    }
    return ((BOOL (*)(id, SEL, id))OriginalPlayerBarShouldShow)(receiver, selector, controller);
}

static BOOL YTKACEAutonavFlag(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [object respondsToSelector:selector] && ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
}

static void YTKACEAutonavShowEndscreen(id receiver, SEL selector) {
    if (!YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.AutoplayPromptHidden")) {
        if (OriginalAutonavShowEndscreen != NULL) {
            ((void (*)(id, SEL))OriginalAutonavShowEndscreen)(receiver, selector);
        }
        return;
    }
    SEL delegateGetter = NSSelectorFromString(@"endscreenDelegate");
    id delegate = [receiver respondsToSelector:delegateGetter] ?
        ((id (*)(id, SEL))objc_msgSend)(receiver, delegateGetter) : nil;
    SEL play = NSSelectorFromString(@"playAutonav");
    if ((YTKACEAutonavFlag(receiver, @"shouldAutonavInBackground") ||
         YTKACEAutonavFlag(receiver, @"shouldStartCountdown")) &&
        !YTKACEAutonavFlag(delegate, @"isVideoInSingleLoop") &&
        [receiver respondsToSelector:play]) {
        ((void (*)(id, SEL))objc_msgSend)(receiver, play);
    }
}

static void YTKACEApplyWatermarkNode(id node) {
    BOOL hide = YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.WatermarkHidden");
    if (!hide && objc_getAssociatedObject(node, YTKACEWatermarkNodeAssociation) == nil) return;
    objc_setAssociatedObject(node, YTKACEWatermarkNodeAssociation, hide ? @YES : nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(node, NSSelectorFromString(@"setHidden:"), hide);
}

static void YTKACEWatermarkNodeApply(id receiver, SEL selector) {
    if (OriginalWatermarkNodeApply != NULL) {
        ((void (*)(id, SEL))OriginalWatermarkNodeApply)(receiver, selector);
    }
    SEL getter = NSSelectorFromString(@"accessibilityIdentifier");
    if (![receiver respondsToSelector:getter] ||
        ![receiver respondsToSelector:NSSelectorFromString(@"setHidden:")]) {
        return;
    }
    id identifier = ((id (*)(id, SEL))objc_msgSend)(receiver, getter);
    if (![identifier isKindOfClass:NSString.class] || ![identifier isEqualToString:@"watermark_image"]) return;
    if (NSThread.isMainThread) {
        YTKACEApplyWatermarkNode(receiver);
        return;
    }
    __weak id weakNode = receiver;
    dispatch_async(dispatch_get_main_queue(), ^{
        id node = weakNode;
        if (node != nil) YTKACEApplyWatermarkNode(node);
    });
}

static NSString *const YTKACEFullscreenActionsKey =
    @"YTKACE.Preference.Overlay.FullscreenActionsHidden";

static CGFloat const YTKACEFullscreenActionsReservedHeight = 34.0;

static IMP OriginalFullscreenActionsLayout;
static IMP OriginalFullscreenEngagementLayout;
static IMP OriginalFullscreenActionBarHeight;
static IMP OriginalFullscreenActionsSizeThatFits;
static void YTKACEApplyHidden(UIView *view, NSString *key) {
    const BOOL hidden = YTKACEFeatureEnabled(key);
    if (view.hidden != hidden) view.hidden = hidden;
}

// Fullscreen bar (under the progress bar): a pill of buttons on the left and
// More videos on the right, both built from Elements nodes. Hidden buttons are
// collapsed to zero width so the pill shrinks to the ones left.
typedef struct { NSInteger unit; CGFloat value; } YTKACEDimension;
typedef struct {
    YTKACEDimension top, left, bottom, right, start, end, horizontal, vertical, all;
} YTKACEEdgeInsets;
static const void *YTKACEFullscreenCollapsedKey = &YTKACEFullscreenCollapsedKey;
static const void *YTKACEFullscreenWidthsKey = &YTKACEFullscreenWidthsKey;
static const void *YTKACEFullscreenMarginKey = &YTKACEFullscreenMarginKey;
static const void *YTKACEFullscreenGapKey = &YTKACEFullscreenGapKey;
static const void *YTKACEFullscreenPillWidthsKey = &YTKACEFullscreenPillWidthsKey;

static id YTKACEFullscreenGet(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return object != nil && [object respondsToSelector:selector]
        ? ((id (*)(id, SEL))objc_msgSend)(object, selector) : nil;
}

static void YTKACEFullscreenRelayout(id node) {
    for (id current = node; current != nil; current = YTKACEFullscreenGet(current, @"supernode")) {
        SEL invalidate = NSSelectorFromString(@"invalidateCalculatedLayout");
        if ([current respondsToSelector:invalidate]) ((void (*)(id, SEL))objc_msgSend)(current, invalidate);
        SEL needs = NSSelectorFromString(@"setNeedsLayout");
        if ([current respondsToSelector:needs]) ((void (*)(id, SEL))objc_msgSend)(current, needs);
    }
}

static void YTKACEFullscreenSetDimension(id style, NSString *name, YTKACEDimension value) {
    SEL setter = NSSelectorFromString([NSString stringWithFormat:@"set%@%@:",
        [name substringToIndex:1].uppercaseString, [name substringFromIndex:1]]);
    if ([style respondsToSelector:setter]) {
        ((void (*)(id, SEL, YTKACEDimension))objc_msgSend)(style, setter, value);
    }
}

static YTKACEDimension YTKACEFullscreenGetDimension(id style, NSString *name) {
    SEL getter = NSSelectorFromString(name);
    YTKACEDimension value = {0, 0};
    if ([style respondsToSelector:getter]) {
        value = ((YTKACEDimension (*)(id, SEL))objc_msgSend)(style, getter);
    }
    return value;
}

static BOOL YTKACEFullscreenCollapse(id node, BOOL collapse) {
    if (node == nil) return NO;
    if ([objc_getAssociatedObject(node, YTKACEFullscreenCollapsedKey) boolValue] == collapse) return NO;
    id style = YTKACEFullscreenGet(node, @"style");
    // Width collapses the node; margins/padding can still leave a visible gap in
    // the pill (notably the trailing "..." / overflow button's wrapper slot).
    NSArray<NSString *> *names = @[@"width", @"minWidth", @"maxWidth",
                                   @"marginLeft", @"marginRight", @"marginStart", @"marginEnd",
                                   @"marginHorizontal", @"paddingLeft", @"paddingRight",
                                   @"paddingStart", @"paddingEnd", @"paddingHorizontal"];
    if (collapse) {
        // If a layout gap was applied to margins, restore the original margin
        // baseline before snapshotting/zeroing so inflated gap margins can't leak.
        NSValue *marginSaved = objc_getAssociatedObject(node, YTKACEFullscreenMarginKey);
        SEL marginGetter = NSSelectorFromString(@"margin");
        SEL marginSetter = NSSelectorFromString(@"setMargin:");
        if (marginSaved != nil && [style respondsToSelector:marginGetter] && [style respondsToSelector:marginSetter]) {
            YTKACEEdgeInsets margin;
            [marginSaved getValue:&margin];
            ((void (*)(id, SEL, YTKACEEdgeInsets))objc_msgSend)(style, marginSetter, margin);
        }
        objc_setAssociatedObject(node, YTKACEFullscreenGapKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(node, YTKACEFullscreenMarginKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        NSMutableArray *saved = [NSMutableArray array];
        for (NSString *name in names) {
            YTKACEDimension value = YTKACEFullscreenGetDimension(style, name);
            [saved addObject:[NSValue valueWithBytes:&value objCType:@encode(YTKACEDimension)]];
        }
        objc_setAssociatedObject(node, YTKACEFullscreenWidthsKey, saved, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSArray<NSValue *> *saved = objc_getAssociatedObject(node, YTKACEFullscreenWidthsKey);
    for (NSUInteger index = 0; index < names.count; index++) {
        YTKACEDimension value = {1, 0}; // point, 0
        if (!collapse) {
            value = (YTKACEDimension){0, 0};
            if (index < saved.count) [saved[index] getValue:&value];
        }
        YTKACEFullscreenSetDimension(style, names[index], value);
    }
    if (!collapse) {
        // Recompute gap for the current layout position on next order pass.
        objc_setAssociatedObject(node, YTKACEFullscreenGapKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(node, YTKACEFullscreenMarginKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    SEL hidden = NSSelectorFromString(@"setHidden:");
    if ([node respondsToSelector:hidden]) ((void (*)(id, SEL, BOOL))objc_msgSend)(node, hidden, collapse);
    objc_setAssociatedObject(node, YTKACEFullscreenCollapsedKey, @(collapse), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}

static NSString *YTKACEFullscreenID(id node) {
    id value = YTKACEFullscreenGet(node, @"accessibilityIdentifier");
    return [value isKindOfClass:NSString.class] ? value : @"";
}

static NSArray *YTKACEFullscreenChildren(id node) {
    NSArray *children = YTKACEFullscreenGet(node, @"yogaChildren");
    return [children isKindOfClass:NSArray.class] ? children : @[];
}

// The bar's nodes:
//   root > wrapper > [pill, spacer, More videos]
//   pill > [glass, wrapper > like, wrapper > dislike, ..., wrapper > ⋯]
// Wrappers have no size of their own; each button is the one node inside.
static id YTKACEFullscreenButton(id slot) {
    if (YTKACEFullscreenID(slot).length != 0) return slot;
    for (id child in YTKACEFullscreenChildren(slot)) {
        if (YTKACEFullscreenID(child).length != 0) return child;
    }
    return nil;
}

static BOOL YTKACEFullscreenIsPill(id group) {
    for (id slot in YTKACEFullscreenChildren(group)) {
        if ([YTKACEFullscreenID(YTKACEFullscreenButton(slot)) isEqualToString:@"id.video.like.button"]) return YES;
    }
    return NO;
}

// Some bars have no Like button (iPad, some videos: just ⋯ and chat). Then the pill is the
// first group holding any of YouTube's bar buttons.
static BOOL YTKACEFullscreenHasBarButton(id group) {
    static NSSet<NSString *> *ids;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ids = [NSSet setWithArray:@[@"id.video.like.button", @"id.video.dislike.button", @"id.video.add_to.button",
                                    @"id.video.share.button", @"id.player.chat.toggle.button", @"id.elements.button"]];
    });
    for (id slot in YTKACEFullscreenChildren(group)) {
        NSString *identifier = YTKACEFullscreenID(YTKACEFullscreenButton(slot));
        if (identifier != nil && [ids containsObject:identifier]) return YES;
    }
    return NO;
}

static const void *YTKACEFullscreenNameKey = &YTKACEFullscreenNameKey;

// YTKACE's buttons in the fullscreen zone, as [{id, width}] in their own
// order. Each gets a gap of that width in YouTube's pill, placed by the saved
// order (which names YouTube's buttons and ours), and OverlayButtonHost lays
// the button over it. The gap is a margin on the YouTube button next to it.
// Extra nodes in the pill never become real subnodes, and Texture crashes
// when it later inserts a button at a position counted with them.
NSArray<NSDictionary *> *YTKACEFullscreenGroups = nil;


static __weak id YTKACEFullscreenLivePill;
// group id -> {slot, offset, width, gap, after}
static NSDictionary<NSString *, NSDictionary *> *YTKACEFullscreenAnchors;

// Finds element's spot in a layout tree, relative to the tree's node.
static BOOL YTKACEFindInLayout(id layout, id element, CGPoint origin, int depth, CGRect *frame) {
    if (layout == nil || depth > 6) return NO;
    for (id sublayout in YTKACEFullscreenGet(layout, @"sublayouts")) {
        CGPoint position = ((CGPoint (*)(id, SEL))objc_msgSend)(sublayout, NSSelectorFromString(@"position"));
        CGSize size = ((CGSize (*)(id, SEL))objc_msgSend)(sublayout, NSSelectorFromString(@"size"));
        CGPoint at = CGPointMake(origin.x + (isfinite(position.x) ? position.x : 0.0),
                                 origin.y + (isfinite(position.y) ? position.y : 0.0));
        if (YTKACEFullscreenGet(sublayout, @"layoutElement") == element) {
            *frame = (CGRect){at, size};
            return YES;
        }
        if (YTKACEFindInLayout(sublayout, element, at, depth + 1, frame)) return YES;
    }
    return NO;
}

// YouTube lays the left pill out at the width of all its buttons. Collapsing a
// button with a Remove switch shrinks its node, but the pill (and its glass)
// can keep the width it was given, leaving a wide capsule with a few icons in
// it. When some buttons are hidden, pin the pill and its glass to the width of
// the slots that are still visible; restore the original widths when nothing
// is hidden.
static void YTKACEFullscreenFitPill(id pill, NSArray *slots, NSArray<NSNumber *> *visible, BOOL shrink) {
    if (pill == nil || slots.count == 0) return;
    id style = YTKACEFullscreenGet(pill, @"style");
    if (style == nil) return;

    // Every non-slot child of the pill is part of its glass/background. Fit all
    // of them, not just the first: when YouTube adds more than one layer (or the
    // order changes) fitting only one left the other at the old width, which is
    // the empty capsule the Remove switches used to leave.
    NSMutableArray *targets = [NSMutableArray arrayWithObject:pill];
    for (id child in YTKACEFullscreenChildren(pill)) {
        if (![slots containsObject:child]) [targets addObject:child];
    }

    NSMapTable *saved = objc_getAssociatedObject(pill, YTKACEFullscreenPillWidthsKey);
    if (!shrink) {
        if (![saved isKindOfClass:NSMapTable.class]) return;
        for (id target in targets) {
            NSArray<NSValue *> *values = [saved objectForKey:target];
            id targetStyle = YTKACEFullscreenGet(target, @"style");
            if (values.count != 3 || targetStyle == nil) continue;
            NSArray<NSString *> *names = @[@"width", @"minWidth", @"maxWidth"];
            for (NSUInteger index = 0; index < names.count; index++) {
                YTKACEDimension value;
                [values[index] getValue:&value];
                YTKACEFullscreenSetDimension(targetStyle, names[index], value);
            }
        }
        objc_setAssociatedObject(pill, YTKACEFullscreenPillWidthsKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        YTKACEFullscreenRelayout(pill);
        return;
    }

    CGRect extent = CGRectNull;
    id layout = YTKACEFullscreenGet(pill, @"calculatedLayout");
    if (layout != nil) {
        for (NSUInteger index = 0; index < slots.count; index++) {
            // A hidden button can keep its slot when YouTube's node does not reach
            // it; skip it anyway so the glass fits what is actually drawn.
            if (index < visible.count && !visible[index].boolValue) continue;
            id slot = slots[index];
            if ([objc_getAssociatedObject(slot, YTKACEFullscreenCollapsedKey) boolValue]) continue;
            CGRect frame;
            if (!YTKACEFindInLayout(layout, slot, CGPointZero, 0, &frame)) continue;
            if (CGRectIsNull(frame) || frame.size.width < 1.0) continue;
            extent = CGRectIsNull(extent) ? frame : CGRectUnion(extent, frame);
        }
    }
    // Some builds lay the bar out in UIKit instead of a Yoga tree. In that case
    // read the visible buttons' real frames; hidden ones keep their slot there
    // and must not stretch the glass.
    if (CGRectIsNull(extent)) {
        UIView *pillView = YTKACEFullscreenGet(pill, @"view");
        if (![pillView isKindOfClass:UIView.class]) return;
        for (NSUInteger index = 0; index < slots.count; index++) {
            if (index < visible.count && !visible[index].boolValue) continue;
            id slot = slots[index];
            if ([objc_getAssociatedObject(slot, YTKACEFullscreenCollapsedKey) boolValue]) continue;
            UIView *slotView = YTKACEFullscreenGet(slot, @"view");
            if (![slotView isKindOfClass:UIView.class] || slotView.hidden ||
                slotView.alpha < 0.05 || slotView.window == nil) continue;
            CGRect frame = [slotView convertRect:slotView.bounds toView:pillView];
            if (CGRectIsNull(frame) || frame.size.width < 1.0) continue;
            extent = CGRectIsNull(extent) ? frame : CGRectUnion(extent, frame);
        }
    }
    if (CGRectIsNull(extent)) return;
    const CGFloat width = ceil(CGRectGetMaxX(extent) + 8.0);
    if (width < 1.0) return;
    // Already fitted: don't relayout again from inside layoutSubviews.
    YTKACEDimension current = YTKACEFullscreenGetDimension(style, @"width");
    if ([saved isKindOfClass:NSMapTable.class] && current.unit == 1 &&
        fabs(current.value - width) < 0.5) return;

    if (![saved isKindOfClass:NSMapTable.class]) {
        saved = [NSMapTable strongToStrongObjectsMapTable];
        for (id target in targets) {
            id targetStyle = YTKACEFullscreenGet(target, @"style");
            if (targetStyle == nil) continue;
            NSMutableArray<NSValue *> *values = [NSMutableArray array];
            for (NSString *name in @[@"width", @"minWidth", @"maxWidth"]) {
                YTKACEDimension value = YTKACEFullscreenGetDimension(targetStyle, name);
                [values addObject:[NSValue valueWithBytes:&value objCType:@encode(YTKACEDimension)]];
            }
            [saved setObject:values forKey:target];
        }
        objc_setAssociatedObject(pill, YTKACEFullscreenPillWidthsKey, saved,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    for (id target in targets) {
        id targetStyle = YTKACEFullscreenGet(target, @"style");
        if (targetStyle == nil) continue;
        YTKACEFullscreenSetDimension(targetStyle, @"width", (YTKACEDimension){1, width});
        YTKACEFullscreenSetDimension(targetStyle, @"minWidth", (YTKACEDimension){1, 0});
        YTKACEFullscreenSetDimension(targetStyle, @"maxWidth", (YTKACEDimension){1, width});
    }
    YTKACEDebugLog(@"fsbar", @"pill fitted to visible slots: %.0f", width);
    YTKACEFullscreenRelayout(pill);
}

// Where the gap for one of our buttons is, in view's coordinates. It comes
// from the spot of the YouTube button it sits beside in the pill's last layout.
// YES when YouTube's fullscreen pill is mirrored (right-to-left languages): our groups then go
// into it in the opposite order, so each still sits in its own gap.
static BOOL YTKACEFullscreenRTL;
// YouTube's ⋯ in the fullscreen bar (a Texture node): only its menu gets YTKACE's ⋯ rows.
static __weak id YTKACEFullscreenOverflowButton;
BOOL YTKACEIsFullscreenOverflowSource(UIView *view) {
    id button = YTKACEFullscreenOverflowButton;
    SEL loaded = NSSelectorFromString(@"isNodeLoaded");
    if (button == nil || view == nil || ![button respondsToSelector:loaded] ||
        !((BOOL (*)(id, SEL))objc_msgSend)(button, loaded)) return NO;
    UIView *own = YTKACEFullscreenGet(button, @"view");
    if (![own isKindOfClass:UIView.class]) return NO;
    return view == own || [view isDescendantOfView:own];
}
BOOL YTKACEFullscreenPillMirrored(void) { return YTKACEFullscreenRTL; }

BOOL YTKACEFullscreenGroupFrame(NSString *group, UIView *view, CGRect *frame) {
    NSDictionary *anchor = YTKACEFullscreenAnchors[group];
    id pill = YTKACEFullscreenLivePill;
    id slot = anchor[@"slot"];
    if (slot == nil || pill == nil || view == nil) return NO;
    SEL loaded = NSSelectorFromString(@"isNodeLoaded");
    if (![pill respondsToSelector:loaded] || !((BOOL (*)(id, SEL))objc_msgSend)(pill, loaded)) return NO;
    CALayer *layer = YTKACEFullscreenGet(pill, @"layer");
    if (![layer isKindOfClass:CALayer.class]) return NO;
    BOOL inside = NO;
    for (CALayer *current = layer; current != nil; current = current.superlayer) {
        if (current == view.layer) { inside = YES; break; }
    }
    id layout = YTKACEFullscreenGet(pill, @"calculatedLayout");
    CGRect local;
    if (!inside || !YTKACEFindInLayout(layout, slot, CGPointZero, 0, &local)) return NO;
    const CGFloat width = [anchor[@"width"] doubleValue];
    const CGFloat offset = [anchor[@"offset"] doubleValue];
    if (width < 1.0) return NO;
    const BOOL after = [anchor[@"after"] boolValue];
    const CGFloat gap = [anchor[@"gap"] doubleValue];
    // A mirrored pill (right-to-left languages) runs from the right: the room before a button is
    // on its right, the room after the last one on its left.
    const CGFloat x = [anchor[@"rtl"] boolValue]
        ? (after ? CGRectGetMinX(local) - offset - width : CGRectGetMaxX(local) + gap - offset - width)
        : (after ? CGRectGetMaxX(local) + offset : CGRectGetMinX(local) - gap + offset);
    CGFloat midY = CGRectGetMidY(local);
    if (CGRectGetHeight(local) < 1.0 && layout != nil) {
        midY = ((CGSize (*)(id, SEL))objc_msgSend)(layout, NSSelectorFromString(@"size")).height / 2.0;
    }
    *frame = [layer convertRect:CGRectMake(x, midY - 24.0, width, 48.0) toLayer:view.layer];
    return YES;
}

// Adds our gap to the margin YouTube gave the button. Yoga uses start/end
// over left/right when they're set. Returns YES when it changed.
static BOOL YTKACESetSlotGap(id slot, CGFloat before, CGFloat after, BOOL rtl) {
    // Collapsed/hidden slots must not regain margins: that leaves an empty
    // glass gap (e.g. when Overflow/⋯ is hidden). Clear the applied record so
    // uncollapse can reapply the right gap after margins are restored.
    if ([objc_getAssociatedObject(slot, YTKACEFullscreenCollapsedKey) boolValue]) {
        objc_setAssociatedObject(slot, YTKACEFullscreenGapKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return NO;
    }
    NSArray *applied = objc_getAssociatedObject(slot, YTKACEFullscreenGapKey);
    NSArray *wanted = @[@(before), @(after), @(rtl && (before > 0.0 || after > 0.0))];
    if ([applied ?: @[@0.0, @0.0, @NO] isEqualToArray:wanted]) return NO;
    id style = YTKACEFullscreenGet(slot, @"style");
    SEL getter = NSSelectorFromString(@"margin");
    SEL setter = NSSelectorFromString(@"setMargin:");
    if (![style respondsToSelector:getter] || ![style respondsToSelector:setter]) return NO;
    YTKACEEdgeInsets margin;
    NSValue *saved = objc_getAssociatedObject(slot, YTKACEFullscreenMarginKey);
    if (saved == nil) {
        margin = ((YTKACEEdgeInsets (*)(id, SEL))objc_msgSend)(style, getter);
        objc_setAssociatedObject(slot, YTKACEFullscreenMarginKey,
                                 [NSValue valueWithBytes:&margin objCType:@encode(YTKACEEdgeInsets)],
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else {
        [saved getValue:&margin];
    }
    // Before and after in the pill's order: on a mirrored pill, without start/end, that's right and left.
    YTKACEDimension *leading = margin.start.unit != 0 ? &margin.start : (rtl ? &margin.right : &margin.left);
    YTKACEDimension *trailing = margin.end.unit != 0 ? &margin.end : (rtl ? &margin.left : &margin.right);
    if (before > 0.0) *leading = (YTKACEDimension){1, (leading->unit == 1 ? leading->value : 0.0) + before};
    if (after > 0.0) *trailing = (YTKACEDimension){1, (trailing->unit == 1 ? trailing->value : 0.0) + after};
    ((void (*)(id, SEL, YTKACEEdgeInsets))objc_msgSend)(style, setter, margin);
    objc_setAssociatedObject(slot, YTKACEFullscreenGapKey, wanted, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}

// Puts YouTube's buttons in the saved order and gives ours their gaps. Buttons
// the order doesn't name keep their place after the named ones; ours not named
// go last. The reorder is done after the current layout pass. Returns YES when
// a gap changed.
static BOOL YTKACEOrderFullscreenPill(id pill, NSArray *slots, NSArray<NSString *> *keys) {
    NSArray *children = YTKACEFullscreenChildren(pill);
    NSArray *order = YTKACEPreferenceObject(@"YTKACE.Preference.Fullscreen.Order");
    if (![order isKindOfClass:NSArray.class]) order = @[];
    NSMutableDictionary<NSString *, NSNumber *> *widths = [NSMutableDictionary dictionary];
    for (NSDictionary *group in YTKACEFullscreenGroups) {
        NSString *identifier = group[@"id"];
        if (identifier.length != 0 && [group[@"width"] doubleValue] > 0.0) widths[identifier] = group[@"width"];
    }
    NSMutableArray *sequence = [NSMutableArray array];
    for (id name in order) {
        if (![name isKindOfClass:NSString.class]) continue;
        id item = widths[name] != nil ? name : nil;
        if (item == nil && slots.count == keys.count) {
            NSUInteger index = [keys indexOfObject:name];
            if (index != NSNotFound) item = slots[index];
        }
        if (item != nil && ![sequence containsObject:item]) [sequence addObject:item];
    }
    // YouTube buttons the saved order doesn't name (e.g. live chat replay) go just before ⋯,
    // which YouTube always keeps last, instead of after it.
    NSUInteger overflowIndex = slots.count == keys.count ? [keys indexOfObject:@"Overflow"] : NSNotFound;
    id overflowSlot = overflowIndex != NSNotFound ? slots[overflowIndex] : nil;
    for (id slot in slots) {
        if ([sequence containsObject:slot]) continue;
        NSUInteger at = overflowSlot != nil ? [sequence indexOfObject:overflowSlot] : NSNotFound;
        if (at != NSNotFound) [sequence insertObject:slot atIndex:at];
        else [sequence addObject:slot];
    }
    for (NSDictionary *group in YTKACEFullscreenGroups) {
        NSString *identifier = group[@"id"];
        if (widths[identifier] != nil && ![sequence containsObject:identifier]) [sequence addObject:identifier];
    }
    // Our groups run up to the next YouTube button, or after the last one.
    NSMutableDictionary<NSString *, NSDictionary *> *anchors = [NSMutableDictionary dictionary];
    NSMapTable *before = [NSMapTable strongToStrongObjectsMapTable];
    NSMutableArray *sorted = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *pending = [NSMutableArray array];
    CGFloat run = 0.0;
    for (id item in sequence) {
        if ([item isKindOfClass:NSString.class]) {
            [pending addObject:@{@"id": item, @"offset": @(run)}];
            run += widths[item].doubleValue;
            continue;
        }
        if ([objc_getAssociatedObject(item, YTKACEFullscreenCollapsedKey) boolValue]) {
            // Hidden slot: never anchor gaps to it.
            continue;
        }
        for (NSDictionary *entry in pending) {
            anchors[entry[@"id"]] = @{@"slot": item, @"offset": entry[@"offset"], @"width": widths[entry[@"id"]],
                                      @"gap": @(run), @"after": @NO};
        }
        if (run > 0.0) [before setObject:@(run) forKey:item];
        [pending removeAllObjects];
        run = 0.0;
        [sorted addObject:item];
    }
    id last = sorted.lastObject;
    if (last != nil) {
        for (NSDictionary *entry in pending) {
            anchors[entry[@"id"]] = @{@"slot": last, @"offset": entry[@"offset"], @"width": widths[entry[@"id"]],
                                      @"gap": @(run), @"after": @YES};
        }
    }
    // A mirrored pill (right-to-left languages): its buttons run from the right in YouTube's last
    // layout, so our gaps and buttons go the other way too.
    BOOL rtl = UIApplication.sharedApplication.userInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGRect firstFrame, lastFrame;
    id layout = YTKACEFullscreenGet(pill, @"calculatedLayout");
    if (sorted.count >= 2 && YTKACEFindInLayout(layout, sorted.firstObject, CGPointZero, 0, &firstFrame) &&
        YTKACEFindInLayout(layout, sorted.lastObject, CGPointZero, 0, &lastFrame) &&
        fabs(CGRectGetMidX(firstFrame) - CGRectGetMidX(lastFrame)) > 1.0) {
        rtl = CGRectGetMidX(firstFrame) > CGRectGetMidX(lastFrame);
    }
    YTKACEFullscreenRTL = rtl;
    for (NSString *group in anchors.allKeys) {
        NSMutableDictionary *entry = [anchors[group] mutableCopy];
        entry[@"rtl"] = @(rtl);
        anchors[group] = entry;
    }
    BOOL changed = NO;
    for (id slot in slots) {
        BOOL collapsed = [objc_getAssociatedObject(slot, YTKACEFullscreenCollapsedKey) boolValue];
        CGFloat beforeGap = collapsed ? 0.0 : [[before objectForKey:slot] doubleValue];
        CGFloat afterGap = (!collapsed && slot == last && pending.count != 0) ? run : 0.0;
        changed |= YTKACESetSlotGap(slot, beforeGap, afterGap, rtl);
    }
    YTKACEFullscreenAnchors = anchors;

    // Everything else (the glass) keeps its side of the buttons.
    NSMutableArray *leading = [NSMutableArray array];
    NSMutableArray *trailing = [NSMutableArray array];
    BOOL seen = NO;
    for (id child in children) {
        if ([slots containsObject:child]) seen = YES;
        else [seen ? trailing : leading addObject:child];
    }
    NSMutableArray *next = [leading mutableCopy];
    [next addObjectsFromArray:sorted];
    [next addObjectsFromArray:trailing];
    if ([next isEqualToArray:children]) return changed;
    __weak id weakPill = pill;
    dispatch_async(dispatch_get_main_queue(), ^{
        id strongPill = weakPill;
        if (![YTKACEFullscreenChildren(strongPill) isEqualToArray:children]) return;
        SEL set = NSSelectorFromString(@"setYogaChildren:");
        if (![strongPill respondsToSelector:set]) return;
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(strongPill, set, next);
        } @catch (NSException *exception) {
            YTKACEDebugLog(@"fsbar", @"reorder threw %@", exception.reason);
            return;
        }
        YTKACEFullscreenRelayout(strongPill);
    });
    return changed;
}

// Names for the bar's buttons whatever id YouTube drew them with. Newer
// builds give Comments, Ask and ⋯ their own identifiers instead of the shared
// id.elements.button, and those still have to answer the Remove switches.
static NSString *YTKACEFullscreenIdentifierName(NSString *identifier) {
    if (identifier.length == 0) return nil;
    if ([identifier isEqualToString:@"id.video.like.button"]) return @"Like";
    if ([identifier isEqualToString:@"id.video.dislike.button"]) return @"Dislike";
    if ([identifier isEqualToString:@"id.video.add_to.button"] ||
        [identifier isEqualToString:@"id.video.save.button"]) return @"Save";
    if ([identifier isEqualToString:@"id.video.share.button"]) return @"Share";
    if ([identifier isEqualToString:@"id.player.chat.toggle.button"]) return @"LiveChat";
    if ([identifier isEqualToString:@"id.video.comments.button"]) return @"Comments";
    if ([identifier isEqualToString:@"id.video.ask.button"]) return @"Ask";
    if ([identifier isEqualToString:@"id.video.more.button"]) return @"Overflow";
    return nil;
}

static NSString *YTKACEFullscreenLabel(id node) {
    id value = YTKACEFullscreenGet(node, @"accessibilityLabel");
    return [value isKindOfClass:NSString.class] ? value : @"";
}

// The label names the shared-id buttons when the response's order cannot be
// lined up with what YouTube drew. Tokens cover the app's main languages.
static NSString *YTKACEFullscreenLabelName(NSString *label) {
    NSString *text = label.lowercaseString;
    if (text.length == 0) return nil;
    for (NSString *token in @[@"comment", @"coment", @"komment", @"commentaire", @"commento",
                              @"评论", @"留言", @"コメント", @"댓글", @"تعليق", @"коммент",
                              @"yorum", @"ความคิดเห็น", @"bình luận", @"opmerking"]) {
        if ([text containsString:token]) return @"Comments";
    }
    for (NSString *token in @[@"ask", @"pregunt", @"pergunt", @"demand", @"frag", @"chied",
                              @"soru", @"質問", @"질문", @"提问", @"اسأل", @"спрос", @"sor",
                              @"hỏi", @"vraag"]) {
        if ([text containsString:token]) return @"Ask";
    }
    for (NSString *token in @[@"more", @"más", @"mas", @"mehr", @"plus", @"altro", @"mais",
                              @"daha", @"その他", @"더보기", @"更多", @"المزيد", @"ещё", @"еще",
                              @"diğer", @"overig", @"overige", @"outros", @"meer"]) {
        if ([text containsString:token]) return @"Overflow";
    }
    return nil;
}

// The response's names for the shared-id buttons: the ones not already
// claimed by a button that has an identifier of its own.
static NSMutableArray<NSString *> *YTKACEFullscreenElementNames(NSArray *buttons) {
    NSMutableSet<NSString *> *reserved = [NSMutableSet set];
    for (id button in buttons) {
        if ([YTKACEFullscreenID(button) isEqualToString:@"id.elements.button"]) continue;
        NSString *name = YTKACEFullscreenIdentifierName(YTKACEFullscreenID(button));
        if (name != nil) [reserved addObject:name];
    }
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *name in YTKACEFullscreenBarNames() ?: @[]) {
        if (name.length == 0 || [name isEqualToString:@"?"]) continue;
        if ([reserved containsObject:name]) continue;
        [names addObject:name];
    }
    return names;
}

static const void *YTKACEFullscreenNativeHiddenKey =
    &YTKACEFullscreenNativeHiddenKey;
static const void *YTKACEFullscreenNativeSlotsKey =
    &YTKACEFullscreenNativeSlotsKey;
static const void *YTKACEFullscreenNativeSavedKey =
    &YTKACEFullscreenNativeSavedKey;
static const void *YTKACEFullscreenControlSavedKey =
    &YTKACEFullscreenControlSavedKey;
static void YTKACEApplyFullscreenNativeViewState(UIView *view, BOOL hide);
static void YTKACESetFullscreenNativeHidden(UIView *view, BOOL hide);

static NSString *YTKACEFullscreenButtonPrefKey(NSString *name) {
    if (name.length == 0) return nil;
    return [NSString stringWithFormat:@"YTKACE.Preference.Fullscreen.%@Hidden", name];
}

static BOOL YTKACEFullscreenButtonHidden(NSString *name) {
    NSString *key = YTKACEFullscreenButtonPrefKey(name);
    return key != nil && YTKACEFeatureEnabled(key);
}

static NSArray<NSString *> *YTKACEFullscreenButtonNames(void) {
    static NSArray<NSString *> *names;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        names = @[@"Like", @"Dislike", @"Comments", @"Save", @"Share",
                  @"Ask", @"Overflow", @"Thanks", @"Report", @"Remix"];
    });
    return names;
}

// The capsule can be a UIKit effect view behind the pill, not a Yoga child:
// collapsing the nodes then leaves the glass on screen at the old width. When
// the bar is empty, hide those views directly; restore them from the snapshot
// when a button comes back.
static const void *YTKACEFullscreenEmptyViewsKey = &YTKACEFullscreenEmptyViewsKey;
static const void *YTKACEFullscreenEmptySavedKey = &YTKACEFullscreenEmptySavedKey;

static BOOL YTKACEFullscreenGlassView(UIView *view) {
    if ([view isKindOfClass:UIVisualEffectView.class]) return YES;
    NSString *name = NSStringFromClass(view.class).lowercaseString;
    return [name containsString:@"glass"] || [name containsString:@"frosted"];
}

static void YTKACEFullscreenCollectGlass(UIView *view, NSMutableArray<UIView *> *found, int depth) {
    if (view == nil || depth > 10) return;
    if (YTKACEFullscreenGlassView(view)) [found addObject:view];
    for (UIView *subview in view.subviews) YTKACEFullscreenCollectGlass(subview, found, depth + 1);
}

static void YTKACEFullscreenSweepEmptyGlass(UIView *bar, id pill, BOOL hide) {
    NSMutableArray<UIView *> *saved = objc_getAssociatedObject(bar, YTKACEFullscreenEmptyViewsKey);
    if (!hide) {
        for (UIView *view in saved) {
            NSDictionary *state = objc_getAssociatedObject(view, YTKACEFullscreenEmptySavedKey);
            if (![state isKindOfClass:NSDictionary.class]) continue;
            view.hidden = [state[@"hidden"] boolValue];
            view.alpha = [state[@"alpha"] doubleValue];
            objc_setAssociatedObject(view, YTKACEFullscreenEmptySavedKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        objc_setAssociatedObject(bar, YTKACEFullscreenEmptyViewsKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if ([saved isKindOfClass:NSMutableArray.class]) return;
    saved = [NSMutableArray array];
    NSMutableArray<UIView *> *found = [NSMutableArray array];
    YTKACEFullscreenCollectGlass(bar, found, 0);
    UIView *pillView = YTKACEFullscreenGet(pill, @"view");
    if ([pillView isKindOfClass:UIView.class]) [found addObject:pillView];
    for (UIView *view in found) {
        if (view.hidden && view.alpha < 0.05) continue;
        objc_setAssociatedObject(view, YTKACEFullscreenEmptySavedKey,
                                 @{@"hidden": @(view.hidden), @"alpha": @(view.alpha)},
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        view.hidden = YES;
        view.alpha = 0.0;
        [saved addObject:view];
    }
    objc_setAssociatedObject(bar, YTKACEFullscreenEmptyViewsKey, saved,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    YTKACEDebugLog(@"fsbar", @"hid %lu leftover glass views", (unsigned long)saved.count);
}

static void YTKACEApplyFullscreenBar(UIView *bar) {
    id root = nil;
    for (UIView *subview in bar.subviews) {
        root = YTKACEFullscreenGet(subview, @"keepalive_node");
        if (root != nil) break;
    }
    // Step through single-child wrappers to the row of groups.
    NSArray *groups = YTKACEFullscreenChildren(root);
    for (NSUInteger step = 0; groups.count == 1 && step < 3; step++) {
        groups = YTKACEFullscreenChildren(groups.firstObject);
    }
    id pill = nil;
    for (id group in groups) {
        if (YTKACEFullscreenIsPill(group)) pill = group;
    }
    for (id group in groups) {
        if (pill != nil) break;
        if (YTKACEFullscreenHasBarButton(group)) pill = group;
    }
    if (pill == nil) return;
    BOOL changed = NO;
    BOOL hideMore = YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.MoreVideosHidden");
    for (id group in groups) {
        if (group == pill || YTKACEFullscreenChildren(group).count == 0) continue;
        changed |= YTKACEFullscreenCollapse(group, hideMore);
    }
    NSMutableArray *buttons = [NSMutableArray array];
    NSMutableArray *slots = [NSMutableArray array];
    for (id slot in YTKACEFullscreenChildren(pill)) {
        id button = YTKACEFullscreenButton(slot);
        if (button == nil) continue;
        [buttons addObject:button];
        [slots addObject:slot];
    }
    // Comments, Ask and ⋯ share an id; in YouTube's order Comments follows
    // dislike and ⋯ is last. Each button is named the first time it's seen,
    // before any reordering, and keeps that name.
    NSUInteger last = NSNotFound;
    for (NSUInteger index = 0; index < buttons.count; index++) {
        if ([YTKACEFullscreenID(buttons[index]) isEqualToString:@"id.elements.button"]) last = index;
    }
    // When the response's bar was read, the shared-id buttons are named in
    // the order it listed them; that also works when Dislike isn't there.
    NSMutableArray<NSString *> *elementNames = YTKACEFullscreenElementNames(buttons);
    NSUInteger elementIndex = 0;
    BOOL afterDislike = NO;
    NSUInteger shown = 0;
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    NSMutableArray<NSNumber *> *visible = [NSMutableArray array];
    for (NSUInteger index = 0; index < buttons.count; index++) {
        id button = buttons[index];
        NSString *identifier = YTKACEFullscreenID(button);
        NSString *key = objc_getAssociatedObject(button, YTKACEFullscreenNameKey);
        if (key == nil) {
            key = YTKACEFullscreenIdentifierName(identifier);
            if (key == nil && [identifier isEqualToString:@"id.elements.button"]) {
                // The label is the most reliable name when YouTube drew a
                // button whose identifier does not match the response order.
                NSString *labelName = YTKACEFullscreenLabelName(YTKACEFullscreenLabel(button));
                if (labelName != nil) key = labelName;
                else if (elementIndex < elementNames.count) key = elementNames[elementIndex];
                else key = index == last ? @"Overflow" : (afterDislike ? @"Comments" : @"Ask");
            }
            if (key != nil) objc_setAssociatedObject(button, YTKACEFullscreenNameKey, key, OBJC_ASSOCIATION_COPY_NONATOMIC);
        }
        if ([identifier isEqualToString:@"id.elements.button"]) elementIndex++;
        if ([key isEqualToString:@"Overflow"]) YTKACEFullscreenOverflowButton = button;
        [keys addObject:key ?: @""];
        afterDislike = [identifier isEqualToString:@"id.video.dislike.button"];
        BOOL hide = key != nil && YTKACEFullscreenButtonHidden(key);
        changed |= YTKACEFullscreenCollapse(button, hide);
        if (slots[index] != button) changed |= YTKACEFullscreenCollapse(slots[index], hide);
        // Hide backing views to avoid invisible-but-tappable ghost buttons.
        UIView *buttonView = YTKACEFullscreenGet(button, @"view");
        if ([buttonView isKindOfClass:UIView.class]) YTKACEApplyFullscreenNativeViewState(buttonView, hide);
        if (slots[index] != button) {
            UIView *slotView = YTKACEFullscreenGet(slots[index], @"view");
            if ([slotView isKindOfClass:UIView.class] && slotView != buttonView) {
                YTKACEApplyFullscreenNativeViewState(slotView, hide);
            }
        }
        [visible addObject:@(!hide)];
        if (!hide) shown++;
    }
    // Nothing left in the pill: hide the pill and every glass/background node
    // around it. The glass is a separate node, and YouTube can keep a slot for
    // a button we never got to name, so "no names left in Settings" also counts
    // as empty: otherwise that invisible slot is exactly the gap the liquid
    // glass wraps.
    YTKACEFullscreenLivePill = pill;
    BOOL allNamedHidden = YES;
    for (NSString *name in YTKACEFullscreenButtonNames()) {
        if (!YTKACEFullscreenButtonHidden(name)) { allNamedHidden = NO; break; }
    }
    const BOOL emptyBar = buttons.count != 0 && (shown == 0 || allNamedHidden);
    NSMutableArray *glassNodes = [NSMutableArray array];
    for (id child in YTKACEFullscreenChildren(pill)) {
        if (![slots containsObject:child]) [glassNodes addObject:child];
    }
    if (emptyBar) {
        YTKACEDebugLog(@"fsbar", @"empty bar: %lu buttons, %lu glass nodes",
                       (unsigned long)buttons.count, (unsigned long)glassNodes.count);
    }
    changed |= YTKACEFullscreenCollapse(pill, emptyBar);
    for (id glassNode in glassNodes) {
        changed |= YTKACEFullscreenCollapse(glassNode, emptyBar);
    }
    if (!emptyBar) YTKACEFullscreenFitPill(pill, slots, visible, shown > 0 && shown < buttons.count);
    changed |= YTKACEOrderFullscreenPill(pill, slots, keys);
    // With custom YTKACE buttons the pill is theirs; only sweep when the bar is
    // really empty.
    const BOOL sweepGlass = emptyBar && YTKACEFullscreenGroups.count == 0;
    YTKACEFullscreenSweepEmptyGlass(bar, pill, sweepGlass);
    if (changed) YTKACEFullscreenRelayout(root);
}

static NSString *YTKACEFullscreenNativeName(UIView *view, BOOL allowLabel) {
    NSString *identifier = view.accessibilityIdentifier;
    NSString *named = YTKACEFullscreenIdentifierName(identifier);
    if (named != nil) return named;
    if (!allowLabel) return nil;
    NSString *label = view.accessibilityLabel.lowercaseString;
    if (label.length == 0) return nil;
    // The shared id's label is the only way to tell Comments, Ask and ⋯ apart
    // when YouTube drew them with id.elements.button.
    if ([identifier isEqualToString:@"id.elements.button"]) {
        return YTKACEFullscreenLabelName(label);
    }
    if (identifier.length != 0) return nil;
    // Some builds draw the bar's buttons without an identifier. Inside the bar
    // the label names the button, so Save and Ask still answer the setting.
    if (label.length > 24) return nil;
    if ([label containsString:@"save"] || [label containsString:@"guardar"]) return @"Save";
    if ([label containsString:@"ask"] || [label containsString:@"preguntar"]) return @"Ask";
    if ([label containsString:@"share"] || [label containsString:@"compartir"]) return @"Share";
    if ([label containsString:@"comment"] || [label containsString:@"comentario"]) return @"Comments";
    if ([label containsString:@"dislike"] || [label containsString:@"no me gusta"]) return @"Dislike";
    if ([label containsString:@"like"] || [label containsString:@"me gusta"]) return @"Like";
    return nil;
}


// The identifier YouTube exposes can sit on the icon inside a button. Hiding
// only that icon removes the glyph but leaves the control tappable over an
// empty glass slot, which is the ghost the Remove switches used to leave.
// Walk up to the smallest ancestor that owns this single button (a UIControl
// or button-like wrapper below the bar) and hide that too. The bar itself is
// never touched, so the other buttons and the bar keep working.
static BOOL YTKACEIsFullscreenBarClass(UIView *view) {
    NSString *name = NSStringFromClass(view.class);
    return [name containsString:@"FullscreenActions"] ||
           [name containsString:@"FullscreenEngagement"];
}

static NSUInteger YTKACECountFullscreenIDs(UIView *view, int depth) {
    if (view == nil || depth > 8) return 0;
    NSUInteger count = [view.accessibilityIdentifier containsString:@"id."] ? 1 : 0;
    for (UIView *subview in view.subviews) {
        count += YTKACECountFullscreenIDs(subview, depth + 1);
    }
    return count;
}

static BOOL YTKACEIsButtonHost(UIView *view) {
    if ([view isKindOfClass:UIControl.class]) return YES;
    NSString *name = NSStringFromClass(view.class);
    if ([name containsString:@"Button"]) return YES;
    return view.gestureRecognizers.count != 0 && view.subviews.count <= 2;
}

static UIView *YTKACEFullscreenButtonHost(UIView *view) {
    UIView *host = [view isKindOfClass:UIControl.class] ? view : nil;
    UIView *current = view.superview;
    for (NSUInteger depth = 0; current != nil && depth < 10; depth++, current = current.superview) {
        if (YTKACEIsFullscreenBarClass(current)) break;
        if (!YTKACEIsButtonHost(current)) continue;
        // A wrapper that holds more than this one button is a row: hiding it
        // would take the buttons next to it out as well.
        if (YTKACECountFullscreenIDs(current, 0) != 1) break;
        const CGSize size = current.bounds.size;
        if (size.width <= 1.0 || size.height <= 1.0 || size.width > 220.0 || size.height > 220.0) continue;
        host = current;
    }
    return host;
}

static void YTKACEApplyFullscreenControlState(UIView *view, BOOL hide) {
    UIView *control = YTKACEFullscreenButtonHost(view);
    if (control == nil) return;
    if (hide) {
        if (objc_getAssociatedObject(control, YTKACEFullscreenControlSavedKey) == nil) {
            objc_setAssociatedObject(control, YTKACEFullscreenControlSavedKey,
                                     @{@"hidden": @(control.hidden),
                                       @"alpha": @(control.alpha),
                                       @"interaction": @(control.userInteractionEnabled)},
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        control.hidden = YES;
        control.alpha = 0.0;
        control.userInteractionEnabled = NO;
        control.accessibilityElementsHidden = YES;
    } else {
        NSDictionary *saved = objc_getAssociatedObject(control, YTKACEFullscreenControlSavedKey);
        if (![saved isKindOfClass:NSDictionary.class]) return;
        control.hidden = [saved[@"hidden"] boolValue];
        control.alpha = [saved[@"alpha"] doubleValue];
        control.userInteractionEnabled = [saved[@"interaction"] boolValue];
        control.accessibilityElementsHidden = NO;
        objc_setAssociatedObject(control, YTKACEFullscreenControlSavedKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void YTKACEApplyFullscreenNativeViewState(UIView *view, BOOL hide) {
    if (![view isKindOfClass:UIView.class]) return;
    if (hide) {
        if (objc_getAssociatedObject(view, YTKACEFullscreenNativeSavedKey) == nil) {
            objc_setAssociatedObject(view, YTKACEFullscreenNativeSavedKey,
                                     @{@"hidden": @(view.hidden),
                                       @"alpha": @(view.alpha),
                                       @"interaction": @(view.userInteractionEnabled)},
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.hidden = YES;
        view.alpha = 0.0;
        view.userInteractionEnabled = NO;
        view.accessibilityElementsHidden = YES;
    } else {
        NSDictionary *saved = objc_getAssociatedObject(view, YTKACEFullscreenNativeSavedKey);
        if ([saved isKindOfClass:NSDictionary.class]) {
            view.hidden = [saved[@"hidden"] boolValue];
            view.alpha = [saved[@"alpha"] respondsToSelector:@selector(doubleValue)] ? [saved[@"alpha"] doubleValue] : 1.0;
            view.userInteractionEnabled = [saved[@"interaction"] respondsToSelector:@selector(boolValue)] ? [saved[@"interaction"] boolValue] : YES;
            view.accessibilityElementsHidden = NO;
            objc_setAssociatedObject(view, YTKACEFullscreenNativeSavedKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    YTKACEApplyFullscreenControlState(view, hide);
}

// Hiding the drawn control is not enough: the Elements node behind it keeps
// its slot in the bar, and the pill's glass then covers that empty space.
// Collapse that node's own width. Its wrappers are left alone: the bar's own
// code collapses groups and the pill, and touching them here would undo a
// "More videos" or "nothing left" collapse on the next visibility pass.
// The one exception is the slot chain that wraps this button alone: its margin
// is what keeps the gap open when the button is gone.
static void YTKACECollapseFullscreenNativeNode(UIView *view, BOOL hide) {
    id node = YTKACEFullscreenGet(view, @"keepalive_node");
    if (node == nil) return;

    // The node's backing view can differ from the walked view; hiding only the
    // walked view can leave an invisible but tappable ghost (e.g. Share).
    UIView *nodeView = YTKACEFullscreenGet(node, @"view");
    if ([nodeView isKindOfClass:UIView.class] && nodeView != view) {
        YTKACEApplyFullscreenNativeViewState(nodeView, hide);
    }

    if (hide) {
        NSMutableArray *slots = objc_getAssociatedObject(view, YTKACEFullscreenNativeSlotsKey);
        if (slots == nil) {
            slots = [NSMutableArray array];
            objc_setAssociatedObject(view, YTKACEFullscreenNativeSlotsKey, slots,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        // Collapse single-child wrapper chain so margins/padding don't leave a ghost slot.
        id current = node;
        id parent = YTKACEFullscreenGet(current, @"supernode");
        while (parent != nil && parent != YTKACEFullscreenLivePill &&
               !YTKACEFullscreenIsPill(parent)) {
            NSArray *children = YTKACEFullscreenChildren(parent);
            if (children.count != 1 || children.firstObject != current) break;
            if (![slots containsObject:parent]) {
                [slots addObject:parent];
                if (YTKACEFullscreenCollapse(parent, YES)) YTKACEFullscreenRelayout(parent);
            }
            current = parent;
            parent = YTKACEFullscreenGet(current, @"supernode");
        }
    } else {
        NSMutableArray *slots = objc_getAssociatedObject(view, YTKACEFullscreenNativeSlotsKey);
        for (id slot in [slots reverseObjectEnumerator]) {
            if (YTKACEFullscreenCollapse(slot, NO)) YTKACEFullscreenRelayout(slot);
        }
        [slots removeAllObjects];
    }
    if (YTKACEFullscreenCollapse(node, hide)) YTKACEFullscreenRelayout(node);
}

static void YTKACESetFullscreenNativeHidden(UIView *view, BOOL hide) {
    if (![view isKindOfClass:UIView.class]) return;
    YTKACEApplyFullscreenNativeViewState(view, hide);
    YTKACECollapseFullscreenNativeNode(view, hide);
}

static void YTKACECollectFullscreenNative(UIView *view,
                                          NSMutableDictionary<NSString *, UIView *> *known,
                                          NSMutableArray<UIView *> *elements, int depth) {
    if (depth > 14) return;
    NSString *name = YTKACEFullscreenNativeName(view, YES);
    if (name != nil && known[name] == nil) known[name] = view;
    // Comments, Ask and ⋯ share one id; their order names them later.
    if ([view.accessibilityIdentifier isEqualToString:@"id.elements.button"]) {
        [elements addObject:view];
    }
    for (UIView *subview in view.subviews) {
        YTKACECollectFullscreenNative(subview, known, elements, depth + 1);
    }
}

// The Elements bar collapses hidden buttons at the node level. When that does
// not reach a button (YouTube rebuilt it, the shared Ask id was named
// differently), hide the drawn control too so the setting always shows.
static void YTKACEApplyFullscreenNativeVisibility(UIView *bar) {
    if (bar == nil) return;
    NSMutableDictionary<NSString *, UIView *> *known = [NSMutableDictionary dictionary];
    NSMutableArray<UIView *> *elements = [NSMutableArray array];
    YTKACECollectFullscreenNative(bar, known, elements, 0);
    for (NSString *name in known) {
        BOOL hide = YTKACEFullscreenButtonHidden(name);
        YTKACESetFullscreenNativeHidden(known[name], hide);
    }
    if (elements.count == 0) return;
    [elements sortUsingComparator:^NSComparisonResult(UIView *left, UIView *right) {
        const CGFloat a = [left convertRect:left.bounds toView:bar].origin.x;
        const CGFloat b = [right convertRect:right.bounds toView:bar].origin.x;
        return [@(a) compare:@(b)];
    }];
    // Views whose identifier or label named them are already done above.
    NSMutableArray<UIView *> *unnamed = [NSMutableArray array];
    for (UIView *element in elements) {
        if (YTKACEFullscreenNativeName(element, YES) == nil) [unnamed addObject:element];
    }
    if (unnamed.count == 0) return;
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *name in YTKACEFullscreenBarNames() ?: @[]) {
        if (name.length == 0 || [name isEqualToString:@"?"]) continue;
        if ([@[@"Like", @"Dislike", @"Save", @"Share"] containsObject:name]) continue;
        // A button with its own identifier (newer builds) already owns it.
        if (known[name] != nil) continue;
        [names addObject:name];
    }
    for (NSUInteger index = 0; index < unnamed.count; index++) {
        NSString *name = index < names.count ? names[index] : nil;
        if (name == nil) {
            name = index == unnamed.count - 1 ? @"Overflow"
                : (index == 0 ? @"Comments" : @"Ask");
        }
        BOOL hide = YTKACEFullscreenButtonHidden(name);
        YTKACESetFullscreenNativeHidden(unnamed[index], hide);
    }
}

static BOOL YTKACEHasHiddenFullscreenButton(void) {
    for (NSString *name in YTKACEFullscreenButtonNames()) {
        if (YTKACEFullscreenButtonHidden(name)) return YES;
    }
    return YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.MoreVideosHidden");
}

static NSUInteger YTKACECountFullscreenButtons(UIView *view, int depth) {
    if (view == nil || depth > 14) return 0;
    NSUInteger count = YTKACEFullscreenNativeName(view, NO) != nil ? 1 : 0;
    for (UIView *subview in view.subviews) {
        count += YTKACECountFullscreenButtons(subview, depth + 1);
    }
    return count;
}

// The bottom-left row of the fullscreen player (Like, Save, Ask, …) is not
// always a YTFullscreenActionsView: newer builds draw it in another container,
// so no hook reached it and the buttons stayed on screen with the setting on.
// Find the fullscreen bar by its buttons and apply the switches there.
static void YTKACEApplyFullscreenTree(UIView *view, int depth) {
    if (view == nil || depth > 18 || view.hidden) return;
    if ([NSStringFromClass(view.class) containsString:@"Fullscreen"] &&
        YTKACECountFullscreenButtons(view, 0) >= 2) {
        YTKACEApplyFullscreenNativeVisibility(view);
        return;
    }
    for (UIView *subview in view.subviews) YTKACEApplyFullscreenTree(subview, depth + 1);
}

static void YTKACEApplyFullscreenButtonsInTree(UIView *view, int depth, BOOL allowLabel) {
    if (view == nil || depth > 18) return;
    NSString *name = YTKACEFullscreenNativeName(view, allowLabel);
    if (name != nil) {
        BOOL hide = YTKACEFullscreenButtonHidden(name);
        YTKACESetFullscreenNativeHidden(view, hide);
    }
    for (UIView *subview in view.subviews) {
        YTKACEApplyFullscreenButtonsInTree(subview, depth + 1, allowLabel);
    }
}

static void YTKACESweepFullscreenButtons(UIView *root, UIView *overlay) {
    if (!YTKACEHasHiddenFullscreenButton()) return;
    static CFTimeInterval lastSweep = 0.0;
    const CFTimeInterval now = CACurrentMediaTime();
    if (now - lastSweep < 0.3) return;
    lastSweep = now;
    YTKACEApplyFullscreenTree(root, 0);
    // The bar can live inside the player overlay under a class of its own.
    // Inside the player every like/save/share is the fullscreen row, never the
    // panel under the video, so the identifiers are enough there.
    if (overlay != nil && overlay != root) {
        YTKACEApplyFullscreenButtonsInTree(overlay, 0, NO);
    }
}

// Fullscreen's More videos cards wait below the screen until you swipe them up. For some
// accounts YouTube rests them a little higher, so their top peeks over the fullscreen button
// bar and covers its buttons. A peek of up to 40pt is pushed down below the bar; the push
// eases off over the next 40pt of a swipe, and cards pulled up further aren't touched.
// Only the contents move (sublayerTransform): YouTube's swipe reads the cards view's frame.
static __weak UIView *YTKACELiveFullscreenBar;
static IMP OriginalRelatedVideosLayout;
static const CGFloat YTKACECardsPeekLimit = 40.0;

static void YTKACEKeepCardsBelowBar(UIView *related) {
    UIView *cards = related.subviews.firstObject;
    UIWindow *window = related.window;
    if (cards == nil || window == nil) return;
    UIView *bar = YTKACELiveFullscreenBar;
    CGFloat push = 0.0;
    if (bar.window == window && !bar.hidden) {
        // The cards' place as YouTube set it, without our push.
        CGRect laid = CGRectMake(cards.center.x - cards.bounds.size.width * 0.5,
                                 cards.center.y - cards.bounds.size.height * 0.5,
                                 cards.bounds.size.width, cards.bounds.size.height);
        CGFloat top = CGRectGetMinY([cards.superview convertRect:laid toView:nil]);
        CGFloat barBottom = MIN(CGRectGetMaxY([bar convertRect:bar.bounds toView:nil]), CGRectGetHeight(window.bounds));
        // Covering the bar by up to the limit: pushed fully; up to twice that: easing off.
        push = MAX(0.0, MIN(YTKACECardsPeekLimit, top - (barBottom - 2.0 * YTKACECardsPeekLimit)));
        if (top >= barBottom) push = 0.0;
    }
    CATransform3D shift = push > 0.0 ? CATransform3DMakeTranslation(0.0, push, 0.0) : CATransform3DIdentity;
    if (CATransform3DEqualToTransform(cards.layer.sublayerTransform, shift)) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    cards.layer.sublayerTransform = shift;
    [CATransaction commit];
}

static void YTKACERelatedVideosLayout(UIView *receiver, SEL selector) {
    ((void (*)(id, SEL))OriginalRelatedVideosLayout)(receiver, selector);
    YTKACEKeepCardsBelowBar(receiver);
}

static void YTKACEFullscreenActionsLayout(UIView *receiver, SEL selector) {
    if (OriginalFullscreenActionsLayout != NULL) {
        ((void (*)(id, SEL))OriginalFullscreenActionsLayout)(receiver, selector);
    }
    YTKACEApplyHidden(receiver, YTKACEFullscreenActionsKey);
    YTKACELiveFullscreenBar = receiver;
    if (!receiver.hidden) {
        // The fullscreen bar is outside the controls overlay, so the overlay
        // hide switches (cast, captions, autoplay, gear) never reached its
        // icons. Sweep them here too.
        YTKACEApplyOverlayTree(receiver);
        YTKACEApplyFullscreenBar(receiver);
        YTKACEApplyFullscreenNativeVisibility(receiver);
        YTKACEFullscreenBarDidLayout(receiver);
    }
}

static void YTKACEFullscreenEngagementLayout(UIView *receiver, SEL selector) {
    if (OriginalFullscreenEngagementLayout != NULL) {
        ((void (*)(id, SEL))OriginalFullscreenEngagementLayout)(receiver, selector);
    }
    YTKACEApplyHidden(receiver, YTKACEFullscreenActionsKey);
    if (!receiver.hidden) {
        YTKACEApplyOverlayTree(receiver);
        YTKACEApplyFullscreenNativeVisibility(receiver);
    }
}

static CGFloat YTKACEFullscreenActionBarHeight(id receiver, SEL selector) {
    if (YTKACEFeatureEnabled(YTKACEFullscreenActionsKey)) return 0.0;
    return ((CGFloat (*)(id, SEL))OriginalFullscreenActionBarHeight)(
        receiver, selector);
}

static CGSize YTKACEFullscreenActionsSizeThatFits(id receiver, SEL selector,
                                                   CGSize size) {
    CGSize fitted = ((CGSize (*)(id, SEL, CGSize))
        OriginalFullscreenActionsSizeThatFits)(receiver, selector, size);
    if (!YTKACEFeatureEnabled(YTKACEFullscreenActionsKey)) return fitted;
    return CGSizeMake(fitted.width, YTKACEFullscreenActionsReservedHeight);
}

static IMP OriginalCreatePanelNavigation;

// Products panels ("PAproduct_list") can open on their own when a video
// loads (the landscape and iPad sidebar). With Remove Products on, the
// panel isn't created.
static BOOL YTKACEIsProductsPanelCommand(id command) {
    if (!YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.ProductsHidden")) return NO;
    NSString *text = [command description];
    return [text containsString:@"PAproduct_list"] || [text containsString:@"shopping_panel"];
}

static id YTKACECreatePanelNavigation(id self, SEL _cmd, id command, id parent, id delegate) {
    if (YTKACEIsProductsPanelCommand(command)) {
        YTKACEDebugLog(@"products", @"blocked products panel");
        return nil;
    }
    id navigation = ((id (*)(id, SEL, id, id, id))OriginalCreatePanelNavigation)(self, _cmd, command, parent, delegate);
    if (navigation != nil) {
        __weak id weakNavigation = navigation;
        for (NSNumber *delay in @[@0.35, @0.8, @1.6, @2.6, @4.0, @6.0]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                id strong = weakNavigation;
                UIView *view = [strong isKindOfClass:UIViewController.class]
                    ? ((UIViewController *)strong).view : nil;
                YTKACEApplyAIGlassToView(view);
            });
        }
    }
    return navigation;
}

void YTKACEInstallOverlayVisibilityHooks(void) {
    YTKACEInstallInstanceHook(@"YTEngagementPanelViewControllerManager",
                              @"createNavigationControllerWithRootShowCommand:parentResponder:delegate:",
                              (IMP)YTKACECreatePanelNavigation, &OriginalCreatePanelNavigation);
    YTKACEInstallInstanceHook(@"ELMTextNode", @"__setNodeController:",
                              (IMP)YTKACETextNodeSetNodeController,
                              &OriginalTextNodeSetNodeController);
    YTKACEInstallInstanceHook(@"YTFullscreenActionsView", @"layoutSubviews",
                              (IMP)YTKACEFullscreenActionsLayout,
                              &OriginalFullscreenActionsLayout);
    YTKACEInstallInstanceHook(@"YTRelatedVideosView", @"layoutSubviews",
                              (IMP)YTKACERelatedVideosLayout, &OriginalRelatedVideosLayout);
    YTKACEInstallInstanceHook(@"YTFullscreenEngagementActionBarView",
                              @"layoutSubviews",
                              (IMP)YTKACEFullscreenEngagementLayout,
                              &OriginalFullscreenEngagementLayout);
    YTKACEInstallInstanceHook(@"YTFullscreenEngagementActionBarView",
                              @"actionBarHeight",
                              (IMP)YTKACEFullscreenActionBarHeight,
                              &OriginalFullscreenActionBarHeight);
    YTKACEInstallInstanceHook(@"YTFullscreenActionsView",
                              @"sizeThatFits:",
                              (IMP)YTKACEFullscreenActionsSizeThatFits,
                              &OriginalFullscreenActionsSizeThatFits);
    YTKACERegisterOverlayConfigurator(@"visibility", ^(UIView *overlay,
                                                        UIStackView *stack) {
        for (UIView *subview in overlay.subviews) {
            if (subview != stack) {
                YTKACEApplyOverlayTree(subview);
            }
        }
        YTKACEApplyOverlaySelectors(overlay);
        YTKACEApplyProductVisibility(overlay);
        YTKACEApplyPreviousNextVisibility(
            overlay,
            YTKACEFeatureEnabled(@"YTKACE.Preference.Overlay.PreviousNextHidden"));
    });
    YTKACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayView",
                              @"layoutSubviews",
                              (IMP)YTKACEVideoOverlayLayout,
                              &OriginalVideoOverlayLayout);
    YTKACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"playerOverlayProvider:didUpdateContentForPlayerOverlay:",
                              (IMP)YTKACEDidUpdatePlayerOverlayContent,
                              &OriginalDidUpdatePlayerOverlayContent);
    YTKACEInstallInstanceHook(@"YTIPlayerOverlayRenderer",
                              @"hasProductsInVideoOverlayRenderer",
                              (IMP)YTKACEHasProductsInVideoOverlay,
                              &OriginalHasProductsInVideoOverlay);
    YTKACEInstallInstanceHook(@"YTIPlayerOverlayRenderer",
                              @"productsInVideoOverlayRenderer",
                              (IMP)YTKACEProductsInVideoOverlay,
                              &OriginalProductsInVideoOverlay);
    YTKACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayView",
                              @"didAddSubview:",
                              (IMP)YTKACEProductPillDidAddSubviewHook,
                              &OriginalProductPillOverlayDidAddSubview);
    YTKACEInstallInstanceHook(@"YTMainAppControlsOverlayView",
                              @"didAddSubview:",
                              (IMP)YTKACEProductPillDidAddSubviewHook,
                              &OriginalProductPillControlsDidAddSubview);
    YTKACEInstallInstanceHook(@"YTTimelyShelfStateManager",
                              @"playerOverlayProvider:didInsertPlayerOverlay:",
                              (IMP)YTKACETimelyShelfDidInsert,
                              &OriginalTimelyShelfDidInsert);
    YTKACEInstallInstanceHook(@"YTTimelyShelfStateManager",
                              @"playerOverlayProvider:didUpdateContentForPlayerOverlay:",
                              (IMP)YTKACETimelyShelfDidUpdate,
                              &OriginalTimelyShelfDidUpdate);
    YTKACEInstallInstanceHook(@"YTTimelyShelfStateManager",
                              @"updateTimelyShelfOverlay:",
                              (IMP)YTKACEUpdateTimelyShelfOverlay,
                              &OriginalUpdateTimelyShelfOverlay);
    YTKACEInstallInstanceHook(@"YTTimelyShelfStateManager",
                              @"updateTimelyShelfState:",
                              (IMP)YTKACEUpdateTimelyShelfStateWith,
                              &OriginalUpdateTimelyShelfStateWith);
    YTKACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayView",
                              @"setTimelyShelfFrame:fromOverlayBounds:",
                              (IMP)YTKACETimelyShelfFrame,
                              &OriginalTimelyShelfFrame);
    YTKACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"timelyShelfHeight",
                              (IMP)YTKACETimelyShelfHeightHook,
                              &OriginalTimelyShelfHeightVC);
    YTKACEInstallInstanceHook(@"YTPlayerBarController",
                              @"timelyShelfHeight",
                              (IMP)YTKACETimelyShelfHeightHook,
                              &OriginalTimelyShelfHeightBar);
    YTKACEInstallInstanceHook(@"YTPlayerBarLayoutInput",
                              @"timelyShelfHeight",
                              (IMP)YTKACETimelyShelfHeightHook,
                              &OriginalTimelyShelfHeightInput);
    YTKACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"shouldHidePreviousButton",
                              (IMP)YTKACEShouldHidePreviousButton,
                              &OriginalShouldHidePreviousButton);
    YTKACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"shouldHideNextButton",
                              (IMP)YTKACEShouldHideNextButton,
                              &OriginalShouldHideNextButton);
    YTKACEInstallInstanceHook(@"YTMainAppControlsOverlayView",
                              @"setPreviousButtonEnabled:",
                              (IMP)YTKACESetPreviousButtonEnabled,
                              &OriginalSetPreviousButtonEnabled);
    YTKACEInstallInstanceHook(@"YTMainAppControlsOverlayView",
                              @"setNextButtonEnabled:",
                              (IMP)YTKACESetNextButtonEnabled,
                              &OriginalSetNextButtonEnabled);
    YTKACEInstallInstanceHook(@"YTMainAppVideoPlayerOverlayViewController",
                              @"playerBarControllerShouldShowPlayerBarView:",
                              (IMP)YTKACEPlayerBarShouldShow,
                              &OriginalPlayerBarShouldShow);
    YTKACEInstallInstanceHook(@"YTAutonavEndscreenController",
                              @"showEndscreen",
                              (IMP)YTKACEAutonavShowEndscreen,
                              &OriginalAutonavShowEndscreen);
    YTKACEInstallInstanceHook(@"ELMImageNode",
                              @"controllerDidApplyProperties",
                              (IMP)YTKACEWatermarkNodeApply,
                              &OriginalWatermarkNodeApply);
}
