#import "../../YTKACE.h"
#import "../Downloads/DownloadLog.h"
#import "../../Runtime/Hooking.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/OverlayButtonHost.h"

#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>

extern "C" NSString *YTKACEElementIconName(UIView *view);

static IMP OriginalSheetLayout;
static IMP OriginalSheetAppear;
static IMP OriginalContextualAppear;
static IMP OriginalSheetWillAppear;
static IMP OriginalActivityWillAppear;
static IMP OriginalActivityDidAppear;
static IMP OriginalActivityLayout;
static IMP OriginalModalShow;
static IMP OriginalModalReposition;
static IMP OriginalContextualWillAppear;
static IMP OriginalContextualLayout;
static IMP OriginalEngagementPanelLayout;

// The AI "summary / ask" panel opens as an engagement panel, not as one of
// YouTube's bottom sheets, so it never went through the sheet glass. Its
// content is recognised by the spark/gemini icon or by the summary/ask labels.
static BOOL YTKACEPanelNodeIsAI(UIView *view) {
    if (view == nil) return NO;
    NSMutableString *token = [NSMutableString stringWithString:NSStringFromClass(view.class)];
    if (view.accessibilityIdentifier.length != 0) [token appendFormat:@" %@", view.accessibilityIdentifier];
    if (view.accessibilityLabel.length != 0) [token appendFormat:@" %@", view.accessibilityLabel];
    if ([view isKindOfClass:UILabel.class] && ((UILabel *)view).text.length != 0) {
        [token appendFormat:@" %@", ((UILabel *)view).text];
    }
    NSString *lower = token.lowercaseString;
    for (NSString *needle in @[@"gemini", @"spark", @"summar", @"resum", @"ai_summary",
                               @"aisummary", @"ask_about", @"askabout", @"ask video",
                               @"preguntar", @"pregunta sobre"]) {
        if ([lower containsString:needle]) return YES;
    }
    NSString *icon = YTKACEElementIconName(view).lowercaseString;
    return [icon containsString:@"spark"] || [icon containsString:@"gemini"];
}

static BOOL YTKACEPanelHasAIContent(UIView *view, int depth) {
    if (view == nil || depth > 12) return NO;
    NSMutableString *token = [NSMutableString stringWithString:NSStringFromClass(view.class)];
    if (view.accessibilityIdentifier.length != 0) [token appendFormat:@" %@", view.accessibilityIdentifier];
    if (view.accessibilityLabel.length != 0) [token appendFormat:@" %@", view.accessibilityLabel];
    if ([view isKindOfClass:UILabel.class] && ((UILabel *)view).text.length != 0) {
        [token appendFormat:@" %@", ((UILabel *)view).text];
    }
    NSString *lower = token.lowercaseString;
    for (NSString *needle in @[@"gemini", @"spark", @"summar", @"resum", @"ai_summary",
                               @"aisummary", @"ask_about", @"askabout", @"ask video",
                               @"preguntar", @"pregunta sobre"]) {
        if ([lower containsString:needle]) return YES;
    }
    NSString *icon = YTKACEElementIconName(view).lowercaseString;
    if ([icon containsString:@"spark"] || [icon containsString:@"gemini"]) return YES;
    for (UIView *subview in view.subviews) {
        if (YTKACEPanelHasAIContent(subview, depth + 1)) return YES;
    }
    return NO;
}


static const void *YTKACESheetGlassAssociation = &YTKACESheetGlassAssociation;

static BOOL YTKACESheetGlassEnabled(void) {
    return YTKACELiquidGlassAvailable() && YTKACEFeatureEnabled(@"YTKACE.Preference.Glass.Menus");
}

// Save to playlist is the one sheet that mixes its rows: the playlists are
// one section of Texture cells and "New playlist" is another. Rebuilding it as
// our own row sheet used to drop that second section (and the create-playlist
// window with it), so it keeps YouTube's own sheet: every row stays, the native
// sheet window keeps its drag and stretch, and the panel glass goes behind it.
static BOOL YTKACETextAsksForPlaylist(NSString *text) {
    if (text.length == 0) return NO;
    NSString *lower = text.lowercaseString;
    // YouTube's Spanish UI says "Nueva playlist" (not "Nueva lista"), and the
    // sheet's own title is just "Guardar en…". Missing those made the Save
    // sheet look like an ordinary bottom sheet, so it was converted to a page
    // sheet: huge blank top, and "Nueva playlist" over the last playlist.
    for (NSString *needle in @[@"new playlist", @"nueva playlist", @"new list", @"nueva lista",
                               @"create playlist", @"crear playlist", @"crear lista de reproducción",
                               @"crear lista",
                               @"save to playlist", @"guardar en una lista", @"guardar en lista",
                               @"guardar en playlist", @"guardar en",
                               @"save video to", @"guardar vídeo en", @"guardar video en",
                               @"save to watch later", @"guardar para ver más tarde",
                               @"add to playlist", @"añadir a la lista", @"añadir a playlist",
                               @"agregar a la lista", @"agregar a playlist"]) {
        if ([lower containsString:needle]) return YES;
    }
    return NO;
}

static BOOL YTKACEControllerHasPlaylistContent(UIViewController *controller) {
    if (!controller.isViewLoaded) return NO;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:controller.view];
    NSUInteger visited = 0;
    while (queue.count != 0 && visited < 700) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        if (YTKACETextAsksForPlaylist(view.accessibilityLabel) ||
            YTKACETextAsksForPlaylist(view.accessibilityIdentifier)) return YES;
        // The title and rows can arrive after the sheet is presented. A view
        // class that is itself about playlists is a reliable early signal.
        if ([NSStringFromClass(view.class).lowercaseString containsString:@"playlist"]) return YES;
        if ([view isKindOfClass:UILabel.class]) {
            UILabel *label = (UILabel *)view;
            if (YTKACETextAsksForPlaylist(label.text) ||
                YTKACETextAsksForPlaylist(label.attributedText.string)) return YES;
        }
        if ([view isKindOfClass:UIButton.class]) {
            UIButton *button = (UIButton *)view;
            if (YTKACETextAsksForPlaylist(button.currentTitle) ||
                YTKACETextAsksForPlaylist(button.titleLabel.text)) return YES;
        }
        // Texture and YouTube's Elements text are not UILabels: their text
        // lives on the backing node, so "Nueva playlist" and the sheet title
        // were invisible to the check above.
        NSString *viewName = NSStringFromClass(view.class);
        if ([viewName isEqualToString:@"_ASDisplayView"] || [viewName containsString:@"TextNode"]) {
            id node = nil;
            @try { node = [view valueForKey:@"asyncdisplaykit_node"]; } @catch (__unused NSException *exception) {}
            if (node == nil) node = view;
            id text = nil;
            @try { text = [node valueForKey:@"attributedText"]; } @catch (__unused NSException *exception) {}
            if ([text isKindOfClass:NSAttributedString.class] &&
                YTKACETextAsksForPlaylist(((NSAttributedString *)text).string)) return YES;
            if ([text isKindOfClass:NSString.class] && YTKACETextAsksForPlaylist(text)) return YES;
        }
        for (UIView *subview in view.subviews) [queue addObject:subview];
    }
    return NO;
}

// A sheet that asks for typing (create playlist, rename) cannot be rebuilt from
// its rows: the field would go with it, and a page-sheet conversion fights the
// keyboard. Leave YouTube's own window alone; only the glass is applied.
static const void *YTKACEPlaylistSheetAssociation = &YTKACEPlaylistSheetAssociation;

static BOOL YTKACEIsPlaylistSheet(UIViewController *controller) {
    NSNumber *cached = objc_getAssociatedObject(controller, YTKACEPlaylistSheetAssociation);
    if (cached != nil) return cached.boolValue;
    BOOL found = YTKACEControllerHasPlaylistContent(controller);
    if (found) objc_setAssociatedObject(controller, YTKACEPlaylistSheetAssociation, @YES,
                                        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return found;
}

static BOOL YTKACEControllerHasTextInput(UIViewController *controller) {
    if (!controller.isViewLoaded) return NO;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:controller.view];
    NSUInteger visited = 0;
    while (queue.count != 0 && visited < 700) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        if ([view isKindOfClass:UITextField.class] || [view isKindOfClass:UITextView.class] ||
            [view isKindOfClass:UISearchBar.class]) return YES;
        for (UIView *subview in view.subviews) [queue addObject:subview];
    }
    return NO;
}

static UIView *YTKACEFindViewOfClass(UIView *root, NSString *name) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    while (queue.count != 0) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([NSStringFromClass(view.class) isEqualToString:name]) return view;
        [queue addObjectsFromArray:view.subviews];
    }
    return nil;
}

static BOOL YTKACEColorIsSolid(UIColor *color) {
    CGFloat red = 0.0, green = 0.0, blue = 0.0, alpha = 0.0;
    return color != nil && [color getRed:&red green:&green blue:&blue alpha:&alpha] && alpha > 0.3;
}

// Some of YouTube's labels paint their own solid background in the sheet's old
// color (white or black), which shows as a box on glass. Badges and chips use
// real colors, so only plain gray backgrounds are cleared.
static BOOL YTKACEIsPlainLabelBackground(UIView *view) {
    if (![view isKindOfClass:UILabel.class]) return NO;
    CGFloat red = 0.0, green = 0.0, blue = 0.0, alpha = 0.0;
    if (![view.backgroundColor getRed:&red green:&green blue:&blue alpha:&alpha] || alpha <= 0.3) return NO;
    return fabs(red - green) < 0.02 && fabs(green - blue) < 0.02;
}

static BOOL YTKACEIsSheetContainer(UIView *view) {
    static NSSet<NSString *> *names;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        names = [NSSet setWithArray:@[@"YTDraggableView", @"YTDialogContainerScrollView", @"GOODialogView",
                                      @"YTContextualWrapView", @"YTActionSheetHeaderView", @"UIScrollView",
                                      @"GOODialogContentView", @"YTMinimumWidthDialogView",
                                      @"YTSheetContainerView", @"YTSheetView", @"YTSheetBackgroundView"]];
    });
    return [names containsObject:NSStringFromClass(view.class)];
}

// YouTube paints some fills on the layer instead of the view, so clearing only
// `backgroundColor` left those boxes in front of the glass.
static void YTKACEClearFill(UIView *view) {
    if (view == nil) return;
    view.backgroundColor = UIColor.clearColor;
    view.layer.backgroundColor = NULL;
}

static BOOL YTKACEIsDimmingView(UIView *view) {
    NSString *name = NSStringFromClass(view.class).lowercaseString;
    return [name containsString:@"dimming"] || [name containsString:@"scrim"];
}

// iOS 26 gives its own sheets (Settings, Sleep Timer, the share sheet) a real
// glass backdrop. If that view is already there, painting another glass on top
// changes the tone and hides the system's edges, so those sheets keep theirs.
static BOOL YTKACEHasSystemGlass(UIView *root) {
    if (root == nil) return NO;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    NSUInteger visited = 0;
    while (queue.count != 0 && visited < 900) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        if (YTKACEIsDimmingView(view)) continue;
        if (view.tag == 0x59474C53 || view.tag == 0x594D4154 || view.tag == 0x59544B) continue;
        NSString *name = NSStringFromClass(view.class);
        if ([view isKindOfClass:UIVisualEffectView.class]) {
            UIVisualEffect *effect = ((UIVisualEffectView *)view).effect;
            NSString *effectName = NSStringFromClass(effect.class);
            // The share sheet's close button is a little glass circle. That is
            // not the sheet's backdrop; only a sheet-sized glass means the
            // system already drew the glass body.
            const CGFloat wide = CGRectGetWidth(root.bounds) * 0.45;
            const CGFloat tall = CGRectGetHeight(root.bounds) * 0.2;
            const BOOL big = CGRectGetWidth(view.bounds) >= wide && CGRectGetHeight(view.bounds) >= tall;
            if (big && ([effectName containsString:@"Glass"] || [name containsString:@"Glass"])) return YES;
        } else if ([name containsString:@"Glass"] &&
                   CGRectGetWidth(view.bounds) >= CGRectGetWidth(root.bounds) * 0.45 &&
                   CGRectGetHeight(view.bounds) >= CGRectGetHeight(root.bounds) * 0.2) {
            return YES;
        }
        [queue addObjectsFromArray:view.subviews];
    }
    return NO;
}

// The sheet draws a large system backdrop over our glass. Hiding that view in
// build 82 also hid the share rows when they live inside it, which left an
// empty glass card. Hiding the backdrop's private layers did the same. So never
// hide anything: only drop the visual effect and the flat fill of the large
// backdrops. With no effect and no fill they stop painting over our glass, and
// every label, row and button stays on screen.
static BOOL YTKACEIsLargeBackdrop(UIView *view, UIView *reference) {
    if (view == nil || reference == nil || YTKACEIsDimmingView(view)) return NO;
    const CGFloat width = CGRectGetWidth(view.bounds);
    const CGFloat height = CGRectGetHeight(view.bounds);
    const CGFloat refWidth = MAX(1.0, CGRectGetWidth(reference.bounds));
    const CGFloat refHeight = MAX(1.0, CGRectGetHeight(reference.bounds));
    if (width < refWidth * 0.5 || height < refHeight * 0.3) return NO;
    if ([view isKindOfClass:UIVisualEffectView.class]) return YES;
    NSString *name = NSStringFromClass(view.class);
    return [name containsString:@"Background"] || [name containsString:@"Backdrop"] ||
        [name containsString:@"Blur"] || [name containsString:@"Material"];
}

static void YTKACEStripSystemBackdrops(UIView *root, UIView *reference, UIView *keep, NSInteger depth) {
    if (root == nil || depth > 6) return;
    for (UIView *subview in root.subviews) {
        if (subview == keep || subview.tag == 0x59474C53 || subview.tag == 0x594D4154) continue;
        if (YTKACEIsLargeBackdrop(subview, reference)) {
            if ([subview isKindOfClass:UIVisualEffectView.class]) {
                ((UIVisualEffectView *)subview).effect = nil;
            }
            subview.backgroundColor = UIColor.clearColor;
            subview.layer.backgroundColor = NULL;
        }
        YTKACEStripSystemBackdrops(subview, reference, keep, depth + 1);
    }
}

static BOOL YTKACEIsELMRoot(UIView *view) {
    return [NSStringFromClass(view.class) hasSuffix:@"ELMView"];
}

static BOOL YTKACEIsELMView(UIView *view) {
    NSString *name = NSStringFromClass(view.class);
    return YTKACEIsELMRoot(view) || [name hasPrefix:@"_AS"] || [name hasPrefix:@"AS"];
}

static void YTKACEClearELMBackground(UIView *view, UIView *sheet, NSInteger depth) {
    if (depth > 4) return;
    for (UIView *subview in view.subviews) {
        if (![NSStringFromClass(subview.class) isEqualToString:@"_ASDisplayView"]) continue;
        if (YTKACEColorIsSolid(subview.backgroundColor) &&
            CGRectGetWidth(subview.bounds) >= CGRectGetWidth(sheet.bounds) * 0.9 &&
            CGRectGetHeight(subview.bounds) >= 40.0) {
            id node = nil;
            @try { node = [subview valueForKey:@"asyncdisplaykit_node"]; } @catch (__unused NSException *exception) {}
            if ([node respondsToSelector:@selector(setBackgroundColor:)]) {
                ((void (*)(id, SEL, id))objc_msgSend)(node, @selector(setBackgroundColor:), UIColor.clearColor);
            } else {
                YTKACEClearFill(subview);
            }
        }
        YTKACEClearELMBackground(subview, sheet, depth + 1);
    }
}

static void YTKACEClearSheetBackgrounds(UIView *view, UIView *sheet, UIView *glass, NSInteger depth) {
    if (depth > 10) return;
    for (UIView *subview in view.subviews) {
        if (subview == glass || subview.tag == 0x59544B || subview.tag == 0x59474C53 ||
            subview.tag == 0x594D4154) continue;
        if (YTKACEIsELMRoot(subview)) {
            YTKACEClearELMBackground(subview, sheet, 0);
            continue;
        }
        if (YTKACEIsELMView(subview)) continue;
        if ((YTKACEIsSheetContainer(subview) &&
             (YTKACEColorIsSolid(subview.backgroundColor) || subview.layer.backgroundColor != NULL)) ||
            YTKACEIsPlainLabelBackground(subview)) {
            YTKACEClearFill(subview);
        }
        YTKACEClearSheetBackgrounds(subview, sheet, glass, depth + 1);
    }
}

