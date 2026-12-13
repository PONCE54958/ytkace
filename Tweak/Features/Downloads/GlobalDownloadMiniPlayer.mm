#import "GlobalDownloadMiniPlayer.h"
#import "../../YTKACE.h"
#import "MediaArtwork.h"
#import "YTKACEAudioPlayerController.h"
#import "YTKACEDownloadPlayerController.h"
#import "../../Runtime/Preferences.h"
#import "../SponsorBlock/SponsorPreferences.h"

#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>

static NSString * const YTKACEMiniSizeKey = @"YTKACE.Library.MiniPlayerSize";
static NSString * const YTKACEMiniCornerKey = @"YTKACE.Library.MiniPlayerCorner";
static NSString * const YTKACEIslandKey = @"YTKACE.Preference.Downloads.DynamicIsland";

static BOOL YTKACEIslandEnabled(void) {
    return YTKACEFeatureEnabled(YTKACEIslandKey);
}


@interface YTKACEMiniProgressView : UIView
@property(nonatomic, assign) CGFloat progress;
@property(nonatomic, copy) NSArray<NSDictionary<NSString *, id> *> *segments;
@property(nonatomic, assign) NSTimeInterval duration;
@end

@implementation YTKACEMiniProgressView

- (void)drawRect:(CGRect)rect {
    (void)rect;
    CGFloat width = CGRectGetWidth(self.bounds);
    CGFloat height = CGRectGetHeight(self.bounds);
    [[UIColor colorWithWhite:1.0 alpha:0.3] setFill];
    UIRectFill(self.bounds);
    CGFloat playedWidth = width * MAX(0.0, MIN(1.0, self.progress));
    if (playedWidth > 0.0) {
        CGContextRef context = UIGraphicsGetCurrentContext();
        CGContextSaveGState(context);
        UIRectClip(CGRectMake(0.0, 0.0, playedWidth, height));
        [YTKACEProgressFillImage(width, height) drawInRect:CGRectMake(0.0, 0.0, width, height)];
        CGContextRestoreGState(context);
    }
    if (!isfinite(self.duration) || self.duration <= 0.0 || !YTKACESponsorBlockEnabled()) {
        return;
    }
    for (NSDictionary<NSString *, id> *segment in self.segments) {
        NSString *category = segment[@"category"];
        if (YTKACESponsorCategoryBehavior(category) == 2) continue;
        CGFloat start = (CGFloat)([segment[@"start"] doubleValue] / self.duration) * width;
        CGFloat end = (CGFloat)([segment[@"end"] doubleValue] / self.duration) * width;
        start = MAX(0.0, MIN(width, start));
        end = MAX(start + 1.0, MIN(width, end));
        [YTKACESponsorCategoryColor(category) setFill];
        UIRectFill(CGRectMake(start, 0.0, end - start, height));
    }
}

@end

// A display link keeps its target alive, so it ticks through a proxy that only
// holds the wave view weakly. Without it the bars would freeze the moment the
// capsule left the screen and never be released.
@interface YTKACEWeakDisplayLinkProxy : NSObject
@property(nonatomic, weak) id target;
+ (instancetype)proxyWithTarget:(id)target;
@end

@implementation YTKACEWeakDisplayLinkProxy
+ (instancetype)proxyWithTarget:(id)target {
    YTKACEWeakDisplayLinkProxy *proxy = [YTKACEWeakDisplayLinkProxy new];
    proxy.target = target;
    return proxy;
}
- (id)forwardingTargetForSelector:(SEL)selector {
    return self.target;
}
@end

// Four short bars that move only while audio is playing, the way the real
// Dynamic Island shows a live activity. Drawn by hand so it stays crisp at
// every scale and does not need an image asset.
@interface YTKACEIslandWaveView : UIView
@property(nonatomic, assign) CGFloat phase;
@property(nonatomic, assign) BOOL playing;
@property(nonatomic, strong) CADisplayLink *link;
@end

