#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

// Internal declarations shared by the GlassSheets translation units. Every
// surface here is still part of the same sheet/menu glass subsystem; this
// header only makes the existing helpers and hook state visible across files.

// Original hook IMPs and shared state.
extern IMP OriginalSheetLayout, OriginalSheetAppear, OriginalContextualAppear,
    OriginalSheetWillAppear, OriginalActivityWillAppear, OriginalActivityDidAppear,
    OriginalActivityLayout, OriginalModalShow, OriginalModalReposition,
    OriginalContextualWillAppear, OriginalContextualLayout, OriginalEngagementPanelLayout;
extern IMP OriginalShadowSetFrame, OriginalShadowSetBounds;
extern IMP OriginalViewPortBottomOffset, OriginalSheetBottomOffset, OriginalCanExtendSheet;
extern IMP OriginalMenuMaxHeight, OriginalMenuTitleFont;
extern IMP OriginalTopToBaseline, OriginalBaselineToBottom, OriginalTopToBaselineSub,
    OriginalBaselineToBottomSub;
extern IMP OriginalPresentController, OriginalSendEvent;

extern const void *YTKACESheetGlassAssociation;
extern const void *YTKACESheetWidthAssociation;
extern const void *YTKACEPickedSheetAssociation;
extern const void *YTKACEActionPickAssociation;
extern const void *YTKACEActionTextsAssociation;
extern const void *YTKACEActionSwitchAssociation;
extern const void *YTKACEActionTrailingAssociation;
extern const void *YTKACEActionHeightAssociation;
extern const void *YTKACEActionTrailingImageAssociation;
extern const void *YTKACEActionHighlightAssociation;
extern const void *YTKACEActionKindAssociation;
extern const void *YTKACEActionIconXAssociation;
extern const void *YTKACEActionTitleXAssociation;
extern const void *YTKACEActionFontAssociation;
extern const void *YTKACEActionTrailingGapAssociation;
extern const void *YTKACEActionDividerAssociation;
extern const void *YTKACEActionDimAssociation;

extern BOOL YTKACEAllowCellRows;
extern NSUInteger YTKACEPresentCount;
extern CFAbsoluteTime YTKACENativeMenuRequested;
extern UIView * __weak YTKACELastMenuSource;
extern UIView * __weak YTKACENativeMenuSource;

// Shared sheet/native helpers.
BOOL YTKACESheetGlassEnabled(void);
BOOL YTKACEPanelNodeIsAI(UIView *view);
BOOL YTKACEPanelHasAIContent(UIView *view, int depth);
BOOL YTKACEIsPlaylistSheet(UIViewController *controller);
BOOL YTKACEControllerHasTextInput(UIViewController *controller);
UIView *YTKACEFindViewOfClass(UIView *root, NSString *name);
BOOL YTKACEColorIsSolid(UIColor *color);
BOOL YTKACEIsELMRoot(UIView *view);
void YTKACEClearELMBackground(UIView *view, UIView *sheet, NSInteger depth);
void YTKACEClearFill(UIView *view);
BOOL YTKACEIsDimmingView(UIView *view);
BOOL YTKACEHasSystemGlass(UIView *root);
void YTKACEStripSystemBackdrops(UIView *root, UIView *reference, UIView *keep, NSInteger depth);
void YTKACEClearSheetBackgrounds(UIView *view, UIView *sheet, UIView *glass, NSInteger depth);
void YTKACEClearFullPanelFills(UIView *view, UIView *sheet, UIView *glass, NSInteger depth);
BOOL YTKACEIsSheetLikePanel(UIView *panel);
void YTKACEClearBackdropChain(UIView *panel);
void YTKACEClearShadows(UIView *view, UIView *stop);

void YTKACENarrowNativeSheet(UIViewController *sheet);
BOOL YTKACEMakeNativeSheet(UIViewController *sheet);
void YTKACESkinShareControllerLater(UIViewController *controller);
void YTKACEShadowSetFrame(UIView *receiver, SEL selector, CGRect frame);
void YTKACEShadowSetBounds(UIView *receiver, SEL selector, CGRect bounds);
CGFloat YTKACEViewPortBottomOffset(UIView *receiver, SEL selector);
CGFloat YTKACESheetBottomOffset(UIView *receiver, SEL selector);
BOOL YTKACECanExtendSheet(UIView *receiver, SEL selector);
void YTKACEEngagementPanelLayout(UIView *receiver, SEL selector);

CGFloat YTKACEMenuMaxHeight(id r, SEL s);
UIFont *YTKACEMenuTitleFontGetter(id r, SEL s);
CGFloat YTKACETopToBaseline(id r, SEL s);
CGFloat YTKACEBaselineToBottom(id r, SEL s);
CGFloat YTKACETopToBaselineSub(id r, SEL s);
CGFloat YTKACEBaselineToBottomSub(id r, SEL s);
void YTKACECollectMenuRows(UIView *view, NSMutableArray<UIButton *> *rows);
void YTKACESortMenuRows(NSMutableArray<UIButton *> *rows);
NSArray<UIAction *> *YTKACEMenuActionsForRows(UIViewController *sheet, NSArray<UIButton *> *rows,
                                              CGFloat menuTextWidth, void (^willPick)(void));
BOOL YTKACEPresentNativeMenuForSheet(UIViewController *sheet, UIView *source);
BOOL YTKACENativeMenuPending(void);
void YTKACESetPopoverFrameAlpha(UIViewController *popover, CGFloat alpha);
void YTKACESendEvent(UIWindow *app, SEL selector, UIEvent *event);