// Gemini and the share sheet paint a flat, full-panel fill that has none of
// the class names above, so the glass stayed hidden behind it and the panel
// looked solid black. Clear only big, square fills; rounded chips, rows and
// buttons keep their own backgrounds.
static void YTKACEClearFullPanelFills(UIView *view, UIView *sheet, UIView *glass, NSInteger depth) {
    if (depth > 12) return;
    const CGFloat sheetWidth = MAX(1.0, CGRectGetWidth(sheet.bounds));
    const CGFloat sheetHeight = MAX(1.0, CGRectGetHeight(sheet.bounds));
    for (UIView *subview in view.subviews) {
        if (subview == glass || subview.tag == 0x59544B || subview.tag == 0x59474C53 ||
            subview.tag == 0x594D4154) continue;
        if (![subview isKindOfClass:UIControl.class]) {
            const CGFloat width = CGRectGetWidth(subview.bounds);
            const CGFloat height = CGRectGetHeight(subview.bounds);
            const BOOL big = width >= sheetWidth * 0.55 && height >= sheetHeight * 0.2 &&
                width * height >= sheetWidth * sheetHeight * 0.2;
            if (big && (YTKACEColorIsSolid(subview.backgroundColor) ||
                        subview.layer.backgroundColor != NULL)) {
                id node = nil;
                @try { node = [subview valueForKey:@"asyncdisplaykit_node"]; } @catch (__unused NSException *exception) {}
                if ([node respondsToSelector:@selector(setBackgroundColor:)]) {
                    ((void (*)(id, SEL, id))objc_msgSend)(node, @selector(setBackgroundColor:), UIColor.clearColor);
                } else {
                    YTKACEClearFill(subview);
                }
            }
        }
        YTKACEClearFullPanelFills(subview, sheet, glass, depth + 1);
    }
}

// The panel is only half of the problem: YouTube wraps its sheet in opaque
// container views (YTSheetContainerView and friends). The glass samples what
// is painted behind it, so an opaque wrapper turned it into a flat dark slab.
// Clear those wrappers up to the window, but leave the dimming view alone: it
// is what keeps the glass dark enough for white text, like the reference menus.
static BOOL YTKACEIsSheetLikePanel(UIView *panel) {
    NSUInteger steps = 0;
    for (UIView *view = panel; view != nil && steps < 8; view = view.superview, steps++) {
        NSString *name = NSStringFromClass(view.class);
        if ([name containsString:@"Sheet"] || [name containsString:@"Presentation"] ||
            [name containsString:@"EngagementPanel"] || [name isEqualToString:@"YTDraggableView"]) return YES;
    }
    return NO;
}

static void YTKACEClearBackdropChain(UIView *panel) {
    UIWindow *window = panel.window;
    NSUInteger steps = 0;
    for (UIView *view = panel.superview; view != nil && view != window && steps < 12;
         view = view.superview, steps++) {
        if (YTKACEIsDimmingView(view) || [view isKindOfClass:UIVisualEffectView.class]) continue;
        if (view.layer.cornerRadius > 0.0 || YTKACEColorIsSolid(view.backgroundColor)) {
            YTKACEClearFill(view);
            if (view.layer.shadowOpacity > 0.0) view.layer.shadowOpacity = 0.0;
        } else if (view.layer.backgroundColor != NULL) {
            view.layer.backgroundColor = NULL;
        }
    }
}

// iOS's own sheets (Settings, Sleep Timer, the share sheet) draw their glass
// with UIKit's private sheet material. Making the effect by hand is close, but
// not the same tone as those sheets. The first time one of them is on screen,
// borrow its exact effect and use it for every sheet YTKACE glasses.
static UIVisualEffect *YTKACESystemSheetEffect;

static UIVisualEffectView *YTKACEFindSystemGlassIn(UIView *root) {
    if (root == nil) return nil;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    NSUInteger visited = 0;
    while (queue.count != 0 && visited < 900) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        if (YTKACEIsDimmingView(view)) continue;
        if ([view isKindOfClass:UIVisualEffectView.class]) {
            UIVisualEffect *effect = ((UIVisualEffectView *)view).effect;
            Class glassClass = NSClassFromString(@"UIGlassEffect");
            if (glassClass != Nil && [effect isKindOfClass:glassClass]) return (UIVisualEffectView *)view;
        }
        [queue addObjectsFromArray:view.subviews];
    }
    return nil;
}

static void YTKACECaptureSystemSheetGlass(UIViewController *controller) {
    if (YTKACESystemSheetEffect != nil || controller == nil) return;
    UIPresentationController *presentation = controller.presentationController;
    UIView *presented = presentation.presentedView;
    NSArray<UIView *> *roots = @[
        presented ?: (id)[NSNull null],
        presented.superview ?: (id)[NSNull null],
        presentation.containerView ?: (id)[NSNull null],
    ];
    for (UIView *root in roots) {
        if (![root isKindOfClass:UIView.class]) continue;
        UIVisualEffectView *found = YTKACEFindSystemGlassIn(root);
        if (found != nil) {
            YTKACESystemSheetEffect = [found.effect copy];
            YTKACEDebugLog(@"sheetplaylist", @"captured system sheet glass %@",
                           NSStringFromClass(found.effect.class));
            return;
        }
    }
}

static CGFloat YTKACECustomGlassLook(void) {
    id stored = YTKACEPreferenceObject(@"YTKACE.Preference.Glass.CustomTint");
    double value = [stored isKindOfClass:NSNumber.class] ? [stored doubleValue] : 0.5;
    if (!isfinite(value)) value = 0.5;
    return (CGFloat)MIN(1.0, MAX(0.0, value));
}

// The Custom style follows SimpMusic's Liquid glass look slider: 0 is the
// clearest glass, 0.5 the regular frosted glass, and 1 the most tinted glass.
static CGFloat YTKACECustomTintAlpha(void) {
    // A free 0–1 tint that grows with the slider instead of switching on at
    // the middle, so Custom never looks like Frost + Dark mixed together.
    return YTKACECustomGlassLook() * 0.30;
}

// Builds the panel glass for one style. Kept separate so the Custom preview in
// Settings shows the exact glass the Custom style paints, instead of a separate
// approximation that drifts from the real thing.
extern "C" UIVisualEffect *YTKACEGlassEffectForStyle(NSInteger style) {
    // Every style builds its own effect. Reusing the effect captured from a
    // system sheet let one style leak into another (Frost could end up with the
    // glass borrowed for Clear or Dark), so the styles stay independent.
    Class effectClass = NSClassFromString(@"UIGlassEffect");
    if (effectClass == Nil) return nil;
    SEL styleSelector = NSSelectorFromString(@"effectWithStyle:");
    // Clear keeps the panel glass it had before the slider existed: the
    // regular UIGlassEffect with the frosted material, which is the look the
    // user wants on sheets, toasts, popups and Share. Custom is built from the
    // same Clear glass and the slider only adds its tint.
    NSInteger effectStyle = 0;
    UIVisualEffect *effect = [effectClass respondsToSelector:styleSelector]
        ? ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, effectStyle)
        : [effectClass new];
    if (effect == nil && effectStyle != 0 && [effectClass respondsToSelector:styleSelector]) {
        effect = ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, 0);
    }
    // Dark glass and the top end of Custom are the same glass with a black
    // tint, so every surface gets the same tone instead of a separate scrim.
    CGFloat tintAlpha = 0.0;
    if (style == 2) tintAlpha = 0.45;
    else if (style == 3) tintAlpha = YTKACECustomTintAlpha();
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

extern "C" UIVisualEffect *YTKACEGlassEffect(void) {
    return YTKACEGlassEffectForStyle(YTKACEPlayerGlassStyle());
}

extern "C" CGFloat YTKACEGlassMaterialAlpha(void) {
    const NSInteger style = YTKACEPlayerGlassStyle();
    // Frost, Clear and Custom share the frosted material from before the
    // slider. Dark is the tinted glass without material.
    if (style == 0 || style == 1 || style == 3) return 1.0;
    return 0.0;
}

// Player buttons, rows, bars and the other controls keep Apple's true Clear
// glass for the Clear style; only panels, toasts, popups and sheets use the
// frosted panel look above.
extern "C" UIVisualEffect *YTKACEPlayerControlGlassEffect(void) {
    const NSInteger style = YTKACEPlayerGlassStyle();
    Class effectClass = NSClassFromString(@"UIGlassEffect");
    if (effectClass == Nil) return nil;
    SEL styleSelector = NSSelectorFromString(@"effectWithStyle:");
    // Dark shares Clear's base glass and only adds the black tint, so the
    // player buttons, timestamps, fullscreen and the fullscreen side bar show
    // the same liquid glass as the bars instead of disappearing on dark video.
    NSInteger effectStyle = 0;
    if (style != 0) effectStyle = 1;
    UIVisualEffect *effect = [effectClass respondsToSelector:styleSelector]
        ? ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, effectStyle)
        : [effectClass new];
    if (effect == nil && effectStyle != 0 && [effectClass respondsToSelector:styleSelector]) {
        effect = ((id (*)(id, SEL, NSInteger))objc_msgSend)(effectClass, styleSelector, 0);
    }
    CGFloat tintAlpha = 0.0;
    if (style == 2) tintAlpha = 0.45;
    else if (style == 3) tintAlpha = YTKACECustomTintAlpha();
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

extern "C" BOOL YTKACEGlassWantsMaterial(void) {
    return YTKACEGlassMaterialAlpha() > 0.0;
}

extern "C" UIVisualEffect *YTKACESheetGlassEffect(void) {
    return YTKACEGlassEffect();
}

static void YTKACEClearShadows(UIView *view, UIView *stop) {
    for (UIView *current = view; current != nil && current != stop; current = current.superview) {
        if (current.layer.shadowOpacity > 0.0) current.layer.shadowOpacity = 0.0;
    }
}

static void YTKACEApplyPanelGlass(UIView *sheet, CGFloat fallbackRadius);
static void YTKACEAttachPressToControls(UIView *root, NSInteger depth);


#pragma mark - Native sheets for YouTube's bottom sheets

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

static const void *YTKACESheetWidthAssociation = &YTKACESheetWidthAssociation;
// YouTube's hidden sheet under one of our row sheets, once a row was picked from ours.
static const void *YTKACEPickedSheetAssociation = &YTKACEPickedSheetAssociation;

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

static IMP OriginalShadowSetFrame, OriginalShadowSetBounds;