@implementation YTKACEIslandWaveView
- (void)setPhase:(CGFloat)phase {
    _phase = phase;
    [self setNeedsDisplay];
}
- (void)setPlaying:(BOOL)playing {
    if (_playing == playing) return;
    _playing = playing;
    [self updateLink];
    [self setNeedsDisplay];
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self updateLink];
}
- (void)updateLink {
    if (self.playing && self.window != nil) {
        if (self.link != nil) return;
        self.link = [CADisplayLink displayLinkWithTarget:
            [YTKACEWeakDisplayLinkProxy proxyWithTarget:self] selector:@selector(tick)];
        [self.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        return;
    }
    [self.link invalidate];
    self.link = nil;
}
- (void)tick {
    self.phase += 0.16;
    [self setNeedsDisplay];
}
- (void)drawRect:(CGRect)rect {
    (void)rect;
    const CGFloat width = CGRectGetWidth(self.bounds);
    const CGFloat height = CGRectGetHeight(self.bounds);
    const NSUInteger bars = 4;
    const CGFloat gap = 2.0;
    const CGFloat barWidth = MAX(1.5, (width - gap * (bars - 1)) / bars);
    [[UIColor colorWithWhite:1.0 alpha:self.playing ? 0.95 : 0.35] setFill];
    for (NSUInteger index = 0; index < bars; index++) {
        CGFloat wave = sin(self.phase + index * 0.9);
        CGFloat scale = self.playing ? 0.45 + 0.55 * fabs(wave) : 0.28;
        CGFloat barHeight = MAX(3.0, height * scale);
        CGRect bar = CGRectMake(index * (barWidth + gap),
                                (height - barHeight) * 0.5, barWidth, barHeight);
        UIBezierPath *path = [UIBezierPath bezierPathWithRoundedRect:bar
                                                       cornerRadius:barWidth * 0.5];
        [path fill];
    }
}
@end

static UIWindow *YTKACEGlobalWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] ||
            scene.activationState != UISceneActivationStateForegroundActive) {
            continue;
        }
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) return window;
        }
    }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (!window.hidden && window.alpha > 0.0) return window;
        }
    }
    return nil;
}

static UIViewController *YTKACEGlobalPresenter(void) {
    UIViewController *controller = YTKACEGlobalWindow().rootViewController;
    while (controller != nil) {
        if (controller.presentedViewController != nil) {
            controller = controller.presentedViewController;
        } else if ([controller isKindOfClass:UINavigationController.class]) {
            controller = ((UINavigationController *)controller).visibleViewController;
        } else if ([controller isKindOfClass:UITabBarController.class]) {
            controller = ((UITabBarController *)controller).selectedViewController;
        } else {
            break;
        }
    }
    return controller;
}

static BOOL YTKACEIsFullPlayer(UIViewController *controller) {
    return [controller isKindOfClass:YTKACEDownloadPlayerController.class] ||
        [controller isKindOfClass:YTKACEAudioPlayerController.class];
}

static BOOL YTKACEGlobalFullPlayerVisible(void) {
    UIViewController *controller = YTKACEGlobalWindow().rootViewController;
    while (controller != nil) {
        if (YTKACEIsFullPlayer(controller)) return YES;
        if (controller.presentedViewController != nil) {
            controller = controller.presentedViewController;
        } else if ([controller isKindOfClass:UINavigationController.class]) {
            UINavigationController *navigation = (UINavigationController *)controller;
            for (UIViewController *child in navigation.viewControllers) {
                if (YTKACEIsFullPlayer(child)) return YES;
            }
            controller = navigation.visibleViewController;
        } else if ([controller isKindOfClass:UITabBarController.class]) {
            controller = ((UITabBarController *)controller).selectedViewController;
        } else {
            break;
        }
    }
    return NO;
}

static CGFloat YTKACEGlobalTabTop(UIWindow *window) {
    __block CGFloat top = CGRectGetHeight(window.bounds) -
        window.safeAreaInsets.bottom;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:window];
    while (stack.count != 0) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        if (view.hidden || view.alpha < 0.05) continue;
        NSString *name = NSStringFromClass(view.class).lowercaseString;
        BOOL tab = [view isKindOfClass:UITabBar.class] ||
            [name containsString:@"pivotbar"];
        if (tab && CGRectGetHeight(view.bounds) >= 35.0) {
            CGRect frame = [view convertRect:view.bounds toView:window];
            if (CGRectGetMinY(frame) > CGRectGetHeight(window.bounds) * 0.55) {
                top = MIN(top, CGRectGetMinY(frame));
            }
        }
        [stack addObjectsFromArray:view.subviews];
    }
    return top;
}

