#import "../../YTKACE.h"
#import "../Downloads/DownloadLog.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/OverlayButtonHost.h"
#import "../../UI/GlassRecipe.h"
#import "GlassSheetsInternal.h"

#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>

#pragma mark - Native sheets for YouTube's bottom sheets

static void YTKACEApplyPanelGlass(UIView *sheet, CGFloat fallbackRadius);
static void YTKACEAttachPressToControls(UIView *root, NSInteger depth);

// With glass menus on, YouTube's bottom sheets go up as iOS's own sheet: real glass,
// the system's motion, grabber and drag. YouTube's sheet (and its rows) stays as is.
static const void *YTKACENativeSheetAssociation = &YTKACENativeSheetAssociation;

static BOOL YTKACEIsNativeSheet(UIViewController *controller) {
    return objc_getAssociatedObject(controller, YTKACENativeSheetAssociation) != nil;
}

static UIView *YTKACESheetPanel(UIViewController *sheet) {
    SEL getter = NSSelectorFromString(@"draggableView");
    UIView *panel = [sheet respondsToSelector:getter] ? ((id (*)(id, SEL))objc_msgSend)(sheet, getter) : nil;
    return [panel isKindOfClass:UIView.class] ? panel : nil;
}

// YouTube's panel inside the native sheet: no dimming, no own background or grabber,
// pinned to the top, and not draggable itself (the native sheet does that).

const void *YTKACESheetWidthAssociation = &YTKACESheetWidthAssociation;
// YouTube's hidden sheet under one of our row sheets, once a row was picked from ours.
const void *YTKACEPickedSheetAssociation = &YTKACEPickedSheetAssociation;

