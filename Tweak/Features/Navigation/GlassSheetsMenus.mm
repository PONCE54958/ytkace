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

#pragma mark - Native menus for YouTube's ⋯

// With glass menus on, YouTube's ⋯ menus open as a real iOS menu from the button: the
// system's morph, stretch and drag-to-select. The rows are YouTube's own actions, so each
// one runs YouTube's handler. Menus with anything that isn't a plain row keep YouTube's card.


// iOS's menu rows are a fixed height (shorter on iPad). While our menu is up, its row
// spacing is stretched so rows are as tall as YouTube's.
static CGFloat YTKACEMenuRowTarget;
// iOS scales row spacing by title size; undo that when we shrink the title.
static CGFloat YTKACEMenuSpacingScale = 1.0;
IMP OriginalMenuMaxHeight;
CGFloat YTKACEMenuMaxHeight(id r, SEL s) {
    CGFloat value = ((CGFloat (*)(id, SEL))OriginalMenuMaxHeight)(r, s);
    return YTKACEMenuRowTarget > 0.0 ? MAX(value, 2000.0) : value;
}
IMP OriginalTopToBaseline, OriginalBaselineToBottom, OriginalTopToBaselineSub, OriginalBaselineToBottomSub;

static CGFloat YTKACEMenuRowExtra(id metrics, IMP top, IMP bottom, SEL topSel, SEL bottomSel) {
    if (YTKACEMenuRowTarget < 1.0) return 0.0;
    CGFloat natural = ((CGFloat (*)(id, SEL))top)(metrics, topSel) + ((CGFloat (*)(id, SEL))bottom)(metrics, bottomSel);
    return MAX(0.0, YTKACEMenuRowTarget - natural) * 0.5;
}

CGFloat YTKACETopToBaseline(id r, SEL s) {
    return (YTKACEMenuRowTarget > 0.0 ? YTKACEMenuSpacingScale : 1.0) * (((CGFloat (*)(id, SEL))OriginalTopToBaseline)(r, s) +
        YTKACEMenuRowExtra(r, OriginalTopToBaseline, OriginalBaselineToBottom,
                           NSSelectorFromString(@"itemTopToFirstBaseline"), NSSelectorFromString(@"itemLastBaselineToBottom")));
}
CGFloat YTKACEBaselineToBottom(id r, SEL s) {
    return (YTKACEMenuRowTarget > 0.0 ? YTKACEMenuSpacingScale : 1.0) * (((CGFloat (*)(id, SEL))OriginalBaselineToBottom)(r, s) +
        YTKACEMenuRowExtra(r, OriginalTopToBaseline, OriginalBaselineToBottom,
                           NSSelectorFromString(@"itemTopToFirstBaseline"), NSSelectorFromString(@"itemLastBaselineToBottom")));
}
CGFloat YTKACETopToBaselineSub(id r, SEL s) {
    return (YTKACEMenuRowTarget > 0.0 ? YTKACEMenuSpacingScale : 1.0) * (((CGFloat (*)(id, SEL))OriginalTopToBaselineSub)(r, s) +
        YTKACEMenuRowExtra(r, OriginalTopToBaseline, OriginalBaselineToBottom,
                           NSSelectorFromString(@"itemTopToFirstBaseline"), NSSelectorFromString(@"itemLastBaselineToBottom")));
}
CGFloat YTKACEBaselineToBottomSub(id r, SEL s) {
    return (YTKACEMenuRowTarget > 0.0 ? YTKACEMenuSpacingScale : 1.0) * (((CGFloat (*)(id, SEL))OriginalBaselineToBottomSub)(r, s) +
        YTKACEMenuRowExtra(r, OriginalTopToBaseline, OriginalBaselineToBottom,
                           NSSelectorFromString(@"itemTopToFirstBaseline"), NSSelectorFromString(@"itemLastBaselineToBottom")));
}