static UIButton *YTKACEMiniButton(NSString *symbol, CGFloat size, id target, SEL action) {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *configuration =
        [UIImageSymbolConfiguration configurationWithPointSize:size
                                                        weight:UIImageSymbolWeightBold];
    [button setImage:[UIImage systemImageNamed:symbol withConfiguration:configuration]
            forState:UIControlStateNormal];
    button.tintColor = UIColor.whiteColor;
    button.layer.shadowColor = UIColor.blackColor.CGColor;
    button.layer.shadowOpacity = 0.45;
    button.layer.shadowRadius = 3.0;
    button.layer.shadowOffset = CGSizeZero;
    [button addTarget:target action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

@interface YTKACEGlobalDownloadMiniPlayer : NSObject <UIGestureRecognizerDelegate>
@property(nonatomic, strong) UIView *card;
@property(nonatomic, strong) UIView *content;
@property(nonatomic, strong) UIImageView *artworkView;
@property(nonatomic, strong) CAGradientLayer *shade;
@property(nonatomic, strong) UIButton *playButton;
@property(nonatomic, strong) UIButton *closeButton;
@property(nonatomic, strong) UIButton *collapseButton;
@property(nonatomic, strong) UIView *compactView;
@property(nonatomic, strong) UIImageView *compactArtwork;
@property(nonatomic, strong) UILabel *compactTitle;
@property(nonatomic, strong) YTKACEIslandWaveView *waveView;
@property(nonatomic, assign) CGFloat wavePhase;
@property(nonatomic, strong) YTKACEMiniProgressView *progressView;
@property(nonatomic, strong) NSTimer *positionTimer;
@property(nonatomic, assign) BOOL interacting;
@property(nonatomic, assign) BOOL dismissing;
@property(nonatomic, assign) BOOL audio;
@property(nonatomic, assign) BOOL videoAttached;
@property(nonatomic, assign) BOOL fullPlayerHiding;
@property(nonatomic, assign) BOOL island;
@property(nonatomic, assign) BOOL islandExpanded;
@property(nonatomic, assign) CGFloat baseSize;
@property(nonatomic, assign) CGFloat pinchStartSize;
@property(nonatomic, assign) NSInteger corner;
@property(nonatomic, assign) CGPoint panStartCenter;
- (void)handleTap;
- (void)collapseIsland;
- (void)setIslandExpanded:(BOOL)expanded;
- (CGRect)islandFrameInArea:(CGRect)area window:(UIWindow *)window;
@end

@implementation YTKACEGlobalDownloadMiniPlayer

+ (instancetype)sharedPlayer {
    static YTKACEGlobalDownloadMiniPlayer *player;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ player = [YTKACEGlobalDownloadMiniPlayer new]; });
    return player;
}

- (instancetype)init {
    self = [super init];
    if (self == nil) return nil;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    self.baseSize = [defaults doubleForKey:YTKACEMiniSizeKey];
    self.corner = [defaults objectForKey:YTKACEMiniCornerKey] != nil
        ? MAX(0, MIN([defaults integerForKey:YTKACEMiniCornerKey], 3)) : 3;
    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(playbackChanged:)
        name:YTKACEDownloadPlaybackDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(playbackChanged:)
        name:YTKACEDownloadPlaybackDidStopNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(playbackChanged:)
        name:YTKACELibraryPiPDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(applicationBecameActive:)
        name:UIApplicationDidBecomeActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(fullPlayerWillShow:)
        name:YTKACELibraryFullPlayerWillShowNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(fullPlayerWillHide:)
        name:YTKACELibraryFullPlayerWillHideNotification object:nil];
    __weak YTKACEGlobalDownloadMiniPlayer *weakSelf = self;
    [YTKACELibraryPiP sharedPiP].restoreHandler = ^(UIView *owner) {
        YTKACEGlobalDownloadMiniPlayer *strongSelf = weakSelf;
        if (strongSelf == nil) return;
        (void)owner;
        if (YTKACELibraryVideoView().superview == strongSelf.content) {
            dispatch_async(dispatch_get_main_queue(), ^{ [strongSelf refresh]; });
            return;
        }
        [strongSelf openPlayer];
    };
    return self;
}