// YouTube's own sheet width (its content lays out narrower than iOS's sheet on iPad).
static CGFloat YTKACEYouTubeSheetWidth(UIViewController *sheet) {
    NSNumber *saved = objc_getAssociatedObject(sheet, YTKACESheetWidthAssociation);
    if (saved != nil) return saved.doubleValue;
    UIView *container = YTKACEFindViewOfClass(sheet.view, @"YTSheetContainerView");
    CGFloat width = CGRectGetWidth(container.bounds);
    UIWindow *window = sheet.view.window;
    CGFloat screenWidth = CGRectGetWidth(window != nil ? window.bounds : UIScreen.mainScreen.bounds);
    if (width > 1.0 && width < screenWidth - 1.0) {
        objc_setAssociatedObject(sheet, YTKACESheetWidthAssociation, @(width), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return width;
    }
    return 0.0;
}

// iOS sizes the sheet from its own layout; the sheet's view is set to YouTube's width
// (narrower in landscape, wider in portrait), kept centered, as iOS sets its frame.
static NSMapTable<UIView *, NSNumber *> *YTKACENarrowViews(void) {
    static NSMapTable *table;
    if (table == nil) table = [NSMapTable weakToStrongObjectsMapTable];
    return table;
}

IMP OriginalShadowSetFrame, OriginalShadowSetBounds;

void YTKACEShadowSetFrame(UIView *receiver, SEL selector, CGRect frame) {
    NSNumber *width = [YTKACENarrowViews() objectForKey:receiver];
    if (width != nil) {
        // iOS keeps its own x once it adopts our width, so center on the container instead.
        CGFloat superWidth = CGRectGetWidth(receiver.superview.bounds);
        CGFloat midX = superWidth > width.doubleValue ? superWidth * 0.5 : CGRectGetMidX(frame);
        frame = CGRectMake(midX - width.doubleValue * 0.5, CGRectGetMinY(frame),
                           width.doubleValue, CGRectGetHeight(frame));
    }
    ((void (*)(id, SEL, CGRect))OriginalShadowSetFrame)(receiver, selector, frame);
}

void YTKACEShadowSetBounds(UIView *receiver, SEL selector, CGRect bounds) {
    NSNumber *width = [YTKACENarrowViews() objectForKey:receiver];
    if (width != nil) bounds.size.width = width.doubleValue;
    ((void (*)(id, SEL, CGRect))OriginalShadowSetBounds)(receiver, selector, bounds);
}

void YTKACENarrowNativeSheet(UIViewController *sheet) {
    CGFloat width = YTKACEYouTubeSheetWidth(sheet);
    UIView *view = sheet.presentationController.presentedView;
    if (width < 1.0 || view == nil || [YTKACENarrowViews() objectForKey:view] != nil) return;
    // Already YouTube's width (iPhone): leave iOS's sheet alone.
    if (fabs(CGRectGetWidth(view.bounds) - width) < 1.0) return;
    [YTKACENarrowViews() setObject:@(width) forKey:view];
    view.frame = view.frame;
}

// The playlist rows paint their own solid fill (the section under the header,
// including "New playlist"); on glass that reads as a box, so clear the row
// fills and let the panel's glass show through.
static void YTKACEClearPlaylistRowFills(UIView *view, NSInteger depth) {
    if (depth > 14) return;
    for (UIView *subview in view.subviews) {
        NSString *name = NSStringFromClass(subview.class);
        BOOL rowLike = [subview isKindOfClass:UIButton.class] ||
            [name isEqualToString:@"YTSpacerButton"] ||
            ([name hasPrefix:@"_AS"] && CGRectGetHeight(subview.bounds) <= 120.0);
        if (rowLike && YTKACEColorIsSolid(subview.backgroundColor)) {
            id node = nil;
            @try { node = [subview valueForKey:@"asyncdisplaykit_node"]; } @catch (__unused NSException *exception) {}
            if ([node respondsToSelector:@selector(setBackgroundColor:)]) {
                ((void (*)(id, SEL, id))objc_msgSend)(node, @selector(setBackgroundColor:), UIColor.clearColor);
            } else {
                subview.backgroundColor = UIColor.clearColor;
            }
        }
        YTKACEClearPlaylistRowFills(subview, depth + 1);
    }
}

// The rows in YouTube's own sheet paint a solid fill (the same color as its
// old opaque sheet). On the settings and sleep timer sheets the rows are
// transparent and the system sheet's glass shows through them, so the Save
// and Share sheets need the same: clear only row-sized, neutral fills, and
// leave colored chips, thumbnails, fields and badges untouched.
static BOOL YTKACEIsNeutralFill(UIView *view) {
    UIColor *color = view.backgroundColor;
    if (color == nil) {
        CGColorRef layerColor = view.layer.backgroundColor;
        if (layerColor == NULL) return NO;
        color = [UIColor colorWithCGColor:layerColor];
    }
    CGFloat red = 0.0, green = 0.0, blue = 0.0, alpha = 0.0;
    if (color == nil || ![color getRed:&red green:&green blue:&blue alpha:&alpha]) return NO;
    return alpha > 0.03 && fabs(red - green) < 0.04 && fabs(green - blue) < 0.04;
}

static BOOL YTKACEIsRowView(UIView *view, UIView *sheet) {
    if ([view isKindOfClass:UITextField.class] || [view isKindOfClass:UITextView.class] ||
        [view isKindOfClass:UISearchBar.class] || [view isKindOfClass:UISwitch.class] ||
        [view isKindOfClass:UIImageView.class] || [view isKindOfClass:UILabel.class]) return NO;
    if (!YTKACEIsNeutralFill(view)) return NO;
    const CGFloat width = CGRectGetWidth(view.bounds);
    const CGFloat height = CGRectGetHeight(view.bounds);
    if (height < 30.0 || height > 140.0 || width < CGRectGetWidth(sheet.bounds) * 0.6) return NO;
    NSString *name = NSStringFromClass(view.class);
    return [view isKindOfClass:UIControl.class] || [view isKindOfClass:UITableViewCell.class] ||
        [view isKindOfClass:UICollectionViewCell.class] || [name containsString:@"Cell"] ||
        [name containsString:@"Row"] || [name containsString:@"Playlist"] ||
        [name containsString:@"Action"] || [name hasPrefix:@"_AS"] || [name hasPrefix:@"AS"];
}

static void YTKACEClearSheetRowFills(UIView *view, UIView *sheet, UIView *glass, NSInteger depth) {
    if (depth > 14 || view == nil) return;
    for (UIView *subview in view.subviews) {
        if (subview == glass || subview.tag == YTKACEBackdropScrimTag) continue;
        if (YTKACEIsRowView(subview, sheet)) {
            id node = nil;
            if ([NSStringFromClass(subview.class) hasPrefix:@"_AS"]) {
                @try { node = [subview valueForKey:@"asyncdisplaykit_node"]; } @catch (__unused NSException *exception) {}
            }
            if ([node respondsToSelector:@selector(setBackgroundColor:)]) {
                ((void (*)(id, SEL, id))objc_msgSend)(node, @selector(setBackgroundColor:), UIColor.clearColor);
            } else {
                YTKACEClearFill(subview);
            }
        }
        YTKACEClearSheetRowFills(subview, sheet, glass, depth + 1);
    }
}

// The AI panel (and some share panels) paint their title bar and footer as
// full-width black strips. They are shorter than the big panel fills, so they
// stayed black over the glass. Clear full-width neutral strips too; fields,
// images and switches keep their own color.
static void YTKACEClearBarFills(UIView *view, UIView *sheet, UIView *glass, NSInteger depth) {
    if (depth > 12 || view == nil) return;
    const CGFloat sheetWidth = MAX(1.0, CGRectGetWidth(sheet.bounds));
    const CGFloat sheetHeight = MAX(1.0, CGRectGetHeight(sheet.bounds));
    for (UIView *subview in view.subviews) {
        if (subview == glass || subview.tag == YTKACEBackdropScrimTag || subview.tag == YTKACEMaterialViewTag) continue;
        if (![subview isKindOfClass:UITextField.class] && ![subview isKindOfClass:UITextView.class] &&
            ![subview isKindOfClass:UISearchBar.class] && ![subview isKindOfClass:UISwitch.class] &&
            ![subview isKindOfClass:UIImageView.class] &&
            CGRectGetWidth(subview.bounds) >= sheetWidth * 0.85 &&
            CGRectGetHeight(subview.bounds) >= 24.0 &&
            CGRectGetHeight(subview.bounds) <= sheetHeight * 0.45 &&
            YTKACEIsNeutralFill(subview)) {
            id node = nil;
            if ([NSStringFromClass(subview.class) hasPrefix:@"_AS"]) {
                @try { node = [subview valueForKey:@"asyncdisplaykit_node"]; } @catch (__unused NSException *exception) {}
            }
            if ([node respondsToSelector:@selector(setBackgroundColor:)]) {
                ((void (*)(id, SEL, id))objc_msgSend)(node, @selector(setBackgroundColor:), UIColor.clearColor);
            } else {
                YTKACEClearFill(subview);
            }
        }
        YTKACEClearBarFills(subview, sheet, glass, depth + 1);
    }
}

// Share sheets are the one surface where the system hierarchy changes with the
// presentation context (a bottom card from the watch page, a full-height page
// from fullscreen/landscape). These helpers make the share path independent of
// that: clear every large fill/backdrop that can sit above the glass, and keep
// a compact hierarchy trace in the debug log so an unexpected system view can
// be identified from the device.
static BOOL YTKACEIsProtectedContent(UIView *view) {
    return [view isKindOfClass:UILabel.class] || [view isKindOfClass:UIImageView.class] ||
        [view isKindOfClass:UITextField.class] || [view isKindOfClass:UITextView.class] ||
        [view isKindOfClass:UISearchBar.class] || [view isKindOfClass:UISwitch.class] ||
        [view isKindOfClass:UIControl.class];
}

static NSString *YTKACEViewColorSummary(UIView *view) {
    CGFloat red = 0.0, green = 0.0, blue = 0.0, alpha = 0.0;
    if ([view.backgroundColor getRed:&red green:&green blue:&blue alpha:&alpha]) {
        return [NSString stringWithFormat:@"(%.2f,%.2f,%.2f,%.2f)", red, green, blue, alpha];
    }
    return view.backgroundColor != nil ? NSStringFromClass(view.backgroundColor.class) : @"nil";
}

static void YTKACEDumpViewTree(UIView *view, NSInteger depth, NSInteger maxDepth,
                               NSInteger *count, NSString *tag) {
    if (view == nil || depth > maxDepth || count == NULL || *count >= 140) return;
    (*count)++;
    NSMutableString *pad = [NSMutableString string];
    for (NSInteger i = 0; i < depth; i++) [pad appendString:@"."];
    NSString *effectName = @"";
    if ([view isKindOfClass:UIVisualEffectView.class]) {
        UIVisualEffect *effect = ((UIVisualEffectView *)view).effect;
        effectName = [NSString stringWithFormat:@" eff=%@", effect != nil ? NSStringFromClass(effect.class) : @"nil"];
    }
    NSString *line = [NSString stringWithFormat:@"%@%@ cls=%@ b=%.0fx%.0f bg=%@ lbg=%d r=%.0f hid=%d a=%.2f%@",
        tag ?: @"", pad, NSStringFromClass(view.class),
        CGRectGetWidth(view.bounds), CGRectGetHeight(view.bounds),
        YTKACEViewColorSummary(view), view.layer.backgroundColor != NULL ? 1 : 0,
        view.layer.cornerRadius, view.hidden ? 1 : 0, view.alpha, effectName];
    YTKACEDownloadLog(@"share", @"%@", line);
    for (UIView *subview in view.subviews) {
        YTKACEDumpViewTree(subview, depth + 1, maxDepth, count, tag);
    }
}

static void YTKACEDumpShareHierarchy(UIView *root, NSString *tag, NSInteger *count) {
    YTKACEDumpViewTree(root, 0, 9, count, tag);
}

// Always-on share diagnostics (not gated by the debug toggle): written to the
// regular diagnostic log so the device hierarchy can be read from Settings.
static void YTKACERecordShareDiagnostic(UIViewController *controller, UIView *target,
                                        UIView *container, NSString *tag) {
    if (controller == nil && target == nil) return;
    static __weak UIViewController *lastController;
    static CFTimeInterval lastRecord;
    CFTimeInterval now = CACurrentMediaTime();
    if (controller == lastController && now - lastRecord < 1.5) return;
    lastController = controller;
    lastRecord = now;
    UIWindow *window = target.window ?: controller.view.window;
    UIPresentationController *presentation = controller.presentationController;
    UIView *presented = presentation.presentedView;
    YTKACEDownloadLog(@"share", @"[%@] vc=%@ style=%ld modal=%ld pres=%@ presented=%@ %.0fx%.0f target=%@ %.0fx%.0f container=%@ %.0fx%.0f win=%.0fx%.0f port=%d",
        tag ?: @"", NSStringFromClass(controller.class),
        (long)YTKACEPlayerGlassStyle(), (long)controller.modalPresentationStyle,
        presentation != nil ? NSStringFromClass(presentation.class) : @"nil",
        presented != nil ? NSStringFromClass(presented.class) : @"nil",
        CGRectGetWidth(presented.bounds), CGRectGetHeight(presented.bounds),
        target != nil ? NSStringFromClass(target.class) : @"nil",
        CGRectGetWidth(target.bounds), CGRectGetHeight(target.bounds),
        container != nil ? NSStringFromClass(container.class) : @"nil",
        CGRectGetWidth(container.bounds), CGRectGetHeight(container.bounds),
        CGRectGetWidth(window.bounds), CGRectGetHeight(window.bounds),
        CGRectGetHeight(window.bounds) >= CGRectGetWidth(window.bounds) ? 1 : 0);
    NSInteger count = 0;
    if (target != nil) YTKACEDumpShareHierarchy(target, @"shareT", &count);
    if (container != nil && container != target) YTKACEDumpShareHierarchy(container, @"shareC", &count);
    if (presented != nil && presented != target) YTKACEDumpShareHierarchy(presented, @"shareP", &count);
}

// Clears every large fill or visual effect that could hide the share glass:
// system backdrops with unexpected class names, full-screen wrappers, page
// backgrounds. Small controls, labels, images, text fields and the dimming
// view keep their own look.
static void YTKACEShareClearOpaqueFills(UIView *view, UIView *sheet, UIView *glass, NSInteger depth) {
    if (view == nil || depth > 14) return;
    const CGFloat sheetWidth = MAX(1.0, CGRectGetWidth(sheet.bounds));
    const CGFloat sheetHeight = MAX(1.0, CGRectGetHeight(sheet.bounds));
    for (UIView *subview in view.subviews) {
        if (subview == glass || subview.tag == YTKACEBackdropScrimTag || subview.tag == YTKACEMaterialViewTag ||
            subview.tag == YTKACEGlassViewTag) continue;
        if (YTKACEIsDimmingView(subview)) continue;
        if (!YTKACEIsProtectedContent(subview)) {
            const CGFloat width = CGRectGetWidth(subview.bounds);
            const CGFloat height = CGRectGetHeight(subview.bounds);
            const BOOL wide = width >= sheetWidth * 0.45 && height >= sheetHeight * 0.08 &&
                width * height >= sheetWidth * sheetHeight * 0.05;
            const BOOL tall = height >= sheetHeight * 0.55 && width >= sheetWidth * 0.25;
            if (wide || tall) {
                BOOL effectView = [subview isKindOfClass:UIVisualEffectView.class];
                BOOL hasFill = YTKACEColorIsSolid(subview.backgroundColor) ||
                    subview.layer.backgroundColor != NULL;
                BOOL hasEffect = effectView && ((UIVisualEffectView *)subview).effect != nil;
                if (hasFill || hasEffect) {
                    if (effectView) ((UIVisualEffectView *)subview).effect = nil;
                    id node = nil;
                    @try { node = [subview valueForKey:@"asyncdisplaykit_node"]; } @catch (__unused NSException *exception) {}
                    if ([node respondsToSelector:@selector(setBackgroundColor:)]) {
                        ((void (*)(id, SEL, id))objc_msgSend)(node, @selector(setBackgroundColor:), UIColor.clearColor);
                        YTKACEClearFill(subview);
                    } else {
                        YTKACEClearFill(subview);
                    }
                }
            }
        }
        YTKACEShareClearOpaqueFills(subview, sheet, glass, depth + 1);
    }
}

// The presentation container can hold a system platter or backdrop as a
// sibling of the presented view. Clear those big siblings too (never hiding a
// view), leaving the dimming view and the sheet itself untouched.
static void YTKACEShareClearContainer(UIView *container, UIView *sheet, UIView *glass) {
    if (container == nil) return;
    const CGFloat containerWidth = MAX(1.0, CGRectGetWidth(container.bounds));
    const CGFloat containerHeight = MAX(1.0, CGRectGetHeight(container.bounds));
    for (UIView *subview in container.subviews) {
        if (subview == sheet || subview == glass) continue;
        if (YTKACEIsDimmingView(subview)) continue;
        BOOL containsSheet = NO;
        for (UIView *current = sheet; current != nil; current = current.superview) {
            if (current == subview) { containsSheet = YES; break; }
        }
        if (containsSheet) continue;
        const CGFloat width = CGRectGetWidth(subview.bounds);
        const CGFloat height = CGRectGetHeight(subview.bounds);
        if (width >= containerWidth * 0.45 && height >= containerHeight * 0.15) {
            if ([subview isKindOfClass:UIVisualEffectView.class]) {
                ((UIVisualEffectView *)subview).effect = nil;
            }
            YTKACEClearFill(subview);
            YTKACEShareClearOpaqueFills(subview, sheet, glass, 0);
        }
    }
}

// YouTube's sticky footer (Save to playlist's New playlist) sits over the end of the list,
// hidden behind the sheet's solid color. With the color cleared for glass, the rows showed
// through the button; stop the list at the footer like YouTube's sheet looks without glass.
static void YTKACEClipListAboveFooter(UIView *panel) {
    UIView *dialog = YTKACEFindViewOfClass(panel, @"YTDialogContainerScrollView");
    UIView *draggable = dialog.superview;
    UIView *container = draggable.superview;
    if (dialog == nil || container == nil) return;
    CGFloat footerTop = CGFLOAT_MAX;
    for (UIView *sibling in container.subviews) {
        if (sibling == draggable || sibling.hidden || sibling.alpha < 0.01) continue;
        CGRect frame = sibling.frame;
        if (CGRectGetWidth(frame) < CGRectGetWidth(container.bounds) * 0.8 || CGRectGetHeight(frame) < 30.0) continue;
        if (CGRectGetMaxY(frame) < CGRectGetHeight(container.bounds) - 2.0) continue;  // footers sit at the bottom
        footerTop = MIN(footerTop, CGRectGetMinY(frame));
    }
    // Mask the list's parent: it doesn't scroll, so the mask stays put while the rows move.
    CGFloat visible = footerTop == CGFLOAT_MAX ? CGFLOAT_MAX
        : [container convertPoint:CGPointMake(0.0, footerTop) toView:draggable].y;
    if (visible <= 0.0 || visible >= CGRectGetHeight(draggable.bounds) - 0.5) {
        draggable.layer.mask = nil;
        return;
    }
    CALayer *mask = draggable.layer.mask ?: [CALayer layer];
    mask.backgroundColor = UIColor.blackColor.CGColor;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    mask.frame = CGRectMake(0.0, 0.0, CGRectGetWidth(draggable.bounds), visible);
    [CATransaction commit];
    draggable.layer.mask = mask;
}

// YouTube's own sheet (kept on iPhone landscape) has its sticky footer (Save to playlist's
// New playlist) next to the panel, not in it, so the footer kept its solid color under glass.
// Clear it like the panel, and stop the list at the footer. The panel's glass is in the same
// view as the list, so the list's own scroll view is clipped (kept in place as it scrolls).
static const void *YTKACEFooterClipAssociation = &YTKACEFooterClipAssociation;
static IMP OriginalDialogSetBounds;

static void YTKACEUpdateFooterClip(UIView *list) {
    NSNumber *visible = objc_getAssociatedObject(list, YTKACEFooterClipAssociation);
    if (visible == nil) return;
    CALayer *mask = list.layer.mask ?: [CALayer layer];
    mask.backgroundColor = UIColor.blackColor.CGColor;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    mask.frame = CGRectMake(0.0, CGRectGetMinY(list.bounds), CGRectGetWidth(list.bounds), visible.doubleValue);
    [CATransaction commit];
    list.layer.mask = mask;
}

static void YTKACEDialogSetBounds(UIView *receiver, SEL selector, CGRect bounds) {
    ((void (*)(id, SEL, CGRect))OriginalDialogSetBounds)(receiver, selector, bounds);
    YTKACEUpdateFooterClip(receiver);
}

static void YTKACEClearSheetFooter(UIView *sheet) {
    UIView *container = sheet.superview;
    UIView *list = YTKACEFindViewOfClass(sheet, @"YTDialogContainerScrollView");
    if (container == nil || list == nil) return;
    CGFloat footerTop = CGFLOAT_MAX;
    for (UIView *sibling in container.subviews) {
        if (sibling == sheet || sibling.hidden || sibling.alpha < 0.01) continue;
        CGRect frame = sibling.frame;
        if (CGRectGetWidth(frame) < CGRectGetWidth(container.bounds) * 0.8 || CGRectGetHeight(frame) < 30.0) continue;
        if (CGRectGetMaxY(frame) < CGRectGetHeight(container.bounds) - 2.0) continue;
        footerTop = MIN(footerTop, CGRectGetMinY(frame));
        if (YTKACEColorIsSolid(sibling.backgroundColor)) {
            YTKACEDebugLog(@"sheetglass", @"cleared footer %@ %@", NSStringFromClass(sibling.class), NSStringFromCGRect(frame));
            sibling.backgroundColor = UIColor.clearColor;
        }
        if (YTKACEIsELMRoot(sibling)) YTKACEClearELMBackground(sibling, sheet, 0);
        else YTKACEClearSheetBackgrounds(sibling, sheet, nil, 0);
    }
    CGFloat visible = footerTop == CGFLOAT_MAX ? CGFLOAT_MAX
        : [container convertPoint:CGPointMake(0.0, footerTop) toView:list.superview].y - CGRectGetMinY(list.frame);
    if (visible <= 0.0 || visible >= CGRectGetHeight(list.bounds) - 0.5) {
        if (objc_getAssociatedObject(list, YTKACEFooterClipAssociation) != nil) {
            objc_setAssociatedObject(list, YTKACEFooterClipAssociation, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            list.layer.mask = nil;
        }
        return;
    }
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        YTKACEInstallInstanceHook(@"YTDialogContainerScrollView", @"setBounds:", (IMP)YTKACEDialogSetBounds,
                                  &OriginalDialogSetBounds);
    });
    objc_setAssociatedObject(list, YTKACEFooterClipAssociation, @(visible), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    YTKACEUpdateFooterClip(list);
}

static void YTKACEFitNativeSheet(UIViewController *sheet) {
    YTKACENarrowNativeSheet(sheet);
    SEL dimmingGetter = NSSelectorFromString(@"dimmingView");
    UIView *dimming = [sheet respondsToSelector:dimmingGetter] ? ((id (*)(id, SEL))objc_msgSend)(sheet, dimmingGetter) : nil;
    // Keep YouTube's dimming behind the native sheet. Quality and the gear
    // menu use it, and it is what keeps their glass dark enough to read; hiding
    // it left white text over a bright video.
    if ([dimming isKindOfClass:UIView.class]) dimming.hidden = NO;
    sheet.view.backgroundColor = UIColor.clearColor;
    UIView *panel = YTKACESheetPanel(sheet);
    if (panel == nil) return;
    UIView *painted = objc_getAssociatedObject(panel, YTKACESheetGlassAssociation);
    [painted removeFromSuperview];
    panel.backgroundColor = UIColor.clearColor;
    panel.layer.shadowOpacity = 0.0;
    for (UIGestureRecognizer *recognizer in panel.gestureRecognizers) {
        if ([recognizer isKindOfClass:UIPanGestureRecognizer.class]) recognizer.enabled = NO;
    }
    // Hand YouTube's outer list to the native sheet as its content scroll view: then a pull on
    // the rows bounces the list, which the sheet turns into its own stretch (like any iOS
    // sheet), instead of sliding YouTube's text around inside it. Inner lists stay still.
    UIScrollView *outerScroll = nil;
    NSMutableArray<UIView *> *scrollQueue = [NSMutableArray arrayWithObject:panel];
    NSUInteger scrollVisited = 0;
    while (scrollQueue.count != 0 && scrollVisited < 300) {
        UIView *view = scrollQueue.firstObject;
        [scrollQueue removeObjectAtIndex:0];
        scrollVisited++;
        if ([view isKindOfClass:UIScrollView.class] && ![view isKindOfClass:UITextView.class]) {
            UIScrollView *scroll = (UIScrollView *)view;
            if (scroll.contentSize.width > CGRectGetWidth(scroll.bounds) + 1.0) {
                [scrollQueue addObjectsFromArray:view.subviews];
                continue;  // a sideways scroller (chips): leave it alone
            }
            if (outerScroll == nil) {
                outerScroll = scroll;
                scroll.scrollEnabled = YES;
                scroll.bounces = YES;
                scroll.alwaysBounceVertical = YES;
            } else {
                BOOL overflows = scroll.contentSize.height > CGRectGetHeight(scroll.bounds) + 1.0;
                scroll.scrollEnabled = overflows;
                scroll.bounces = overflows;
            }
        }
        [scrollQueue addObjectsFromArray:view.subviews];
    }
    if (outerScroll != nil && [sheet respondsToSelector:@selector(setContentScrollView:forEdge:)]) {
        [sheet setContentScrollView:outerScroll forEdge:NSDirectionalRectEdgeAll];
    }
    YTKACEClearSheetBackgrounds(panel, panel, nil, 0);
    YTKACEClipListAboveFooter(panel);
    // Every full-width solid fill in YouTube's sheet hides the glass; clear them.
    NSMutableArray<UIView *> *fills = [NSMutableArray arrayWithObject:sheet.view];
    NSUInteger visited = 0;
    while (fills.count != 0 && visited < 400) {
        UIView *view = fills.firstObject;
        [fills removeObjectAtIndex:0];
        visited++;
        if (YTKACEColorIsSolid(view.backgroundColor) &&
            CGRectGetWidth(view.bounds) >= CGRectGetWidth(panel.bounds) * 0.9) {
            id node = nil;
            if ([NSStringFromClass(view.class) hasPrefix:@"_AS"]) {
                @try { node = [view valueForKey:@"asyncdisplaykit_node"]; } @catch (__unused NSException *exception) {}
            }
            if ([node respondsToSelector:@selector(setBackgroundColor:)]) {
                ((void (*)(id, SEL, id))objc_msgSend)(node, @selector(setBackgroundColor:), UIColor.clearColor);
            } else {
                view.backgroundColor = UIColor.clearColor;
            }
        }
        [fills addObjectsFromArray:view.subviews];
    }
    if (YTKACEIsPlaylistSheet(sheet)) YTKACEClearPlaylistRowFills(sheet.view, 0);
    // YouTube's own grabber: the native sheet has one.
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithArray:panel.subviews];
    while (queue.count != 0) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        CGSize size = view.bounds.size;
        if (size.height > 0.0 && size.height <= 6.0 && size.width >= 20.0 && size.width <= 60.0 &&
            view.subviews.count == 0) {
            view.hidden = YES;
            continue;
        }
        if (queue.count < 300) [queue addObjectsFromArray:view.subviews];
    }

    for (UIView *view = panel; view != nil && view != sheet.view.superview; view = view.superview) {
        view.backgroundColor = UIColor.clearColor;
    }
}

