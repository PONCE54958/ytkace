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

extern "C" NSString *YTKACEElementIconName(UIView *view);

IMP OriginalSheetLayout;
IMP OriginalSheetAppear;
IMP OriginalContextualAppear;
IMP OriginalSheetWillAppear;
IMP OriginalActivityWillAppear;
IMP OriginalActivityDidAppear;
IMP OriginalActivityLayout;
IMP OriginalModalShow;
IMP OriginalModalReposition;
IMP OriginalContextualWillAppear;
IMP OriginalContextualLayout;
IMP OriginalEngagementPanelLayout;

// The AI "summary / ask" panel opens as an engagement panel, not as one of
// YouTube's bottom sheets, so it never went through the sheet glass. Its
// content is recognised by the spark/gemini icon or by the summary/ask labels.
BOOL YTKACEPanelNodeIsAI(UIView *view) {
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

BOOL YTKACEPanelHasAIContent(UIView *view, int depth) {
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

const void *YTKACESheetGlassAssociation = &YTKACESheetGlassAssociation;

BOOL YTKACESheetGlassEnabled(void) {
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

BOOL YTKACEIsPlaylistSheet(UIViewController *controller) {
    NSNumber *cached = objc_getAssociatedObject(controller, YTKACEPlaylistSheetAssociation);
    if (cached != nil) return cached.boolValue;
    BOOL found = YTKACEControllerHasPlaylistContent(controller);
    if (found) objc_setAssociatedObject(controller, YTKACEPlaylistSheetAssociation, @YES,
                                        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return found;
}

BOOL YTKACEControllerHasTextInput(UIViewController *controller) {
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

UIView *YTKACEFindViewOfClass(UIView *root, NSString *name) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    while (queue.count != 0) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        if ([NSStringFromClass(view.class) isEqualToString:name]) return view;
        [queue addObjectsFromArray:view.subviews];
    }
    return nil;
}

BOOL YTKACEColorIsSolid(UIColor *color) {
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
void YTKACEClearFill(UIView *view) {
    if (view == nil) return;
    view.backgroundColor = UIColor.clearColor;
    view.layer.backgroundColor = NULL;
}

BOOL YTKACEIsDimmingView(UIView *view) {
    NSString *name = NSStringFromClass(view.class).lowercaseString;
    return [name containsString:@"dimming"] || [name containsString:@"scrim"];
}

// iOS 26 gives its own sheets (Settings, Sleep Timer, the share sheet) a real
// glass backdrop. If that view is already there, painting another glass on top
// changes the tone and hides the system's edges, so those sheets keep theirs.
BOOL YTKACEHasSystemGlass(UIView *root) {
    if (root == nil) return NO;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    NSUInteger visited = 0;
    while (queue.count != 0 && visited < 900) {
        UIView *view = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited++;
        if (YTKACEIsDimmingView(view)) continue;
        if (view.tag == YTKACEGlassViewTag || view.tag == YTKACEMaterialViewTag || view.tag == YTKACEBackdropScrimTag) continue;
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

void YTKACEStripSystemBackdrops(UIView *root, UIView *reference, UIView *keep, NSInteger depth) {
    if (root == nil || depth > 6) return;
    for (UIView *subview in root.subviews) {
        if (subview == keep || subview.tag == YTKACEGlassViewTag || subview.tag == YTKACEMaterialViewTag) continue;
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

void YTKACEClearSheetBackgrounds(UIView *view, UIView *sheet, UIView *glass, NSInteger depth) {
    if (depth > 10) return;
    for (UIView *subview in view.subviews) {
        if (subview == glass || subview.tag == YTKACEBackdropScrimTag || subview.tag == YTKACEGlassViewTag ||
            subview.tag == YTKACEMaterialViewTag) continue;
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
void YTKACEClearFullPanelFills(UIView *view, UIView *sheet, UIView *glass, NSInteger depth) {
    if (depth > 12) return;
    const CGFloat sheetWidth = MAX(1.0, CGRectGetWidth(sheet.bounds));
    const CGFloat sheetHeight = MAX(1.0, CGRectGetHeight(sheet.bounds));
    for (UIView *subview in view.subviews) {
        if (subview == glass || subview.tag == YTKACEBackdropScrimTag || subview.tag == YTKACEGlassViewTag ||
            subview.tag == YTKACEMaterialViewTag) continue;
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
BOOL YTKACEIsSheetLikePanel(UIView *panel) {
    NSUInteger steps = 0;
    for (UIView *view = panel; view != nil && steps < 8; view = view.superview, steps++) {
        NSString *name = NSStringFromClass(view.class);
        if ([name containsString:@"Sheet"] || [name containsString:@"Presentation"] ||
            [name containsString:@"EngagementPanel"] || [name isEqualToString:@"YTDraggableView"]) return YES;
    }
    return NO;
}

void YTKACEClearBackdropChain(UIView *panel) {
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

void YTKACEClearShadows(UIView *view, UIView *stop) {
    for (UIView *current = view; current != nil && current != stop; current = current.superview) {
        if (current.layer.shadowOpacity > 0.0) current.layer.shadowOpacity = 0.0;
    }
}