- (void)buildUI {
    if (self.card != nil) return;
    self.card = [UIView new];
    self.card.layer.shadowColor = UIColor.blackColor.CGColor;
    self.card.layer.shadowOpacity = 0.35;
    self.card.layer.shadowRadius = 12.0;
    self.card.layer.shadowOffset = CGSizeMake(0.0, 4.0);

    self.content = [UIView new];
    self.content.backgroundColor = UIColor.blackColor;
    self.content.layer.cornerRadius = 12.0;
    self.content.clipsToBounds = YES;
    self.content.autoresizingMask = UIViewAutoresizingFlexibleWidth |
        UIViewAutoresizingFlexibleHeight;
    [self.card addSubview:self.content];


    self.artworkView = [UIImageView new];
    self.artworkView.contentMode = UIViewContentModeScaleAspectFill;
    self.artworkView.clipsToBounds = YES;
    self.artworkView.autoresizingMask = UIViewAutoresizingFlexibleWidth |
        UIViewAutoresizingFlexibleHeight;
    [self.content addSubview:self.artworkView];

    self.shade = [CAGradientLayer layer];
    self.shade.colors = @[
        (id)[UIColor colorWithWhite:0.0 alpha:0.45].CGColor,
        (id)[UIColor colorWithWhite:0.0 alpha:0.0].CGColor,
        (id)[UIColor colorWithWhite:0.0 alpha:0.0].CGColor,
        (id)[UIColor colorWithWhite:0.0 alpha:0.55].CGColor
    ];
    self.shade.locations = @[@0.0, @0.35, @0.6, @1.0];
    [self.content.layer addSublayer:self.shade];

    self.playButton = YTKACEMiniButton(@"pause.fill", 15.0, self, @selector(togglePlayback));
    [self.content addSubview:self.playButton];
    self.closeButton = YTKACEMiniButton(@"xmark", 14.0, self, @selector(closePlayback));
    [self.content addSubview:self.closeButton];
    self.collapseButton = YTKACEMiniButton(@"chevron.down", 13.0, self, @selector(collapseIsland));
    [self.content addSubview:self.collapseButton];

    self.progressView = [YTKACEMiniProgressView new];
    self.progressView.backgroundColor = UIColor.clearColor;
    self.progressView.userInteractionEnabled = NO;
    [self.content addSubview:self.progressView];

    // Compact island: album art, title and live bars inside the black capsule.
    self.compactView = [UIView new];
    self.compactView.userInteractionEnabled = NO;
    [self.content addSubview:self.compactView];
    self.compactArtwork = [UIImageView new];
    self.compactArtwork.contentMode = UIViewContentModeScaleAspectFill;
    self.compactArtwork.clipsToBounds = YES;
    self.compactArtwork.layer.cornerRadius = 8.0;
    self.compactArtwork.layer.cornerCurve = kCACornerCurveContinuous;
    self.compactArtwork.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    [self.compactView addSubview:self.compactArtwork];
    self.compactTitle = [UILabel new];
    self.compactTitle.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
    self.compactTitle.textColor = UIColor.whiteColor;
    self.compactTitle.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.compactView addSubview:self.compactTitle];
    self.waveView = [YTKACEIslandWaveView new];
    self.waveView.backgroundColor = UIColor.clearColor;
    [self.compactView addSubview:self.waveView];
    self.compactView.hidden = YES;

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
        initWithTarget:self action:@selector(handleTap)];
    tap.delegate = self;
    [self.card addGestureRecognizer:tap];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc]
        initWithTarget:self action:@selector(handlePan:)];
    pan.delegate = self;
    [self.card addGestureRecognizer:pan];
    UIPinchGestureRecognizer *pinch = [[UIPinchGestureRecognizer alloc]
        initWithTarget:self action:@selector(handlePinch:)];
    pinch.delegate = self;
    [self.card addGestureRecognizer:pinch];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
       shouldReceiveTouch:(UITouch *)touch {
    (void)gestureRecognizer;
    return ![touch.view isKindOfClass:UIControl.class];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return [gestureRecognizer isKindOfClass:UIPinchGestureRecognizer.class] ||
        [other isKindOfClass:UIPinchGestureRecognizer.class];
}

- (CGRect)allowedAreaInWindow:(UIWindow *)window {
    UIEdgeInsets safe = window.safeAreaInsets;
    CGFloat margin = 10.0;
    CGFloat top = safe.top + margin;
    CGFloat bottom = MIN(CGRectGetHeight(window.bounds) - safe.bottom,
                         YTKACEGlobalTabTop(window)) - margin;
    CGFloat left = safe.left + margin;
    CGFloat right = CGRectGetWidth(window.bounds) - safe.right - margin;
    return CGRectMake(left, top, MAX(0.0, right - left), MAX(0.0, bottom - top));
}

- (CGFloat)aspectRatio {
    if (self.audio) return 1.0;
    CGSize size = YTKACEDownloadPlaybackSession.sharedSession.player.currentItem.presentationSize;
    CGFloat aspect = size.width > 0.0 && size.height > 0.0
        ? size.width / size.height : 16.0 / 9.0;
    return MAX(9.0 / 16.0, MIN(aspect, 16.0 / 9.0));
}

- (CGFloat)clampedSize:(CGFloat)size inArea:(CGRect)area {
    CGFloat aspect = [self aspectRatio];
    CGFloat maxWidth = CGRectGetWidth(area);
    CGFloat maxHeight = CGRectGetHeight(area) * 0.6;
    CGFloat limit = aspect >= 1.0 ? MIN(maxWidth, maxHeight * aspect)
                                  : MIN(maxHeight, maxWidth / aspect);
    CGFloat minimum = MIN(150.0, limit);
    return MAX(minimum, MIN(size, limit));
}

- (CGSize)cardSizeInArea:(CGRect)area {
    CGFloat base = self.baseSize > 0.0 ? self.baseSize :
        (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad ? 340.0 : 220.0);
    base = [self clampedSize:base inArea:area];
    CGFloat aspect = [self aspectRatio];
    if (aspect >= 1.0) return CGSizeMake(round(base), round(base / aspect));
    return CGSizeMake(round(base * aspect), round(base));
}