// YouTube's content height (its rows).
static CGFloat YTKACENativeSheetHeight(UIViewController *sheet) {
    SEL contentGetter = NSSelectorFromString(@"contentViewController");
    UIViewController *content = [sheet respondsToSelector:contentGetter]
        ? ((id (*)(id, SEL))objc_msgSend)(sheet, contentGetter) : nil;
    // The rows' own height when YouTube's list has laid out: its preferred size can be taller
    // (100pt more on Save to playlist), which showed as a blank band above the rows.
    CGFloat height = 0.0;
    UIScrollView *list = nil;
    SEL listGetter = NSSelectorFromString(@"contentScrollView");
    if ([content respondsToSelector:listGetter]) list = ((id (*)(id, SEL))objc_msgSend)(content, listGetter);
    if ([list isKindOfClass:UIScrollView.class]) height = list.contentSize.height;
    if (height < 1.0) height = content.preferredContentSize.height;
    // YouTube's panel already leaves room for its own grabber (hidden here), where the native one sits.
    return height > 1.0 ? height : 300.0;
}

// The share sheet is opened from the watch page (portrait) and from the
// fullscreen player (usually landscape). In landscape MakeNativeSheet kept
// YouTube's own bottom sheet, which is a full-height opaque panel from
// fullscreen, while the portrait share sheet was a proper native glass sheet.
// Recognise the share sheet so it gets the same native glass in every
// orientation and presentation context.
static BOOL YTKACETextLooksLikeShareSheet(NSString *text) {
    if (text.length == 0) return NO;
    NSString *lower = text.lowercaseString;
    for (NSString *needle in @[@"copy link", @"copiar enlace", @"share video", @"compartir vídeo",
                               @"compartir video", @"share sheet", @"compartir enlace",
                               @"send link", @"enviar enlace"]) {
        if ([lower containsString:needle]) return YES;
    }
    return NO;
}

static const void *YTKACEShareSheetFlagAssociation = &YTKACEShareSheetFlagAssociation;

