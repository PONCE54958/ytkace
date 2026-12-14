#import "../../YTKACE.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/OverlayButtonHost.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>

static NSString *const YTKACEQualityButtonKey = @"YTKACE.Preference.Player.QualityButton";
static const void *YTKACEQualityStyledAssociation = &YTKACEQualityStyledAssociation;
static NSHashTable<UIButton *> *YTKACEQualityButtons;
static IMP OriginalRedesignedDidSelectFormat;
static IMP OriginalOriginalDidSelectFormat;

static id YTKACEQualityGet(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (object == nil || ![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static BOOL YTKACEQualityCompact(void) {
    return [YTKACEPreferenceObject(@"YTKACE.Preference.Player.QualityButtonStyle") integerValue] == 1;
}

static NSArray<NSString *> *YTKACEQualityWords(NSString *label) {
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    for (NSString *word in [label componentsSeparatedByCharactersInSet:
             NSCharacterSet.whitespaceCharacterSet]) {
        if (word.length != 0) [words addObject:word];
    }
    return words;
}

static BOOL YTKACEQualityIsPremium(NSString *label) {
    return [label rangeOfString:@"Premium" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

// Standard: "1080p60 HDR" -> "1080p60", "1080p Premium" -> "1080p+"
// Compact: "1080p60" -> "HD\n60", "2160p60 HDR" -> "4K\n60\nHDR", "1080p Premium" -> "HD+"
static NSString *YTKACEShortQualityLabel(NSString *label) {
    NSArray<NSString *> *words = YTKACEQualityWords(label);
    NSString *first = words.firstObject;
    if (first.length == 0) return nil;
    if (!YTKACEQualityCompact()) {
        return YTKACEQualityIsPremium(label) ? [first stringByAppendingString:@"+"] : first;
    }
    NSRange p = [first rangeOfString:@"p"];
    NSString *resolution = p.location == NSNotFound ? first : [first substringToIndex:p.location];
    NSString *fps = p.location == NSNotFound ? @"" : [first substringFromIndex:p.location + 1];
    NSString *name = @{@"2160": @"4K", @"1440": @"2K", @"1080": @"HD"}[resolution]
        ?: (p.location == NSNotFound ? first : [resolution stringByAppendingString:@"p"]);
    if (YTKACEQualityIsPremium(label)) name = [name stringByAppendingString:@"+"];
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObject:name];
    if (fps.length != 0) [lines addObject:fps];
    for (NSUInteger index = 1; index < words.count && lines.count < 3; index++) {
        if (!YTKACEQualityIsPremium(words[index])) [lines addObject:words[index]];
    }
    return [lines componentsJoinedByString:@"\n"];
}

// The last label from the quality switch, which keeps "Premium".
static NSString *YTKACEQualityLastLabel;

// The quality of the stream that's playing right now.
static NSString *YTKACECurrentQualityLabel(UIView *overlay) {
    for (UIResponder *responder = overlay; responder != nil; responder = responder.nextResponder) {
        if (![NSStringFromClass(responder.class) isEqualToString:@"YTPlayerViewController"]) continue;
        id format = YTKACEQualityGet(YTKACEQualityGet(responder, @"activeVideo"), @"selectedVideoFormat");
        id label = YTKACEQualityGet(format, @"qualityLabel");
        if (![label isKindOfClass:NSString.class]) return nil;
        NSString *last = YTKACEQualityLastLabel;
        BOOL same = last.length != 0 &&
            [YTKACEQualityWords(last).firstObject isEqualToString:YTKACEQualityWords(label).firstObject];
        return same ? last : label;
    }
    return nil;
}

@interface YTKACEQualityButtonTarget : NSObject
+ (instancetype)sharedTarget;
- (void)openQuality:(UIButton *)sender;
@end

@implementation YTKACEQualityButtonTarget

+ (instancetype)sharedTarget {
    static YTKACEQualityButtonTarget *target;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        target = [YTKACEQualityButtonTarget new];
    });
    return target;
}

// Opens YouTube's own quality menu, like the quality row in the settings sheet.
- (void)openQuality:(UIButton *)sender {
    SEL open = NSSelectorFromString(@"didPressVideoQuality:");
    for (UIResponder *responder = sender; responder != nil; responder = responder.nextResponder) {
        if ([responder respondsToSelector:open]) {
            ((void (*)(id, SEL, id))objc_msgSend)(responder, open, sender);
            return;
        }
    }
    YTKACEDebugLog(@"quality", @"no responder for didPressVideoQuality:");
}

@end

static const void *YTKACEQualityWidthAssociation = &YTKACEQualityWidthAssociation;

// The chip is text, not a glyph: pinning it to a 40pt square clipped the label
// against the glass and made it read bigger than the icons beside it. Size the
// button from the title plus 7pt of air on each side (close to the optical gap
// a glyph gets inside its square), and cap it so a long localisation cannot
// turn the row into one wide pill.
static CGFloat YTKACEQualityWidth(NSString *title, UIFont *font, BOOL compact) {
    if (title.length == 0) return 40.0;
    CGFloat text = 0.0;
    if (compact) {
        for (NSString *line in [title componentsSeparatedByString:@"\n"]) {
            text = MAX(text, [line sizeWithAttributes:@{NSFontAttributeName: font}].width);
        }
    } else {
        text = [title sizeWithAttributes:@{NSFontAttributeName: font}].width;
    }
    return ceil(MIN(66.0, MAX(42.0, text + 14.0)));
}

static void YTKACEApplyQualityWidth(UIButton *button) {
    NSLayoutConstraint *width = objc_getAssociatedObject(button, YTKACEQualityWidthAssociation);
    if (width == nil) return;
    NSString *title = [button titleForState:UIControlStateNormal] ?: @"";
    const CGFloat value = YTKACEQualityWidth(title, button.titleLabel.font, YTKACEQualityCompact());
    if (fabs(width.constant - value) < 0.5) return;
    width.constant = value;
    YTKACEOverlayButtonResized(button);
}

static void YTKACEStyleQualityButton(UIButton *button) {
    BOOL compact = YTKACEQualityCompact();
    if (objc_getAssociatedObject(button, YTKACEQualityStyledAssociation) == nil) {
        objc_setAssociatedObject(button, YTKACEQualityStyledAssociation, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        [button setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                forAxis:UILayoutConstraintAxisHorizontal];
        [button setContentHuggingPriority:UILayoutPriorityRequired
                                  forAxis:UILayoutConstraintAxisHorizontal];
        // Replace the overlay's fixed 40pt width with one that follows the
        // title. A width constraint rather than content insets keeps the label
        // away from the capsule edge without the deprecated button insets.
        for (NSLayoutConstraint *constraint in button.constraints) {
            if (constraint.firstItem == button && constraint.firstAttribute == NSLayoutAttributeWidth &&
                constraint.relation == NSLayoutRelationEqual) constraint.active = NO;
        }
        NSLayoutConstraint *width = [button.widthAnchor constraintEqualToConstant:40.0];
        width.active = YES;
        objc_setAssociatedObject(button, YTKACEQualityWidthAssociation, width,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // 12pt keeps the digits in the same optical box as the 20pt glyphs, as the
    // overlay audit asks; the compact form stacks resolution, frame rate and
    // HDR in three short lines.
    UIFont *font = [UIFont monospacedDigitSystemFontOfSize:compact ? 9.0 : 12.0
                                                    weight:UIFontWeightSemibold];
    button.titleLabel.font = font;
    button.titleLabel.numberOfLines = compact ? 3 : 1;
    button.titleLabel.lineBreakMode = NSLineBreakByClipping;
    button.titleLabel.textAlignment = NSTextAlignmentCenter;
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumScaleFactor = 0.85;
    YTKACEApplyQualityWidth(button);
}

static void YTKACESetQualityTitle(UIButton *button, NSString *quality) {
    if ([quality isEqualToString:[button titleForState:UIControlStateNormal]]) return;
    [button setTitle:quality forState:UIControlStateNormal];
    [button setImage:quality.length != 0 ? nil
        : [UIImage systemImageNamed:@"slider.horizontal.3"
                  withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:21.0
                                                                                    weight:UIImageSymbolWeightMedium]]
            forState:UIControlStateNormal];
    YTKACEApplyQualityWidth(button);
    YTKACEOverlayButtonResized(button);
}

// The stream switched quality (Auto changing it, or a pick in the menu).
static void YTKACEQualityDidSelectFormat(id receiver, SEL selector, id video, id format, IMP original) {
    if (original != NULL) ((void (*)(id, SEL, id, id))original)(receiver, selector, video, format);
    id label = YTKACEQualityGet(format, @"qualityLabel");
    if (![label isKindOfClass:NSString.class] || !YTKACEFeatureEnabled(YTKACEQualityButtonKey)) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        YTKACEQualityLastLabel = [label copy];
        NSString *quality = YTKACEShortQualityLabel(label);
        for (UIButton *button in YTKACEQualityButtons.allObjects) {
            if (!button.hidden && button.window != nil) {
                YTKACEStyleQualityButton(button);
                YTKACESetQualityTitle(button, quality);
            }
        }
    });
}

static void YTKACERedesignedDidSelectFormat(id receiver, SEL selector, id video, id format) {
    YTKACEQualityDidSelectFormat(receiver, selector, video, format, OriginalRedesignedDidSelectFormat);
}

static void YTKACEOriginalDidSelectFormat(id receiver, SEL selector, id video, id format) {
    YTKACEQualityDidSelectFormat(receiver, selector, video, format, OriginalOriginalDidSelectFormat);
}

// YouTube keeps its quality sheet in _actionSheetController and only clears it when a row is
// picked. Closed any other way (Cancel, tapping outside, swiping down) it stays set, and
// shouldDisplayActionSheet then says no forever: the quality menu never opens again.
static IMP OriginalOriginalShowMenu;
static IMP OriginalRedesignedShowMenu;

static BOOL YTKACEAnySheetShowing(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            for (UIViewController *top = window.rootViewController.presentedViewController; top != nil;
                 top = top.presentedViewController) {
                if (!top.isBeingDismissed && [NSStringFromClass(top.class) containsString:@"Sheet"]) return YES;
            }
        }
    }
    return NO;
}