- (CGRect)frameForCorner:(NSInteger)corner size:(CGSize)size area:(CGRect)area {
    CGFloat x = (corner == 0 || corner == 2) ? CGRectGetMinX(area)
                                             : CGRectGetMaxX(area) - size.width;
    CGFloat y = (corner == 0 || corner == 1) ? CGRectGetMinY(area)
                                             : CGRectGetMaxY(area) - size.height;
    return CGRectMake(x, y, size.width, size.height);
}

- (void)applyFrame:(CGRect)frame {
    const BOOL island = YTKACEIslandEnabled() && self.island;
    const BOOL collapsed = island && !self.islandExpanded;
    CGFloat radius = collapsed ? CGRectGetHeight(frame) * 0.5 : (island ? 44.0 : 12.0);
    self.card.bounds = CGRectMake(0.0, 0.0, frame.size.width, frame.size.height);
    self.card.center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
    self.content.frame = self.card.bounds;
    self.content.backgroundColor = UIColor.blackColor;
    self.content.layer.cornerRadius = radius;
    self.content.layer.cornerCurve = kCACornerCurveContinuous;
    self.content.layer.borderWidth = island ? 0.5 : 0.0;
    self.content.layer.borderColor = island
        ? [UIColor colorWithWhite:1.0 alpha:0.08].CGColor : UIColor.clearColor.CGColor;
    self.card.layer.shadowOpacity = collapsed ? 0.0 : 0.35;
    self.card.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.card.bounds
                                                            cornerRadius:radius].CGPath;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.shade.frame = self.content.bounds;
    [CATransaction commit];
    CGFloat width = frame.size.width;
    CGFloat height = frame.size.height;

    self.compactView.hidden = !collapsed;
    self.compactView.frame = CGRectMake(0.0, 0.0, width, height);
    self.artworkView.hidden = collapsed || !self.audio;
    self.shade.hidden = collapsed;
    self.progressView.hidden = collapsed;
    self.compactArtwork.hidden = NO;
    self.waveView.hidden = NO;

    if (collapsed) {
        self.closeButton.hidden = YES;
        self.collapseButton.hidden = YES;
        self.playButton.hidden = YES;
        const CGFloat artSide = MIN(23.0, height - 12.0);
        self.compactArtwork.frame = CGRectMake(6.0, (height - artSide) * 0.5,
                                               artSide, artSide);
        const CGFloat waveWidth = 20.0;
        self.waveView.frame = CGRectMake(width - waveWidth - 8.0,
                                        (height - 13.0) * 0.5, waveWidth, 13.0);
        CGFloat titleX = CGRectGetMaxX(self.compactArtwork.frame) + 6.0;
        self.compactTitle.frame = CGRectMake(titleX, 0.0,
            MAX(0.0, CGRectGetMinX(self.waveView.frame) - titleX - 5.0), height);
    } else {
        self.closeButton.hidden = NO;
        self.playButton.hidden = NO;
        self.collapseButton.hidden = !island;
        self.closeButton.frame = CGRectMake(width - 38.0, 2.0, 36.0, 36.0);
        self.collapseButton.frame = CGRectMake(width - 70.0, 3.0, 34.0, 34.0);
        self.playButton.frame = CGRectMake(2.0, height - 40.0, 38.0, 36.0);
        self.progressView.frame = CGRectMake(0.0, height - 3.0, width, 3.0);
    }
    if (self.progressView.hidden) self.progressView.frame = CGRectZero;
    [self updateProgress];
}

- (CGRect)islandFrameInArea:(CGRect)area window:(UIWindow *)window {
    // Sit exactly on the hardware island: its top edge is about 48pt above
    // where the safe area starts, and the compact island is 126 x 37. Matching
    // those numbers is what makes it read as the real island instead of a pill
    // floating below the notch.
    const CGFloat top = MAX(6.0, window.safeAreaInsets.top - 48.0);
    if (!self.islandExpanded) {
        const CGFloat width = 126.0;
        const CGFloat height = 37.0;
        return CGRectMake(CGRectGetMidX(window.bounds) - width * 0.5,
                          top, width, height);
    }
    CGFloat width = MIN(CGRectGetWidth(window.bounds) - 22.0, 371.0);
    CGFloat height;
    if (self.audio) {
        height = MIN(width * 0.54, 280.0);
    } else {
        CGFloat aspect = [self aspectRatio];
        height = aspect >= 1.0 ? width / aspect : width;
    }
    height = MIN(MAX(150.0, height), CGRectGetHeight(area) * 0.62);
    return CGRectMake(CGRectGetMidX(window.bounds) - width * 0.5,
                      top, width, height);
}