static BOOL YTKACEControllerIsShareSheet(UIViewController *controller) {
    if (controller == nil) return NO;
    NSNumber *cached = objc_getAssociatedObject(controller, YTKACEShareSheetFlagAssociation);
    if (cached != nil) return cached.boolValue;
    if (!controller.isViewLoaded) return NO;
    NSString *name = NSStringFromClass(controller.class).lowercaseString;
    BOOL result = [name containsString:@"share"] || [name containsString:@"activity"];
    if (!result) {
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:controller.view];
        NSUInteger visited = 0;
        while (queue.count != 0 && visited < 600) {
            UIView *view = queue.firstObject;
            [queue removeObjectAtIndex:0];
            visited++;
            if (YTKACETextLooksLikeShareSheet(view.accessibilityLabel) ||
                YTKACETextLooksLikeShareSheet(view.accessibilityIdentifier)) { result = YES; break; }
            NSString *viewName = NSStringFromClass(view.class).lowercaseString;
            if ([viewName containsString:@"share"]) { result = YES; break; }
            if ([view isKindOfClass:UILabel.class]) {
                UILabel *label = (UILabel *)view;
                if (YTKACETextLooksLikeShareSheet(label.text) ||
                    YTKACETextLooksLikeShareSheet(label.attributedText.string)) { result = YES; break; }
            } else if ([view isKindOfClass:UIButton.class]) {
                UIButton *button = (UIButton *)view;
                if (YTKACETextLooksLikeShareSheet(button.currentTitle) ||
                    YTKACETextLooksLikeShareSheet(button.titleLabel.text)) { result = YES; break; }
            } else if ([viewName isEqualToString:@"_asdisplayview"] || [viewName containsString:@"textnode"]) {
                id node = nil;
                @try { node = [view valueForKey:@"asyncdisplaykit_node"]; } @catch (__unused NSException *exception) {}
                id text = nil;
                if (node != nil) {
                    @try { text = [node valueForKey:@"attributedText"]; } @catch (__unused NSException *exception) {}
                }
                if ([text isKindOfClass:NSAttributedString.class] &&
                    YTKACETextLooksLikeShareSheet(((NSAttributedString *)text).string)) { result = YES; break; }
                if ([text isKindOfClass:NSString.class] && YTKACETextLooksLikeShareSheet(text)) { result = YES; break; }
            }
            if (visited < 500) [queue addObjectsFromArray:view.subviews];
        }
    }
    if (result) {
        objc_setAssociatedObject(controller, YTKACEShareSheetFlagAssociation, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return result;

}

// iOS adds the home indicator's room below most native sheets, but not below very short ones
// (a one-row sheet came out exactly as tall as asked). YouTube's sheet still keeps that room
// clear inside (its sheetBounds drop the bottom offsets), so the row was cut off. Only when iOS
// left no room, YouTube's sheet keeps none either.
static const void *YTKACEAskedHeightAssociation = &YTKACEAskedHeightAssociation;
IMP OriginalViewPortBottomOffset;
IMP OriginalSheetBottomOffset;

static BOOL YTKACESheetHasNoBottomRoom(UIView *container) {
    UIResponder *responder = container;
    while (responder != nil && ![responder isKindOfClass:UIViewController.class]) responder = responder.nextResponder;
    UIViewController *sheet = (UIViewController *)responder;
    if (sheet == nil || objc_getAssociatedObject(sheet, YTKACENativeSheetAssociation) == nil) return NO;
    CGFloat asked = [objc_getAssociatedObject(sheet, YTKACEAskedHeightAssociation) doubleValue];
    CGFloat shown = CGRectGetHeight(sheet.sheetPresentationController.presentedView.bounds);
    return asked > 1.0 && shown > 1.0 && fabs(shown - asked) < 1.0;
}

CGFloat YTKACEViewPortBottomOffset(UIView *receiver, SEL selector) {
    if (YTKACESheetHasNoBottomRoom(receiver)) return 0.0;
    return OriginalViewPortBottomOffset != NULL ? ((CGFloat (*)(id, SEL))OriginalViewPortBottomOffset)(receiver, selector) : 0.0;
}

CGFloat YTKACESheetBottomOffset(UIView *receiver, SEL selector) {
    if (YTKACESheetHasNoBottomRoom(receiver)) return 0.0;
    return OriginalSheetBottomOffset != NULL ? ((CGFloat (*)(id, SEL))OriginalSheetBottomOffset)(receiver, selector) : 0.0;
}

// Long lists in YouTube's sheet open part way and extend to full height on a drag. In our
// native sheet that drag is the sheet's own, so YouTube's panel stayed in its part-way spot:
// rows low in the sheet, the rest off screen, nothing to scroll (Save to playlist fills in
// after it opens, so it can grow past this). Tell YouTube it can't extend: it then fits the
// panel to the sheet and scrolls its list.
IMP OriginalCanExtendSheet;

BOOL YTKACECanExtendSheet(UIView *receiver, SEL selector) {
    UIResponder *responder = receiver;
    while (responder != nil && ![responder isKindOfClass:UIViewController.class]) responder = responder.nextResponder;
    if (responder != nil && objc_getAssociatedObject(responder, YTKACENativeSheetAssociation) != nil) return NO;
    return OriginalCanExtendSheet != NULL && ((BOOL (*)(id, SEL))OriginalCanExtendSheet)(receiver, selector);
}

BOOL YTKACEMakeNativeSheet(UIViewController *sheet) {
    // iPhone landscape: iOS makes page sheets full height there, so the sheet is pinned to the
    // bottom edge at YouTube's width instead (like our row sheets): short, and it swipes away.
    CGRect screen = UIScreen.mainScreen.bounds;
    const BOOL phoneLandscape = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone &&
        CGRectGetWidth(screen) > CGRectGetHeight(screen);
    if (@available(iOS 16.0, *)) {
        [sheet loadViewIfNeeded];
        [sheet.view setNeedsLayout];
        [sheet.view layoutIfNeeded];
        if (YTKACEControllerHasTextInput(sheet)) return NO;
        // Save to playlist keeps YouTube's own sheet, rows and "New playlist".
        // Making it a native page sheet left its content opaque, with a huge
        // blank top and the "Nueva playlist" footer over the last playlist.
        if (YTKACEIsPlaylistSheet(sheet)) return NO;
        UIView *panel = YTKACESheetPanel(sheet);
        if (panel == nil) {
            YTKACEDebugLog(@"sheetglass", @"kept YouTube's %@: no panel", NSStringFromClass(sheet.class));
            return NO;
        }
        // Even when the text isn't readable yet, a tall sheet must stay
        // YouTube's: a page sheet anchors its bottom sheet low and leaves a
        // huge blank area above the title, like Save to playlist did.
        // In iPhone landscape the sheet stops short of the top and the list scrolls inside it.
        const CGFloat screenHeight = CGRectGetHeight(screen);
        const CGFloat panelHeight = CGRectGetHeight(panel.bounds);
        if (!phoneLandscape && screenHeight > 1.0 && panelHeight > screenHeight * 0.62) {
            YTKACEDebugLog(@"sheetplaylist", @"keep tall sheet %@ %.0f/%.0f",
                           NSStringFromClass(sheet.class), panelHeight, screenHeight);
            return NO;
        }
        // Long lists (Save to playlist, Auto-translate): YouTube's sheet opens part way and
        // grows to full height as you scroll. A native sheet can't do that, so the rows sat
        // low in a full-height sheet that wouldn't scroll (and lost its glass). Keep YouTube's.
        // In iPhone landscape the sheet stops short of the top and the list scrolls inside it.
        CGFloat rows = YTKACENativeSheetHeight(sheet);
        if (!phoneLandscape && rows > CGRectGetHeight(screen) * 0.6) {
            YTKACEDebugLog(@"sheetglass", @"kept YouTube's %@: rows %.0f over 60%% of %.0f", NSStringFromClass(sheet.class),
                           rows, CGRectGetHeight(screen));
            return NO;
        }
        YTKACEYouTubeSheetWidth(sheet);
        sheet.transitioningDelegate = nil;
        sheet.modalPresentationStyle = UIModalPresentationPageSheet;
        UISheetPresentationController *native = sheet.sheetPresentationController;
        if (native == nil) return NO;
        __weak UIViewController *weakSheet = sheet;
        UISheetPresentationControllerDetent *fit = [UISheetPresentationControllerDetent
            customDetentWithIdentifier:@"ytkace.fit"
                              resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
            UIViewController *strong = weakSheet;
            // Past 60% of the screen the list scrolls inside instead (full height drops the glass).
            CGFloat cap = phoneLandscape ? context.maximumDetentValue * 0.82 : CGRectGetHeight(UIScreen.mainScreen.bounds) * 0.6;
            CGFloat asked = MIN(MIN(YTKACENativeSheetHeight(strong), context.maximumDetentValue), cap);
            if (strong != nil) objc_setAssociatedObject(strong, YTKACEAskedHeightAssociation, @(asked), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return asked;
        }];
        native.detents = @[fit];

        native.prefersGrabberVisible = YES;
        if (phoneLandscape) {
            CGFloat screenWidth = CGRectGetWidth(screen);
            CGFloat youtubeWidth = YTKACEYouTubeSheetWidth(sheet);
            UIEdgeInsets safe = sheet.presentingViewController.view.window.safeAreaInsets;
            CGFloat width = youtubeWidth > 1.0 && youtubeWidth < screenWidth * 0.9 ? youtubeWidth : 400.0;
            width = MIN(width, screenWidth - 2.0 * MAX(safe.left, safe.right));
            native.prefersEdgeAttachedInCompactHeight = YES;
            native.widthFollowsPreferredContentSizeWhenEdgeAttached = YES;
            sheet.preferredContentSize = CGSizeMake(width, rows);
            objc_setAssociatedObject(sheet, YTKACESheetWidthAssociation, @(width), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        // iOS 26 shrinks small floating sheets on iPhone (to 0.96), so YouTube's rows came out
        // smaller than its own sheet's; keep the glass sheet at full size.
        SEL noShrink = NSSelectorFromString(@"_setDisableSolariumInsets:");
        if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone && [native respondsToSelector:noShrink]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(native, noShrink, YES);
        }
        // On iPad keep the narrower sheet width instead of the page's (too wide in landscape).
        // Runtime calls: the CI SDK predates these APIs.
        SEL pageSizing = NSSelectorFromString(@"setPrefersPageSizing:");
        if ([native respondsToSelector:pageSizing]) ((void (*)(id, SEL, BOOL))objc_msgSend)(native, pageSizing, NO);
        // Let the sheet's own glass show through YouTube's panel.
        sheet.view.backgroundColor = UIColor.clearColor;
        objc_setAssociatedObject(sheet, YTKACENativeSheetAssociation, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        // Some sheets load first (Share shows a spinner): grow the sheet when YouTube's content arrives.
        __block CGFloat lastHeight = YTKACENativeSheetHeight(sheet);
        for (NSUInteger step = 1; step <= 25; step++) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(step * 0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                UIViewController *strong = weakSheet;
                if (strong == nil || strong.view.window == nil || strong.isBeingDismissed) return;
                CGFloat height = YTKACENativeSheetHeight(strong);
                if (fabs(height - lastHeight) < 1.0) return;
                lastHeight = height;
                UISheetPresentationController *presentation = strong.sheetPresentationController;
                [presentation animateChanges:^{ [presentation invalidateDetents]; }];
            });
        }
        return YES;
    }
    return NO;
}

static void YTKACERemovePanelGlass(UIView *sheet);
static void YTKACEApplyPopoverStyle(UIViewController *controller, UIView *target, UIView *container);
static BOOL YTKACEIsSystemGlassPopover(UIViewController *controller, UIView *target);

// iOS's own page sheets (Settings, Sleep Timer, Share) already have their
// regular system glass. Frost keeps that exact look; Clear, Dark and Custom
// paint their own effect underneath the content, which stays on top.
static void YTKACEApplyStyleToNativeSheet(UIViewController *controller) {
    // Frost keeps iOS's own sheet glass. Clear, Dark and Custom paint their
    // own effect on native sheets, as in the build before the slider.
    if (controller == nil || YTKACEPlayerGlassStyle() == YTKACEGlassStyleFrost) return;
    UIView *presented = controller.presentationController.presentedView;
    if (presented == nil || CGRectIsEmpty(presented.bounds)) presented = controller.view;
    if (presented == nil) return;
    UIView *container = controller.presentationController.containerView;
    if (YTKACEIsSystemGlassPopover(controller, presented)) {
        // Keep the system popover glass intact and layer Clear/Dark/Custom
        // exactly like every other popover instead of forcing it to Frost.
        YTKACEApplyPopoverStyle(controller, presented, container);
        return;
    }
    YTKACEApplyPanelGlass(presented, 28.0);
    UIVisualEffectView *glass = objc_getAssociatedObject(presented, YTKACESheetGlassAssociation);
    YTKACEStripSystemBackdrops(presented, presented, glass, 0);
    if (container != nil) YTKACEStripSystemBackdrops(container, presented, presented, 0);
    if (YTKACEControllerIsShareSheet(controller)) {
        YTKACEShareClearOpaqueFills(presented, presented, glass, 0);
        if (container != nil) YTKACEShareClearContainer(container, presented, glass);
        YTKACERecordShareDiagnostic(controller, presented, container, @"native-share");
    }
}

// iOS 26 presents UIActivityViewController from the fullscreen player as a
// popover (modalPresentationStyle 7); the hierarchy trace confirmed it:
// _UIPopoverView -> UIVisualEffectView(UIGlassEffect) -> _UIPopoverGlassBackground
// -> GlassPopoverView. The system already draws liquid glass there, so
// stripping it and painting our own panel made the sheet dark and flat.
static BOOL YTKACEIsSystemGlassPopover(UIViewController *controller, UIView *target) {
    if (controller == nil) return NO;
    if (controller.modalPresentationStyle == UIModalPresentationPopover) return YES;
    UIPresentationController *presentation = controller.presentationController;
    if (presentation != nil &&
        [NSStringFromClass(presentation.class) rangeOfString:@"Popover"
                                                       options:NSCaseInsensitiveSearch].location != NSNotFound) {
        return YES;
    }
    return target != nil && [NSStringFromClass(target.class) containsString:@"Popover"];
}

static void YTKACEApplySheetGlass(UIViewController *controller) {
    if (!YTKACESheetGlassEnabled() || !controller.isViewLoaded) return;
    // The system share sheet is a UIActivityViewController: it has none of
    // YouTube's draggable classes, so it was skipped and stayed solid black.
    // Glass the sheet itself, not the full-screen root: the root also holds the
    // dimming and the presentation backdrop, which hid our glass and left the
    // sheet opaque.
    Class activityClass = NSClassFromString(@"UIActivityViewController");
    if (activityClass != Nil && [controller isKindOfClass:activityClass]) {
        UIView *root = controller.view;
        if (CGRectIsEmpty(root.bounds)) return;
        UIView *presented = controller.presentationController.presentedView;
        UIView *target = presented;
        const CGFloat rootWidth = CGRectGetWidth(root.bounds);
        // A fullscreen share sheet is nearly as tall as the screen; it is still
        // the sheet, so use its presented view instead of hunting for a smaller
        // subview (that left the real sheet opaque).
        if (target == nil || CGRectIsEmpty(target.bounds)) {
            target = nil;
            CGFloat bestArea = 0.0;
            for (UIView *subview in root.subviews) {
                if (YTKACEIsDimmingView(subview) || subview.alpha < 0.05) continue;
                const CGFloat width = CGRectGetWidth(subview.bounds);
                const CGFloat height = CGRectGetHeight(subview.bounds);
                if (width < rootWidth * 0.7 || height < 180.0) continue;
                if (width * height > bestArea) {
                    bestArea = width * height;
                    target = subview;
                }
            }
        }
        if (target == nil) target = root;
        // In fullscreen the share sheet is presented from the player, and the
        // presented view can be the whole window while the real sheet is a
        // smaller child. Glass the sheet itself, not the window behind it.
        UIWindow *sheetWindow = root.window ?: target.window;
        if (sheetWindow != nil && target != nil) {
            const CGFloat windowHeight = CGRectGetHeight(sheetWindow.bounds);
            const CGFloat windowWidth = CGRectGetWidth(sheetWindow.bounds);
            const BOOL targetIsWindow = CGRectGetHeight(target.bounds) >= windowHeight * 0.96 &&
                CGRectGetWidth(target.bounds) >= windowWidth * 0.96;
            UIView *candidate = controller.view;
            if (targetIsWindow && candidate != nil && candidate != target &&
                !CGRectIsEmpty(candidate.bounds) &&
                CGRectGetHeight(candidate.bounds) < windowHeight * 0.95 &&
                CGRectGetWidth(candidate.bounds) > windowWidth * 0.5) {
                target = candidate;
            }
        }
        if (target != root && target.layer.cornerRadius < 8.0) {
            target.layer.cornerRadius = 28.0;
            target.layer.cornerCurve = kCACornerCurveContinuous;
        }
        target.layer.masksToBounds = YES;
        UIView *container = controller.presentationController.containerView;
        if (YTKACEIsSystemGlassPopover(controller, presented ?: target)) {
            // Popover = Apple's own liquid glass popover. Keep its glass but
            // tint it for Dark/Custom so the style is respected.
            YTKACEApplyPopoverStyle(controller, target, container);
            YTKACEDownloadLog(@"share", @"popover keeps system glass on %@ %.0fx%.0f style=%ld",
                              NSStringFromClass(target.class),
                              CGRectGetWidth(target.bounds), CGRectGetHeight(target.bounds),
                              (long)YTKACEPlayerGlassStyle());
            YTKACERecordShareDiagnostic(controller, target, container, @"activity-popover-system");
            return;
        }
        // Frost can reuse iOS's own sheet glass (the same one Settings and the
        // Sleep Timer use). Clear and Dark are explicit choices, so the sheet
        // must get that effect too instead of keeping the regular system glass.
        // Only Frost reuses iOS's own share glass. Clear, Dark and Custom get
        // YTKACE's liquid glass underneath the content, never Apple's thin
        // glass and never hiding the system backdrop: that backdrop also hosts
        // the share rows, so hiding it made the sheet look like an empty card.
        BOOL systemGlass = YTKACEPlayerGlassStyle() == YTKACEGlassStyleFrost &&
            (YTKACEHasSystemGlass(target) || YTKACEHasSystemGlass(container));
        YTKACERecordShareDiagnostic(controller, target, container,
                                    systemGlass ? @"activity-system" : @"activity-glass");
        if (!systemGlass) {
            YTKACEApplyPanelGlass(target, 28.0);
            UIVisualEffectView *glass = objc_getAssociatedObject(target, YTKACESheetGlassAssociation);
            const CGFloat radius = target.layer.cornerRadius > 0.0 ? target.layer.cornerRadius : 28.0;
            glass.layer.cornerRadius = radius;
            glass.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner |
                kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
            YTKACEStripSystemBackdrops(target, target, glass, 0);
            YTKACEStripSystemBackdrops(container, target, target, 0);
            YTKACEShareClearOpaqueFills(target, target, glass, 0);
            YTKACEShareClearContainer(container, target, glass);
            // From fullscreen the sheet comes up as a full-height page and the
            // opaque system card can live in the presented view above the one
            // we picked. Glass that view too and clear its fills, so the sheet
            // looks exactly like the one opened from the video page.
            if (presented != nil && presented != target && !CGRectIsEmpty(presented.bounds)) {
                YTKACEApplyPanelGlass(presented, 28.0);
                UIVisualEffectView *outerGlass =
                    objc_getAssociatedObject(presented, YTKACESheetGlassAssociation);
                if (outerGlass != nil) {
                    const CGFloat outerRadius = presented.layer.cornerRadius > 0.0
                        ? presented.layer.cornerRadius : 28.0;
                    outerGlass.layer.cornerRadius = outerRadius;
                    outerGlass.layer.maskedCorners = kCALayerMinXMinYCorner |
                        kCALayerMaxXMinYCorner | kCALayerMinXMaxYCorner |
                        kCALayerMaxXMaxYCorner;
                    YTKACEStripSystemBackdrops(presented, presented, outerGlass, 0);
                    YTKACEClearFullPanelFills(presented, presented, outerGlass, 0);
                    YTKACEClearSheetBackgrounds(presented, presented, outerGlass, 0);
                    YTKACEClearBarFills(presented, presented, outerGlass, 0);
                    YTKACEShareClearOpaqueFills(presented, presented, outerGlass, 0);
                    YTKACEShareClearContainer(container, presented, outerGlass);
                }
            }
        } else {
            YTKACEClearSheetBackgrounds(target, target, nil, 0);
            YTKACEClearFullPanelFills(target, target, nil, 0);
            YTKACEClearSheetRowFills(target, target, nil, 0);
            YTKACEShareClearOpaqueFills(target, target, nil, 0);
        }
        YTKACEAttachPressToControls(target, 0);
        YTKACEDownloadLog(@"share", @"activity %@ glass applied on %@ %.0fx%.0f",
                       systemGlass ? @"system" : @"ytkace",
                       NSStringFromClass(target.class),
                       CGRectGetWidth(target.bounds), CGRectGetHeight(target.bounds));
        YTKACERecordShareDiagnostic(controller, target, container,
                                    systemGlass ? @"activity-system-after" : @"activity-glass-after");
        return;
    }
    // Save to playlist keeps YouTube's own rows and window (no rebuild, no page
    // sheet) but takes the same panel glass as the sleep timer menu, applied to
    // the draggable panel below instead of being skipped.
    if (YTKACEIsPlaylistSheet(controller)) {
        if (YTKACEIsNativeSheet(controller)) {
            YTKACEFitNativeSheet(controller);
            YTKACEApplyStyleToNativeSheet(controller);
            return;
        }
        YTKACEDebugLog(@"sheetplaylist", @"panel glass on %@", NSStringFromClass(controller.class));
    } else if (YTKACEIsNativeSheet(controller)) {
        YTKACEFitNativeSheet(controller);
        YTKACEApplyStyleToNativeSheet(controller);
        return;
    }
    UIView *sheet = YTKACEFindViewOfClass(controller.view, @"YTDraggableView");
    if (sheet == nil) {
        sheet = YTKACEFindViewOfClass(controller.view, @"YTContextualWrapView");
        if (sheet != nil) {
            YTKACEClearShadows(sheet, controller.view.window);
            for (UIView *current = sheet; current != nil; current = current.superview) {
                SEL shadow = NSSelectorFromString(@"shadowLayer");
                if ([NSStringFromClass(current.class) isEqualToString:@"YTContextualSheetView"] &&
                    [current respondsToSelector:shadow]) {
                    CALayer *layer = ((id (*)(id, SEL))objc_msgSend)(current, shadow);
                    layer.shadowOpacity = 0.0;
                    layer.shadowPath = NULL;
                    current.layer.shadowOpacity = 0.0;
                    break;
                }
            }
        }
    }
    if (sheet == nil || CGRectIsEmpty(sheet.bounds)) return;
    YTKACEApplyPanelGlass(sheet, 24.0);
    YTKACEClearSheetFooter(sheet);
    {
        UIVisualEffectView *sheetGlass = objc_getAssociatedObject(sheet, YTKACESheetGlassAssociation);
        YTKACEShareClearOpaqueFills(sheet, sheet, sheetGlass, 0);
        UIView *sheetContainer = controller.presentationController.containerView;
        if (sheetContainer != nil) YTKACEShareClearContainer(sheetContainer, sheet, sheetGlass);
        if (YTKACEControllerIsShareSheet(controller)) {
            YTKACERecordShareDiagnostic(controller, sheet, sheetContainer, @"youtube-share-sheet");
        }
    }
    // The playlist rows paint their own fills over the glass; on the Save sheet
    // those are the section behind the playlist cells and "New playlist".
    if (YTKACEIsPlaylistSheet(controller)) {
        YTKACEClearPlaylistRowFills(sheet, 0);
        YTKACEClearSheetRowFills(sheet, sheet, objc_getAssociatedObject(sheet, YTKACESheetGlassAssociation), 0);
    }
    YTKACEAttachPressToControls(sheet, 0);
    // With glass on, YouTube lays out its contextual card (iPad speed) with extra space at the bottom.
    // Move it back to where it sits with glass off and trim the glass to the same size.
    if ([NSStringFromClass(sheet.class) isEqualToString:@"YTContextualWrapView"]) {
        UIView *dialog = YTKACEFindViewOfClass(sheet, @"YTDialogContainerScrollView");
        UIView *inner = YTKACEFindViewOfClass(sheet, @"YTMinimumWidthDialogView");
        CGFloat extra = dialog != nil && inner != nil ? CGRectGetHeight(dialog.bounds) - CGRectGetHeight(inner.bounds) - 16.0 : 0.0;
        if (extra > 1.0 && extra < 40.0) {
            UIView *glass = objc_getAssociatedObject(sheet, YTKACESheetGlassAssociation);
            CGRect frame = sheet.bounds;
            frame.size.height -= extra;
            glass.frame = frame;
            UIView *card = sheet.superview;
            if ([NSStringFromClass(card.class) isEqualToString:@"YTContextualSheetView"]) {
                card.transform = CGAffineTransformMakeTranslation(0.0, floor(extra / 2.0));
            }
        }
    }
}


// YouTube's own share sheet can be presented by different controllers
// depending on where it was opened from (the watch page, fullscreen, a
// channel...). Find its sheet panel from the controller tree and give it the
// same glass the activity share sheet gets, clearing the system fills in the
// way. Native sheets already go through YTKACEApplyStyleToNativeSheet.
static void YTKACESkinShareController(UIViewController *controller) {
    if (!YTKACESheetGlassEnabled() || controller == nil || !controller.isViewLoaded) return;
    if (controller.presentationController == nil || controller.isBeingDismissed) return;
    if (YTKACEIsNativeSheet(controller)) return;
    NSString *controllerName = NSStringFromClass(controller.class);
    if ([controllerName hasPrefix:@"YTKACE"]) return;
    Class activityClass = NSClassFromString(@"UIActivityViewController");
    if (activityClass != Nil && [controller isKindOfClass:activityClass]) {
        YTKACEApplySheetGlass(controller);
        return;
    }
    UIView *root = controller.presentationController.presentedView;
    if (root == nil || CGRectIsEmpty(root.bounds)) root = controller.view;
    if (root == nil || CGRectIsEmpty(root.bounds) || root.window == nil) return;
    UIView *target = YTKACEFindViewOfClass(root, @"YTDraggableView");
    if (target == nil) target = YTKACEFindViewOfClass(root, @"YTContextualWrapView");
    if (target == nil) {
        // Pick the largest sheet-like panel below the window that isn't the
        // dimming view, preferring classes YouTube names as sheet/share views.
        UIWindow *window = root.window;
        const CGFloat windowWidth = MAX(1.0, CGRectGetWidth(window.bounds));
        const CGFloat windowHeight = MAX(1.0, CGRectGetHeight(window.bounds));
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
        CGFloat bestScore = 0.0;
        NSUInteger visited = 0;
        while (queue.count != 0 && visited < 500) {
            UIView *view = queue.firstObject;
            [queue removeObjectAtIndex:0];
            visited++;
            if (view != root) {
                if (!YTKACEIsDimmingView(view) && view.alpha > 0.05 && !view.hidden) {
                    const CGFloat width = CGRectGetWidth(view.bounds);
                    const CGFloat height = CGRectGetHeight(view.bounds);
                    const CGFloat ratio = (width * height) / (windowWidth * windowHeight);
                    NSString *name = NSStringFromClass(view.class).lowercaseString;
                    const BOOL sheetLike = [name containsString:@"share"] || [name containsString:@"sheet"] ||
                        [name containsString:@"panel"] || [name containsString:@"card"] ||
                        view.layer.cornerRadius >= 8.0;
                    if (sheetLike && width >= windowWidth * 0.5 && height >= windowHeight * 0.15 &&
                        ratio <= 0.999) {
                        CGFloat score = width * height;
                        if ([name containsString:@"share"]) score *= 1.8;
                        else if ([name containsString:@"sheet"] || [name containsString:@"panel"]) score *= 1.3;
                        if (score > bestScore) { bestScore = score; target = view; }
                    }
                }
            }
            if (queue.count < 400) [queue addObjectsFromArray:view.subviews];
        }
    }
    if (target == nil) target = root;
    UIView *container = controller.presentationController.containerView;
    if (YTKACEIsSystemGlassPopover(controller, target)) {
        YTKACEApplyPopoverStyle(controller, target, container);
        YTKACEDownloadLog(@"share", @"share skin %@ popover keeps system glass on %@ %.0fx%.0f style=%ld",
                          controllerName, NSStringFromClass(target.class),
                          CGRectGetWidth(target.bounds), CGRectGetHeight(target.bounds),
                          (long)YTKACEPlayerGlassStyle());
        YTKACERecordShareDiagnostic(controller, target, container, @"generic-popover-system");
        return;
    }
    BOOL systemGlass = YTKACEPlayerGlassStyle() == YTKACEGlassStyleFrost &&
        (YTKACEHasSystemGlass(target) || YTKACEHasSystemGlass(container));
    if (!systemGlass) {
        YTKACEApplyPanelGlass(target, 24.0);
        UIVisualEffectView *glass = objc_getAssociatedObject(target, YTKACESheetGlassAssociation);
        if (glass != nil) {
            YTKACEShareClearOpaqueFills(target, target, glass, 0);
            YTKACEShareClearContainer(container, target, glass);
        }
    } else {
        YTKACEClearSheetBackgrounds(target, target, nil, 0);
        YTKACEClearFullPanelFills(target, target, nil, 0);
        YTKACEClearSheetRowFills(target, target, nil, 0);
        YTKACEShareClearOpaqueFills(target, target, nil, 0);
    }
    YTKACEAttachPressToControls(target, 0);
    YTKACEDownloadLog(@"share", @"share skin %@ glass on %@ %.0fx%.0f system=%d",
                   controllerName, NSStringFromClass(target.class),
                   CGRectGetWidth(target.bounds), CGRectGetHeight(target.bounds), systemGlass);
    YTKACERecordShareDiagnostic(controller, target, container, @"generic-share");
}

void YTKACESkinShareControllerLater(UIViewController *controller) {
    __weak UIViewController *weakController = controller;
    for (NSNumber *delay in @[@0.05, @0.2, @0.5, @1.0, @1.8, @3.0, @4.5]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIViewController *strong = weakController;
            if (strong == nil || strong.view.window == nil) return;
            YTKACESkinShareController(strong);
        });
    }
}

