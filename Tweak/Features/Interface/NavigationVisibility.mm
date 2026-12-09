#import "OpenLink.h"
#import "NavigationVisibility.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../YTKACE.h"

#import <objc/message.h>
#import <objc/runtime.h>
#import <stdlib.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>

static IMP OriginalHeaderLogoLayout;
static IMP OriginalLogoViewLayout;
static IMP OriginalHeaderLogoSetHidden;
static IMP OriginalLogoViewSetHidden;
static IMP OriginalYTImageSetHidden;
static IMP OriginalQTMButtonLayout;
static IMP OriginalLightweightQTMButtonLayout;
static IMP OriginalQTMButtonSetHidden;
static IMP OriginalQTMButtonSetIdentifier;
static IMP OriginalQTMButtonDidMoveToWindow;
static IMP OriginalQTMButtonSetTint;
static IMP OriginalQTMButtonSetImage;
static IMP OriginalNavigationImageSetTint;
static IMP OriginalNavigationImageSetImage;
static IMP OriginalYTImageViewLayout;
static IMP OriginalMainWindowTraitChanged;
static IMP OriginalRightNavigationTraitChanged;
static NSMutableDictionary<NSString *, NSValue *> *YTKACENavigationOriginals;
static const void *YTKACENavigationHiddenAssociation = &YTKACENavigationHiddenAssociation;
static BOOL YTKACENavigationObserverInstalled;
static NSHashTable<UIView *> *YTKACENavigationOwners;
static UIUserInterfaceStyle YTKACENavigationStyle = UIUserInterfaceStyleUnspecified;

static void YTKACEApplyNavigationWindows(void);
static void YTKACEApplyNavigationSelectors(id owner);
static BOOL YTKACEInsideRightNavigation(UIView *view);
static BOOL YTKACEIsNavigationIcon(UIView *view);

static NSValue *YTKACENavigationIMPValue(IMP implementation) {
    return [NSValue value:&implementation withObjCType:@encode(IMP)];
}

static IMP YTKACENavigationIMP(NSValue *value) {
    IMP implementation = NULL;
    [value getValue:&implementation];
    return implementation;
}

static NSString *YTKACENavigationHookKey(Class cls, SEL selector) {
    return [NSString stringWithFormat:@"%@|%@",
            NSStringFromClass(cls), NSStringFromSelector(selector)];
}

static IMP YTKACENavigationOriginal(id receiver, SEL selector) {
    for (Class cls = object_getClass(receiver); cls != Nil; cls = class_getSuperclass(cls)) {
        NSValue *value = YTKACENavigationOriginals[
            YTKACENavigationHookKey(cls, selector)
        ];
        if (value != nil) return YTKACENavigationIMP(value);
    }
    return NULL;
}