- (void)setIslandExpanded:(BOOL)expanded {
    if (_islandExpanded == expanded) return;
    _islandExpanded = expanded;
    UIWindow *window = YTKACEGlobalWindow();
    if (window == nil || self.card.superview != window) return;
    UIImpactFeedbackGenerator *haptic =
        [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [haptic impactOccurred];
    CGRect frame = [self islandFrameInArea:[self allowedAreaInWindow:window] window:window];
    // The real island morphs with a spring and a slight overshoot; 0.72 damping
    // gives that same small bounce without wobbling the video.
    [UIView animateWithDuration:0.5 delay:0.0 usingSpringWithDamping:0.72
          initialSpringVelocity:0.7
                        options:UIViewAnimationOptionAllowUserInteraction |
                                UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ [self applyFrame:frame]; }
                     completion:nil];
}

- (void)handleTap {
    if (YTKACEIslandEnabled() && self.island && !self.islandExpanded) {
        [self setIslandExpanded:YES];
        return;
    }
    [self openPlayer];
}

- (void)collapseIsland {
    [self setIslandExpanded:NO];
}

- (void)updateProgress {
    AVPlayer *player = YTKACEDownloadPlaybackSession.sharedSession.player;
    NSTimeInterval elapsed = CMTimeGetSeconds(player.currentTime);
    NSTimeInterval duration = CMTimeGetSeconds(player.currentItem.duration);
    CGFloat ratio = isfinite(elapsed) && isfinite(duration) && duration > 0.0
        ? (CGFloat)MAX(0.0, MIN(1.0, elapsed / duration)) : 0.0;
    self.progressView.progress = ratio;
    self.progressView.duration = duration;
    self.progressView.segments = YTKACEDownloadPlaybackSession.sharedSession.sponsorSegments;
    [self.progressView setNeedsDisplay];
}

- (BOOL)shouldHideCard {
    return (YTKACEGlobalFullPlayerVisible() && !self.fullPlayerHiding) ||
        [YTKACELibraryPiP sharedPiP].active;
}

- (void)layoutCard {
    UIWindow *window = YTKACEGlobalWindow();
    if (window == nil || self.card.superview != window || self.dismissing) return;
    BOOL hidden = [self shouldHideCard];
    if (!YTKACEGlobalFullPlayerVisible()) self.fullPlayerHiding = NO;
    self.card.hidden = hidden;
    [self updateVideoAttachment:!hidden || self.fullPlayerHiding];
    if (hidden || self.interacting) return;
    CGRect area = [self allowedAreaInWindow:window];
    self.island = YTKACEIslandEnabled();
    if (self.island) {
        [self applyFrame:[self islandFrameInArea:area window:window]];
        return;
    }
    [self applyFrame:[self frameForCorner:self.corner
                                     size:[self cardSizeInArea:area] area:area]];
}

- (void)updateVideoAttachment:(BOOL)visible {
    UIView *video = YTKACELibraryVideoView();
    if (self.audio) {
        if (video.superview == self.content) [video removeFromSuperview];
        self.videoAttached = NO;
        return;
    }
    self.videoAttached = video.superview == self.content;
    if (!visible || self.videoAttached || self.content == nil) return;
    [video removeFromSuperview];
    video.translatesAutoresizingMaskIntoConstraints = YES;
    video.frame = self.content.bounds;
    video.autoresizingMask = UIViewAutoresizingFlexibleWidth |
        UIViewAutoresizingFlexibleHeight;
    ((AVPlayerLayer *)video.layer).videoGravity = AVLayerVideoGravityResizeAspectFill;
    [self.content insertSubview:video atIndex:0];
    self.videoAttached = YES;
    [[YTKACELibraryPiP sharedPiP] useLayer:(AVPlayerLayer *)video.layer owner:video];
}

- (CGRect)targetFrame {
    UIWindow *window = YTKACEGlobalWindow();
    NSURL *URL = YTKACEDownloadPlaybackSession.sharedSession.currentURL;
    if (window == nil || URL == nil) return CGRectNull;
    self.audio = [URL.path containsString:@"/Downloads/Audio/"];
    CGRect area = [self allowedAreaInWindow:window];
    if (YTKACEIslandEnabled()) {
        self.island = YES;
        return [self islandFrameInArea:area window:window];
    }
    return [self frameForCorner:self.corner size:[self cardSizeInArea:area] area:area];
}