static void YTKACEApplyPanelGlass(UIView *sheet, CGFloat fallbackRadius) {
    UIVisualEffectView *glass = objc_getAssociatedObject(sheet, YTKACESheetGlassAssociation);
    if (glass == nil) {
        glass = [[UIVisualEffectView alloc] initWithEffect:YTKACEGlassEffect()];
        // Marks our glass so the system-glass detection never mistakes it for
        // iOS's own popover/sheet glass.
        glass.tag = YTKACEGlassViewTag;
        glass.userInteractionEnabled = NO;
        glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        glass.layer.cornerCurve = kCACornerCurveContinuous;
        objc_setAssociatedObject(sheet, YTKACESheetGlassAssociation, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else {
        glass.effect = YTKACEGlassEffect();
    }
    // Frost keeps the frosted material of the Settings toast. Clear is Apple's
    // thin glass and Dark is the tinted glass, so neither needs a material or a
    // separate black scrim.
    const CGFloat materialAlpha = YTKACEGlassMaterialAlpha();
    const BOOL wantsMaterial = materialAlpha > 0.0;
    [[sheet viewWithTag:YTKACEBackdropScrimTag] removeFromSuperview];
    UIVisualEffectView *material = (UIVisualEffectView *)[sheet viewWithTag:YTKACEMaterialViewTag];
    if (wantsMaterial) {
        if (material == nil) {
            material = [[UIVisualEffectView alloc] initWithEffect:YTKACEPanelMaterialEffect()];
            material.tag = YTKACEMaterialViewTag;
            material.userInteractionEnabled = NO;
            material.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            material.layer.cornerCurve = kCACornerCurveContinuous;
        }
        material.alpha = materialAlpha;
        if (material.superview != sheet) [sheet insertSubview:material atIndex:0];
        else [sheet sendSubviewToBack:material];
    } else {
        [material removeFromSuperview];
        material = nil;
    }
    if (glass.superview != sheet) [sheet insertSubview:glass atIndex:0];
    if (material != nil) [sheet insertSubview:glass aboveSubview:material];
    else [sheet sendSubviewToBack:glass];
    glass.frame = sheet.bounds;
    if (material != nil) material.frame = sheet.bounds;
    CGFloat radius = sheet.layer.cornerRadius > 0.0 ? sheet.layer.cornerRadius : fallbackRadius;
    glass.layer.cornerRadius = radius;
    glass.layer.maskedCorners = sheet.layer.cornerRadius > 0.0 ? sheet.layer.maskedCorners
        : (kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner);
    if (material != nil) {
        material.layer.cornerRadius = radius;
        material.layer.maskedCorners = glass.layer.maskedCorners;
        material.clipsToBounds = YES;
    }
    YTKACEClearFill(sheet);
    if (YTKACEIsSheetLikePanel(sheet)) YTKACEClearBackdropChain(sheet);
    YTKACEClearSheetBackgrounds(sheet, sheet, glass, 0);
    YTKACEClearFullPanelFills(sheet, sheet, glass, 0);
    YTKACEClearBarFills(sheet, sheet, glass, 0);
    // Dark never paints the frosted material, so anything the system still
    // blurred under the sheet made it look like a light blur instead of our
    // dark glass. Drop those backdrops and give the panel its own black tone
    // behind the glass, the same one the Save sheet has.
    if (!wantsMaterial) {
        YTKACEStripSystemBackdrops(sheet, sheet, glass, 0);
        sheet.backgroundColor = YTKACEPanelBackgroundColorForStyle(YTKACEPlayerGlassStyle());
        sheet.layer.backgroundColor = NULL;
    }
}

// A share sheet presented as an iOS 26 popover already carries the system's
// own liquid glass (UIGlassEffect + GlassPopoverView). Painting ours on top and
// stripping the system effect left it flat and opaque, so drop ours and keep
// iOS's glass intact.
static void YTKACERemovePanelGlass(UIView *sheet) {
    if (sheet == nil) return;
    UIVisualEffectView *glass = objc_getAssociatedObject(sheet, YTKACESheetGlassAssociation);
    if (glass != nil) {
        [glass removeFromSuperview];
        objc_setAssociatedObject(sheet, YTKACESheetGlassAssociation, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [[sheet viewWithTag:YTKACEMaterialViewTag] removeFromSuperview];
    [[sheet viewWithTag:YTKACEBackdropScrimTag] removeFromSuperview];
    [[sheet viewWithTag:YTKACETintViewTag] removeFromSuperview];
}

static const void *YTKACEPopoverOriginalBackgroundAssociation =
    &YTKACEPopoverOriginalBackgroundAssociation;

static void YTKACESavePopoverOriginalBackground(UIView *target) {
    if (target == nil ||
        objc_getAssociatedObject(target, YTKACEPopoverOriginalBackgroundAssociation) != nil) {
        return;
    }
    id original = target.backgroundColor;
    objc_setAssociatedObject(target, YTKACEPopoverOriginalBackgroundAssociation,
                             original != nil ? original : (id)NSNull.null,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void YTKACERestorePopoverOriginalBackground(UIView *target) {
    id saved = objc_getAssociatedObject(target, YTKACEPopoverOriginalBackgroundAssociation);
    if (saved == nil) return;
    target.backgroundColor = saved == NSNull.null ? nil : (UIColor *)saved;
}

// Style for the system popover that hosts UIActivityViewController. Apple's
// glass stays in place and is never edited; Clear/Custom add the same frosted
// material as YTKACE panels and Dark/Custom add a tint layer above the system
// glass (or its direct-child container) but below the content.
static void YTKACEApplyPopoverStyle(UIViewController *controller, UIView *target, UIView *container) {
    (void)controller;
    if (target == nil) return;
    YTKACESavePopoverOriginalBackground(target);
    YTKACERemovePanelGlass(target);
    if (container != nil && container != target) YTKACERemovePanelGlass(container);
    YTKACERestorePopoverOriginalBackground(target);
    const NSInteger style = YTKACEPlayerGlassStyle();

    UIVisualEffectView *systemGlass = nil;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:target];
    NSUInteger visited = 0;
    while (queue.count != 0 && visited < 800) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        if (view.tag == YTKACEGlassViewTag || view.tag == YTKACEMaterialViewTag || view.tag == YTKACETintViewTag) continue;
        if ([view isKindOfClass:UIVisualEffectView.class]) {
            UIVisualEffect *effect = ((UIVisualEffectView *)view).effect;
            NSString *effectName = NSStringFromClass(effect.class);
            if ([effectName containsString:@"Glass"] &&
                CGRectGetWidth(view.bounds) >= CGRectGetWidth(target.bounds) * 0.45 &&
                CGRectGetHeight(view.bounds) >= CGRectGetHeight(target.bounds) * 0.2) {
                systemGlass = (UIVisualEffectView *)view;
                break;
            }
        }
        [queue addObjectsFromArray:view.subviews];
    }

    const CGFloat radius = target.layer.cornerRadius > 0.0 ? target.layer.cornerRadius : 28.0;
    UIView *anchor = systemGlass;
    while (anchor != nil && anchor.superview != target) anchor = anchor.superview;
    UIView *insertAbove = anchor;

    BOOL materialAdded = NO;
    BOOL tintAdded = NO;
    const CGFloat tintAlpha = YTKACEPopoverOverlayAlphaForStyle(style);
    if (style == YTKACEGlassStyleClear || style == YTKACEGlassStyleCustom) {
        UIVisualEffectView *material = [[UIVisualEffectView alloc]
            initWithEffect:YTKACEPanelMaterialEffect()];
        material.tag = YTKACEMaterialViewTag;
        material.userInteractionEnabled = NO;
        material.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        material.layer.cornerRadius = radius;
        material.layer.cornerCurve = kCACornerCurveContinuous;
        material.layer.masksToBounds = YES;
        material.frame = target.bounds;
        if (insertAbove != nil) [target insertSubview:material aboveSubview:insertAbove];
        else [target insertSubview:material atIndex:0];
        insertAbove = material;
        materialAdded = YES;
    }
    if (tintAlpha > 0.0) {
        UIView *tintView = [UIView new];
        tintView.tag = YTKACETintViewTag;
        tintView.userInteractionEnabled = NO;
        tintView.autoresizingMask = UIViewAutoresizingFlexibleWidth |
            UIViewAutoresizingFlexibleHeight;
        tintView.layer.cornerRadius = radius;
        tintView.layer.cornerCurve = kCACornerCurveContinuous;
        tintView.layer.masksToBounds = YES;
        tintView.frame = target.bounds;
        tintView.backgroundColor = [UIColor colorWithWhite:0.0 alpha:tintAlpha];
        if (insertAbove != nil) [target insertSubview:tintView aboveSubview:insertAbove];
        else [target insertSubview:tintView atIndex:0];
        tintAdded = YES;
    }
    if (style == YTKACEGlassStyleDark) {
        target.backgroundColor = YTKACEPanelBackgroundColorForStyle(style);
        target.layer.backgroundColor = NULL;
    }
    YTKACEDownloadLog(@"share",
        @"popover style=%ld target=%@ systemGlass=%@ anchor=%@ material=%d tint=%d/%.2f bg=%@",
        (long)style, NSStringFromClass(target.class),
        systemGlass == nil ? @"-" : NSStringFromClass(systemGlass.class),
        anchor == nil ? @"-" : NSStringFromClass(anchor.class),
        materialAdded, tintAdded, (double)tintAlpha,
        target.backgroundColor == nil ? @"nil" : NSStringFromClass(target.backgroundColor.class));
}

// Every button in one of our sheets or popups gets the same tiny held-down
// scale that the player's own controls use. Attaching it here covers the rows
// YouTube builds (Save, comments, Gemini) as well as the ones we make.
static void YTKACEAttachPressToControls(UIView *root, NSInteger depth) {
    if (root == nil || depth > 14) return;
    for (UIView *subview in root.subviews) {
        if ([subview isKindOfClass:UIControl.class]) YTKACEAttachPressMotion(subview);
        YTKACEAttachPressToControls(subview, depth + 1);
    }
}

// The AI panel leaves through a navigation controller the manager creates, not
// always through YTEngagementPanelView. Find the spark/Ask content in the
// controller's tree and put the glass on its panel-sized ancestor.
void YTKACEApplyAIGlassToView(UIView *root) {
    if (root == nil || !YTKACESheetGlassEnabled()) return;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    NSUInteger visited = 0;
    while (queue.count != 0 && visited < 400) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        if (YTKACEPanelNodeIsAI(view)) {
            // Climb to the panel-sized ancestor, not the first big one: in
            // fullscreen the first match can be the whole player, and glassing
            // that put the effect behind the entire screen.
            UIView *best = nil;
            CGFloat bestScore = 0.0;
            for (UIView *candidate = view; candidate != nil; candidate = candidate.superview) {
                const CGSize size = candidate.bounds.size;
                UIWindow *window = candidate.window;
                if (window == nil) continue;
                const CGFloat maxWidth = CGRectGetWidth(window.bounds) * 0.99;
                const CGFloat maxHeight = CGRectGetHeight(window.bounds) * 0.9;
                if (size.width < 220.0 || size.height < 180.0 ||
                    size.width > maxWidth || size.height > maxHeight) continue;
                CGFloat score = size.width * size.height;
                NSString *name = NSStringFromClass(candidate.class);
                if ([name containsString:@"Panel"] || [name containsString:@"Sheet"]) score *= 1.5;
                if (score > bestScore) {
                    bestScore = score;
                    best = candidate;
                }
            }
            if (best != nil) {
                YTKACEDebugLog(@"aipanel", @"fallback glass on %@ %.0fx%.0f",
                               NSStringFromClass(best.class),
                               CGRectGetWidth(best.bounds), CGRectGetHeight(best.bounds));
                YTKACEApplyPanelGlass(best, 24.0);
                YTKACEAttachPressToControls(best, 0);
                return;
            }
        }
        for (UIView *subview in view.subviews) [queue addObject:subview];
    }
}

static BOOL YTKACEEngagementPanelApply(UIView *panel) {
    if (panel == nil) return NO;
    if (!YTKACESheetGlassEnabled() || panel.hidden || panel.alpha < 0.05 ||
        panel.window == nil || CGRectIsEmpty(panel.bounds)) {
        UIVisualEffectView *old = objc_getAssociatedObject(panel, YTKACESheetGlassAssociation);
        [old removeFromSuperview];
        return NO;
    }
    // Comments, Gemini and the queue share the engagement panel container. All
    // of them get the same glass as YouTube's action sheets.
    YTKACEDebugLog(@"aipanel", @"glass on %@ %.0fx%.0f ai=%d",
                   NSStringFromClass(panel.class), CGRectGetWidth(panel.bounds),
                   CGRectGetHeight(panel.bounds), YTKACEPanelHasAIContent(panel, 0));
    YTKACEApplyPanelGlass(panel, 24.0);
    YTKACEClearSheetRowFills(panel, panel, objc_getAssociatedObject(panel, YTKACESheetGlassAssociation), 0);
    YTKACEAttachPressToControls(panel, 0);
    return YES;
}

void YTKACEEngagementPanelLayout(UIView *receiver, SEL selector) {
    if (OriginalEngagementPanelLayout != NULL) {
        ((void (*)(id, SEL))OriginalEngagementPanelLayout)(receiver, selector);
    }
    if (YTKACEEngagementPanelApply(receiver)) return;
    // The AI content may arrive a beat after the panel's first layout.
    __weak UIView *weakPanel = receiver;
    for (NSNumber *delay in @[@0.2, @0.5]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            YTKACEEngagementPanelApply(weakPanel);
        });
    }
}

static void YTKACEApplySheetGlassLater(UIViewController *controller) {
    __weak UIViewController *weakController = controller;
    // Gemini and the share sheet build their content (and repaint their fills)
    // well after the presentation animation, so keep re-skinning for a few
    // seconds instead of stopping at 1.2 s and losing the glass again.
    for (NSNumber *delay in @[@0.05, @0.15, @0.3, @0.5, @0.8, @1.2, @2.0, @3.0, @4.5, @6.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIViewController *strong = weakController;
            if (strong == nil || strong.view.window == nil) return;
            YTKACEApplySheetGlass(strong);
        });
    }
}