static void YTKACESetNavigationHidden(UIView *view, BOOL hidden) {
    if (view == nil ||
        [view.accessibilityLabel hasPrefix:@"YTKACE"] ||
        [view.accessibilityIdentifier hasPrefix:@"YTKACE"]) {
        return;
    }
    NSNumber *baseline = objc_getAssociatedObject(
        view,
        YTKACENavigationHiddenAssociation
    );
    if (hidden) {
        if (baseline == nil) {
            objc_setAssociatedObject(view,
                                     YTKACENavigationHiddenAssociation,
                                     @(view.hidden),
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        view.hidden = YES;
        view.userInteractionEnabled = NO;
    } else if (baseline != nil) {
        view.hidden = baseline.boolValue;
        view.userInteractionEnabled = YES;
        objc_setAssociatedObject(view,
                                 YTKACENavigationHiddenAssociation,
                                 nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static BOOL YTKACEIsMessagesToken(NSString *token) {
    return [token containsString:@"id.connections.inbox.button"] ||
        [token containsString:@"connectionsinboxbutton"] ||
        [token containsString:@"connections_inbox"] ||
        [token containsString:@"messages_inbox"] ||
        [token containsString:@"messagebutton"] ||
        [token containsString:@"messages button"] ||
        [token containsString:@"chatbutton"] ||
        [token containsString:@"inboxbutton"];
}

// YouTube labels its top bar buttons in the app language, and the settings
// labels are translated, so "notifications" alone left the bell on screen in
// Spanish and every other language. Match the word in each supported language.
static BOOL YTKACENotificationToken(NSString *token) {
    for (NSString *word in @[
             @"notification", @"notific", @"notificaç", @"benachrichtig",
             @"powiadomie", @"уведомл", @"bildirim", @"通知", @"알림",
             @"ئاگادار", @"melding", @"ilmoitus", @"varsel", @"thông báo",
             @"thong bao", @"bell", @"campana", @"cloche", @"glocke",
             @"klokke", @"kello", @"zil"
         ]) {
        if ([token containsString:word]) return YES;
    }
    return NO;
}

static BOOL YTKACEInsideHeaderBar(UIView *view) {
    for (UIView *current = view; current != nil; current = current.superview) {
        NSString *name = NSStringFromClass(current.class).lowercaseString;
        if ([name containsString:@"rightnavigation"] ||
            [name containsString:@"headernavigation"] ||
            [name containsString:@"topbar"] ||
            [name containsString:@"appheader"]) return YES;
    }
    if (view.window == nil) return NO;
    const CGRect frame = [view convertRect:view.bounds toView:view.window];
    return CGRectGetWidth(frame) > 0.0 && CGRectGetMaxY(frame) <= 160.0;
}

static id YTKACENavigationButton(id receiver, SEL selector) {
    IMP original = YTKACENavigationOriginal(receiver, selector);
    id value = original == NULL
        ? nil
        : ((id (*)(id, SEL))original)(receiver, selector);
    if ([value isKindOfClass:UIView.class]) {
        NSString *selectorName = NSStringFromSelector(selector).lowercaseString;
        BOOL messages = YTKACEIsMessagesToken(selectorName) ||
            [selectorName isEqualToString:@"connectionsbutton"] ||
            [selectorName isEqualToString:@"messagesbutton"] ||
            [selectorName isEqualToString:@"messagebutton"] ||
            [selectorName isEqualToString:@"chatbutton"] ||
            [selectorName isEqualToString:@"inboxbutton"];
        YTKACESetNavigationHidden(
            value,
            YTKACEFeatureEnabled(messages
                ? @"YTKACE.Preference.Navigation.MessagesHidden"
                : @"YTKACE.Preference.Navigation.NotificationsHidden")
        );
    }
    return value;
}

static void YTKACEInstallNavigationMethodHooks(void) {
    if (YTKACENavigationOriginals == nil) {
        YTKACENavigationOriginals = [NSMutableDictionary dictionary];
    }
    NSString *version = NSBundle.mainBundle
        .infoDictionary[@"CFBundleShortVersionString"] ?: @"unknown";
    NSString *cacheKey =
        [@"YTKACENavigationHookTargets." stringByAppendingString:version];
    NSDictionary<NSString *, NSValue *> *replacements = @{
        @"notificationButton":
            YTKACENavigationIMPValue((IMP)YTKACENavigationButton),
        @"newNotificationButton":
            YTKACENavigationIMPValue((IMP)YTKACENavigationButton),
        @"connectionsButton":
            YTKACENavigationIMPValue((IMP)YTKACENavigationButton),
        @"messagesButton":
            YTKACENavigationIMPValue((IMP)YTKACENavigationButton),
        @"messageButton":
            YTKACENavigationIMPValue((IMP)YTKACENavigationButton),
        @"chatButton":
            YTKACENavigationIMPValue((IMP)YTKACENavigationButton),
        @"inboxButton":
            YTKACENavigationIMPValue((IMP)YTKACENavigationButton)
    };
    void (^applyTargets)(NSArray<NSString *> *) =
        ^(NSArray<NSString *> *targets) {
            for (NSString *target in targets) {
                NSArray<NSString *> *parts =
                    [target componentsSeparatedByString:@"|"];
                if (parts.count != 2) continue;
                Class cls = NSClassFromString(parts[0]);
                SEL selector = NSSelectorFromString(parts[1]);
                Method method = class_getInstanceMethod(cls, selector);
                NSValue *replacement = replacements[parts[1]];
                if (method == NULL || replacement == nil) continue;
                IMP hook = YTKACENavigationIMP(replacement);
                IMP original = method_getImplementation(method);
                if (original == hook) continue;
                YTKACENavigationOriginals[
                    YTKACENavigationHookKey(cls, selector)
                ] = YTKACENavigationIMPValue(original);
                method_setImplementation(method, hook);
            }
        };
    applyTargets([NSUserDefaults.standardUserDefaults arrayForKey:cacheKey]);
}

static void YTKACEDiscoverNavigationMethodHooks(void) {
    NSSet<NSString *> *selectors = [NSSet setWithArray:@[
        @"notificationButton",
        @"newNotificationButton",
        @"connectionsButton",
        @"messagesButton",
        @"messageButton",
        @"chatButton",
        @"inboxButton"
    ]];
    NSMutableOrderedSet<NSString *> *targets = [NSMutableOrderedSet orderedSet];
    for (NSString *scanName in YTKACEAppClassNames()) {
        Class cls = NSClassFromString(scanName);
        if (cls == Nil) continue;
        unsigned int methodCount = 0;
        Method *methods = class_copyMethodList(cls, &methodCount);
        for (unsigned int methodIndex = 0; methodIndex < methodCount; methodIndex++) {
            Method method = methods[methodIndex];
            SEL selector = method_getName(method);
            NSString *selectorName = NSStringFromSelector(selector);
            if (![selectors containsObject:selectorName]) continue;
            [targets addObject:[NSString stringWithFormat:@"%@|%@",
                NSStringFromClass(cls), selectorName]];
        }
        free(methods);
    }

    NSString *version = NSBundle.mainBundle
        .infoDictionary[@"CFBundleShortVersionString"] ?: @"unknown";
    NSString *cacheKey =
        [@"YTKACENavigationHookTargets." stringByAppendingString:version];
    NSArray<NSString *> *result = targets.array;
    [NSUserDefaults.standardUserDefaults setObject:result forKey:cacheKey];
    dispatch_async(dispatch_get_main_queue(), ^{
        YTKACEInstallNavigationMethodHooks();
        YTKACEApplyNavigationWindows();
    });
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

static BOOL YTKACENavigationShouldHide(UIView *view) {
    if (!YTKACEIsNavigationIcon(view)) return NO;
    NSString *token = [[NSString stringWithFormat:@"%@ %@ %@",
                        NSStringFromClass(view.class),
                        view.accessibilityIdentifier ?: @"",
                        view.accessibilityLabel ?: @""] lowercaseString];
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Navigation.AccountHidden") &&
        ([token containsString:@"account"] ||
         [token containsString:@"avatar"] ||
         [token containsString:@"profile"])) {
        return YES;
    }
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Navigation.SearchHidden") &&
        [token containsString:@"search"]) {
        return YES;
    }
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Navigation.CastHidden") &&
        ([token containsString:@"cast"] ||
         [token containsString:@"airplay"] ||
         [token containsString:@"routebutton"] ||
         YTKACEMatchesAncestorButton(view, @"MDXButton"))) {
        return YES;
    }
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Navigation.NotificationsHidden") &&
        YTKACENotificationToken(token)) {
        return YES;
    }
    if (YTKACEFeatureEnabled(@"YTKACE.Preference.Navigation.MessagesHidden") &&
        YTKACEInsideRightNavigation(view) && YTKACEIsMessagesToken(token)) {
        return YES;
    }
    return NO;
}

static BOOL YTKACEIsNavigationIcon(UIView *view) {
    NSString *token = [[NSString stringWithFormat:@"%@ %@ %@",
                        NSStringFromClass(view.class),
                        view.accessibilityIdentifier ?: @"",
                        view.accessibilityLabel ?: @""] lowercaseString];
    if ([token containsString:@"account"] ||
        [token containsString:@"avatar"] ||
        [token containsString:@"profile"] ||
        [token containsString:@"logo"]) return NO;
    if ((YTKACEInsideHeaderBar(view) && YTKACENotificationToken(token)) ||
        [token containsString:@"search"] ||
        [token containsString:@"cast"] ||
        [token containsString:@"airplay"] ||
        [token containsString:@"routebutton"] ||
        (YTKACEInsideRightNavigation(view) && YTKACEIsMessagesToken(token))) {
        return YES;
    }
    if (![view isKindOfClass:UIButton.class] &&
        ![view isKindOfClass:UIImageView.class]) return NO;
    for (UIView *ancestor = view.superview; ancestor != nil;
         ancestor = ancestor.superview) {
        NSString *name = NSStringFromClass(ancestor.class).lowercaseString;
        if ([name containsString:@"rightnavigation"] ||
            [name containsString:@"headernavigation"] ||
            [name containsString:@"topbar"]) return YES;
    }
    return NO;
}

static UIColor *YTKACENavigationForeground(UIView *view) {
    if (YTKACEInsideRightNavigation(view)) {
        UIUserInterfaceStyle style = YTKACENavigationStyle;
        if (style == UIUserInterfaceStyleUnspecified) {
            style = view.window.traitCollection.userInterfaceStyle;
        }
        if (style == UIUserInterfaceStyleUnspecified) {
            style = view.traitCollection.userInterfaceStyle;
        }
        return style == UIUserInterfaceStyleDark
            ? UIColor.whiteColor : UIColor.blackColor;
    }
    for (UIView *current = view.superview; current != nil;
         current = current.superview) {
        UIColor *resolved = [current.backgroundColor
            resolvedColorWithTraitCollection:view.traitCollection];
        CGFloat red = 0.0, green = 0.0, blue = 0.0, alpha = 0.0;
        if ([resolved getRed:&red green:&green blue:&blue alpha:&alpha] &&
            alpha > 0.5) {
            CGFloat luminance = red * 0.2126 + green * 0.7152 + blue * 0.0722;
            return luminance < 0.5 ? UIColor.whiteColor : UIColor.blackColor;
        }
    }
    return view.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark
        ? UIColor.whiteColor : UIColor.blackColor;
}

static BOOL YTKACEInsideRightNavigation(UIView *view) {
    for (UIView *current = view; current != nil; current = current.superview) {
        if ([NSStringFromClass(current.class)
                isEqualToString:@"YTRightNavigationButtons"]) return YES;
    }
    return NO;
}

static void YTKACEApplyNavigationTint(UIView *view, UIColor *color) {
    view.tintColor = color;
    if ([view isKindOfClass:UIButton.class]) {
        UIButton *button = (UIButton *)view;
        for (NSNumber *stateValue in @[@(UIControlStateNormal),
                                        @(UIControlStateHighlighted),
                                        @(UIControlStateSelected)]) {
            UIControlState state = (UIControlState)stateValue.unsignedIntegerValue;
            UIImage *image = [button imageForState:state];
            if (image != nil) {
                [button setImage:[image imageWithRenderingMode:
                    UIImageRenderingModeAlwaysTemplate] forState:state];
            }
        }
    } else if ([view isKindOfClass:UIImageView.class]) {
        UIImageView *imageView = (UIImageView *)view;
        if (imageView.image != nil) {
            imageView.image = [imageView.image imageWithRenderingMode:
                UIImageRenderingModeAlwaysTemplate];
        }
    }
    for (UIView *subview in view.subviews) {
        YTKACEApplyNavigationTint(subview, color);
    }
}

static void YTKACEApplyNavigationTree(UIView *view) {
    if ([NSStringFromClass(view.class) isEqualToString:@"YTRightNavigationButtons"]) {
        YTKACEApplyNavigationSelectors(view);
    }
    YTKACESetNavigationHidden(view, YTKACENavigationShouldHide(view));
    if (YTKACEFeatureEnabled(YTKACEOLEDKey) &&
        YTKACEIsNavigationIcon(view)) {
        YTKACEApplyNavigationTint(view, YTKACENavigationForeground(view));
    }
    for (UIView *subview in view.subviews) {
        YTKACEApplyNavigationTree(subview);
    }
}

void YTKACERefreshNavigationAppearance(void) {
    if (!YTKACEFeatureEnabled(YTKACEOLEDKey)) return;
    YTKACEApplyNavigationWindows();
    for (UIView *owner in YTKACENavigationOwners.allObjects) {
        YTKACEApplyNavigationSelectors(owner);
    }
}

static void YTKACEApplyNavigationWindows(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] ||
            scene.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (!window.hidden) YTKACEApplyNavigationTree(window);
        }
    }
}

