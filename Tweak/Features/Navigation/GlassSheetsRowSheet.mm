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
    // In fullscreen YouTube can lay the player out left-to-right in a right-to-left app; the
    // sheet would take that from it, so it follows the app instead.
    NSInteger direction = -1;
    if (UIApplication.sharedApplication.userInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft) {
        direction = UITraitEnvironmentLayoutDirectionRightToLeft;
    }
    SEL traitOverrides = NSSelectorFromString(@"traitOverrides");
    if (direction >= 0 && [self respondsToSelector:traitOverrides]) {
        id overrides = ((id (*)(id, SEL))objc_msgSend)(self, traitOverrides);
        SEL setDirection = NSSelectorFromString(@"setLayoutDirection:");
        if ([overrides respondsToSelector:setDirection]) ((void (*)(id, SEL, NSInteger))objc_msgSend)(overrides, setDirection, direction);
    }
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
@property (nonatomic) BOOL hidePopoverFrame;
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
        // Not loading: a row YouTube keeps hidden (Audio Track with one track, no height) or
        // the short gap between groups (More's 9pt divider). Quality's rows are 42pt;
        // Accounts' blank placeholders are 36pt.
        if (row != rows.firstObject && height >= 20.0 && height < 40.0) loading = YES;
    }
    self.checks++;
    // The system fades a popover's box in as it appears, undoing the hide; keep it hidden.
    if (self.hidePopoverFrame && sheet != nil) YTKACESetPopoverFrameAlpha(sheet, 0.0);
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
            probe.hidePopoverFrame = isPopover;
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
    // YouTube can make every view left-to-right by default (Hebrew on some accounts). iOS's menus
    // and our sheets then lay out left-to-right too, with the icons on the wrong side: inside them,
    // views go back to following the language.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (UIApplication.sharedApplication.userInterfaceLayoutDirection != UIUserInterfaceLayoutDirectionRightToLeft) return;
        NSMutableArray<Class> *containers = [NSMutableArray arrayWithObject:YTKACERowSheetController.class];
        Class menu = NSClassFromString(@"_UIContextMenuContainerView");
        if (menu != Nil && [menu conformsToProtocol:@protocol(UIAppearanceContainer)]) [containers addObject:menu];
        for (Class container in containers) {
            [[UIView appearanceWhenContainedInInstancesOfClasses:@[container]]
                setSemanticContentAttribute:UISemanticContentAttributeUnspecified];
        }
    });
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