static void YTKACESheetLayout(UIViewController *receiver, SEL selector) {
    if (OriginalSheetLayout != NULL) ((void (*)(id, SEL))OriginalSheetLayout)(receiver, selector);
    if (!YTKACESheetGlassEnabled()) return;
    __weak UIViewController *weakController = receiver;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *controller = weakController;
        if (controller != nil) YTKACEApplySheetGlass(controller);
    });
}

static void YTKACESheetWillAppear(UIViewController *receiver, SEL selector, BOOL animated) {
    if (OriginalSheetWillAppear != NULL) ((void (*)(id, SEL, BOOL))OriginalSheetWillAppear)(receiver, selector, animated);
    if (!YTKACESheetGlassEnabled()) return;
    [receiver.view layoutIfNeeded];
    YTKACEApplySheetGlass(receiver);
}

// Fullscreen presents the share sheet from the player, and the hierarchy is
// only final after the presentation animation; re-skin on layout and once it
// has appeared so the sheet opened from fullscreen gets the same glass.
static void YTKACEActivityDidAppear(UIViewController *receiver, SEL selector, BOOL animated) {
    if (OriginalActivityDidAppear != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalActivityDidAppear)(receiver, selector, animated);
    }
    if (!YTKACESheetGlassEnabled()) return;
    YTKACEApplySheetGlass(receiver);
}