- (void)handlePan:(UIPanGestureRecognizer *)gesture {
    UIWindow *window = self.card.window;
    if (window == nil) return;
    CGPoint translation = [gesture translationInView:window];
    if (gesture.state == UIGestureRecognizerStateBegan) {
        self.interacting = YES;
        self.panStartCenter = self.card.center;
        return;
    }
    if (gesture.state == UIGestureRecognizerStateChanged) {
        self.card.center = CGPointMake(self.panStartCenter.x + translation.x,
                                       self.panStartCenter.y + translation.y);
        return;
    }
    if (gesture.state != UIGestureRecognizerStateEnded &&
        gesture.state != UIGestureRecognizerStateCancelled) {
        return;
    }
    CGPoint velocity = [gesture velocityInView:window];
    CGRect area = [self allowedAreaInWindow:window];
    if (YTKACEIslandEnabled() && self.island) {
        CGPoint translation = [gesture translationInView:window];
        BOOL expand = translation.y < -30.0 || velocity.y < -450.0;
        BOOL collapse = translation.y > 30.0 || velocity.y > 450.0;
        if (expand && !self.islandExpanded) {
            [self setIslandExpanded:YES];
        } else if (collapse && self.islandExpanded) {
            [self setIslandExpanded:NO];
        }
        self.interacting = NO;
        return;
    }
    CGPoint projected = CGPointMake(self.card.center.x + velocity.x * 0.18,
                                    self.card.center.y + velocity.y * 0.18);
    CGFloat halfWidth = CGRectGetWidth(self.card.bounds) * 0.5;
    BOOL flungLeft = projected.x + halfWidth * 0.4 < CGRectGetMinX(area) &&
        velocity.x < -500.0;
    BOOL flungRight = projected.x - halfWidth * 0.4 > CGRectGetMaxX(area) &&
        velocity.x > 500.0;
    if (flungLeft || flungRight) {
        [self dismissTowards:flungLeft ? -1.0 : 1.0 velocity:velocity];
        return;
    }
    BOOL left = projected.x < CGRectGetMidX(area);
    BOOL top = projected.y < CGRectGetMidY(area);
    self.corner = (top ? 0 : 2) + (left ? 0 : 1);
    [NSUserDefaults.standardUserDefaults setInteger:self.corner forKey:YTKACEMiniCornerKey];
    CGRect target = [self frameForCorner:self.corner size:self.card.bounds.size area:area];
    [UIView animateWithDuration:0.45 delay:0.0 usingSpringWithDamping:0.82
          initialSpringVelocity:0.4 options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self.card.center = CGPointMake(CGRectGetMidX(target), CGRectGetMidY(target));
    } completion:^(__unused BOOL finished) {
        self.interacting = NO;
    }];
}

- (void)handlePinch:(UIPinchGestureRecognizer *)gesture {
    UIWindow *window = self.card.window;
    if (window == nil || (YTKACEIslandEnabled() && self.island)) return;
    CGRect area = [self allowedAreaInWindow:window];
    if (gesture.state == UIGestureRecognizerStateBegan) {
        self.interacting = YES;
        CGSize size = self.card.bounds.size;
        self.pinchStartSize = MAX(size.width, size.height);
        return;
    }
    if (gesture.state == UIGestureRecognizerStateChanged) {
        self.baseSize = [self clampedSize:self.pinchStartSize * gesture.scale inArea:area];
        [self applyFrame:[self frameForCorner:self.corner
                                         size:[self cardSizeInArea:area] area:area]];
        return;
    }
    if (gesture.state == UIGestureRecognizerStateEnded ||
        gesture.state == UIGestureRecognizerStateCancelled) {
        [NSUserDefaults.standardUserDefaults setDouble:self.baseSize forKey:YTKACEMiniSizeKey];
        self.interacting = NO;
        [self layoutCard];
    }
}

- (void)dismissTowards:(CGFloat)direction velocity:(CGPoint)velocity {
    self.dismissing = YES;
    CGFloat distance = CGRectGetWidth(self.card.window.bounds);
    [UIView animateWithDuration:0.25 delay:0.0
                        options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.card.center = CGPointMake(self.card.center.x + direction * distance,
                                       self.card.center.y + velocity.y * 0.08);
        self.card.alpha = 0.0;
    } completion:^(__unused BOOL finished) {
        self.card.alpha = 1.0;
        self.interacting = NO;
        self.dismissing = NO;
        [self closePlayback];
    }];
}

- (void)fullPlayerWillHide:(NSNotification *)notification {
    (void)notification;
    if (YTKACEDownloadPlaybackSession.sharedSession.currentURL == nil) return;
    self.fullPlayerHiding = YES;
    [self refresh];
}

- (void)fullPlayerWillShow:(NSNotification *)notification {
    (void)notification;
    self.fullPlayerHiding = NO;
    self.card.hidden = YES;
    [self updateVideoAttachment:NO];
}

- (void)playbackChanged:(NSNotification *)notification {
    (void)notification;
    dispatch_async(dispatch_get_main_queue(), ^{ [self refresh]; });
}

- (void)applicationBecameActive:(NSNotification *)notification {
    (void)notification;
    if (self.card == nil) return;
    dispatch_async(dispatch_get_main_queue(), ^{ [self refresh]; });
}