static UIView *YTKACENavigationValue(id owner, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if ([owner respondsToSelector:selector]) {
        id value = ((id (*)(id, SEL))objc_msgSend)(owner, selector);
        if ([value isKindOfClass:UIView.class]) return value;
    }
    @try {
        id value = [owner valueForKey:name];
        return [value isKindOfClass:UIView.class] ? value : nil;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static void YTKACEApplyNavigationSelectors(id owner) {
    NSDictionary<NSString *, NSArray<NSString *> *> *groups = @{
        @"YTKACE.Preference.Navigation.NotificationsHidden": @[
            @"notificationButton", @"newNotificationButton",
            @"notificationBellButton", @"notificationBellView"
        ],
        @"YTKACE.Preference.Navigation.MessagesHidden": @[
            @"connectionsButton", @"messagesButton", @"messageButton",
            @"chatButton", @"inboxButton"
        ],
        @"YTKACE.Preference.Navigation.SearchHidden": @[@"searchButton"],
        @"YTKACE.Preference.Navigation.CastHidden": @[@"castButton", @"MDXButton"],
        @"YTKACE.Preference.Navigation.AccountHidden": @[@"accountButton", @"avatarButton"]
    };
    for (NSString *key in groups) {
        BOOL hidden = YTKACEFeatureEnabled(key);
        for (NSString *name in groups[key]) {
            UIView *target = YTKACENavigationValue(owner, name);
            YTKACESetNavigationHidden(target, hidden);
            if (target != nil && !hidden &&
                YTKACEFeatureEnabled(YTKACEOLEDKey)) {
                YTKACEApplyNavigationTint(
                    target, YTKACENavigationForeground(target));
            }
        }
    }
}

void YTKACEApplyRightNavigationVisibility(UIView *view) {
    if (YTKACENavigationOwners == nil) {
        YTKACENavigationOwners = [NSHashTable weakObjectsHashTable];
    }
    [YTKACENavigationOwners addObject:view];
    YTKACEApplyNavigationSelectors(view);
    YTKACEAttachOpenLink(YTKACENavigationValue(view, @"searchButton"));
    YTKACEApplyNavigationTree(view);
}

static void YTKACEHeaderLogoLayout(UIView *receiver, SEL selector) {
    if (OriginalHeaderLogoLayout != NULL) {
        ((void (*)(id, SEL))OriginalHeaderLogoLayout)(receiver, selector);
    }
    YTKACESetNavigationHidden(
        receiver,
        YTKACEFeatureEnabled(@"YTKACE.Preference.Navigation.LogoHidden")
    );
}

static void YTKACELogoViewLayout(UIView *receiver, SEL selector) {
    if (OriginalLogoViewLayout != NULL) {
        ((void (*)(id, SEL))OriginalLogoViewLayout)(receiver, selector);
    }
    YTKACESetNavigationHidden(
        receiver,
        YTKACEFeatureEnabled(@"YTKACE.Preference.Navigation.LogoHidden")
    );
}

static void YTKACEHeaderLogoSetHidden(UIView *receiver,
                                      SEL selector,
                                      BOOL hidden) {
    if (hidden || !YTKACEFeatureEnabled(
            @"YTKACE.Preference.Navigation.LogoHidden")) {
        if (OriginalHeaderLogoSetHidden != NULL) {
            ((void (*)(id, SEL, BOOL))OriginalHeaderLogoSetHidden)(
                receiver, selector, hidden);
        }
        return;
    }
    if (OriginalHeaderLogoSetHidden != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalHeaderLogoSetHidden)(
            receiver, selector, YES);
    }
}

static void YTKACELogoViewSetHidden(UIView *receiver,
                                    SEL selector,
                                    BOOL hidden) {
    if (hidden || !YTKACEFeatureEnabled(
            @"YTKACE.Preference.Navigation.LogoHidden")) {
        if (OriginalLogoViewSetHidden != NULL) {
            ((void (*)(id, SEL, BOOL))OriginalLogoViewSetHidden)(
                receiver, selector, hidden);
        }
        return;
    }
    if (OriginalLogoViewSetHidden != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalLogoViewSetHidden)(
            receiver, selector, YES);
    }
}