static void YTKACEActivityLayout(UIViewController *receiver, SEL selector) {
    if (OriginalActivityLayout != NULL) {
        ((void (*)(id, SEL))OriginalActivityLayout)(receiver, selector);
    }
    if (!YTKACESheetGlassEnabled()) return;
    __weak UIViewController *weakController = receiver;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *controller = weakController;
        if (controller != nil && controller.isViewLoaded) YTKACEApplySheetGlass(controller);
    });
}

static void YTKACEActivityWillAppear(UIViewController *receiver, SEL selector, BOOL animated) {
    if (OriginalActivityWillAppear != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalActivityWillAppear)(receiver, selector, animated);
    }
    if (!YTKACESheetGlassEnabled()) return;
    [receiver.view layoutIfNeeded];
    YTKACEApplySheetGlass(receiver);
    YTKACEApplySheetGlassLater(receiver);
}

static void YTKACEApplyModalGlass(UIView *modal) {
    if (!YTKACESheetGlassEnabled() || modal.window == nil) return;
    UIView *dialog = nil;
    @try { dialog = [modal valueForKey:@"_dialogView"]; } @catch (__unused NSException *exception) {}
    // YTAlertView (What's New, delete confirmations) keeps its dialog directly
    // in the alert view, so fall back to the alert glass there.
    if (![dialog isKindOfClass:UIView.class] || CGRectIsEmpty(dialog.bounds)) {
        dialog = YTKACEFindViewOfClass(modal, @"GOODialogView");
    }
    if (![dialog isKindOfClass:UIView.class] || CGRectIsEmpty(dialog.bounds)) dialog = modal;
    if (![dialog isKindOfClass:UIView.class] || CGRectIsEmpty(dialog.bounds)) return;
    YTKACEClearShadows(dialog, modal.superview);
    dialog.layer.shadowOpacity = 0.0;
    YTKACEApplyPanelGlass(dialog, 28.0);
    UIVisualEffectView *glass = objc_getAssociatedObject(dialog, YTKACESheetGlassAssociation);
    glass.layer.maskedCorners = kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner |
        kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    if (dialog.layer.cornerRadius < 12.0) {
        dialog.layer.cornerRadius = 28.0;
        dialog.layer.cornerCurve = kCACornerCurveContinuous;
    }
    dialog.clipsToBounds = YES;
    YTKACEAttachPressToControls(dialog, 0);
}