static void YTKACEShadowSetFrame(UIView *receiver, SEL selector, CGRect frame) {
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

static void YTKACEShadowSetBounds(UIView *receiver, SEL selector, CGRect bounds) {
    NSNumber *width = [YTKACENarrowViews() objectForKey:receiver];
    if (width != nil) bounds.size.width = width.doubleValue;
    ((void (*)(id, SEL, CGRect))OriginalShadowSetBounds)(receiver, selector, bounds);
}

static void YTKACENarrowNativeSheet(UIViewController *sheet) {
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
        if (subview == glass || subview.tag == 0x59544B) continue;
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
        if (subview == glass || subview.tag == 0x59544B || subview.tag == 0x594D4154) continue;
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
        if (subview == glass || subview.tag == 0x59544B || subview.tag == 0x594D4154 ||
            subview.tag == 0x59474C53) continue;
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
static IMP OriginalViewPortBottomOffset;
static IMP OriginalSheetBottomOffset;

static BOOL YTKACESheetHasNoBottomRoom(UIView *container) {
    UIResponder *responder = container;
    while (responder != nil && ![responder isKindOfClass:UIViewController.class]) responder = responder.nextResponder;
    UIViewController *sheet = (UIViewController *)responder;
    if (sheet == nil || objc_getAssociatedObject(sheet, YTKACENativeSheetAssociation) == nil) return NO;
    CGFloat asked = [objc_getAssociatedObject(sheet, YTKACEAskedHeightAssociation) doubleValue];
    CGFloat shown = CGRectGetHeight(sheet.sheetPresentationController.presentedView.bounds);
    return asked > 1.0 && shown > 1.0 && fabs(shown - asked) < 1.0;
}

static CGFloat YTKACEViewPortBottomOffset(UIView *receiver, SEL selector) {
    if (YTKACESheetHasNoBottomRoom(receiver)) return 0.0;
    return OriginalViewPortBottomOffset != NULL ? ((CGFloat (*)(id, SEL))OriginalViewPortBottomOffset)(receiver, selector) : 0.0;
}

static CGFloat YTKACESheetBottomOffset(UIView *receiver, SEL selector) {
    if (YTKACESheetHasNoBottomRoom(receiver)) return 0.0;
    return OriginalSheetBottomOffset != NULL ? ((CGFloat (*)(id, SEL))OriginalSheetBottomOffset)(receiver, selector) : 0.0;
}

// Long lists in YouTube's sheet open part way and extend to full height on a drag. In our
// native sheet that drag is the sheet's own, so YouTube's panel stayed in its part-way spot:
// rows low in the sheet, the rest off screen, nothing to scroll (Save to playlist fills in
// after it opens, so it can grow past this). Tell YouTube it can't extend: it then fits the
// panel to the sheet and scrolls its list.
static IMP OriginalCanExtendSheet;

static BOOL YTKACECanExtendSheet(UIView *receiver, SEL selector) {
    UIResponder *responder = receiver;
    while (responder != nil && ![responder isKindOfClass:UIViewController.class]) responder = responder.nextResponder;
    if (responder != nil && objc_getAssociatedObject(responder, YTKACENativeSheetAssociation) != nil) return NO;
    return OriginalCanExtendSheet != NULL && ((BOOL (*)(id, SEL))OriginalCanExtendSheet)(receiver, selector);
}

static BOOL YTKACEMakeNativeSheet(UIViewController *sheet) {
    // iPhone landscape: iOS makes page sheets full height and they can't be swiped away; keep YouTube's.
    // The share sheet is the exception: it already goes full height from the
    // fullscreen player, and as a native sheet it gets the same glass as from
    // the watch page instead of an opaque YouTube panel.
    CGRect screen = UIScreen.mainScreen.bounds;
    if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone &&
        CGRectGetWidth(screen) > CGRectGetHeight(screen) &&
        !YTKACEControllerIsShareSheet(sheet)) return NO;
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
        if (panel == nil) return NO;
        // Even when the text isn't readable yet, a tall sheet must stay
        // YouTube's: a page sheet anchors its bottom sheet low and leaves a
        // huge blank area above the title, like Save to playlist did.
        const CGFloat screenHeight = CGRectGetHeight(UIScreen.mainScreen.bounds);
        const CGFloat panelHeight = CGRectGetHeight(panel.bounds);
        if (screenHeight > 1.0 && panelHeight > screenHeight * 0.62) {
            YTKACEDebugLog(@"sheetplaylist", @"keep tall sheet %@ %.0f/%.0f",
                           NSStringFromClass(sheet.class), panelHeight, screenHeight);
            return NO;
        }
        // Long lists (Save to playlist, Auto-translate): YouTube's sheet opens part way and
        // grows to full height as you scroll. A native sheet can't do that, so the rows sat
        // low in a full-height sheet that wouldn't scroll (and lost its glass). Keep YouTube's.
        CGFloat rows = YTKACENativeSheetHeight(sheet);
        if (rows > CGRectGetHeight(screen) * 0.6) return NO;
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
            CGFloat asked = MIN(MIN(YTKACENativeSheetHeight(strong), context.maximumDetentValue),
                                CGRectGetHeight(UIScreen.mainScreen.bounds) * 0.6);
            if (strong != nil) objc_setAssociatedObject(strong, YTKACEAskedHeightAssociation, @(asked), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return asked;
        }];
        native.detents = @[fit];

        native.prefersGrabberVisible = YES;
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
    if (controller == nil || YTKACEPlayerGlassStyle() == 0) return;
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
    if (YTKACEIsNativeSheet(controller)) YTKACECaptureSystemSheetGlass(controller);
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
        YTKACECaptureSystemSheetGlass(controller);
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
        BOOL systemGlass = YTKACEPlayerGlassStyle() == 0 &&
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
    YTKACECaptureSystemSheetGlass(controller);
    BOOL systemGlass = YTKACEPlayerGlassStyle() == 0 &&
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

static void YTKACESkinShareControllerLater(UIViewController *controller) {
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
        glass.tag = 0x59474C53;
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
    static const NSInteger scrimTag = 0x59544B;
    static const NSInteger materialTag = 0x594D4154;
    static const NSInteger frostTag = 0x59465254;
    const CGFloat materialAlpha = YTKACEGlassMaterialAlpha();
    const BOOL wantsMaterial = materialAlpha > 0.0;
    [[glass.contentView viewWithTag:frostTag] removeFromSuperview];
    [[sheet viewWithTag:scrimTag] removeFromSuperview];
    UIVisualEffectView *material = (UIVisualEffectView *)[sheet viewWithTag:materialTag];
    if (wantsMaterial) {
        if (material == nil) {
            material = [[UIVisualEffectView alloc] initWithEffect:
                [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
            material.tag = materialTag;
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
        sheet.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.34];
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
    [[sheet viewWithTag:0x594D4154] removeFromSuperview];
    [[sheet viewWithTag:0x59544B] removeFromSuperview];
    [[sheet viewWithTag:0x59544E] removeFromSuperview];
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
        if (view.tag == 0x59474C53 || view.tag == 0x594D4154 || view.tag == 0x59544E) continue;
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
    CGFloat tintAlpha = 0.0;
    if (style == 1 || style == 3) {
        UIVisualEffectView *material = [[UIVisualEffectView alloc] initWithEffect:
            [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]];
        material.tag = 0x594D4154;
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
    if (style == 2 || style == 3) {
        tintAlpha = style == 2 ? 0.34 : MIN(0.30, YTKACECustomTintAlpha());
        if (tintAlpha > 0.0) {
            UIView *tintView = [UIView new];
            tintView.tag = 0x59544E;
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
    }
    if (style == 2) {
        target.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.34];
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

static void YTKACEEngagementPanelLayout(UIView *receiver, SEL selector) {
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

#pragma mark - Native menus for YouTube's ⋯

// With glass menus on, YouTube's ⋯ menus open as a real iOS menu from the button: the
// system's morph, stretch and drag-to-select. The rows are YouTube's own actions, so each
// one runs YouTube's handler. Menus with anything that isn't a plain row keep YouTube's card.


// iOS's menu rows are a fixed height (shorter on iPad). While our menu is up, its row
// spacing is stretched so rows are as tall as YouTube's.
static CGFloat YTKACEMenuRowTarget;
// iOS scales row spacing by title size; undo that when we shrink the title.
static CGFloat YTKACEMenuSpacingScale = 1.0;
static IMP OriginalMenuMaxHeight;
static CGFloat YTKACEMenuMaxHeight(id r, SEL s) {
    CGFloat value = ((CGFloat (*)(id, SEL))OriginalMenuMaxHeight)(r, s);
    return YTKACEMenuRowTarget > 0.0 ? MAX(value, 2000.0) : value;
}
static IMP OriginalTopToBaseline, OriginalBaselineToBottom, OriginalTopToBaselineSub, OriginalBaselineToBottomSub;

static CGFloat YTKACEMenuRowExtra(id metrics, IMP top, IMP bottom, SEL topSel, SEL bottomSel) {
    if (YTKACEMenuRowTarget < 1.0) return 0.0;
    CGFloat natural = ((CGFloat (*)(id, SEL))top)(metrics, topSel) + ((CGFloat (*)(id, SEL))bottom)(metrics, bottomSel);
    return MAX(0.0, YTKACEMenuRowTarget - natural) * 0.5;
}

static CGFloat YTKACETopToBaseline(id r, SEL s) {
    return (YTKACEMenuRowTarget > 0.0 ? YTKACEMenuSpacingScale : 1.0) * (((CGFloat (*)(id, SEL))OriginalTopToBaseline)(r, s) +
        YTKACEMenuRowExtra(r, OriginalTopToBaseline, OriginalBaselineToBottom,
                           NSSelectorFromString(@"itemTopToFirstBaseline"), NSSelectorFromString(@"itemLastBaselineToBottom")));
}
static CGFloat YTKACEBaselineToBottom(id r, SEL s) {
    return (YTKACEMenuRowTarget > 0.0 ? YTKACEMenuSpacingScale : 1.0) * (((CGFloat (*)(id, SEL))OriginalBaselineToBottom)(r, s) +
        YTKACEMenuRowExtra(r, OriginalTopToBaseline, OriginalBaselineToBottom,
                           NSSelectorFromString(@"itemTopToFirstBaseline"), NSSelectorFromString(@"itemLastBaselineToBottom")));
}
static CGFloat YTKACETopToBaselineSub(id r, SEL s) {
    return (YTKACEMenuRowTarget > 0.0 ? YTKACEMenuSpacingScale : 1.0) * (((CGFloat (*)(id, SEL))OriginalTopToBaselineSub)(r, s) +
        YTKACEMenuRowExtra(r, OriginalTopToBaseline, OriginalBaselineToBottom,
                           NSSelectorFromString(@"itemTopToFirstBaseline"), NSSelectorFromString(@"itemLastBaselineToBottom")));
}
static CGFloat YTKACEBaselineToBottomSub(id r, SEL s) {
    return (YTKACEMenuRowTarget > 0.0 ? YTKACEMenuSpacingScale : 1.0) * (((CGFloat (*)(id, SEL))OriginalBaselineToBottomSub)(r, s) +
        YTKACEMenuRowExtra(r, OriginalTopToBaseline, OriginalBaselineToBottom,
                           NSSelectorFromString(@"itemTopToFirstBaseline"), NSSelectorFromString(@"itemLastBaselineToBottom")));
}

// YouTube's row text is a little smaller than iOS's menu text; use its font while our menu is up.
static UIFont *YTKACEMenuTitleFont;
static IMP OriginalMenuTitleFont;
static UIFont *YTKACEMenuTitleFontGetter(id r, SEL s) {
    UIFont *font = ((UIFont * (*)(id, SEL))OriginalMenuTitleFont)(r, s);
    // Keep iOS's font (it carries the text style iOS scales by); only take YouTube's size.
    if (YTKACEMenuRowTarget > 0.0 && YTKACEMenuTitleFont != nil && YTKACEMenuTitleFont.pointSize < font.pointSize) {
        return [font fontWithSize:YTKACEMenuTitleFont.pointSize];
    }
    return font;
}

static UIFont *YTKACERowFont(UIView *row) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:row];
    while (queue.count != 0) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([view isKindOfClass:UILabel.class] && !view.hidden && ((UILabel *)view).text.length != 0) return ((UILabel *)view).font;
        [queue addObjectsFromArray:view.subviews];
    }
    return nil;
}

static NSUInteger YTKACEPresentCount;
// The card a row was just picked from: its anchor and when.
static __weak UIView *YTKACEPickedSource;
static CFTimeInterval YTKACEPickTime;
static const void *YTKACENativeCardAssociation = &YTKACENativeCardAssociation;
static __weak UIView *YTKACELastMenuSource;

@interface YTKACENativeMenuButton : UIButton
@property(nonatomic, strong) UIViewController *card;
@property(nonatomic, weak) UIView *source;
@property(nonatomic) BOOL picked;
@property(nonatomic, copy) void (^pendingPick)(void);
@property(nonatomic) NSUInteger presentCountAtPick;
@property(nonatomic) CGFloat menuWidth;
@end

static BOOL YTKACEPresentNativeMenuForSheet(UIViewController *sheet, UIView *source);

@implementation YTKACENativeMenuButton
- (id)_contextMenuInteraction:(UIContextMenuInteraction *)interaction styleForMenuWithConfiguration:(id)configuration {
    struct objc_super parent = {self, UIButton.class};
    id style = ((id (*)(struct objc_super *, SEL, id, id))objc_msgSendSuper)(&parent, _cmd, interaction, configuration);
    SEL internalWidth = NSSelectorFromString(@"set_internalPreferredMenuWidth:");
    // YouTube's card width (setPreferredMenuWidth: itself is limited to Apple's apps).
    if ([style respondsToSelector:internalWidth]) {
        ((void (*)(id, SEL, CGFloat))objc_msgSend)(style, internalWidth, MAX(MAX(self.menuWidth, CGRectGetWidth(self.bounds)), 200.0));
    }
    return style;
}
- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction
       willEndForConfiguration:(UIContextMenuConfiguration *)configuration
                      animator:(id<UIContextMenuInteractionAnimating>)animator {
    [super contextMenuInteraction:interaction willEndForConfiguration:configuration animator:animator];
    __weak YTKACENativeMenuButton *weakSelf = self;
    YTKACEMenuRowTarget = 0.0;
    if (!self.picked && self.pendingPick == nil) {
        UIViewController *card = self.card;
        if (card.presentingViewController != nil && !card.isBeingDismissed) {
            [card dismissViewControllerAnimated:NO completion:nil];
        }
    }
    void (^remove)(void) = ^{
        // Closed without a pick: YouTube's hidden card goes away too.
        dispatch_async(dispatch_get_main_queue(), ^{
            YTKACENativeMenuButton *button = weakSelf;
            UIViewController *card = button.card;
            // The pick runs once the menu is gone: YouTube's row may present a new page from
            // its card, which can't happen while the menu is still on top of it.
            if (button.pendingPick != nil) {
                void (^pick)(void) = button.pendingPick;
                button.pendingPick = nil;
                button.presentCountAtPick = YTKACEPresentCount;
                pick();
                // Give YouTube a moment to open whatever the row opens.
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    YTKACENativeMenuButton *again = weakSelf;
                    UIViewController *card = again.card;
                    if (again != nil && card.presentingViewController != nil) {
                        if (again.presentCountAtPick != YTKACEPresentCount) {
                            if (!card.isBeingDismissed) [card dismissViewControllerAnimated:NO completion:nil];
                        } else if (!card.isBeingDismissed) {
                            [card.view setNeedsLayout];
                            [card.view layoutIfNeeded];
                            if (!YTKACEPresentNativeMenuForSheet(card, again.source)) card.view.alpha = 1.0;
                        }
                    }
                    again.card = nil;
                    [again removeFromSuperview];
                });
                return;
            }
            if (button != nil && card.presentingViewController != nil) {
                if (!button.picked) {
                    [card dismissViewControllerAnimated:NO completion:nil];
                } else if (button.presentCountAtPick != YTKACEPresentCount) {
                    // The pick opened a new page of its own (Quality); the hidden card is done.
                    if (!card.isBeingDismissed) [card dismissViewControllerAnimated:NO completion:nil];
                } else if (!card.isBeingDismissed) {
                    // The pick opened another page inside YouTube's card (Playback speed):
                    // show it as a menu too, or show YouTube's card if it isn't a list.
                    UIView *source = button.source;
                    [card.view setNeedsLayout];
                    [card.view layoutIfNeeded];
                    if (!YTKACEPresentNativeMenuForSheet(card, source)) card.view.alpha = 1.0;
                }
            }
            button.card = nil;
            [button removeFromSuperview];
        });
    };
    if (animator != nil) [animator addCompletion:remove];
    else remove();
}
@end

// Full-colour row images for our own sheets, by row title. YouTube turns a sheet's icons into
// templates before we read them, so these go around it (the App Icon picker's icons).
static NSDictionary<NSString *, UIImage *> *YTKACESheetRowImages;
static CFAbsoluteTime YTKACESheetRowImagesSetAt;

void YTKACESetSheetRowImages(NSDictionary<NSString *, UIImage *> *images) {
    YTKACESheetRowImages = [images copy];
    YTKACESheetRowImagesSetAt = CFAbsoluteTimeGetCurrent();
}

UIImage *YTKACESheetRowImage(NSString *title) {
    if (title.length == 0 || YTKACESheetRowImages.count == 0) return nil;
    // Only for the sheet they were set for: it builds within a moment of being shown.
    if (CFAbsoluteTimeGetCurrent() - YTKACESheetRowImagesSetAt > 3.0) return nil;
    return YTKACESheetRowImages[title];
}

static UIImage *YTKACEMenuIcon(UIImage *icon) {
    if (![icon isKindOfClass:UIImage.class] || icon.size.width <= 0.0 || icon.size.height <= 0.0) return nil;
    // Images marked full-colour (e.g. the App Icon picker's icons) keep their colours, a little bigger.
    const BOOL original = icon.renderingMode == UIImageRenderingModeAlwaysOriginal;
    const CGFloat side = original ? 28.0 : 22.0;
    CGFloat scale = MIN(side / icon.size.width, side / icon.size.height);
    CGSize size = CGSizeMake(icon.size.width * scale, icon.size.height * scale);
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size];
    UIImage *drawn = [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
        [icon drawInRect:CGRectMake(0.0, 0.0, size.width, size.height)];
    }];
    return [drawn imageWithRenderingMode:original ? UIImageRenderingModeAlwaysOriginal : UIImageRenderingModeAlwaysTemplate];
}

// YouTube's ⋯ menu still builds its card as usual (so every row and label is exactly
// YouTube's, in any language). Right before the card would show, its rows are read and
// shown as a native menu instead; picking one presses YouTube's own row.
static __weak UIView *YTKACENativeMenuSource;
static CFAbsoluteTime YTKACENativeMenuRequested;
static IMP OriginalPresentController;

// YouTube may present its card a moment after asking for the menu, so a request stays
// good for a short while instead of ending when the call returns.
void YTKACEPrepareNativeMenu(UIView *source) {
    if (source == nil || !YTKACESheetGlassEnabled()) return;
    YTKACENativeMenuSource = source;
    YTKACENativeMenuRequested = CFAbsoluteTimeGetCurrent();
}

static BOOL YTKACENativeMenuPending(void) {
    return YTKACENativeMenuSource != nil && CFAbsoluteTimeGetCurrent() - YTKACENativeMenuRequested < 1.5;
}

static void YTKACECollectButtonRows(UIView *view, NSMutableArray<UIButton *> *rows) {
    static Class rowClass, elementsRowClass, subtitledClass, dialogActionClass;
    if (dialogActionClass == Nil) dialogActionClass = NSClassFromString(@"GOODialogActionMDCButton");
    if (rowClass == Nil) rowClass = NSClassFromString(@"YTMenuItemMDCButton");
    if (elementsRowClass == Nil) elementsRowClass = NSClassFromString(@"YTMenuItemElementsMDCButton");
    if (subtitledClass == Nil) subtitledClass = NSClassFromString(@"YTSubtitledDialogActionButton");
    for (UIView *subview in view.subviews) {
        if ((rowClass != Nil && [subview isKindOfClass:rowClass]) ||
            (elementsRowClass != Nil && [subview isKindOfClass:elementsRowClass]) ||
            (subtitledClass != Nil && [subview isKindOfClass:subtitledClass]) ||
            (dialogActionClass != Nil && [subview isKindOfClass:dialogActionClass])) {
            if (!subview.hidden && subview.alpha > 0.01) [rows addObject:(UIButton *)subview];
            continue;
        }
        YTKACECollectButtonRows(subview, rows);
    }
}

// Lists built only from Texture cells (Audio Track): a run of 3+ row-height cells in one container.
static BOOL YTKACEIsCellRow(UIView *view) {
    CGSize size = view.bounds.size;
    // Plain Texture cells (Audio Track), or Texture rows wrapped in YTSpacerButton (iPad fullscreen ⋯).
    NSString *name = NSStringFromClass(view.class);
    // Wrapped rows can be taller (a title plus a line of description, like live chat's filter).
    BOOL wrapped = [name isEqualToString:@"YTSpacerButton"];
    return !view.hidden && view.alpha > 0.01 && size.height >= 30.0 && size.height <= (wrapped ? 110.0 : 64.0) &&
        size.width >= 200.0 && ([name isEqualToString:@"_ASDisplayView"] || wrapped);
}

static void YTKACECollectCellRows(UIView *root, NSMutableArray<UIButton *> *rows) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    NSUInteger visited = 0;
    while (queue.count != 0 && visited < 600) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        NSMutableArray<UIView *> *cells = [NSMutableArray array];
        BOOL wrapped = NO;
        for (UIView *subview in view.subviews) {
            if (!YTKACEIsCellRow(subview)) continue;
            [cells addObject:subview];
            if ([NSStringFromClass(subview.class) isEqualToString:@"YTSpacerButton"]) wrapped = YES;
        }
        // Wrapped rows are always menu rows (even just Report); bare cells need a run of 3.
        if (cells.count >= 3 || (wrapped && cells.count >= 1)) {
            [rows addObjectsFromArray:(NSArray *)cells];
            return;
        }
        [queue addObjectsFromArray:view.subviews];
    }
}

static BOOL YTKACEAllowCellRows;

// Top to bottom, as YouTube shows them. Cancel goes last: in a list that scrolls (Quality in
// landscape) the rows further down sit below YouTube's Cancel, which stays at the bottom.
static void YTKACESortMenuRows(NSMutableArray<UIButton *> *rows) {
    [rows sortUsingComparator:^NSComparisonResult(UIButton *a, UIButton *b) {
        CGFloat ay = [a convertPoint:CGPointZero toView:nil].y, by = [b convertPoint:CGPointZero toView:nil].y;
        return ay < by ? NSOrderedAscending : (ay > by ? NSOrderedDescending : NSOrderedSame);
    }];
    static Class cancelClass;
    if (cancelClass == Nil) cancelClass = NSClassFromString(@"GOODialogActionMDCButton");
    if (cancelClass == Nil) return;
    NSMutableArray<UIButton *> *cancels = [NSMutableArray array];
    for (UIButton *row in rows) if ([row isMemberOfClass:cancelClass]) [cancels addObject:row];
    if (cancels.count == 0 || cancels.count == rows.count) return;
    [rows removeObjectsInArray:cancels];
    [rows addObjectsFromArray:cancels];
}

static void YTKACECollectMenuRows(UIView *view, NSMutableArray<UIButton *> *rows) {
    YTKACECollectButtonRows(view, rows);
    if (!YTKACEAllowCellRows) return;
    // The fullscreen ⋯ card mixes YTKACE's moved buttons with YouTube's own wrapped rows: keep both.
    NSMutableArray<UIButton *> *cells = [NSMutableArray array];
    YTKACECollectCellRows(view, cells);
    for (UIButton *cell in cells) {
        BOOL inside = NO;
        for (UIButton *row in rows) {
            if ([cell isDescendantOfView:row] || [row isDescendantOfView:cell]) { inside = YES; break; }
        }
        if (!inside && (rows.count == 0 || [NSStringFromClass(cell.class) isEqualToString:@"YTSpacerButton"])) [rows addObject:cell];
    }
}