- (void)refresh {
    [self buildUI];
    YTKACEDownloadPlaybackSession *session =
        YTKACEDownloadPlaybackSession.sharedSession;
    NSURL *URL = session.currentURL;
    if (URL == nil) {
        [self.card removeFromSuperview];
        [self.positionTimer invalidate];
        self.positionTimer = nil;
        self.islandExpanded = NO;
        [self updateVideoAttachment:NO];
        return;
    }
    UIWindow *window = YTKACEGlobalWindow();
    if (window == nil) return;
    if (self.card.superview != window) {
        [self.card removeFromSuperview];
        [window addSubview:self.card];
    }
    [window bringSubviewToFront:self.card];
    self.audio = [URL.path containsString:@"/Downloads/Audio/"];
    self.island = YTKACEIslandEnabled();
    self.artworkView.hidden = !self.audio;
    UIImage *artwork = YTKACEMediaArtworkImage(URL);
    self.artworkView.image = self.audio ? artwork : nil;
    NSString *title = session.queueTitle;
    if (title.length == 0) title = URL.lastPathComponent.stringByDeletingPathExtension;
    self.compactTitle.text = title;
    if (artwork != nil) {
        self.compactArtwork.image = artwork;
        self.compactArtwork.contentMode = UIViewContentModeScaleAspectFill;
        self.compactArtwork.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    } else {
        self.compactArtwork.image = [[UIImage systemImageNamed:@"play.rectangle.fill"]
            imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        self.compactArtwork.tintColor = UIColor.whiteColor;
        self.compactArtwork.contentMode = UIViewContentModeCenter;
        self.compactArtwork.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
    }
    self.waveView.playing = session.player.rate != 0.0f;
    UIImageSymbolConfiguration *configuration =
        [UIImageSymbolConfiguration configurationWithPointSize:15.0
                                                        weight:UIImageSymbolWeightBold];
    NSString *symbol = session.player.rate == 0.0f ? @"play.fill" : @"pause.fill";
    [self.playButton setImage:[UIImage systemImageNamed:symbol withConfiguration:configuration]
                     forState:UIControlStateNormal];
    [self layoutCard];
    if (self.positionTimer == nil) {
        __weak YTKACEGlobalDownloadMiniPlayer *weakSelf = self;
        self.positionTimer = [NSTimer scheduledTimerWithTimeInterval:0.35
            repeats:YES block:^(__unused NSTimer *timer) {
                YTKACEGlobalDownloadMiniPlayer *strongSelf = weakSelf;
                [strongSelf layoutCard];
                [strongSelf updateProgress];
                UIWindow *activeWindow = YTKACEGlobalWindow();
                if (strongSelf.card.superview != activeWindow) [strongSelf refresh];
                [activeWindow bringSubviewToFront:strongSelf.card];
            }];
    }
}

- (void)togglePlayback {
    [YTKACEDownloadPlaybackSession.sharedSession togglePlayback];
}

- (void)closePlayback {
    [[YTKACELibraryPiP sharedPiP] stop];
    [YTKACEDownloadPlaybackSession.sharedSession stop];
}

- (void)openPlayer {
    YTKACEDownloadPlaybackSession *session =
        YTKACEDownloadPlaybackSession.sharedSession;
    if (session.currentURL == nil) return;
    UIViewController *presenter = YTKACEGlobalPresenter();
    if (presenter == nil || YTKACEGlobalFullPlayerVisible()) {
        return;
    }
    BOOL audio = [session.currentURL.path containsString:@"/Downloads/Audio/"];
    UIViewController *player = audio
        ? [[YTKACEAudioPlayerController alloc] initWithSession:session]
        : [[YTKACEDownloadPlayerController alloc] initWithSession:session];
    __weak YTKACEGlobalDownloadMiniPlayer *weakSelf = self;
    dispatch_block_t minimized = ^{ [weakSelf refresh]; };
    if (audio) {
        ((YTKACEAudioPlayerController *)player).minimizeHandler = minimized;
    } else {
        ((YTKACEDownloadPlayerController *)player).minimizeHandler = minimized;
    }
    if (!audio && self.card.superview != nil && !self.card.hidden) {
        ((YTKACEDownloadPlayerController *)player).sourceFrame =
            [self.card convertRect:self.card.bounds toView:nil];
    }
    self.card.hidden = YES;
    [self updateVideoAttachment:NO];
    [presenter presentViewController:player animated:YES completion:nil];
}

@end

void YTKACEInstallGlobalDownloadMiniPlayer(void) {
    [YTKACEGlobalDownloadMiniPlayer sharedPlayer];
}

CGRect YTKACEMiniPlayerTargetFrame(void) {
    return [[YTKACEGlobalDownloadMiniPlayer sharedPlayer] targetFrame];
}