static IMP OriginalAlertLayout;
static IMP OriginalAlertReveal;
static IMP OriginalYTAlertLayout;
static IMP OriginalReportLayout;
static IMP OriginalReportReveal;
static IMP OriginalContextualBegin;
static IMP OriginalContextualContainerLayout;

static void YTKACEAlertLayout(UIView *receiver, SEL selector) {
    if (OriginalAlertLayout != NULL) ((void (*)(id, SEL))OriginalAlertLayout)(receiver, selector);
    YTKACEApplyModalGlass(receiver);
}

static void YTKACEAlertReveal(UIView *receiver, SEL selector) {
    if (OriginalAlertReveal != NULL) ((void (*)(id, SEL))OriginalAlertReveal)(receiver, selector);
    YTKACEApplyModalGlass(receiver);
}

static void YTKACEYTAlertLayout(UIView *receiver, SEL selector) {
    if (OriginalYTAlertLayout != NULL) ((void (*)(id, SEL))OriginalYTAlertLayout)(receiver, selector);
    YTKACEApplyModalGlass(receiver);
}

static void YTKACEReportLayout(UIView *receiver, SEL selector) {
    if (OriginalReportLayout != NULL) ((void (*)(id, SEL))OriginalReportLayout)(receiver, selector);
    YTKACEApplyModalGlass(receiver);
}

static void YTKACEReportReveal(UIView *receiver, SEL selector) {
    if (OriginalReportReveal != NULL) ((void (*)(id, SEL))OriginalReportReveal)(receiver, selector);
    YTKACEApplyModalGlass(receiver);
}

static void YTKACEContextualBegin(UIPresentationController *receiver, SEL selector) {
    if (OriginalContextualBegin != NULL) ((void (*)(id, SEL))OriginalContextualBegin)(receiver, selector);
    UIViewController *presented = receiver.presentedViewController;
    [presented.view layoutIfNeeded];
    YTKACEApplySheetGlass(presented);
}

static void YTKACEContextualContainerLayout(UIPresentationController *receiver, SEL selector) {
    if (OriginalContextualContainerLayout != NULL) {
        ((void (*)(id, SEL))OriginalContextualContainerLayout)(receiver, selector);
    }
    YTKACEApplySheetGlass(receiver.presentedViewController);
}

static void YTKACEModalShow(UIView *receiver, SEL selector) {
    if (OriginalModalShow != NULL) ((void (*)(id, SEL))OriginalModalShow)(receiver, selector);
    YTKACEApplyModalGlass(receiver);
}

static void YTKACEModalReposition(UIView *receiver, SEL selector) {
    if (OriginalModalReposition != NULL) ((void (*)(id, SEL))OriginalModalReposition)(receiver, selector);
    YTKACEApplyModalGlass(receiver);
}

static void YTKACESheetAppear(UIViewController *receiver, SEL selector, BOOL animated) {
    if (OriginalSheetAppear != NULL) ((void (*)(id, SEL, BOOL))OriginalSheetAppear)(receiver, selector, animated);
    YTKACEApplySheetGlass(receiver);
    YTKACEApplySheetGlassLater(receiver);
}

static void YTKACEContextualAppear(UIViewController *receiver, SEL selector, BOOL animated) {
    if (OriginalContextualAppear != NULL) ((void (*)(id, SEL, BOOL))OriginalContextualAppear)(receiver, selector, animated);
    YTKACEApplySheetGlass(receiver);
    YTKACEApplySheetGlassLater(receiver);
}

static void YTKACEContextualWillAppear(UIViewController *receiver, SEL selector, BOOL animated) {
    if (OriginalContextualWillAppear != NULL) {
        ((void (*)(id, SEL, BOOL))OriginalContextualWillAppear)(receiver, selector, animated);
    }
    [receiver.view layoutIfNeeded];
    YTKACEApplySheetGlass(receiver);
}

static void YTKACEContextualLayout(UIViewController *receiver, SEL selector) {
    if (OriginalContextualLayout != NULL) ((void (*)(id, SEL))OriginalContextualLayout)(receiver, selector);
    if (!YTKACESheetGlassEnabled()) return;
    __weak UIViewController *weakController = receiver;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *controller = weakController;
        if (controller != nil) YTKACEApplySheetGlass(controller);
    });
}

__attribute__((constructor)) static void YTKACEInstallGlassSheets(void) {
    if (!YTKACELiquidGlassAvailable()) return;
    YTKACEInstallInstanceHook(@"UIActivityViewController", @"viewWillAppear:",
                              (IMP)YTKACEActivityWillAppear, &OriginalActivityWillAppear);
    YTKACEInstallInstanceHook(@"UIActivityViewController", @"viewDidAppear:",
                              (IMP)YTKACEActivityDidAppear, &OriginalActivityDidAppear);
    YTKACEInstallInstanceHook(@"UIActivityViewController", @"viewDidLayoutSubviews",
                              (IMP)YTKACEActivityLayout, &OriginalActivityLayout);
    YTKACEInstallInstanceHook(@"YTBottomSheetController", @"viewWillLayoutSubviews",
                              (IMP)YTKACESheetLayout, &OriginalSheetLayout);
    YTKACEInstallInstanceHook(@"YTBottomSheetController", @"viewDidAppear:",
                              (IMP)YTKACESheetAppear, &OriginalSheetAppear);
    YTKACEInstallInstanceHook(@"YTBottomSheetController", @"viewWillAppear:",
                              (IMP)YTKACESheetWillAppear, &OriginalSheetWillAppear);
    YTKACEInstallInstanceHook(@"GOOAlertView", @"layoutSubviews",
                              (IMP)YTKACEAlertLayout, &OriginalAlertLayout);
    YTKACEInstallInstanceHook(@"GOOAlertView", @"revealDialog",
                              (IMP)YTKACEAlertReveal, &OriginalAlertReveal);
    YTKACEInstallInstanceHook(@"YTAlertView", @"layoutSubviews",
                              (IMP)YTKACEYTAlertLayout, &OriginalYTAlertLayout);
    YTKACEInstallInstanceHook(@"YTReportFormModalAlertView", @"layoutSubviews",
                              (IMP)YTKACEReportLayout, &OriginalReportLayout);
    YTKACEInstallInstanceHook(@"YTReportFormModalAlertView", @"revealDialog",
                              (IMP)YTKACEReportReveal, &OriginalReportReveal);
    YTKACEInstallInstanceHook(@"YTContextualSheetPresentationController", @"presentationTransitionWillBegin",
                              (IMP)YTKACEContextualBegin, &OriginalContextualBegin);
    YTKACEInstallInstanceHook(@"YTContextualSheetPresentationController", @"containerViewDidLayoutSubviews",
                              (IMP)YTKACEContextualContainerLayout, &OriginalContextualContainerLayout);
    YTKACEInstallInstanceHook(@"GOOModalView", @"show",
                              (IMP)YTKACEModalShow, &OriginalModalShow);
    YTKACEInstallInstanceHook(@"GOOModalView", @"reposition",
                              (IMP)YTKACEModalReposition, &OriginalModalReposition);
    YTKACEInstallInstanceHook(@"YTContextualSheetViewController", @"viewDidAppear:",
                              (IMP)YTKACEContextualAppear, &OriginalContextualAppear);
    YTKACEInstallInstanceHook(@"YTContextualSheetViewController", @"viewWillAppear:",
                              (IMP)YTKACEContextualWillAppear, &OriginalContextualWillAppear);
    YTKACEInstallInstanceHook(@"YTContextualSheetViewController", @"viewWillLayoutSubviews",
                              (IMP)YTKACEContextualLayout, &OriginalContextualLayout);
}