// YouTube's row text is a little smaller than iOS's menu text; use its font while our menu is up.
static UIFont *YTKACEMenuTitleFont;
IMP OriginalMenuTitleFont;
UIFont *YTKACEMenuTitleFontGetter(id r, SEL s) {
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

NSUInteger YTKACEPresentCount;
// The card a row was just picked from: its anchor and when.
static __weak UIView *YTKACEPickedSource;
static CFTimeInterval YTKACEPickTime;
static const void *YTKACENativeCardAssociation = &YTKACENativeCardAssociation;
__weak UIView *YTKACELastMenuSource;

@interface YTKACENativeMenuButton : UIButton
@property(nonatomic, strong) UIViewController *card;
@property(nonatomic, weak) UIView *source;
@property(nonatomic) BOOL picked;
@property(nonatomic, copy) void (^pendingPick)(void);
@property(nonatomic) NSUInteger presentCountAtPick;
@property(nonatomic) CGFloat menuWidth;
@end

BOOL YTKACEPresentNativeMenuForSheet(UIViewController *sheet, UIView *source);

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
__weak UIView *YTKACENativeMenuSource;
CFAbsoluteTime YTKACENativeMenuRequested;
IMP OriginalPresentController;

// YouTube may present its card a moment after asking for the menu, so a request stays
// good for a short while instead of ending when the call returns.
void YTKACEPrepareNativeMenu(UIView *source) {
    if (source == nil || !YTKACESheetGlassEnabled()) return;
    YTKACENativeMenuSource = source;
    YTKACENativeMenuRequested = CFAbsoluteTimeGetCurrent();
}

BOOL YTKACENativeMenuPending(void) {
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

BOOL YTKACEAllowCellRows;

// Top to bottom, as YouTube shows them. Cancel goes last: in a list that scrolls (Quality in
// landscape) the rows further down sit below YouTube's Cancel, which stays at the bottom.
void YTKACESortMenuRows(NSMutableArray<UIButton *> *rows) {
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

void YTKACECollectMenuRows(UIView *view, NSMutableArray<UIButton *> *rows) {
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
    // YouTube's title font (medium), and the system's secondary gray for the value and chevron,
    // so they read right in light and dark mode.
    UIFont *titleFont = font ?: [UIFont systemFontOfSize:16.0 weight:UIFontWeightMedium];
    UIFont *valueFont = [UIFont systemFontOfSize:titleFont.pointSize];
    UIColor *valueColor = UIColor.secondaryLabelColor;
    NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
    // Right-to-left languages (Hebrew, Arabic) mirror the line: the value goes to the left end, so
    // the tab that lines it up is mirrored too.
    const BOOL rtl = UIApplication.sharedApplication.userInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    paragraph.baseWritingDirection = rtl ? NSWritingDirectionRightToLeft : NSWritingDirectionLeftToRight;
    paragraph.tabStops = @[[[NSTextTab alloc] initWithTextAlignment:rtl ? NSTextAlignmentLeft : NSTextAlignmentRight
                                                           location:width options:@{}]];
    paragraph.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableAttributedString *result = [[NSMutableAttributedString alloc] initWithString:title ?: @""
        attributes:@{NSFontAttributeName: titleFont, NSParagraphStyleAttributeName: paragraph}];
    NSDictionary *valueAttributes = @{NSFontAttributeName: valueFont, NSParagraphStyleAttributeName: paragraph,
                                      NSForegroundColorAttributeName: valueColor};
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
        // Isolated (FSI…PDI) so a value mixing directions ("הגדרה מתקדמת (720p)") keeps its own order.
        NSString *isolated = [NSString stringWithFormat:@"\u2068%@\u2069 ", shown];
        [result appendAttributedString:[[NSAttributedString alloc] initWithString:isolated attributes:valueAttributes]];
    }
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:titleFont.pointSize * 0.8
                                                                                         weight:UIImageSymbolWeightSemibold];
    UIImage *chevron = trailingImage ?: [[UIImage systemImageNamed:rtl ? @"chevron.left" : @"chevron.right" withConfiguration:config]
        imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    if (chevron != nil) {
        NSTextAttachment *attachment = [NSTextAttachment textAttachmentWithImage:chevron];
        if (trailingImage != nil) {
            // Sit the switch on the text's middle.
            CGFloat y = (titleFont.capHeight - trailingImage.size.height) * 0.5;
            attachment.bounds = CGRectMake(0, y, trailingImage.size.width, trailingImage.size.height);
        }
        NSMutableAttributedString *mark = [[NSAttributedString attributedStringWithAttachment:attachment] mutableCopy];
        [mark addAttributes:@{NSParagraphStyleAttributeName: paragraph, NSForegroundColorAttributeName: valueColor}
                      range:NSMakeRange(0, mark.length)];
        [result appendAttributedString:mark];
    }
    return result;
}

static const void *YTKACEActionPickAssociation = &YTKACEActionPickAssociation;
static const void *YTKACEActionIconAssociation = &YTKACEActionIconAssociation;
const void *YTKACEActionTextsAssociation = &YTKACEActionTextsAssociation;
const void *YTKACEActionSwitchAssociation = &YTKACEActionSwitchAssociation;
const void *YTKACEActionTrailingAssociation = &YTKACEActionTrailingAssociation;
const void *YTKACEActionHeightAssociation = &YTKACEActionHeightAssociation;
const void *YTKACEActionTrailingImageAssociation = &YTKACEActionTrailingImageAssociation;
const void *YTKACEActionHighlightAssociation = &YTKACEActionHighlightAssociation;
const void *YTKACEActionKindAssociation = &YTKACEActionKindAssociation;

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

const void *YTKACEActionIconXAssociation = &YTKACEActionIconXAssociation;
const void *YTKACEActionTitleXAssociation = &YTKACEActionTitleXAssociation;
const void *YTKACEActionFontAssociation = &YTKACEActionFontAssociation;
const void *YTKACEActionTrailingGapAssociation = &YTKACEActionTrailingGapAssociation;
const void *YTKACEActionDividerAssociation = &YTKACEActionDividerAssociation;
const void *YTKACEActionDimAssociation = &YTKACEActionDimAssociation;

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

NSArray<UIAction *> *YTKACEMenuActionsForRows(UIViewController *sheet, NSArray<UIButton *> *rows,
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
        UIColor *shownColor = titleColor ?: YTKACEReadTitleColor;
        if (shownColor != nil && [shownColor getWhite:&titleWhite alpha:&titleAlpha]) {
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
        // YouTube's grayed-out rows (Captions on a video without any) stay gray: title and icon.
        const BOOL dimmed = objc_getAssociatedObject(item, YTKACEActionDimAssociation) != nil;
        NSMutableAttributedString *shownTitle = nil;
        if (trailing && [item respondsToSelector:setAttributed]) {
            shownTitle = [YTKACETrailingTitle(texts.firstObject, texts.count > 1 ? texts[1] : nil, rowFont, menuTextWidth,
                                              switchImage) mutableCopy];
        } else if (texts.count > 1) {
            item.subtitle = texts[1];
        } else if (titleFont != nil && texts.count == 1 && [item respondsToSelector:setAttributed]) {
            // A plain row (Lock screen) in YouTube's font too, like the rows with a value.
            // In the language's direction: right-to-left titles stay right-aligned like the others.
            NSMutableParagraphStyle *plainParagraph = [NSMutableParagraphStyle new];
            const BOOL rtl = UIApplication.sharedApplication.userInterfaceLayoutDirection ==
                UIUserInterfaceLayoutDirectionRightToLeft;
            plainParagraph.baseWritingDirection = rtl ? NSWritingDirectionRightToLeft : NSWritingDirectionLeftToRight;
            plainParagraph.alignment = NSTextAlignmentNatural;
            shownTitle = [[NSMutableAttributedString alloc] initWithString:texts.firstObject
                attributes:@{NSFontAttributeName: titleFont, NSParagraphStyleAttributeName: plainParagraph}];
        }
        if (shownTitle != nil) {
            if (dimmed) {
                [shownTitle addAttribute:NSForegroundColorAttributeName value:UIColor.secondaryLabelColor
                                   range:NSMakeRange(0, MIN(shownTitle.length, texts.firstObject.length))];
            }
            ((void (*)(id, SEL, id))objc_msgSend)(item, setAttributed, shownTitle);
        }
        if (dimmed && item.image != nil) {
            item.image = [item.image imageWithTintColor:UIColor.secondaryLabelColor renderingMode:UIImageRenderingModeAlwaysOriginal];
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

BOOL YTKACEPresentNativeMenuForSheet(UIViewController *sheet, UIView *source) {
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
    // A source inside a glass view (the channel page's search + ⋯ capsule): iOS hides the glass
    // around the menu's button while the menu is open and for a moment after it closes, so the
    // button goes on a large view above it and the capsule stays on screen.
    UIView *menuHost = source;
    for (UIView *view = source; view != nil && view != window; view = view.superview) {
        NSString *name = NSStringFromClass(view.class);
        if (([view isKindOfClass:UIVisualEffectView.class] || [name containsString:@"Glass"]) && view.superview != nil) {
            menuHost = view.superview;
        }
    }
    if (menuHost != source) {
        while (menuHost.superview != nil && menuHost.superview != window && CGRectGetHeight(menuHost.bounds) < 300.0) {
            menuHost = menuHost.superview;
        }
    }
    button.frame = [window convertRect:strip toView:menuHost];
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
        // The player keeps its controls left-to-right, and the menu would take that from the
        // button: in a right-to-left language it follows the app instead (icons on the right).
        if (UIApplication.sharedApplication.userInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft) {
            SEL setDirection = NSSelectorFromString(@"setLayoutDirection:");
            if ([overrides respondsToSelector:setDirection]) {
                ((void (*)(id, SEL, NSInteger))objc_msgSend)(overrides, setDirection, UITraitEnvironmentLayoutDirectionRightToLeft);
            }
        }
    }
    if (UIApplication.sharedApplication.userInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft) {
        button.semanticContentAttribute = UISemanticContentAttributeForceRightToLeft;
    }
    button.card = sheet;
    button.source = source;
    objc_setAssociatedObject(sheet, YTKACENativeCardAssociation, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [menuHost addSubview:button];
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
IMP OriginalSendEvent;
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

void YTKACESendEvent(UIWindow *app, SEL selector, UIEvent *event) {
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
void YTKACESetPopoverFrameAlpha(UIViewController *popover, CGFloat alpha) {
    UIView *content = popover.popoverPresentationController.presentedView ?: popover.view;
    for (UIView *view = content; view != nil; view = view.superview) {
        if ([NSStringFromClass(view.class) isEqualToString:@"UITransitionView"] || [view isKindOfClass:UIWindow.class]) break;
        view.alpha = alpha;
    }
    // Newer iOS draws the popover's box and arrow beside its content, not around it: the
    // container holds them all.
    popover.popoverPresentationController.containerView.alpha = alpha;
}