static id YTKACENodeForView(UIView *view) {
    if (![NSStringFromClass(view.class) hasPrefix:@"_AS"]) return nil;
    id node = nil;
    @try { node = [view valueForKey:@"asyncdisplaykit_node"]; } @catch (__unused NSException *exception) {}
    return node;
}

// While reading a row: how many icons it has (a second one is YouTube's chevron) and its title font.
static NSUInteger YTKACEReadImageCount;
static UIFont *YTKACEReadTitleFont;
static UIColor *YTKACEReadTitleColor;

static __weak id YTKACEReadSwitchNode;
static __weak id YTKACEReadTitleNode;
static __weak id YTKACEReadIconNode;

// A picture loaded from the web (an account's photo) is shown as YouTube shows it: in
// its own colours, in a circle. Tinting it like an icon turns it into a solid square.
static UIImage *YTKACEPhotoIconIfNeeded(id node, UIImage *image) {
    SEL urlSel = NSSelectorFromString(@"URL");
    NSURL *url = [node respondsToSelector:urlSel] ? ((id (*)(id, SEL))objc_msgSend)(node, urlSel) : nil;
    if (![url isKindOfClass:NSURL.class] || ![url.scheme.lowercaseString hasPrefix:@"http"]) return image;
    const CGFloat side = 28.0;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)];
    UIImage *round = [renderer imageWithActions:^(__unused UIGraphicsImageRendererContext *context) {
        CGRect frame = CGRectMake(0.0, 0.0, side, side);
        [[UIBezierPath bezierPathWithOvalInRect:frame] addClip];
        [image drawInRect:frame];
    }];
    return [round imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

static void YTKACEReadNode(id node, NSMutableArray<NSString *> *texts, UIImage **icon, NSInteger depth) {
    if (node == nil || depth > 12) return;
    if ([NSStringFromClass([node class]) isEqualToString:@"ELMAnimatedVectorNode"]) YTKACEReadSwitchNode = node;
    SEL hidden = NSSelectorFromString(@"isHidden");
    if ([node respondsToSelector:hidden] && ((BOOL (*)(id, SEL))objc_msgSend)(node, hidden)) return;
    if ([node respondsToSelector:@selector(attributedText)]) {
        id attributed = ((id (*)(id, SEL))objc_msgSend)(node, @selector(attributedText));
        NSString *text = [attributed isKindOfClass:NSAttributedString.class] ? [(NSAttributedString *)attributed string] : nil;
        text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (text.length != 0 && ![texts containsObject:text]) {
            if (texts.count == 0) YTKACEReadTitleNode = node;
            if (texts.count == 0 && [(NSAttributedString *)attributed length] != 0) {
                id font = [(NSAttributedString *)attributed attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL];
                if ([font isKindOfClass:UIFont.class]) YTKACEReadTitleFont = font;
                id color = [(NSAttributedString *)attributed attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL];
                if ([color isKindOfClass:UIColor.class]) YTKACEReadTitleColor = color;
            }
            [texts addObject:text];
        }
    }
    if ([node respondsToSelector:@selector(image)]) {
        id image = ((id (*)(id, SEL))objc_msgSend)(node, @selector(image));
        if ([image isKindOfClass:UIImage.class] && [(UIImage *)image size].width <= 40.0) {
            YTKACEReadImageCount++;
            if (*icon == nil) { *icon = YTKACEPhotoIconIfNeeded(node, image); YTKACEReadIconNode = node; }
        }
    }
    SEL subnodes = NSSelectorFromString(@"subnodes");
    if (![node respondsToSelector:subnodes]) return;
    for (id child in ((id (*)(id, SEL))objc_msgSend)(node, subnodes)) YTKACEReadNode(child, texts, icon, depth + 1);
}

// YouTube's More rows (Loop video, Ambient mode) carry an animated switch. Its on/off state
// isn't exposed, so read it from how it's drawn: an on switch is a bright track, an off one
// dark. Returns -1 when the row has no switch.
// YouTube's More rows (Loop video, Ambient mode) draw their switch as an animation, not a
// real control; take a picture of it, the way YouTube shows it, to put on our row.
static UIImage *YTKACESwitchImageOfNode(id node) {
    if (node == nil || ![node respondsToSelector:@selector(layer)]) return nil;
    CALayer *layer = ((CALayer * (*)(id, SEL))objc_msgSend)(node, @selector(layer));
    CGSize size = layer.bounds.size;
    if (size.width < 10.0 || size.height < 5.0) return nil;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [layer renderInContext:context.CGContext];
    }];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

// A row's texts (title first, then e.g. the current value) and its icon, from YouTube's
// Texture row (its text and icons are layer-only nodes, so the node tree is walked).
static void YTKACEReadMenuRow(UIButton *row, NSMutableArray<NSString *> *texts, UIImage **icon) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:row];
    NSUInteger visited = 0;
    while (queue.count != 0 && visited < 60) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        id node = YTKACENodeForView(view);
        if (node != nil) {
            YTKACEReadNode(node, texts, icon, 0);
            return;
        }
        [queue addObjectsFromArray:view.subviews];
    }
}

static BOOL YTKACERunRowTap(UIView *view) {
    for (UIGestureRecognizer *recognizer in view.gestureRecognizers) {
        if (![recognizer isKindOfClass:UITapGestureRecognizer.class] || !recognizer.enabled) continue;
        NSArray *targets = nil;
        @try { targets = [recognizer valueForKey:@"_targets"]; } @catch (__unused NSException *exception) {}
        for (id entry in targets) {
            id target = nil;
            @try { target = [entry valueForKey:@"_target"]; } @catch (__unused NSException *exception) {}
            Ivar ivar = class_getInstanceVariable([entry class], "_action");
            SEL action = ivar != NULL ? *(SEL *)((uint8_t *)(__bridge void *)entry + ivar_getOffset(ivar)) : NULL;
            if (target == nil || action == NULL || ![target respondsToSelector:action] ||
                [NSStringFromClass([target class]) hasPrefix:@"_UI"]) continue;
            ((void (*)(id, SEL, id))objc_msgSend)(target, action, recognizer);
            return YES;
        }
    }
    for (UIView *subview in view.subviews) {
        if (YTKACERunRowTap(subview)) return YES;
    }
    return NO;
}

// YouTube's sheet keeps a YTActionSheetAction per row. Most hold an empty placeholder block
// (the row really runs from its Texture tap), but some carry a real handler, which is where
// YouTube's classic pages (Playback speed with YTKACE's faster speeds) open from.
static BOOL YTKACERowHasRealHandler(UIViewController *card, NSUInteger index) {
    NSArray *actions = nil;
    @try {
        id sheetController = [card valueForKey:@"delegate"];
        id value = [sheetController valueForKey:@"actions"];
        if ([value isKindOfClass:NSArray.class]) actions = value;
    } @catch (__unused NSException *exception) {}
    if (index >= actions.count) return NO;
    id action = actions[index];
    Ivar ivar = class_getInstanceVariable([action class], "_handler");
    id handler = ivar != NULL ? object_getIvar(action, ivar) : nil;
    return handler != nil && ![NSStringFromClass([handler class]) containsString:@"Global"];
}

static void YTKACEPressMenuRow(UIButton *row) {
    // Texture rows run from their node's tap handler; plain rows from touch up inside.
    BOOL ran = YTKACERunRowTap(row);
    if (![row isKindOfClass:UIButton.class]) {
        return;
    }
    NSMutableString *acts = [NSMutableString string];
    for (id target in row.allTargets) {
        for (UIControlEvents e = 1; e && e <= (1 << 8); e <<= 1) {
            NSArray *names = [row actionsForTarget:target forControlEvent:e];
            if (names.count) [acts appendFormat:@" %@:%lu=%@", NSStringFromClass([target class]), (unsigned long)e, [names componentsJoinedByString:@","]];
        }
    }
    if (!ran) [row sendActionsForControlEvents:UIControlEventTouchUpInside];
}

// sheet: YouTube's card, presented and hidden; its frame decides where the menu goes.
// "Title            Value ›" in one line, like YouTube's settings rows.
static NSAttributedString *YTKACETrailingTitle(NSString *title, NSString *value, UIFont *font, CGFloat width,
                                               UIImage *trailingImage) {
    UIFont *titleFont = font ?: [UIFont systemFontOfSize:16.0 weight:UIFontWeightMedium];
    UIFont *valueFont = [UIFont systemFontOfSize:titleFont.pointSize];
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    paragraph.tabStops = @[[[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentRight location:width options:@{}]];
    paragraph.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableAttributedString *result = [[NSMutableAttributedString alloc] initWithString:title ?: @""
        attributes:@{NSFontAttributeName: titleFont, NSParagraphStyleAttributeName: paragraph}];
    NSDictionary *valueAttributes = @{NSFontAttributeName: valueFont, NSParagraphStyleAttributeName: paragraph,
                                      NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.7]};
    [result appendAttributedString:[[NSAttributedString alloc] initWithString:@"\t" attributes:valueAttributes]];
    if (value.length != 0) {
        // Leave a gap after the title and room for the chevron; cut long values short.
        CGFloat titleWidth = ceil([title ?: @"" sizeWithAttributes:@{NSFontAttributeName: titleFont}].width);
        CGFloat room = width - titleWidth - 24.0 - titleFont.pointSize;
        NSString *shown = value;
        while (shown.length > 1 && [[shown stringByAppendingString:@" "] sizeWithAttributes:@{NSFontAttributeName: valueFont}].width > room) {
            shown = [[shown substringToIndex:shown.length - 2] stringByAppendingString:@"…"];
            if ([shown hasSuffix:@"……"]) shown = [shown substringToIndex:shown.length - 1];
        }
        [result appendAttributedString:[[NSAttributedString alloc] initWithString:[shown stringByAppendingString:@" "]
                                                                         attributes:valueAttributes]];
    }
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:titleFont.pointSize * 0.8
                                                                                         weight:UIImageSymbolWeightSemibold];
    UIImage *chevron = trailingImage ?: [[UIImage systemImageNamed:@"chevron.right" withConfiguration:config]
        imageWithTintColor:[UIColor colorWithWhite:1.0 alpha:0.7] renderingMode:UIImageRenderingModeAlwaysOriginal];
    if (chevron != nil) {
        NSTextAttachment *attachment = [NSTextAttachment textAttachmentWithImage:chevron];
        if (trailingImage != nil) {
            // Sit the switch on the text's middle.
            CGFloat y = (titleFont.capHeight - trailingImage.size.height) * 0.5;
            attachment.bounds = CGRectMake(0, y, trailingImage.size.width, trailingImage.size.height);
        }
        NSMutableAttributedString *mark = [[NSAttributedString attributedStringWithAttachment:attachment] mutableCopy];
        [mark addAttributes:@{NSParagraphStyleAttributeName: paragraph} range:NSMakeRange(0, mark.length)];
        [result appendAttributedString:mark];
    }
    return result;
}

static const void *YTKACEActionPickAssociation = &YTKACEActionPickAssociation;
static const void *YTKACEActionIconAssociation = &YTKACEActionIconAssociation;
static const void *YTKACEActionTextsAssociation = &YTKACEActionTextsAssociation;
static const void *YTKACEActionSwitchAssociation = &YTKACEActionSwitchAssociation;
static const void *YTKACEActionTrailingAssociation = &YTKACEActionTrailingAssociation;
static const void *YTKACEActionHeightAssociation = &YTKACEActionHeightAssociation;
static const void *YTKACEActionTrailingImageAssociation = &YTKACEActionTrailingImageAssociation;
static const void *YTKACEActionHighlightAssociation = &YTKACEActionHighlightAssociation;
static const void *YTKACEActionKindAssociation = &YTKACEActionKindAssociation;

// YouTube's rows as menu actions: titles, values, icons, checks, switches. Picking one presses
// the live row in YouTube's (hidden) card or sheet.
// Where YouTube draws something in a row, in window points (Texture nodes are layer-only).
static CGFloat YTKACELayerWindowX(CALayer *layer, UIView *row, BOOL center) {
    UIWindow *window = row.window;
    if (layer == nil || window == nil) return -1.0;
    CGRect r = [layer convertRect:layer.bounds toLayer:window.layer];
    // Measured from YouTube's sheet's own left edge, so it holds for any sheet width/position.
    CGRect container = window.bounds;
    for (UIView *view = row; view != nil; view = view.superview) {
        if ([NSStringFromClass(view.class) isEqualToString:@"YTSheetContainerView"]) {
            container = [view convertRect:view.bounds toView:nil];
            break;
        }
    }
    // Right-to-left: measured from the right edge, so it maps onto leading constraints.
    if (row.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft) {
        return CGRectGetMaxX(container) - (center ? CGRectGetMidX(r) : CGRectGetMaxX(r));
    }
    return (center ? CGRectGetMidX(r) : CGRectGetMinX(r)) - CGRectGetMinX(container);
}

static CGFloat YTKACESheetRightGap(UIView *view, UIView *edge) {
    if (view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft) {
        // Right-to-left: the trailing gap is on the left.
        CGFloat left = CGRectGetMinX([view convertRect:view.bounds toView:nil]);
        if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone &&
            CGRectGetHeight(UIScreen.mainScreen.bounds) > CGRectGetWidth(UIScreen.mainScreen.bounds)) return left;
        return left - CGRectGetMinX([edge convertRect:edge.bounds toView:nil]);
    }
    CGFloat right = CGRectGetMaxX([view convertRect:view.bounds toView:nil]);
    // iPhone: our sheet spans the screen, so measure from the screen's edge.
    if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPhone &&
        CGRectGetHeight(UIScreen.mainScreen.bounds) > CGRectGetWidth(UIScreen.mainScreen.bounds)) {
        return CGRectGetWidth(UIScreen.mainScreen.bounds) - right;
    }
    // iPad: from YouTube's sheet's right edge (its rows can be narrower than the sheet).
    return CGRectGetMaxX([edge convertRect:edge.bounds toView:nil]) - right;
}

static const void *YTKACEActionIconXAssociation = &YTKACEActionIconXAssociation;
static const void *YTKACEActionTitleXAssociation = &YTKACEActionTitleXAssociation;
static const void *YTKACEActionFontAssociation = &YTKACEActionFontAssociation;
static const void *YTKACEActionTrailingGapAssociation = &YTKACEActionTrailingGapAssociation;
static const void *YTKACEActionDividerAssociation = &YTKACEActionDividerAssociation;
static const void *YTKACEActionDimAssociation = &YTKACEActionDimAssociation;

// A wrapped row YouTube draws lighter than the rest: the current choice (comments' Top / Newest).
static BOOL YTKACERowLit(UIView *row) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:row];
    NSUInteger visited = 0;
    while (queue.count != 0 && visited < 40) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        CGFloat white = 0.0, alpha = 0.0;
        if (view.backgroundColor != nil) [view.backgroundColor getWhite:&white alpha:&alpha];
        else if (view.layer.backgroundColor != NULL) alpha = CGColorGetAlpha(view.layer.backgroundColor);
        if (alpha > 0.05 &&
            CGRectGetWidth(view.bounds) >= CGRectGetWidth(row.bounds) * 0.8 &&
            CGRectGetHeight(view.bounds) >= CGRectGetHeight(row.bounds) * 0.6) return YES;
        [queue addObjectsFromArray:view.subviews];
    }
    return NO;
}

static const void *YTKACEActionLitAssociation = &YTKACEActionLitAssociation;