static void YTKACEYTImageSetHidden(UIView *receiver,
                                   SEL selector,
                                   BOOL hidden) {
    NSString *label = receiver.accessibilityLabel;
    if (hidden ||
        (![receiver.accessibilityIdentifier isEqualToString:@"id.youtube.logo"] &&
         !(label.length != 0 &&
           [label caseInsensitiveCompare:@"YouTube"] == NSOrderedSame)) ||
        !YTKACEFeatureEnabled(@"YTKACE.Preference.Navigation.LogoHidden")) {
        if (OriginalYTImageSetHidden != NULL) {
            ((void (*)(id, SEL, BOOL))OriginalYTImageSetHidden)(
                receiver, selector, hidden);
        }
        return;
    }
    if (OriginalYTImageSetHidden != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalYTImageSetHidden)(
            receiver, selector, YES);
    }
}

// The setting that hides this top bar button, if any. Ids first, since
// labels change with the app language.
static NSString *YTKACEQTMButtonHideKey(UIView *receiver) {
    NSString *identifier = receiver.accessibilityIdentifier.lowercaseString;
    NSString *label = receiver.accessibilityLabel.lowercaseString;
    if ([identifier isEqualToString:@"id.connections.inbox.button"] ||
        [label isEqualToString:@"messages"] ||
        [label isEqualToString:@"message"] ||
        [label isEqualToString:@"chat"] ||
        [label isEqualToString:@"inbox"]) {
        return @"YTKACE.Preference.Navigation.MessagesHidden";
    }
    if ([identifier isEqualToString:@"id.ui.navigation.search.button"] ||
        [label isEqualToString:@"search"]) {
        return @"YTKACE.Preference.Navigation.SearchHidden";
    }
    if (YTKACENotificationToken(label) && YTKACEInsideHeaderBar(receiver)) {
        return @"YTKACE.Preference.Navigation.NotificationsHidden";
    }
    return nil;
}