static void YTKACEClearStaleQualitySheet(id receiver) {
    Ivar ivar = class_getInstanceVariable(object_getClass(receiver), "_actionSheetController");
    if (ivar == NULL || object_getIvar(receiver, ivar) == nil || YTKACEAnySheetShowing()) return;
    object_setIvar(receiver, ivar, nil);
    YTKACEDebugLog(@"quality", @"cleared a quality sheet that was already closed");
}

static void YTKACEOriginalShowMenu(id receiver, SEL selector, UIView *view) {
    YTKACEClearStaleQualitySheet(receiver);
    if (OriginalOriginalShowMenu != NULL) ((void (*)(id, SEL, id))OriginalOriginalShowMenu)(receiver, selector, view);
}

static void YTKACERedesignedShowMenu(id receiver, SEL selector, UIView *view) {
    YTKACEClearStaleQualitySheet(receiver);
    if (OriginalRedesignedShowMenu != NULL) ((void (*)(id, SEL, id))OriginalRedesignedShowMenu)(receiver, selector, view);
}

void YTKACEInstallQualityButtonHooks(void) {
    YTKACEInstallInstanceHook(@"YTVideoQualitySwitchOriginalController", @"showMenuFromView:",
                              (IMP)YTKACEOriginalShowMenu, &OriginalOriginalShowMenu);
    YTKACEInstallInstanceHook(@"YTVideoQualitySwitchRedesignedController", @"showMenuFromView:",
                              (IMP)YTKACERedesignedShowMenu, &OriginalRedesignedShowMenu);
    YTKACEQualityButtons = [NSHashTable weakObjectsHashTable];
    YTKACEInstallInstanceHook(@"YTVideoQualitySwitchRedesignedController", @"singleVideo:didSelectVideoFormat:",
                              (IMP)YTKACERedesignedDidSelectFormat, &OriginalRedesignedDidSelectFormat);
    YTKACEInstallInstanceHook(@"YTVideoQualitySwitchOriginalController", @"singleVideo:didSelectVideoFormat:",
                              (IMP)YTKACEOriginalDidSelectFormat, &OriginalOriginalDidSelectFormat);
    YTKACERegisterOverlayConfigurator(@"quality", ^(UIView *overlay, UIStackView *stack) {
        UIButton *button = YTKACEOverlayButton(stack, @"YTKACE Quality", @"slider.horizontal.3",
                                               YTKACEQualityButtonTarget.sharedTarget,
                                               @selector(openQuality:));
        button.hidden = !YTKACEFeatureEnabled(YTKACEQualityButtonKey);
        if (button.hidden) return;
        YTKACEStyleQualityButton(button);
        [YTKACEQualityButtons addObject:button];
        // shows the icon until the stream has a quality
        NSString *label = YTKACECurrentQualityLabel(overlay);
        YTKACESetQualityTitle(button, label != nil ? YTKACEShortQualityLabel(label) : nil);
    });
}