static NSArray<UIAction *> *YTKACEMenuActionsForRows(UIViewController *sheet, NSArray<UIButton *> *rows,
                                                      CGFloat menuTextWidth, void (^willPick)(void)) {
    NSMutableArray<UIAction *> *elements = [NSMutableArray array];
    // Picker rows (Quality) all carry an image; the current one's (the check) is the odd one out.
    NSCountedSet *rowImages = [NSCountedSet set];
    static Class subtitledRowClass;
    if (subtitledRowClass == Nil) subtitledRowClass = NSClassFromString(@"YTSubtitledDialogActionButton");
    NSUInteger subtitledRows = 0, subtitledWithImage = 0;
    for (UIButton *row in rows) {
        // Only picker rows: Cancel's own icon would make the check impossible to spot.
        if (subtitledRowClass != Nil && [row isKindOfClass:subtitledRowClass] && row.currentTitle.length != 0) {
            subtitledRows++;
            if (row.currentImage != nil) subtitledWithImage++;
        }
        if (subtitledRowClass != Nil && [row isKindOfClass:subtitledRowClass] && row.currentImage != nil) {
            [rowImages addObject:row.currentImage];
        }
    }
    // Rows with a second line that all carry an image (our Playback Speed "1x", Delete playlist) show it
    // as their icon. A picker's image is only its check (sleep timer) or a check among blanks (Quality).
    const BOOL subtitledIcons = subtitledRows > 0 && subtitledWithImage == subtitledRows &&
        !(rowImages.count == 2 && rows.count > 2);
    // The title label's width in iOS's menu (its leading icon column and trailing margin taken off).
    __weak UIViewController *weakCard = sheet;
    NSUInteger rowIndex = 0;
    CGFloat dividerBefore = 0.0;  // YouTube splits groups with a short empty row (More page).
    // Exactly one lighter wrapped row marks YouTube's current choice; ours gets the same highlight.
    NSMutableArray<UIButton *> *litRows = [NSMutableArray array];
    for (UIButton *row in rows) {
        NSString *rowKind = NSStringFromClass(row.class);
        if (([rowKind isEqualToString:@"YTSpacerButton"] || [rowKind isEqualToString:@"YTSubtitledDialogActionButton"]) &&
            YTKACERowLit(row)) [litRows addObject:row];
    }
    UIButton *litRow = litRows.count == 1 && rows.count > 1 ? litRows.firstObject : nil;
    for (UIButton *row in rows) {
        const NSUInteger index = rowIndex++;
        NSMutableArray<NSString *> *texts = [NSMutableArray array];
        UIImage *image = nil;
        BOOL checked = NO;
        BOOL trailing = NO;
        UIImage *switchImage = nil;
        UIImage *trailingImage = nil;
        CGFloat trailingGap = -1.0;
        // iPad's sheet has a container; iPhone's spans the window.
        UIView *sheetEdge = YTKACEFindViewOfClass(sheet.view, @"YTSheetContainerView");
        if (sheetEdge == nil) {
            sheetEdge = row;
            while (sheetEdge.superview != nil) sheetEdge = sheetEdge.superview;
        }
        UIColor *highlight = nil;
        UIFont *rowFont = nil;
        if ([NSStringFromClass(row.class) isEqualToString:@"YTSubtitledDialogActionButton"] && row.currentTitle.length != 0) {
            // Picker rows (Quality): a title, maybe a subtitle, and a check on the current one.
            [texts addObject:row.currentTitle];
            NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithArray:row.subviews];
            while (queue.count != 0) {
                UIView *subview = queue.firstObject;
                [queue removeObjectAtIndex:0];
                if (subview.hidden || subview.alpha <= 0.01) continue;
                if ([subview isKindOfClass:UILabel.class] && subview != row.titleLabel &&
                    ((UILabel *)subview).text.length != 0 && ![texts containsObject:((UILabel *)subview).text]) {
                    [texts addObject:((UILabel *)subview).text];
                }
                [queue addObjectsFromArray:subview.subviews];
            }
            checked = rows.count > 2 && row.currentImage != nil && [rowImages countForObject:row.currentImage] == 1 &&
                rowImages.count == 2;
            if (subtitledIcons && !checked) image = row.currentImage ?: row.imageView.image;
            // Some picker rows (YTKACE's sleep timer) mark the current one with a lighter row and a
            // check on the right instead.
            for (UIView *subview in row.subviews) {
                if (subview != row.imageView && [subview isKindOfClass:UIImageView.class] && !subview.hidden &&
                    ((UIImageView *)subview).image != nil && CGRectGetMinX(subview.frame) > CGRectGetWidth(row.bounds) * 0.5) {
                    trailingImage = ((UIImageView *)subview).image;
                    trailingGap = YTKACESheetRightGap(subview, sheetEdge);
                }
            }
            CGFloat highlightAlpha = 0.0;
            [row.backgroundColor getWhite:NULL alpha:&highlightAlpha];
            if (highlightAlpha > 0.01) highlight = row.backgroundColor;
        } else if (([NSStringFromClass(row.class) isEqualToString:@"YTMenuItemMDCButton"] ||
                    [NSStringFromClass(row.class) isEqualToString:@"GOODialogActionMDCButton"]) && row.currentTitle.length != 0) {
            [texts addObject:row.currentTitle];
            image = row.currentImage ?: row.imageView.image;
            // A second icon on the right (the download sheet's chevrons).
            for (UIView *subview in row.subviews) {
                if (subview != row.imageView && [subview isKindOfClass:UIImageView.class] && ((UIImageView *)subview).image != nil &&
                    CGRectGetMinX(subview.frame) > CGRectGetWidth(row.bounds) * 0.5) {
                    trailingImage = ((UIImageView *)subview).image;
                    trailingGap = YTKACESheetRightGap(subview, sheetEdge);
                }
            }
        } else {
            YTKACEReadImageCount = 0;
            YTKACEReadTitleFont = nil;
            YTKACEReadTitleColor = nil;
            YTKACEReadSwitchNode = nil;
            YTKACEReadTitleNode = nil;
            YTKACEReadIconNode = nil;
            YTKACEReadMenuRow(row, texts, &image);
            // YouTube's settings rows: title on the left, the current value and a chevron on the right.
            if (![row isKindOfClass:UIButton.class]) {
                // Cell lists: only the current choice carries an icon (its check).
                checked = YTKACEReadImageCount > 0;
                image = nil;
            } else {
                switchImage = YTKACESwitchImageOfNode(YTKACEReadSwitchNode);
                // A second text is a value on the right (with a chevron, on a one-line row), or a line of
                // description under the title (a taller row with just its icon, like live chat's filter).
                BOOL describedRow = texts.count > 1 && YTKACEReadImageCount <= 1 && CGRectGetHeight(row.bounds) >= 56.0;
                if (switchImage != nil || (texts.count > 1 && !describedRow) || YTKACEReadImageCount > 1) trailing = YES;
                rowFont = YTKACEReadTitleFont;
            }
        }
        // A row YouTube keeps hidden (e.g. Audio Track on videos with one track) has no text.
        if (texts.count == 0) {
            CGFloat gapHeight = CGRectGetHeight(row.bounds);
            if (gapHeight >= 2.0 && gapHeight < 20.0) dividerBefore = gapHeight;
            continue;
        }
        UIColor *titleColor = [row isKindOfClass:UIButton.class] && image != nil ? YTKACEReadTitleColor : nil;
        void (^handler)(UIAction *) = ^(__unused UIAction *action) {
            if (willPick != nil) willPick();
            void (^pickNow)(void) = ^{
            // YouTube rebuilds its row buttons after the card first draws, so find the row
            // again in the live card.
            UIViewController *card = weakCard;
            NSMutableArray<UIButton *> *live = [NSMutableArray array];
            YTKACEAllowCellRows = YES;
            YTKACECollectMenuRows(card.view, live);
            YTKACEAllowCellRows = NO;
            YTKACESortMenuRows(live);
            SEL sourceGetter = NSSelectorFromString(@"sourceView");
            YTKACEPickedSource = [card respondsToSelector:sourceGetter] ? ((id (*)(id, SEL))objc_msgSend)(card, sourceGetter) : nil;
            YTKACEPickTime = CACurrentMediaTime();
            if (index < live.count) {
                UIButton *liveRow = live[index];
                // A YTSpacerButton only wraps a Texture row; its own touch does nothing, so tap the row.
                BOOL wrapper = [NSStringFromClass(liveRow.class) isEqualToString:@"YTSpacerButton"];
                if (!wrapper && [liveRow isKindOfClass:UIButton.class] && YTKACERowHasRealHandler(card, index)) {
                    [liveRow sendActionsForControlEvents:UIControlEventTouchUpInside];
                } else {
                    YTKACEPressMenuRow(liveRow);
                }
            }
            };
            pickNow();
        };
        UIImage *colored = YTKACESheetRowImage(texts.firstObject);
        if (colored != nil) image = colored;
        UIAction *item = [UIAction actionWithTitle:texts.firstObject image:YTKACEMenuIcon(image) identifier:nil
                                           handler:handler];
        objc_setAssociatedObject(item, YTKACEActionPickAssociation, handler, OBJC_ASSOCIATION_COPY_NONATOMIC);
        objc_setAssociatedObject(item, YTKACEActionIconAssociation, image, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(item, YTKACEActionTextsAssociation, texts, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(item, YTKACEActionHeightAssociation, @(CGRectGetHeight(row.bounds)), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(item, YTKACEActionKindAssociation, NSStringFromClass(row.class), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CGFloat iconX = -1.0, titleX = -1.0;
        if ([row isKindOfClass:UIButton.class] && (row.currentTitle.length != 0)) {
            if (row.imageView.image != nil) iconX = YTKACELayerWindowX(row.imageView.layer, row, YES);
            titleX = YTKACELayerWindowX(row.titleLabel.layer, row, NO);
        } else {
            id titleNode = YTKACEReadTitleNode, iconNode = YTKACEReadIconNode;
            if ([iconNode respondsToSelector:@selector(layer)]) iconX = YTKACELayerWindowX(((CALayer * (*)(id, SEL))objc_msgSend)(iconNode, @selector(layer)), row, YES);
            if ([titleNode respondsToSelector:@selector(layer)]) titleX = YTKACELayerWindowX(((CALayer * (*)(id, SEL))objc_msgSend)(titleNode, @selector(layer)), row, NO);
        }
        UIFont *titleFont = rowFont;
        if (titleFont == nil && [row isKindOfClass:UIButton.class]) titleFont = row.titleLabel.font;
        if (titleFont == nil) titleFont = YTKACEReadTitleFont;
        if (titleFont != nil) objc_setAssociatedObject(item, YTKACEActionFontAssociation, titleFont, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (dividerBefore > 0.0) objc_setAssociatedObject(item, YTKACEActionDividerAssociation, @(dividerBefore), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        dividerBefore = 0.0;
        // A grayed-out row (Stable volume when it can't be used): keep YouTube's dimming.
        // A title's strength is how far it stands from the background: white in dark mode,
        // black in light mode, so a normal light-mode title isn't taken for a dimmed one.
        CGFloat titleWhite = 1.0, titleAlpha = 1.0;
        if (titleColor != nil && [titleColor getWhite:&titleWhite alpha:&titleAlpha]) {
            BOOL light = row.traitCollection.userInterfaceStyle == UIUserInterfaceStyleLight;
            CGFloat strength = (light ? 1.0 - titleWhite : titleWhite) * titleAlpha;
            if (strength < 0.7) {
                objc_setAssociatedObject(item, YTKACEActionDimAssociation, @(MAX(0.3, strength)), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
        if (iconX >= 0.0) objc_setAssociatedObject(item, YTKACEActionIconXAssociation, @(iconX), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (titleX >= 0.0) objc_setAssociatedObject(item, YTKACEActionTitleXAssociation, @(titleX), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (highlight != nil) objc_setAssociatedObject(item, YTKACEActionHighlightAssociation, highlight, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (trailingImage != nil) objc_setAssociatedObject(item, YTKACEActionTrailingImageAssociation, trailingImage, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (trailingGap >= 0.0) objc_setAssociatedObject(item, YTKACEActionTrailingGapAssociation, @(trailingGap), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (switchImage != nil) objc_setAssociatedObject(item, YTKACEActionSwitchAssociation, switchImage, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (trailing) objc_setAssociatedObject(item, YTKACEActionTrailingAssociation, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        SEL setAttributed = NSSelectorFromString(@"setAttributedTitle:");
        if (trailing && [item respondsToSelector:setAttributed]) {
            ((void (*)(id, SEL, id))objc_msgSend)(item, setAttributed,
                YTKACETrailingTitle(texts.firstObject, texts.count > 1 ? texts[1] : nil, rowFont, menuTextWidth, switchImage));
        } else if (texts.count > 1) {
            item.subtitle = texts[1];
        }
        if (checked) item.state = UIMenuElementStateOn;
        if (row == litRow) objc_setAssociatedObject(item, YTKACEActionLitAssociation, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [elements addObject:item];
    }
    return elements;
}

// A header's texts, splitting one string where its styling changes (live chat: "@name" then the message).
static void YTKACEReadHeaderTexts(id node, NSMutableArray<NSString *> *texts, NSInteger depth) {
    if (node == nil || depth > 12) return;
    if ([node respondsToSelector:@selector(attributedText)]) {
        id attributed = ((id (*)(id, SEL))objc_msgSend)(node, @selector(attributedText));
        if ([attributed isKindOfClass:NSAttributedString.class] && [(NSAttributedString *)attributed length] != 0) {
            NSAttributedString *string = attributed;
            __block NSMutableArray<NSString *> *parts = [NSMutableArray array];
            __block id lastFont = nil, lastColor = nil;
            [string enumerateAttributesInRange:NSMakeRange(0, string.length) options:0
                                    usingBlock:^(NSDictionary *attributes, NSRange range, __unused BOOL *stop) {
                NSString *piece = [string.string substringWithRange:range];
                id font = attributes[NSFontAttributeName], color = attributes[NSForegroundColorAttributeName];
                BOOL same = parts.count != 0 && [font isEqual:lastFont] && [color isEqual:lastColor];
                if (same) parts[parts.count - 1] = [parts.lastObject stringByAppendingString:piece];
                else [parts addObject:piece];
                lastFont = font;
                lastColor = color;
            }];
            for (NSString *part in parts) {
                NSString *trimmed = [part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                if (trimmed.length != 0 && ![texts containsObject:trimmed]) [texts addObject:trimmed];
            }
        }
    }
    SEL subnodes = NSSelectorFromString(@"subnodes");
    if (![node respondsToSelector:subnodes]) return;
    for (id child in ((id (*)(id, SEL))objc_msgSend)(node, subnodes)) YTKACEReadHeaderTexts(child, texts, depth + 1);
}

static BOOL YTKACEPresentNativeMenuForSheet(UIViewController *sheet, UIView *source) {
    UIWindow *window = source.window ?: sheet.view.window;
    // The card as drawn (the controller's view has padding around it).
    UIView *drawn = YTKACEFindViewOfClass(sheet.view, @"YTContextualWrapView") ?: sheet.view;
    CGRect card = sheet.view.window != nil ? [drawn convertRect:drawn.bounds toView:nil] : CGRectNull;
    if (window == nil || source == nil || CGRectIsEmpty(card)) return NO;
    NSMutableArray<UIButton *> *rows = [NSMutableArray array];
    YTKACECollectMenuRows(sheet.view, rows);
    if (rows.count == 0) return NO;
    YTKACESortMenuRows(rows);
    YTKACENativeMenuButton *button = [YTKACENativeMenuButton buttonWithType:UIButtonTypeCustom];
    __weak YTKACENativeMenuButton *weakButton = button;
    const CGFloat menuTextWidth = CGRectGetWidth(card) - 62.0 - 36.0;
    NSArray<UIMenuElement *> *elements = YTKACEMenuActionsForRows(sheet, rows, menuTextWidth, ^{
        weakButton.picked = YES;
        weakButton.presentCountAtPick = YTKACEPresentCount;
    });
    // iOS hangs a menu under its button, so the (invisible) button is a strip along the
    // top of YouTube's card; iOS draws the menu 8pt above the button's bottom.
    // Line our first row up with YouTube's (iOS puts 8pt above the first row).
    CGFloat firstRowTop = [rows.firstObject convertRect:rows.firstObject.bounds toView:nil].origin.y;
    // YouTube's card first lays out with 24pt padding, then settles to 16pt (8pt lower).
    CGFloat lastRowBottom = CGRectGetMaxY([rows.lastObject convertRect:rows.lastObject.bounds toView:nil]);
    CGFloat settle = (CGRectGetHeight(card) - (lastRowBottom - firstRowTop) - 32.0) * 0.5;
    if (settle > 0.5 && settle < 12.0) firstRowTop += settle;
    CGFloat menuTop = firstRowTop > CGRectGetMinY(card) ? firstRowTop - 8.0 : CGRectGetMinY(card);
    CGRect strip = CGRectMake(CGRectGetMinX(card), menuTop, CGRectGetWidth(card), 8.0);
    // No room under the strip (a card near the bottom, like iPad fullscreen ⋯): iOS would open the
    // menu upward from the strip. Put the strip at the card's bottom instead so the menu ends there.
    CGFloat menuHeight = (lastRowBottom - firstRowTop) + 16.0;
    CGFloat roomBelow = CGRectGetMaxY(window.bounds) - window.safeAreaInsets.bottom - 60.0;
    // iOS also opens a menu upward when its anchor sits in the lower half of the screen.
    BOOL lowerHalf = CGRectGetMidY(strip) > CGRectGetMidY(window.bounds);
    if (menuTop + menuHeight > roomBelow || lowerHalf) {
        strip.origin.y = MIN(lastRowBottom, CGRectGetMaxY(card)) - CGRectGetHeight(strip);
    }
    button.frame = [window convertRect:strip toView:source];
    // Keep YouTube's row order even when iOS opens the menu upward.
    if (@available(iOS 16.0, *)) button.preferredMenuElementOrder = UIContextMenuConfigurationElementOrderFixed;
    if (elements.count == 0) return NO;
    // Rows with no icon in a list of rows with icons are YouTube's section headers (live chat's
    // "Message" / "Author"): show them as titled sections, like YouTube's grouped list.
    BOOL anyIcon = NO;
    for (UIMenuElement *element in elements) anyIcon |= element.image != nil;
    NSMutableArray<UIMenuElement *> *grouped = [NSMutableArray array];
    NSMutableArray<UIMenuElement *> *section = nil;
    NSString *sectionTitle = nil;
    BOOL hasHeaders = NO;
    for (UIMenuElement *element in elements) {
        NSString *kind = objc_getAssociatedObject(element, YTKACEActionKindAssociation);
        BOOL header = anyIcon && element.image == nil && element.subtitle.length == 0 &&
            [kind isEqualToString:@"YTSpacerButton"];
        if (header) {
            if (section.count != 0) {
                [grouped addObject:[UIMenu menuWithTitle:sectionTitle ?: @"" image:nil identifier:nil
                                                 options:UIMenuOptionsDisplayInline children:section]];
            }
            section = [NSMutableArray array];
            sectionTitle = element.title;
            hasHeaders = YES;
            continue;
        }
        if (section != nil) [section addObject:element];
        else [grouped addObject:element];
    }
    if (section.count != 0) {
        [grouped addObject:[UIMenu menuWithTitle:sectionTitle ?: @"" image:nil identifier:nil
                                         options:UIMenuOptionsDisplayInline children:section]];
    }
    // A grouped list starts with what it's about (live chat: the message); use it as the title.
    NSString *menuTitle = @"";
    // A card with its own title (live chat's "Chat filter") or grouped rows starts with what it's about.
    if (hasHeaders || YTKACEFindViewOfClass(drawn, @"YTActionSheetHeaderView") != nil) {
        NSMutableArray<NSString *> *above = [NSMutableArray array];
        NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:drawn];
        while (queue.count != 0) {
            UIView *view = queue.firstObject;
            [queue removeObjectAtIndex:0];
            CGRect frame = [view convertRect:view.bounds toView:nil];
            if (CGRectGetMinY(frame) >= firstRowTop - 1.0) continue;
            id node = YTKACENodeForView(view);
            if ([node respondsToSelector:@selector(attributedText)] && CGRectGetMaxY(frame) <= firstRowTop + 1.0) {
                id text = ((id (*)(id, SEL))objc_msgSend)(node, @selector(attributedText));
                NSString *string = [text isKindOfClass:NSAttributedString.class] ? [[(NSAttributedString *)text string]
                    stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
                if (string.length != 0 && ![above containsObject:string]) [above addObject:string];
            }
            [queue addObjectsFromArray:view.subviews];
        }
        // Texture often draws text without a view of its own: read the header's node tree too.
        UIView *headerView = YTKACEFindViewOfClass(drawn, @"YTActionSheetHeaderView");
        if (headerView != nil) {
            NSMutableArray<NSString *> *headerTexts = [NSMutableArray array];
            NSMutableArray<UIView *> *headerQueue = [NSMutableArray arrayWithObject:headerView];
            while (headerQueue.count != 0) {
                UIView *view = headerQueue.firstObject;
                [headerQueue removeObjectAtIndex:0];
                id node = YTKACENodeForView(view);
                if (node != nil) { YTKACEReadHeaderTexts(node, headerTexts, 0); continue; }
                [headerQueue addObjectsFromArray:view.subviews];
            }
            if (headerTexts.count != 0) [above setArray:headerTexts];
        }
        menuTitle = [above componentsJoinedByString:@"  "];
    }
    UIMenu *menu = [UIMenu menuWithTitle:menuTitle children:grouped];
    Class preferencesClass = NSClassFromString(@"UIMenuDisplayPreferences");
    SEL setPreferences = NSSelectorFromString(@"setDisplayPreferences:");
    if (preferencesClass != Nil && [menu respondsToSelector:setPreferences]) {
        id preferences = [preferencesClass new];
        SEL setLines = NSSelectorFromString(@"setMaximumNumberOfTitleLines:");
        if ([preferences respondsToSelector:setLines]) ((void (*)(id, SEL, NSInteger))objc_msgSend)(preferences, setLines, 1);
        ((void (*)(id, SEL, id))objc_msgSend)(menu, setPreferences, preferences);
    }
    button.menu = menu;
    button.showsMenuAsPrimaryAction = YES;
    // Larger text makes iOS draw taller rows, like YouTube's.
    SEL traitOverrides = NSSelectorFromString(@"traitOverrides");
    if ([button respondsToSelector:traitOverrides]) {
        id overrides = ((id (*)(id, SEL))objc_msgSend)(button, traitOverrides);
        SEL setCategory = NSSelectorFromString(@"setPreferredContentSizeCategory:");
        if ([overrides respondsToSelector:setCategory]) {
            ((void (*)(id, SEL, id))objc_msgSend)(overrides, setCategory, UIContentSizeCategoryExtraExtraLarge);
        }
    }
    button.card = sheet;
    button.source = source;
    objc_setAssociatedObject(sheet, YTKACENativeCardAssociation, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [source addSubview:button];
    UIContextMenuInteraction *interaction = button.contextMenuInteraction;
    SEL present = NSSelectorFromString(@"_presentMenuAtLocation:");
    if (interaction == nil || ![interaction respondsToSelector:present]) {
        button.card = nil;
        [button removeFromSuperview];
        return NO;
    }
    YTKACEMenuRowTarget = CGRectGetHeight(rows.firstObject.bounds);
    YTKACEMenuTitleFont = YTKACERowFont(rows.firstObject);
    // iOS keeps more room after the text than YouTube does; widen only if a title would wrap.
    CGFloat longest = 0.0;
    for (UIMenuElement *element in elements) {
        if (element.subtitle.length != 0) continue;
        longest = MAX(longest, ceil([element.title sizeWithAttributes:@{NSFontAttributeName: YTKACEMenuTitleFont ?: [UIFont systemFontOfSize:16.0]}].width));
    }
    CGFloat needed = longest + 98.0;
    // Only a little wider than YouTube's card; longer titles get cut short like YouTube's.
    button.menuWidth = needed > CGRectGetWidth(card) ? MIN(needed, CGRectGetWidth(card) + 24.0) : 0.0;
    // iOS's menu title is the body style; spacing scales with it.
    CGFloat bodySize = [UIFont preferredFontForTextStyle:UIFontTextStyleBody].pointSize;
    YTKACEMenuSpacingScale = YTKACEMenuTitleFont.pointSize > 0.0 && YTKACEMenuTitleFont.pointSize < bodySize
        ? bodySize / YTKACEMenuTitleFont.pointSize : 1.0;
    CGPoint location = CGPointMake(CGRectGetMidX(button.bounds), CGRectGetMidY(button.bounds));
    ((void (*)(id, SEL, CGPoint))objc_msgSend)(interaction, present, location);
    // YouTube's current choice is drawn lighter; light the same row in ours.
    NSString *litTitle = nil;
    for (UIMenuElement *element in elements) {
        if (objc_getAssociatedObject(element, YTKACEActionLitAssociation) != nil) litTitle = element.title;
    }
    if (litTitle.length != 0) {
        for (NSNumber *delay in @[@0.05, @0.2, @0.45]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                UIView *menuView = YTKACEFindViewOfClass(window, @"_UIContextMenuView");
                if (menuView == nil) {
                    for (UIWindow *each in window.windowScene.windows ?: @[]) {
                        menuView = YTKACEFindViewOfClass(each, @"_UIContextMenuView");
                        if (menuView != nil) break;
                    }
                }
                if (menuView == nil) return;
                NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:menuView];
                UILabel *label = nil;
                while (queue.count != 0 && label == nil) {
                    UIView *view = queue.firstObject;
                    [queue removeObjectAtIndex:0];
                    if ([view isKindOfClass:UILabel.class] && [((UILabel *)view).text isEqualToString:litTitle]) label = (UILabel *)view;
                    [queue addObjectsFromArray:view.subviews];
                }
                // The row: the label's nearest ancestor that spans most of the menu's width.
                UIView *cell = label.superview;
                while (cell != nil && cell != menuView && CGRectGetWidth(cell.bounds) < CGRectGetWidth(menuView.bounds) * 0.85) cell = cell.superview;
                if (cell == nil || cell == menuView) return;
                static const void *litKey = &litKey;
                if (objc_getAssociatedObject(cell, litKey) != nil) return;
                UIView *fill = [[UIView alloc] initWithFrame:CGRectInset(cell.bounds, 8.0, 2.0)];
                fill.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
                fill.backgroundColor = [UIColor.labelColor colorWithAlphaComponent:0.12];
                fill.layer.cornerRadius = MIN(16.0, CGRectGetHeight(fill.bounds) * 0.5);
                fill.layer.cornerCurve = kCACornerCurveContinuous;
                fill.userInteractionEnabled = NO;
                [cell insertSubview:fill atIndex:0];
                objc_setAssociatedObject(cell, litKey, fill, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            });
        }
    }
    // iOS ignores a new menu while the last one is still closing. Check it showed up; retry
    // once, else show YouTube's card rather than leave it hidden.
    __weak UIViewController *weakSheet = sheet;
    __block NSInteger tries = 0;
    __block void (^verify)(void);
    void (^check)(void) = ^{
        UIViewController *card = weakSheet;
        YTKACENativeMenuButton *strong = weakButton;
        if (card == nil || strong == nil || strong.picked) return;
        if ([NSStringFromClass(card.presentedViewController.class) hasPrefix:@"_UIContextMenu"]) return;
        // iOS may present the menu from another controller (Shorts' comments): any menu on screen counts.
        for (UIWindow *each in strong.window.windowScene.windows ?: @[]) {
            UIView *shown = YTKACEFindViewOfClass(each, @"_UIContextMenuView");
            if (shown != nil && shown.window != nil && CGRectGetWidth(shown.bounds) > 40.0) return;
        }
        if (++tries <= 2) {
            ((void (*)(id, SEL, CGPoint))objc_msgSend)(strong.contextMenuInteraction, present, location);
            verify();
            return;
        }
        strong.card = nil;
        [strong removeFromSuperview];
        card.view.alpha = 1.0;
        card.popoverPresentationController.presentedView.alpha = 1.0;
        card.popoverPresentationController.containerView.alpha = 1.0;
    };
    verify = ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), check);
    };
    verify();
    return YES;
}

// Debug timing: when the last touch lifted, so presents can be timed against it.
static CFTimeInterval YTKACELastTouchUp;
static IMP OriginalSendEvent;
// Debug: what a tap landed on, and what's presented on top right now (a sheet left behind
// would show up here and explain a button that stops responding).
static void YTKACELogTap(UIWindow *window, UITouch *touch) {
    if (!YTKACESheetGlassEnabled()) return;
    UIView *hit = touch.view;
    NSString *identifier = nil;
    for (UIView *view = hit; view != nil && identifier.length == 0; view = view.superview) identifier = view.accessibilityIdentifier;
    NSMutableArray<NSString *> *chain = [NSMutableArray array];
    for (UIViewController *top = window.rootViewController.presentedViewController; top != nil; top = top.presentedViewController) {
        [chain addObject:[NSString stringWithFormat:@"%@%@%@", NSStringFromClass(top.class),
            top.isBeingDismissed ? @"(closing)" : @"", top.view.window == nil ? @"(offscreen)" : @""]];
    }
}

static void YTKACESendEvent(UIWindow *app, SEL selector, UIEvent *event) {
    if (event.type == UIEventTypeTouches) {
        for (UITouch *touch in event.allTouches) {
            if (touch.phase == UITouchPhaseEnded) YTKACELogTap(app, touch);
            if (touch.phase == UITouchPhaseEnded || touch.phase == UITouchPhaseCancelled) YTKACELastTouchUp = CACurrentMediaTime();
        }
    }
    ((void (*)(id, SEL, id))OriginalSendEvent)(app, selector, event);
}

// A popover's frame: iOS's own, or YouTube's GOOPopoverView (black, with the arrow) wrapped
// around the content. Fade every layer between the content and iOS's container.
static void YTKACESetPopoverFrameAlpha(UIViewController *popover, CGFloat alpha) {
    UIView *content = popover.popoverPresentationController.presentedView ?: popover.view;
    for (UIView *view = content; view != nil; view = view.superview) {
        if ([NSStringFromClass(view.class) isEqualToString:@"UITransitionView"] || [view isKindOfClass:UIWindow.class]) break;
        view.alpha = alpha;
    }
}

#pragma mark - Our own sheet for YouTube's bottom sheets (iPhone)

// A plain iOS sheet with YouTube's rows rebuilt as native rows, so it moves and stretches like
// any iOS sheet. YouTube's sheet stays up hidden underneath; picking a row presses its row.
@interface YTKACERowSheetController : UIViewController
@property(nonatomic, strong) UIViewController *youtubeSheet;
@property(nonatomic, copy) NSArray<UIAction *> *actions;
@property(nonatomic, copy) NSString *headerTitle;
@property(nonatomic, copy) NSString *headerSubtitle;
@property(nonatomic) BOOL picked;
@property(nonatomic, strong) UIStackView *stack;
@property(nonatomic) CGRect sheetFrameGuess;
@property(nonatomic) BOOL headerLine;
@property(nonatomic) CGFloat fitWidth;
@property(nonatomic) CGFloat headerX;
@property(nonatomic, strong) UIView *pinnedHeader;
@property(nonatomic) BOOL scrolledToTop;
@property(nonatomic) BOOL ownSheet;
@end

@implementation YTKACERowSheetController
- (UIView *)rowForAction:(UIAction *)action index:(NSUInteger)index {
    NSArray<NSString *> *texts = objc_getAssociatedObject(action, YTKACEActionTextsAssociation);
    UIImage *switchImage = objc_getAssociatedObject(action, YTKACEActionSwitchAssociation);
    BOOL trailing = objc_getAssociatedObject(action, YTKACEActionTrailingAssociation) != nil;
    UIButton *row = [UIButton buttonWithType:UIButtonTypeCustom];
    row.tag = (NSInteger)index;
    [row addTarget:self action:@selector(rowTapped:) forControlEvents:UIControlEventTouchUpInside];
    // YouTube's own row height (picker rows are shorter than settings rows).
    NSString *kind = objc_getAssociatedObject(action, YTKACEActionKindAssociation);
    NSString *previousKind = index > 0 ? objc_getAssociatedObject(self.actions[index - 1], YTKACEActionKindAssociation) : nil;
    // Our own sheets (library, player options) have no Cancel row: their last row only
    // differs in kind because the rows above it carry a second line.
    BOOL closer = index > 0 && index == self.actions.count - 1 && [kind isEqualToString:@"GOODialogActionMDCButton"] &&
        ![previousKind isEqualToString:kind] && !self.ownSheet;
    CGFloat height = [objc_getAssociatedObject(action, YTKACEActionHeightAssociation) doubleValue];
    if (height < 30.0) height = 48.0;
    if (closer) height = 48.0;
    CGFloat divider = [objc_getAssociatedObject(action, YTKACEActionDividerAssociation) doubleValue];
    [row.heightAnchor constraintEqualToConstant:height + (closer ? 16.0 : 0.0) + divider].active = YES;
    if (divider > 0.0) {
        // YouTube's group divider: a short gap with a line, inset from both sides.
        UIView *line = [UIView new];
        line.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.15];
        line.translatesAutoresizingMaskIntoConstraints = NO;
        [row addSubview:line];
        [NSLayoutConstraint activateConstraints:@[
            [line.topAnchor constraintEqualToAnchor:row.topAnchor constant:floor((divider - 1.0) / 2.0)],
            [line.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:24.0],
            [line.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-24.0],
            [line.heightAnchor constraintEqualToConstant:1.0],
        ]];
    }
    if (closer) {
        // Cancel sits under a divider, like YouTube's.
        UIView *line = [UIView new];
        line.backgroundColor = UIColor.separatorColor;
        line.translatesAutoresizingMaskIntoConstraints = NO;
        [row addSubview:line];
        [NSLayoutConstraint activateConstraints:@[
            [line.topAnchor constraintEqualToAnchor:row.topAnchor constant:8.0],
            [line.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
            [line.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
            [line.heightAnchor constraintEqualToConstant:1.0 / UIScreen.mainScreen.scale],
        ]];
    }

    UIImageView *icon = [UIImageView new];
    icon.contentMode = UIViewContentModeCenter;
    icon.tintColor = UIColor.labelColor;
    UIImage *image = action.image;
    if (image == nil && action.state == UIMenuElementStateOn) {
        image = [UIImage systemImageNamed:@"checkmark" withConfiguration:
                 [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightSemibold]];
    }
    icon.image = image.renderingMode == UIImageRenderingModeAlwaysOriginal
        ? image : [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    [icon.widthAnchor constraintEqualToConstant:24.0].active = YES;
    [icon.heightAnchor constraintEqualToConstant:24.0].active = YES;

    UILabel *title = [UILabel new];
    title.text = texts.firstObject ?: action.title;
    UIFont *youtubeFont = objc_getAssociatedObject(action, YTKACEActionFontAssociation);
    title.font = youtubeFont ?: [UIFont systemFontOfSize:16.0 weight:trailing ? UIFontWeightMedium : UIFontWeightRegular];
    title.textColor = UIColor.labelColor;
    [title setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    UIView *titleBlock = title;
    if (!trailing && texts.count > 1) {
        // Picker rows (Quality): a second line under the title.
        UILabel *subtitle = [UILabel new];
        subtitle.text = texts[1];
        subtitle.font = [UIFont systemFontOfSize:13.0];
        subtitle.textColor = UIColor.secondaryLabelColor;
        UIStackView *lines = [[UIStackView alloc] initWithArrangedSubviews:@[title, subtitle]];
        lines.axis = UILayoutConstraintAxisVertical;
        lines.spacing = 2.0;
        titleBlock = lines;
    }
    NSMutableArray<UIView *> *parts = [NSMutableArray arrayWithObjects:icon, titleBlock, [UIView new], nil];
    UIImage *trailingImage = objc_getAssociatedObject(action, YTKACEActionTrailingImageAssociation);
    UIColor *highlight = objc_getAssociatedObject(action, YTKACEActionHighlightAssociation);
    if (highlight != nil) {
        // YouTube's highlight sits inside its own row, a little in from the sheet's edges.
        UIView *fill = [UIView new];
        fill.backgroundColor = highlight;
        fill.userInteractionEnabled = NO;
        fill.translatesAutoresizingMaskIntoConstraints = NO;
        [row insertSubview:fill atIndex:0];
        [NSLayoutConstraint activateConstraints:@[
            [fill.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:8.0],
            [fill.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-8.0],
            [fill.topAnchor constraintEqualToAnchor:row.topAnchor],
            [fill.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
        ]];
    }
    if (switchImage != nil) {
        UIImageView *toggle = [[UIImageView alloc] initWithImage:switchImage];
        // A long title (Portuguese loop row) squeezed the switch to a sliver. Like YouTube's
        // sheet, the switch keeps its size and the title wraps to a second line instead.
        [toggle.widthAnchor constraintEqualToConstant:switchImage.size.width].active = YES;
        [toggle.heightAnchor constraintEqualToConstant:switchImage.size.height].active = YES;
        [toggle setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        title.numberOfLines = 2;
        title.lineBreakMode = NSLineBreakByTruncatingTail;
        [title setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [parts addObject:toggle];
    } else if (trailingImage != nil) {
        UIImageView *end = [[UIImageView alloc] initWithImage:[trailingImage imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]];
        end.tintColor = UIColor.labelColor;
        end.contentMode = UIViewContentModeCenter;
        [end.widthAnchor constraintEqualToConstant:24.0].active = YES;
        [end.heightAnchor constraintEqualToConstant:24.0].active = YES;
        [parts addObject:end];
    } else if (trailing) {
        if (texts.count > 1) {
            UILabel *value = [UILabel new];
            value.text = texts[1];
            value.font = [UIFont systemFontOfSize:title.font.pointSize];
            value.textColor = UIColor.secondaryLabelColor;
            value.lineBreakMode = NSLineBreakByTruncatingTail;
            [value setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
            [parts addObject:value];
        }
        UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.forward" withConfiguration:
            [UIImageSymbolConfiguration configurationWithPointSize:13.0 weight:UIImageSymbolWeightSemibold]]];
        chevron.tintColor = UIColor.secondaryLabelColor;
        [parts addObject:chevron];
    }
    // Put the icon and title where YouTube does (our sheet sits 8pt in from the screen edge).
    CGFloat inset = CGRectGetMinX(self.sheetFrameGuess);
    NSNumber *iconX = objc_getAssociatedObject(action, YTKACEActionIconXAssociation);
    NSNumber *titleX = objc_getAssociatedObject(action, YTKACEActionTitleXAssociation);
    CGFloat leading = 15.0, gap = 14.0;
    // Right-to-left: YouTube's rows don't all report their direction the same way, so their
    // measured spots can't be trusted; use the default spacing.
    if (UIApplication.sharedApplication.userInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft) {
        iconX = nil;
        titleX = nil;
    }
    BOOL noIcon = icon.image == nil && iconX == nil;
    if (noIcon) {
        // No icon column at all (sleep timer): the title starts where YouTube's does.
        [parts removeObject:icon];
        leading = titleX != nil ? MAX(4.0, titleX.doubleValue - inset) : 20.0;
    } else {
        if (iconX != nil) leading = MAX(4.0, iconX.doubleValue - 12.0 - inset);
        if (titleX != nil) gap = MAX(4.0, titleX.doubleValue - inset - leading - 24.0);
    }
    // A spot measured from the wrong edge would push the title out of the row.
    if (leading > 60.0 || gap > 40.0) {
        leading = noIcon ? 20.0 : 15.0;
        gap = 14.0;
    }
    UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:parts];
    content.spacing = 16.0;
    if (!noIcon) [content setCustomSpacing:gap afterView:icon];
    content.alignment = UIStackViewAlignmentCenter;
    content.userInteractionEnabled = NO;
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:content];
    // YouTube's right margin, when its row has a right icon to measure.
    NSNumber *gapNumber = objc_getAssociatedObject(action, YTKACEActionTrailingGapAssociation);
    CGFloat trailingGap = gapNumber != nil ? gapNumber.doubleValue : 26.0;
    if (trailingGap > 60.0 || UIApplication.sharedApplication.userInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft) trailingGap = 26.0;
    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:leading],
        [content.trailingAnchor constraintEqualToAnchor:row.trailingAnchor constant:-trailingGap],
        [content.topAnchor constraintEqualToAnchor:row.topAnchor constant:(closer ? 16.0 : 0.0) + divider],
        [content.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
    ]];
    NSNumber *dim = objc_getAssociatedObject(action, YTKACEActionDimAssociation);
    if (dim != nil) content.alpha = dim.doubleValue;
    return row;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;
    UIScrollView *scroll = [UIScrollView new];
    scroll.alwaysBounceVertical = YES;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];
    UIStackView *stack = [UIStackView new];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];
    self.stack = stack;
    // The header stays put above the rows (long lists scroll under it, like YouTube's).
    UIStackView *top = [UIStackView new];
    top.axis = UILayoutConstraintAxisVertical;
    top.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:top];
    self.pinnedHeader = top;
    [NSLayoutConstraint activateConstraints:@[
        [top.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:24.0],
        [top.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [top.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:top.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        // Without a header, YouTube's own sheet has 32 above its first row (20 + its 12 grabber strip)
        // and nothing below its last; match it so the rows sit where they do with glass off.
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:self.headerTitle.length != 0 ? 0.0 : 8.0],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:self.headerTitle.length != 0 ? -8.0 : 0.0],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor],
    ]];
    if (self.headerTitle.length != 0) {
        UILabel *title = [UILabel new];
        title.text = self.headerTitle;
        title.font = [UIFont systemFontOfSize:20.0 weight:UIFontWeightBold];
        UILabel *subtitle = [UILabel new];
        subtitle.text = self.headerSubtitle;
        subtitle.font = [UIFont systemFontOfSize:14.0];
        subtitle.textColor = UIColor.secondaryLabelColor;
        subtitle.hidden = self.headerSubtitle.length == 0;
        UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[title, subtitle]];
        header.axis = UILayoutConstraintAxisVertical;
        header.spacing = 2.0;
        header.layoutMarginsRelativeArrangement = YES;
        CGFloat headerInset = self.headerX > 1.0 ? self.headerX - CGRectGetMinX(self.sheetFrameGuess) : 26.0;
        if (headerInset > 60.0 || UIApplication.sharedApplication.userInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft) headerInset = 26.0;
        header.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(4.0, headerInset, 12.0, 20.0);
        [top addArrangedSubview:header];
        if (self.headerLine) {
            UIView *line = [UIView new];
            line.backgroundColor = UIColor.separatorColor;
            [line.heightAnchor constraintEqualToConstant:1.0 / UIScreen.mainScreen.scale].active = YES;
            [top addArrangedSubview:line];
            UIView *gap = [UIView new];
            [gap.heightAnchor constraintEqualToConstant:8.0].active = YES;
            [top addArrangedSubview:gap];
        }
    }
    for (NSUInteger i = 0; i < self.actions.count; i++) [stack addArrangedSubview:[self rowForAction:self.actions[i] index:i]];
    if ([self respondsToSelector:@selector(setContentScrollView:forEdge:)]) {
        [self setContentScrollView:scroll forEdge:NSDirectionalRectEdgeAll];
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    // Always open at the first row (iOS can leave the list scrolled while the sheet sizes itself).
    if (!self.scrolledToTop && self.view.window != nil) {
        UIScrollView *scroll = (UIScrollView *)self.stack.superview;
        if ([scroll isKindOfClass:UIScrollView.class]) {
            [scroll setContentOffset:CGPointMake(0.0, -scroll.adjustedContentInset.top) animated:NO];
        }
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    YTKACECaptureSystemSheetGlass(self);
    UIScrollView *scroll = (UIScrollView *)self.stack.superview;
    if ([scroll isKindOfClass:UIScrollView.class]) [scroll setContentOffset:CGPointMake(0.0, -scroll.adjustedContentInset.top) animated:NO];
    self.scrolledToTop = YES;
}

- (CGFloat)fittedHeight {
    [self loadViewIfNeeded];
    CGFloat width = self.fitWidth > 1.0 ? self.fitWidth : CGRectGetWidth(UIScreen.mainScreen.bounds);
    CGSize size = [self.stack systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                            withHorizontalFittingPriority:UILayoutPriorityRequired
                                  verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    CGFloat header = ((UIStackView *)self.pinnedHeader).arrangedSubviews.count != 0 ?
        [self.pinnedHeader systemLayoutSizeFittingSize:CGSizeMake(width, UILayoutFittingCompressedSize.height)
                         withHorizontalFittingPriority:UILayoutPriorityRequired
                               verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height : 0.0;
    // Above the rows: 24 to the header, then the header, and 8 below the last row; without a
    // header, 24 + 8 above the first row and nothing below (see viewDidLoad).
    return size.height + header + (header > 0.0 ? 24.0 + 8.0 : 24.0 + 8.0);
}

- (void)rowTapped:(UIButton *)sender {
    NSUInteger index = (NSUInteger)sender.tag;
    if (index >= self.actions.count || self.picked) return;
    self.picked = YES;
    void (^handler)(UIAction *) = objc_getAssociatedObject(self.actions[index], YTKACEActionPickAssociation);
    UIAction *action = self.actions[index];
    UIViewController *youtube = self.youtubeSheet;
    if (youtube != nil) objc_setAssociatedObject(youtube, YTKACEPickedSheetAssociation, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self dismissViewControllerAnimated:YES completion:^{
        NSUInteger presentsBefore = YTKACEPresentCount;
        if (handler != nil) handler(action);
        // Whatever the row opens shows up on its own; if YouTube's sheet is still there and
        // opened nothing, it's done.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            // Only if the row opened nothing: closing it then would take the new page down too.
            if (YTKACEPresentCount == presentsBefore && youtube.presentingViewController != nil &&
                youtube.presentedViewController == nil && !youtube.isBeingDismissed) {
                [youtube dismissViewControllerAnimated:NO completion:nil];
            }
        });
    }];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    // Closed without a pick (dragged down, tapped outside): YouTube's hidden sheet goes too.
    if (!self.picked && self.isBeingDismissed) {
        UIViewController *youtube = self.youtubeSheet;
        if (youtube.presentingViewController != nil && !youtube.isBeingDismissed) {
            [youtube dismissViewControllerAnimated:NO completion:nil];
        }
    }
}
@end

static NSArray<UIButton *> *YTKACESortedRows(UIView *root, BOOL cells) {
    NSMutableArray<UIButton *> *rows = [NSMutableArray array];
    YTKACEAllowCellRows = cells;
    YTKACECollectMenuRows(root, rows);
    YTKACEAllowCellRows = NO;
    YTKACESortMenuRows(rows);
    return rows;
}

// Present YouTube's bottom sheet hidden, then our own sheet on top built from its rows.
// Returns NO (nothing presented) when the sheet has no rows to rebuild.
static BOOL YTKACEPresentRowSheet(UIViewController *receiver, SEL selector, UIViewController *controller, id completion) {
    if (@available(iOS 16.0, *)) {} else return NO;
    [controller loadViewIfNeeded];
    [controller.view setNeedsLayout];
    [controller.view layoutIfNeeded];
    if (YTKACEIsPlaylistSheet(controller) || YTKACEControllerHasTextInput(controller)) {
        YTKACEDebugLog(@"sheetplaylist", @"keep YouTube's sheet %@ input=%d playlist=%d",
                       NSStringFromClass(controller.class),
                       YTKACEControllerHasTextInput(controller),
                       YTKACEIsPlaylistSheet(controller));
        return NO;
    }
    if (YTKACESortedRows(controller.view, NO).count == 0) return NO;
    const BOOL ownSheet = YTKACEOwnSheetPresenting();
    controller.view.alpha = 0.0;
    __weak UIViewController *weakSheet = controller;
    void (^done)(void) = completion;
    void (^shown)(void) = ^{
        UIViewController *sheet = weakSheet;
        if (sheet == nil) return;
        UIView *container = sheet.presentationController.containerView;
        container.alpha = 0.0;
        container.userInteractionEnabled = NO;
        sheet.view.userInteractionEnabled = NO;
        // Same rows a pick looks up later (YouTube's wrapped rows too, like Report on the fullscreen ⋯),
        // so a row's index points at the same row when it's pressed.
        NSArray<UIButton *> *rows = YTKACESortedRows(sheet.view, YES);
        NSArray<UIAction *> *actions = YTKACEMenuActionsForRows(sheet, rows, CGRectGetWidth(UIScreen.mainScreen.bounds) - 98.0, nil);
        if (actions.count == 0) {
            sheet.view.alpha = 1.0;
            container.alpha = 1.0;
            container.userInteractionEnabled = YES;
            sheet.view.userInteractionEnabled = YES;
            if (done != nil) done();
            return;
        }
        YTKACERowSheetController *ours = [YTKACERowSheetController new];
        ours.youtubeSheet = sheet;
        ours.ownSheet = ownSheet;
        // Rows were measured from YouTube's sheet edge; iPad sets its own offset below.
        UIView *youtubeContainer = YTKACEFindViewOfClass(sheet.view, @"YTSheetContainerView");
        CGFloat containerX = youtubeContainer != nil ? CGRectGetMinX([youtubeContainer convertRect:youtubeContainer.bounds toView:nil]) : 0.0;
        // YTKACE's own sheets (they have a header) keep their inset with glass off too, so place their rows
        // where they really are; YouTube's sit flush when shown, so use their sheet-relative spots.
        BOOL ownSheet = YTKACEFindViewOfClass(sheet.view, @"YTActionSheetHeaderView") != nil;
        ours.sheetFrameGuess = ownSheet ? CGRectMake(-containerX, 0.0, 0.0, 0.0) : CGRectZero;
        ours.actions = actions;
        UIView *header = YTKACEFindViewOfClass(sheet.view, @"YTActionSheetHeaderView");
        NSMutableArray<NSString *> *headerTexts = [NSMutableArray array];
        NSMutableArray<UIView *> *queue = header != nil ? [NSMutableArray arrayWithObject:header] : [NSMutableArray array];
        while (queue.count != 0) {
            UIView *view = queue.firstObject;
            [queue removeObjectAtIndex:0];
            if ([view isKindOfClass:UILabel.class] && !view.hidden) {
                UILabel *label = (UILabel *)view;
                NSString *text = label.text.length != 0 ? label.text : label.attributedText.string;
                if (text.length != 0) {
                    if (headerTexts.count == 0) {
                        CGRect labelFrame = [label convertRect:label.bounds toView:nil];
                        ours.headerX = label.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft ?
                            CGRectGetWidth(UIScreen.mainScreen.bounds) - CGRectGetMaxX(labelFrame) - containerX :
                            CGRectGetMinX(labelFrame) - containerX;
                    }
                    [headerTexts addObject:text];
                }
            }
            [queue addObjectsFromArray:view.subviews];
        }
        // YouTube draws a line under some headers (download sheet) but not others (SponsorBlock).
        BOOL headerLine = NO;
        for (UIView *subview in header.subviews) {
            CGFloat alpha = 0.0;
            [subview.backgroundColor getWhite:NULL alpha:&alpha];
            if (!subview.hidden && subview.alpha > 0.01 && alpha > 0.01 && CGRectGetHeight(subview.bounds) <= 1.5 &&
                CGRectGetWidth(subview.bounds) > CGRectGetWidth(header.bounds) * 0.5) headerLine = YES;
        }
        ours.headerLine = headerLine;
        ours.headerTitle = headerTexts.firstObject;
        ours.headerSubtitle = headerTexts.count > 1 ? headerTexts[1] : nil;
        ours.modalPresentationStyle = UIModalPresentationPageSheet;
        UISheetPresentationController *native = ours.sheetPresentationController;
        __weak YTKACERowSheetController *weakOurs = ours;
        if (@available(iOS 16.0, *)) {
            native.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"ytkace.rows"
                resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
                    // Long lists stop short of full height: a full-height sheet loses its glass.
                    CGFloat fitted = [weakOurs fittedHeight];
                    CGFloat cap = context.maximumDetentValue * 0.82;
                    return fitted > cap ? cap : fitted;
                }]];
        }
        native.prefersGrabberVisible = YES;
        // Full size, not iOS 26's slightly shrunk small sheet, so rows match YouTube's.
        SEL noShrink = NSSelectorFromString(@"_setDisableSolariumInsets:");
        if ([native respondsToSelector:noShrink]) ((void (*)(id, SEL, BOOL))objc_msgSend)(native, noShrink, YES);
        CGFloat youtubeWidth = CGRectGetWidth(YTKACEFindViewOfClass(sheet.view, @"YTSheetContainerView").bounds);
        BOOL pad = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
        if (pad) {
            // Compact width makes the iPad sheet sit on the bottom edge like YouTube's, not float in the middle.
            native.overrideTraitCollection = [UITraitCollection traitCollectionWithHorizontalSizeClass:UIUserInterfaceSizeClassCompact];
            if (youtubeWidth > 1.0) {
                // Same width as YouTube's sheet (full in portrait, a centered column in landscape).
                CGFloat screenWidth = CGRectGetWidth(sheet.view.window.bounds);
                ours.sheetFrameGuess = CGRectMake((screenWidth - youtubeWidth) / 2.0 - containerX, 0.0, 0.0, 0.0);
                ours.fitWidth = youtubeWidth;
                objc_setAssociatedObject(ours, YTKACESheetWidthAssociation, @(youtubeWidth), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
        BOOL phoneLandscape = !pad && CGRectGetWidth(UIScreen.mainScreen.bounds) > CGRectGetHeight(UIScreen.mainScreen.bounds);
        if (phoneLandscape) {
            // iPhone landscape: pin the sheet to the bottom edge at YouTube's width instead of going
            // full screen, so it stays short, swipes away and stretches like a normal sheet.
            CGFloat screenWidth = CGRectGetWidth(UIScreen.mainScreen.bounds);
            UIEdgeInsets safe = sheet.view.window.safeAreaInsets;
            // Full-width YouTube sheets (the classic quality list) would run under the notch: use a
            // column the width of YouTube's other landscape sheets (the gear menu).
            CGFloat width = youtubeWidth > 1.0 && youtubeWidth < screenWidth * 0.9 ? youtubeWidth : 400.0;
            width = MIN(width, screenWidth - 2.0 * MAX(safe.left, safe.right));
            if (@available(iOS 16.0, *)) {
                native.prefersEdgeAttachedInCompactHeight = YES;
                native.widthFollowsPreferredContentSizeWhenEdgeAttached = YES;
            }
            ours.fitWidth = width;
            ours.sheetFrameGuess = CGRectZero;
            ours.preferredContentSize = CGSizeMake(width, [ours fittedHeight]);
            objc_setAssociatedObject(ours, YTKACESheetWidthAssociation, @(width), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [sheet presentViewController:ours animated:YES completion:nil];
        if ((pad && youtubeWidth > 1.0) || phoneLandscape) {
            // The sheet's view only exists once the presentation has started.
            // It can still be missing on the next pass (a busy first open), so retry a few times.
            __weak YTKACERowSheetController *weakOurs = ours;
            __block void (^narrow)(NSInteger) = nil;
            void (^attempt)(NSInteger) = ^(NSInteger tries) {
                YTKACERowSheetController *strong = weakOurs;
                if (strong == nil) return;
                if (strong.presentationController.presentedView == nil && tries > 0) {
                    void (^again)(NSInteger) = narrow;
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.03 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ again(tries - 1); });
                    return;
                }
                YTKACENarrowNativeSheet(strong);
            };
            narrow = attempt;
            dispatch_async(dispatch_get_main_queue(), ^{ attempt(10); });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ narrow = nil; });
        }
        if (done != nil) done();
    };
    ((void (*)(id, SEL, id, BOOL, id))OriginalPresentController)(receiver, selector, controller, NO, shown);
    return YES;
}

// Waits (at most 18 checks, 40 ms apart) for a card's rows to stop changing before
// it is replaced by our menu. It is an object rather than a block that schedules
// itself: copying a block that captures its own rescheduled copy in a __weak __block
// variable crashed inside _Block_object_assign when the menu was presented.
@interface YTKACEMenuSettleProbe : NSObject
@property (nonatomic, weak) UIViewController *sheet;
@property (nonatomic, copy) void (^build)(void);
@property (nonatomic, copy) NSString *lastRows;
@property (nonatomic) NSUInteger checks;
@property (nonatomic) BOOL stopped;
- (void)step;
@end

@implementation YTKACEMenuSettleProbe
- (void)step {
    if (self.stopped) return;
    UIViewController *sheet = self.sheet;
    NSMutableArray<UIButton *> *rows = [NSMutableArray array];
    if (sheet != nil) {
        YTKACEAllowCellRows = YES;
        YTKACECollectMenuRows(sheet.view, rows);
        YTKACEAllowCellRows = NO;
    }
    NSMutableString *shape = [NSMutableString string];
    // A short row after the first (the header) is a row still loading: Accounts shows
    // blank 36pt rows for a moment before the accounts fill in.
    BOOL loading = NO;
    for (UIButton *row in rows) {
        CGFloat height = CGRectGetHeight(row.bounds);
        [shape appendFormat:@"%.0f,", height];
        if (row != rows.firstObject && height < 44.0) loading = YES;
    }
    self.checks++;
    BOOL steady = self.lastRows != nil && [shape isEqualToString:self.lastRows] && !loading;
    if (sheet == nil || steady || self.checks >= 18) {
        self.stopped = YES;
        void (^build)(void) = self.build;
        self.build = nil;
        if (build != nil) build();
        return;
    }
    self.lastRows = shape;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.04 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [self step]; });
}
@end

static void YTKACEPresentController(UIViewController *receiver, SEL selector, UIViewController *controller,
                                    BOOL animated, id completion) {
    if (![NSStringFromClass(controller.class) hasPrefix:@"_UI"]) YTKACEPresentCount++;
    NSString *presentedName = NSStringFromClass(controller.class);
    BOOL shareish = [presentedName rangeOfString:@"share" options:NSCaseInsensitiveSearch].location != NSNotFound ||
        [presentedName rangeOfString:@"activity" options:NSCaseInsensitiveSearch].location != NSNotFound;
    if (YTKACESheetGlassEnabled() && shareish) {
        Class activityClass = NSClassFromString(@"UIActivityViewController");
        if (activityClass != Nil && [controller isKindOfClass:activityClass] &&
            controller.modalPresentationStyle == UIModalPresentationFullScreen) {
            // A fullscreen activity controller draws an opaque page; the native
            // share sheet is a page sheet and keeps the glass visible.
            controller.modalPresentationStyle = UIModalPresentationPageSheet;
        }
        YTKACEDownloadLog(@"share", @"present %@ modal=%ld from %@ win=%.0fx%.0f",
                       presentedName, (long)controller.modalPresentationStyle,
                       NSStringFromClass(receiver.class),
                       CGRectGetWidth(receiver.view.window.bounds),
                       CGRectGetHeight(receiver.view.window.bounds));
        YTKACESkinShareControllerLater(controller);
    } else if ([presentedName rangeOfString:@"sheet" options:NSCaseInsensitiveSearch].location != NSNotFound ||
               [presentedName rangeOfString:@"modal" options:NSCaseInsensitiveSearch].location != NSNotFound) {
        YTKACEDownloadLog(@"share", @"present %@ modal=%ld from %@ win=%.0fx%.0f",
                       presentedName, (long)controller.modalPresentationStyle,
                       NSStringFromClass(receiver.class),
                       CGRectGetWidth(receiver.view.window.bounds),
                       CGRectGetHeight(receiver.view.window.bounds));
    }

    static Class contextual, bottomSheet, popover;
    if (contextual == Nil) contextual = NSClassFromString(@"YTContextualSheetViewController");
    if (popover == Nil) popover = NSClassFromString(@"YTPopoverViewController");
    if (bottomSheet == Nil) bottomSheet = NSClassFromString(@"YTBottomSheetController");
    // iPhone (portrait): our own native sheet with YouTube's rows, so it moves and stretches like iOS's.
    if (bottomSheet != Nil && [controller isKindOfClass:bottomSheet] && YTKACESheetGlassEnabled() &&
        YTKACEPresentRowSheet(receiver, selector, controller, completion)) {
        return;
    }
    if (bottomSheet != Nil && [controller isKindOfClass:bottomSheet] && YTKACESheetGlassEnabled() &&
        YTKACEMakeNativeSheet(controller)) {
        ((void (*)(id, SEL, id, BOOL, id))OriginalPresentController)(receiver, selector, controller, animated, completion);
        // Narrow it now so the sheet rises at its final width instead of shrinking mid-way.
        YTKACENarrowNativeSheet(controller);
        return;
    }
    BOOL isPopover = popover != Nil && [controller isKindOfClass:popover];
    if (((contextual != Nil && [controller isKindOfClass:contextual]) || isPopover) && YTKACESheetGlassEnabled()) {
        // YouTube's card goes up hidden so it places itself (its spot depends on the screen,
        // the ⋯ and the tab bar) and stays alive under the menu; picking a row presses it.
        SEL sourceGetter = NSSelectorFromString(@"sourceView");
        UIView *source = YTKACENativeMenuPending() ? YTKACENativeMenuSource : nil;
        if (source == nil && [controller respondsToSelector:sourceGetter]) {
            source = ((id (*)(id, SEL))objc_msgSend)(controller, sourceGetter);
        }
        if (source == nil && isPopover) source = controller.popoverPresentationController.sourceView;
        if (source == nil && isPopover) source = YTKACELastMenuSource;
        if ([source isKindOfClass:UIView.class]) YTKACELastMenuSource = source;
        YTKACENativeMenuRequested = 0.0;
        if ([source isKindOfClass:UIView.class]) {
            [controller loadViewIfNeeded];
            [controller.view layoutIfNeeded];
            NSMutableArray<UIButton *> *earlyRows = [NSMutableArray array];
            YTKACECollectMenuRows(controller.view, earlyRows);
            // A list whose cells aren't built yet (Audio Track) has 2+ sheet actions; the speed
            // slider has one. Lists wait for their cells; everything else shows right away.
            NSUInteger sheetActions = 0;
            @try {
                id sheetController = [controller valueForKey:@"delegate"];
                id actions = [sheetController valueForKey:@"actions"];
                if ([actions isKindOfClass:NSArray.class]) sheetActions = [(NSArray *)actions count];
            } @catch (__unused NSException *exception) {}
            BOOL cellList = earlyRows.count == 0 && sheetActions >= 2;
            if (earlyRows.count == 0 && !isPopover && !cellList) {
                // Not a list (e.g. the speed slider): YouTube's own card, with its own animation.
                ((void (*)(id, SEL, id, BOOL, id))OriginalPresentController)(receiver, selector, controller, animated, completion);
                return;
            }
            SEL overlay = NSSelectorFromString(@"setUsesOverlayBackground:");
            if ([controller respondsToSelector:overlay]) ((void (*)(id, SEL, BOOL))objc_msgSend)(controller, overlay, NO);
            controller.view.alpha = 0.0;
            __weak UIViewController *weakSheet = controller;
            void (^done)(void) = completion;
            if (isPopover) controller.popoverPresentationController.backgroundColor = UIColor.clearColor;
            void (^build)(void) = ^{
                UIViewController *sheet = weakSheet;
                // A popover's own frame (background, arrow) shows even with its content hidden.
                UIView *frame = isPopover ? sheet.popoverPresentationController.presentedView : nil;
                frame.alpha = 0.0;
                YTKACEAllowCellRows = YES;
                BOOL built = sheet != nil && YTKACEPresentNativeMenuForSheet(sheet, source);
                YTKACEAllowCellRows = NO;
                if (sheet != nil && !built) {
                    sheet.view.alpha = 1.0;
                    frame.alpha = 1.0;
                    if (isPopover) YTKACESetPopoverFrameAlpha(sheet, 1.0);
                } else if (built) {
                    // The hidden card stays up under our menu only so its rows can be pressed;
                    // it must never catch touches, or the app feels frozen right after the menu closes.
                    sheet.presentationController.containerView.userInteractionEnabled = NO;
                    sheet.view.userInteractionEnabled = NO;
                }
                if (built && isPopover) {
                    // Keep the popover's frame (YouTube's black box and arrow) out of sight while
                    // our menu stands in for it.
                    YTKACESetPopoverFrameAlpha(sheet, 0.0);
                }
                if (done != nil) done();
            };
            // Some cards fill in their rows a moment after they appear (Accounts: the account
            // rows, Add a kid account, Incognito). Build the menu once the rows stop changing.
            YTKACEMenuSettleProbe *probe = [YTKACEMenuSettleProbe new];
            probe.sheet = controller;
            probe.build = build;
            void (^shown)(void) = ^{ [probe step]; };
            ((void (*)(id, SEL, id, BOOL, id))OriginalPresentController)(receiver, selector, controller, NO, shown);
            if (isPopover) {
                // Hide the whole popover (its black frame and arrow included) from the start;
                // it's only shown again if it can't be turned into a menu.
                UIPopoverPresentationController *popoverController = controller.popoverPresentationController;
                popoverController.presentedView.alpha = 0.0;
                YTKACESetPopoverFrameAlpha(controller, 0.0);
                dispatch_async(dispatch_get_main_queue(), ^{
                    UIViewController *sheet = weakSheet;
                    if (sheet.view.alpha < 0.01) YTKACESetPopoverFrameAlpha(sheet, 0.0);
                });
            }
            return;
        }
    }
    ((void (*)(id, SEL, id, BOOL, id))OriginalPresentController)(receiver, selector, controller, animated, completion);
}

// Debug: every sheet/menu close, so a sheet that never closes can be spotted.
static IMP OriginalDismissController;
static void YTKACEDismissController(UIViewController *receiver, SEL selector, BOOL animated, id completion) {
    UIViewController *closing = receiver.presentedViewController ?: receiver;
    NSString *name = NSStringFromClass(closing.class);
    // A picked row presses YouTube's row on its hidden sheet, and YouTube then closes that sheet
    // animated before opening what the row leads to (Quality, Speed...). Nobody sees it, so skip
    // the half-second animation; everything else closes as before.
    if (animated && objc_getAssociatedObject(closing, YTKACEPickedSheetAssociation) != nil &&
        closing.presentedViewController == nil && closing.view.alpha < 0.01) {
        animated = NO;
    }
    if ([name hasPrefix:@"YT"] || [name hasPrefix:@"_UIContextMenu"]) {
    }
    ((void (*)(id, SEL, BOOL, id))OriginalDismissController)(receiver, selector, animated, completion);
}

__attribute__((constructor)) static void YTKACEInstallNativeMenus(void) {
    if (!YTKACELiquidGlassAvailable()) return;
    YTKACEInstallInstanceHook(@"UIViewController", @"presentViewController:animated:completion:",
                              (IMP)YTKACEPresentController, &OriginalPresentController);
    YTKACEInstallInstanceHook(@"YTEngagementPanelView", @"layoutSubviews",
                              (IMP)YTKACEEngagementPanelLayout, &OriginalEngagementPanelLayout);
    YTKACEInstallInstanceHook(@"YTSheetContainerView", @"viewPortBottomOffset",
                              (IMP)YTKACEViewPortBottomOffset, &OriginalViewPortBottomOffset);
    YTKACEInstallInstanceHook(@"YTSheetContainerView", @"sheetBottomOffset",
                              (IMP)YTKACESheetBottomOffset, &OriginalSheetBottomOffset);
    YTKACEInstallInstanceHook(@"YTSheetContainerView", @"canExtendSheet",
                              (IMP)YTKACECanExtendSheet, &OriginalCanExtendSheet);
    YTKACEInstallInstanceHook(@"UIWindow", @"sendEvent:", (IMP)YTKACESendEvent, &OriginalSendEvent);
    YTKACEInstallInstanceHook(@"UIViewController", @"dismissViewControllerAnimated:completion:",
                              (IMP)YTKACEDismissController, &OriginalDismissController);
    YTKACEInstallInstanceHook(@"_UIContextMenuPlatformMetrics", @"menuMaximumHeight",
                              (IMP)YTKACEMenuMaxHeight, &OriginalMenuMaxHeight);
    YTKACEInstallInstanceHook(@"_UIContextMenuPlatformMetrics", @"titleFont",
                              (IMP)YTKACEMenuTitleFontGetter, &OriginalMenuTitleFont);
    YTKACEInstallInstanceHook(@"_UIContextMenuPlatformMetrics", @"itemTopToFirstBaseline",
                              (IMP)YTKACETopToBaseline, &OriginalTopToBaseline);
    YTKACEInstallInstanceHook(@"_UIContextMenuPlatformMetrics", @"itemLastBaselineToBottom",
                              (IMP)YTKACEBaselineToBottom, &OriginalBaselineToBottom);
    YTKACEInstallInstanceHook(@"_UIContextMenuPlatformMetrics", @"itemTopToFirstBaselineWithSubtitle",
                              (IMP)YTKACETopToBaselineSub, &OriginalTopToBaselineSub);
    YTKACEInstallInstanceHook(@"_UIContextMenuPlatformMetrics", @"itemLastBaselineToBottomWithSubtitle",
                              (IMP)YTKACEBaselineToBottomSub, &OriginalBaselineToBottomSub);
    YTKACEInstallInstanceHook(@"UIDropShadowView", @"setFrame:", (IMP)YTKACEShadowSetFrame, &OriginalShadowSetFrame);
    YTKACEInstallInstanceHook(@"UIDropShadowView", @"setBounds:", (IMP)YTKACEShadowSetBounds, &OriginalShadowSetBounds);
}