static const void *YTKACEMinimizeGlassKey = &YTKACEMinimizeGlassKey;

static BOOL YTKACEIsPlayerMinimizeButton(UIView *view) {
    NSString *ident = (view.accessibilityIdentifier ?: @"").lowercaseString;
    NSString *label = (view.accessibilityLabel ?: @"").lowercaseString;
    if ([ident isEqualToString:@"id.player.minimize_button"] ||
        [ident isEqualToString:@"id.ui.watch.minimize_button"] ||
        [ident isEqualToString:@"id.watch.minimize_button"] ||
        [ident isEqualToString:@"id.mdx.miniplayer.collapse.button"] ||
        [ident containsString:@"player.minimize"] ||
        [ident containsString:@"minimize_button"] ||
        [ident containsString:@"collapse_button"] ||
        [ident containsString:@"watch.minimize"] ||
        [ident containsString:@"watch.collapse"]) {
        return YES;
    }
    if ([label isEqualToString:@"minimize"] || [label isEqualToString:@"minimizar"] ||
        [label isEqualToString:@"minimise"] || [label isEqualToString:@"collapse"] ||
        [label isEqualToString:@"minimizar reproductor"] ||
        [label isEqualToString:@"minimize player"] ||
        [label containsString:@"minimizar"] ||
        [label containsString:@"minimize"]) {
        return YES;
    }
    return NO;
}

static void YTKACEApplyMinimizeButtonGlass(UIView *button) {
    UIVisualEffectView *glass = objc_getAssociatedObject(button, YTKACEMinimizeGlassKey);
    BOOL enabled = YTKACELiquidGlassAvailable() && YTKACEFeatureEnabled(@"YTKACE.Preference.Glass.Player");
    if (!enabled || !YTKACEIsPlayerMinimizeButton(button)) {
        if (glass != nil) {
            [glass removeFromSuperview];
            objc_setAssociatedObject(button, YTKACEMinimizeGlassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }

    const NSInteger style = YTKACEPlayerGlassStyle();
    if (glass != nil && glass.tag != (NSInteger)(style + 100)) {
        [glass removeFromSuperview];
        glass = nil;
    }
    if (glass == nil) {
        Class effectClass = NSClassFromString(@"UIGlassEffect");
        SEL styleSelector = NSSelectorFromString(@"effectWithStyle:");
        UIVisualEffect *effect = [effectClass respondsToSelector:styleSelector]
            ? ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, style)
            : [effectClass new];
        if (effect == nil && style != 0 && [effectClass respondsToSelector:styleSelector]) {
            effect = ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, 0);
        }
        if (effect == nil) return;
        glass = [[UIVisualEffectView alloc] initWithEffect:effect];
        glass.userInteractionEnabled = NO;
        glass.clipsToBounds = YES;
        glass.layer.cornerCurve = kCACornerCurveContinuous;
        glass.tag = (NSInteger)(style + 100);
        objc_setAssociatedObject(button, YTKACEMinimizeGlassKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    // Match top-right player control proportions (compact circle, ~36pt).
    CGFloat side = MIN(CGRectGetWidth(button.bounds), CGRectGetHeight(button.bounds));
    if (side <= 0.0) side = 36.0;
    side = MIN(MAX(side, 32.0), 36.0);
    CGRect frame = CGRectMake((CGRectGetWidth(button.bounds) - side) / 2.0,
                              (CGRectGetHeight(button.bounds) - side) / 2.0,
                              side, side);
    if (glass.superview != button) [button insertSubview:glass atIndex:0];
    else [button sendSubviewToBack:glass];
    glass.frame = frame;
    glass.layer.cornerRadius = side * 0.5;
    glass.hidden = NO;
    // Do not alter button image/tint/target; only place a glass backdrop behind it.
    button.backgroundColor = UIColor.clearColor;
}
static void YTKACEQTMButtonLayout(UIView *receiver, SEL selector) {
    if (OriginalQTMButtonLayout != NULL) {
        ((void (*)(id, SEL))OriginalQTMButtonLayout)(receiver, selector);
    }
    NSString *key = YTKACEQTMButtonHideKey(receiver);
    if (key != nil) YTKACESetNavigationHidden(receiver, YTKACEFeatureEnabled(key));
    if (YTKACEFeatureEnabled(YTKACEOLEDKey) &&
        YTKACEIsNavigationIcon(receiver)) {
        YTKACEApplyNavigationTint(receiver,
                                  YTKACENavigationForeground(receiver));
    }
    YTKACEApplyMinimizeButtonGlass(receiver);
}

// Some tabs (You) show their top bar buttons again after layout, so keep
// hidden buttons hidden here too.
static void YTKACEQTMButtonSetHidden(UIView *receiver, SEL selector, BOOL hidden) {
    if (!hidden) {
        NSString *key = YTKACEQTMButtonHideKey(receiver);
        if (key != nil && YTKACEFeatureEnabled(key) &&
            YTKACEInsideHeaderBar(receiver)) hidden = YES;
    }
    ((void (*)(id, SEL, BOOL))OriginalQTMButtonSetHidden)(receiver, selector, hidden);
}

// YouTube sets the id after the button is laid out, so check again then.
static void YTKACEQTMButtonSetIdentifier(UIView *receiver, SEL selector, NSString *value) {
    ((void (*)(id, SEL, id))OriginalQTMButtonSetIdentifier)(receiver, selector, value);
    NSString *key = YTKACEQTMButtonHideKey(receiver);
    if (key != nil && YTKACEFeatureEnabled(key) && YTKACEInsideHeaderBar(receiver)) {
        YTKACESetNavigationHidden(receiver, YES);
    }
    YTKACEApplyMinimizeButtonGlass(receiver);
}

static void YTKACEQTMButtonDidMoveToWindow(UIView *receiver, SEL selector) {
    ((void (*)(id, SEL))OriginalQTMButtonDidMoveToWindow)(receiver, selector);
    if (receiver.window == nil) return;
    NSString *key = YTKACEQTMButtonHideKey(receiver);
    if (key != nil && YTKACEFeatureEnabled(key) && YTKACEInsideHeaderBar(receiver)) {
        YTKACESetNavigationHidden(receiver, YES);
    }
    YTKACEApplyMinimizeButtonGlass(receiver);
}

static void YTKACEQTMButtonSetTint(UIView *receiver,
                                   SEL selector,
                                   UIColor *color) {
    if (YTKACEFeatureEnabled(YTKACEOLEDKey) &&
        YTKACEInsideRightNavigation(receiver)) {
        color = YTKACENavigationForeground(receiver);
    }
    if (OriginalQTMButtonSetTint != NULL) {
        ((void (*)(id, SEL, id))OriginalQTMButtonSetTint)(
            receiver, selector, color);
    }
}

static void YTKACENavigationImageSetTint(UIView *receiver,
                                         SEL selector,
                                         UIColor *color) {
    if (YTKACEFeatureEnabled(YTKACEOLEDKey) &&
        YTKACEInsideRightNavigation(receiver)) {
        color = YTKACENavigationForeground(receiver);
    }
    if (OriginalNavigationImageSetTint != NULL) {
        ((void (*)(id, SEL, id))OriginalNavigationImageSetTint)(
            receiver, selector, color);
    }
}

static void YTKACEQTMButtonSetImage(UIButton *receiver,
                                    SEL selector,
                                    UIImage *image,
                                    UIControlState state) {
    BOOL styled = YTKACEFeatureEnabled(YTKACEOLEDKey) &&
        YTKACEInsideRightNavigation(receiver);
    if (styled && image != nil) {
        image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    }
    if (OriginalQTMButtonSetImage != NULL) {
        ((void (*)(id, SEL, id, UIControlState))OriginalQTMButtonSetImage)(
            receiver, selector, image, state);
    }
    if (styled && OriginalQTMButtonSetTint != NULL) {
        ((void (*)(id, SEL, id))OriginalQTMButtonSetTint)(
            receiver, @selector(setTintColor:),
            YTKACENavigationForeground(receiver));
    }
}

static void YTKACENavigationImageSetImage(UIImageView *receiver,
                                          SEL selector,
                                          UIImage *image) {
    BOOL styled = YTKACEFeatureEnabled(YTKACEOLEDKey) &&
        YTKACEInsideRightNavigation(receiver);
    if (styled && image != nil) {
        image = [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    }
    if (OriginalNavigationImageSetImage != NULL) {
        ((void (*)(id, SEL, id))OriginalNavigationImageSetImage)(
            receiver, selector, image);
    }
    if (styled && OriginalNavigationImageSetTint != NULL) {
        ((void (*)(id, SEL, id))OriginalNavigationImageSetTint)(
            receiver, @selector(setTintColor:),
            YTKACENavigationForeground(receiver));
    }
}

static void YTKACEMainWindowTraitChanged(UIWindow *receiver,
                                         SEL selector,
                                         UITraitCollection *previous) {
    if (OriginalMainWindowTraitChanged != NULL) {
        ((void (*)(id, SEL, id))OriginalMainWindowTraitChanged)(
            receiver, selector, previous);
    }
    UIUserInterfaceStyle style = receiver.traitCollection.userInterfaceStyle;
    if (style == UIUserInterfaceStyleUnspecified ||
        style == previous.userInterfaceStyle) return;
    YTKACENavigationStyle = style;
    if (YTKACEFeatureEnabled(YTKACEOLEDKey)) {
        YTKACERefreshNavigationAppearance();
    }
}

static void YTKACERightNavigationTraitChanged(UIView *receiver,
                                              SEL selector,
                                              UITraitCollection *previous) {
    if (OriginalRightNavigationTraitChanged != NULL) {
        ((void (*)(id, SEL, id))OriginalRightNavigationTraitChanged)(
            receiver, selector, previous);
    }
    UIUserInterfaceStyle style = receiver.traitCollection.userInterfaceStyle;
    if (style != UIUserInterfaceStyleUnspecified) {
        YTKACENavigationStyle = style;
    }
    if (YTKACEFeatureEnabled(YTKACEOLEDKey)) {
        YTKACEApplyRightNavigationVisibility(receiver);
    }
}

static void YTKACEYTImageViewLayout(UIView *receiver, SEL selector) {
    if (OriginalYTImageViewLayout != NULL) {
        ((void (*)(id, SEL))OriginalYTImageViewLayout)(receiver, selector);
    }
    NSString *label = receiver.accessibilityLabel;
    if ([receiver.accessibilityIdentifier isEqualToString:@"id.youtube.logo"] ||
        (label.length != 0 &&
         [label caseInsensitiveCompare:@"YouTube"] == NSOrderedSame)) {
        YTKACESetNavigationHidden(
            receiver,
            YTKACEFeatureEnabled(@"YTKACE.Preference.Navigation.LogoHidden")
        );
    }
}

static void YTKACELightweightQTMButtonLayout(UIView *receiver, SEL selector) {
    if (OriginalLightweightQTMButtonLayout != NULL) {
        ((void (*)(id, SEL))OriginalLightweightQTMButtonLayout)(receiver, selector);
    }
    YTKACEApplyMinimizeButtonGlass(receiver);
}

void YTKACEInstallNavigationVisibilityHooks(void) {
    YTKACEInstallNavigationMethodHooks();
    YTKACEInstallInstanceHook(@"YTHeaderLogoView",
                              @"layoutSubviews",
                              (IMP)YTKACEHeaderLogoLayout,
                              &OriginalHeaderLogoLayout);
    YTKACEInstallInstanceHook(@"YTHeaderLogoView",
                              @"setHidden:",
                              (IMP)YTKACEHeaderLogoSetHidden,
                              &OriginalHeaderLogoSetHidden);
    YTKACEInstallInstanceHook(@"YTLogoView",
                              @"layoutSubviews",
                              (IMP)YTKACELogoViewLayout,
                              &OriginalLogoViewLayout);
    YTKACEInstallInstanceHook(@"YTLogoView",
                              @"setHidden:",
                              (IMP)YTKACELogoViewSetHidden,
                              &OriginalLogoViewSetHidden);
    YTKACEInstallInstanceHook(@"YTQTMButton",
                              @"layoutSubviews",
                              (IMP)YTKACEQTMButtonLayout,
                              &OriginalQTMButtonLayout);
    YTKACEInstallInstanceHook(@"YTQTMButton",
                              @"setHidden:",
                              (IMP)YTKACEQTMButtonSetHidden,
                              &OriginalQTMButtonSetHidden);
    YTKACEInstallInstanceHook(@"YTQTMButton",
                              @"setAccessibilityIdentifier:",
                              (IMP)YTKACEQTMButtonSetIdentifier,
                              &OriginalQTMButtonSetIdentifier);
    YTKACEInstallInstanceHook(@"YTQTMButton",
                              @"didMoveToWindow",
                              (IMP)YTKACEQTMButtonDidMoveToWindow,
                              &OriginalQTMButtonDidMoveToWindow);
    YTKACEInstallInstanceHook(@"YTQTMButton",
                              @"setTintColor:",
                              (IMP)YTKACEQTMButtonSetTint,
                              &OriginalQTMButtonSetTint);
    YTKACEInstallInstanceHook(@"YTQTMButton",
                              @"setImage:forState:",
                              (IMP)YTKACEQTMButtonSetImage,
                              &OriginalQTMButtonSetImage);
    YTKACEInstallInstanceHook(@"YTLightweightQTMButton",
                              @"layoutSubviews",
                              (IMP)YTKACELightweightQTMButtonLayout,
                              &OriginalLightweightQTMButtonLayout);
    YTKACEInstallInstanceHook(@"UIImageView",
                              @"setTintColor:",
                              (IMP)YTKACENavigationImageSetTint,
                              &OriginalNavigationImageSetTint);
    YTKACEInstallInstanceHook(@"UIImageView",
                              @"setImage:",
                              (IMP)YTKACENavigationImageSetImage,
                              &OriginalNavigationImageSetImage);
    YTKACEInstallInstanceHook(@"YTImageView",
                              @"layoutSubviews",
                              (IMP)YTKACEYTImageViewLayout,
                              &OriginalYTImageViewLayout);
    YTKACEInstallInstanceHook(@"YTImageView",
                              @"setHidden:",
                              (IMP)YTKACEYTImageSetHidden,
                              &OriginalYTImageSetHidden);
    YTKACEInstallInstanceHook(@"YTMainWindow",
                              @"traitCollectionDidChange:",
                              (IMP)YTKACEMainWindowTraitChanged,
                              &OriginalMainWindowTraitChanged);
    YTKACEInstallInstanceHook(@"YTRightNavigationButtons",
                              @"traitCollectionDidChange:",
                              (IMP)YTKACERightNavigationTraitChanged,
                              &OriginalRightNavigationTraitChanged);
    YTKACEApplyNavigationWindows();
    if (!YTKACENavigationObserverInstalled) {
        YTKACENavigationObserverInstalled = YES;
        [NSNotificationCenter.defaultCenter
            addObserverForName:UIApplicationDidBecomeActiveNotification
            object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(__unused NSNotification *notification) {
                NSString *version = NSBundle.mainBundle
                    .infoDictionary[@"CFBundleShortVersionString"] ?: @"unknown";
                NSString *cacheKey = [@"YTKACENavigationHookTargets."
                    stringByAppendingString:version];
                if ([NSUserDefaults.standardUserDefaults
                        arrayForKey:cacheKey].count == 0) {
                    static dispatch_once_t discoveryToken;
                    dispatch_once(&discoveryToken, ^{
                        dispatch_async(
                            dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                                YTKACEDiscoverNavigationMethodHooks();
                            }
                        );
                    });
                }
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                    (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        YTKACEApplyNavigationWindows();
                    });
            }];
    }
}
