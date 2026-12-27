#import "../../YTKACE.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/Assets.h"
#import "../../UI/Notice.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>

// What's New: after a build update, show the release notes for this exact
// commit once. The notes come from GitHub; the commit hash is compiled into the
// tweak so a build is only greeted once.

static NSString * const YTKACEWhatsNewEnabledKey = @"YTKACE.Preference.App.WhatsNew";
static NSString * const YTKACEWhatsNewBuildKey = @"YTKACE.State.WhatsNewBuild";
static NSString * const YTKACEWhatsNewReleasesURL =
    @"https://api.github.com/repos/PONCE54958/ytkace/releases?per_page=10";
static NSString * const YTKACEWhatsNewReleasesPage =
    @"https://github.com/PONCE54958/ytkace/releases";
static const NSInteger YTKACEWhatsNewPanelTag = 0x594B574E;

static BOOL YTKACEWhatsNewRunning;
static BOOL YTKACEWhatsNewManualRunning;

#pragma mark - Model

typedef NS_ENUM(NSInteger, YTKACEWNTopic) {
    YTKACEWNTopicGeneral = 0,
    YTKACEWNTopicInterface,
    YTKACEWNTopicPlayback,
    YTKACEWNTopicShorts,
    YTKACEWNTopicDownloads,
    YTKACEWNTopicCaptions,
    YTKACEWNTopicHomeFeed,
};

@interface YTKACEWNItem : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *text;
@end

@implementation YTKACEWNItem
@end

@interface YTKACEWNCategory : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, strong) NSMutableArray<YTKACEWNItem *> *items;
@property (nonatomic, assign) YTKACEWNTopic topic;
@property (nonatomic, strong) UIColor *tint;
@property (nonatomic, copy) NSString *symbol;
@end

@implementation YTKACEWNCategory
- (instancetype)init {
    self = [super init];
    if (self != nil) _items = [NSMutableArray array];
    return self;
}
@end

@interface YTKACEWNSection : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, strong) NSMutableArray<YTKACEWNCategory *> *categories;
- (NSUInteger)itemCount;
@end

@implementation YTKACEWNSection
- (instancetype)init {
    self = [super init];
    if (self != nil) _categories = [NSMutableArray array];
    return self;
}
- (NSUInteger)itemCount {
    NSUInteger count = 0;
    for (YTKACEWNCategory *category in self.categories) count += category.items.count;
    return count;
}
@end

@interface YTKACEWNRelease : NSObject
@property (nonatomic, copy) NSString *version;
@property (nonatomic, strong) NSDate *date;
@property (nonatomic, copy) NSArray<YTKACEWNSection *> *sections;
@end

@implementation YTKACEWNRelease
@end

#pragma mark - Parsing

static UIColor *YTKACEWNColor(CGFloat red, CGFloat green, CGFloat blue) {
    return [UIColor colorWithRed:red green:green blue:blue alpha:1.0];
}

static NSArray<YTKACEWNSection *> *YTKACEWNEmptySections(void) {
    NSArray<NSString *> *titles = @[
        YTKACELocalized(@"New features"),
        YTKACELocalized(@"Fixes"),
        YTKACELocalized(@"Known issues"),
    ];
    NSMutableArray<YTKACEWNSection *> *sections = [NSMutableArray array];
    for (NSString *title in titles) {
        YTKACEWNSection *section = [YTKACEWNSection new];
        section.title = title;
        [sections addObject:section];
    }
    return sections;
}

static NSString *YTKACEWNNormalized(NSString *text) {
    NSString *folded = [text stringByFoldingWithOptions:NSDiacriticInsensitiveSearch
                                                  locale:NSLocale.currentLocale];
    return folded.lowercaseString;
}

static NSInteger YTKACEWNSectionIndexForHeading(NSString *line) {
    NSString *normalized = YTKACEWNNormalized(line);
    if ([normalized containsString:@"problem"] || [normalized containsString:@"issue"] ||
        [normalized containsString:@"conocid"] || [normalized containsString:@"limitacion"]) {
        return 2;
    }
    if ([normalized containsString:@"correcc"] || [normalized containsString:@"arregl"] ||
        [normalized containsString:@"fix"] || [normalized containsString:@"solucion"]) {
        return 1;
    }
    return 0;
}

static BOOL YTKACEWNMetaLine(NSString *text) {
    NSString *normalized = YTKACEWNNormalized(text);
    NSArray<NSString *> *prefixes = @[
        @"tweak:", @"base de youtube:", @"youtube base:", @"commit:",
        @"descarga estable", @"stable download", @"build ", @"http",
        @"update sidestore source", @"merge ",
    ];
    for (NSString *prefix in prefixes) {
        if ([normalized hasPrefix:prefix]) return YES;
    }
    return NO;
}

static BOOL YTKACEWNContainsAny(NSString *haystack, NSArray<NSString *> *needles) {
    for (NSString *needle in needles) {
        if ([haystack containsString:needle]) return YES;
    }
    return NO;
}

static YTKACEWNTopic YTKACEWNTopicForText(NSString *title, NSString *detail) {
    NSString *haystack = YTKACEWNNormalized([NSString stringWithFormat:@"%@ %@",
                                              title ?: @"", detail ?: @""]);
    // Design, layout, sheets, buttons and other UI/UX work share one bucket
    // so related changes are grouped under a single card.
    static NSArray<NSString *> *interfaceWords;
    static NSArray<NSString *> *playbackWords;
    static NSArray<NSString *> *downloadWords;
    static NSArray<NSString *> *captionWords;
    static NSArray<NSString *> *homeWords;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        interfaceWords = @[
            @"interfaz", @"interface", @"ui/ux", @"ux", @"hoja", @"sheet", @"tarjeta",
            @"card", @"cabecera", @"header", @"footer", @"pie fijo", @"pie ", @"boton",
            @"button", @"pestana", @"tab bar", @"scroll", @"desplaz", @"area segura",
            @"safe area", @"margen", @"ventana", @"window", @"adapt", @"compact",
            @"proporcion", @"layout", @"diseno", @"design", @"estilo", @"style",
            @"apariencia", @"appearance", @"tema", @"theme", @"glass", @"vidrio",
            @"color", @"icono", @"icon ", @"logo", @"tipografia", @"font", @"titulo",
            @"title", @"animacion", @"animation", @"borde", @"border", @"esquina",
            @"corner", @"pildora", @"pill", @"contraste", @"contrast", @"oscuro",
            @"dark", @"claro", @"light", @"accesib", @"disposicion", @"presentacion",
            @"texto", @"text",
        ];
        playbackWords = @[
            @"reproduc", @"playback", @"player", @"reproductor", @"autoplay",
            @"seek", @"saltar", @"skip", @"loop", @"bucle", @"velocidad", @"speed",
            @"pantalla completa", @"fullscreen", @"audio", @"volumen", @"brillo",
            @"gesto", @"gesture", @"hud", @"pip", @"picture in picture",
            @"imagen en imagen", @"airplay",
        ];
        downloadWords = @[
            @"descarga", @"download", @"guardar", @"save", @"export", @"import",
            @"copia de seguridad", @"backup", @"biblioteca", @"library",
            @"almacenamiento", @"storage",
        ];
        captionWords = @[
            @"subtitulo", @"subtitulos", @"caption", @"transcripcion", @"transcript",
        ];
        homeWords = @[
            @"inicio", @"home", @"feed", @"suscrip", @"subscription", @"busqueda",
            @"search", @"canal", @"channel", @"comentario", @"comment",
            @"navegacion", @"navigation", @"barra superior", @"top bar",
            @"playlist", @"lista de reproduccion", @"historial", @"history",
        ];
    });
    if (YTKACEWNContainsAny(haystack, interfaceWords)) return YTKACEWNTopicInterface;
    if (YTKACEWNContainsAny(haystack, @[@"shorts"])) return YTKACEWNTopicShorts;
    if (YTKACEWNContainsAny(haystack, playbackWords)) return YTKACEWNTopicPlayback;
    if (YTKACEWNContainsAny(haystack, downloadWords)) return YTKACEWNTopicDownloads;
    if (YTKACEWNContainsAny(haystack, captionWords)) return YTKACEWNTopicCaptions;
    if (YTKACEWNContainsAny(haystack, homeWords)) return YTKACEWNTopicHomeFeed;
    return YTKACEWNTopicGeneral;
}

static NSString *YTKACEWNTitleForTopic(YTKACEWNTopic topic) {
    switch (topic) {
        case YTKACEWNTopicInterface:
            return YTKACELocalized(@"Interface");
        case YTKACEWNTopicPlayback:
            return YTKACELocalized(@"Playback");
        case YTKACEWNTopicShorts:
            return YTKACELocalized(@"Shorts");
        case YTKACEWNTopicDownloads:
            return YTKACELocalized(@"Downloads");
        case YTKACEWNTopicCaptions:
            return YTKACELocalized(@"Captions");
        case YTKACEWNTopicHomeFeed:
            return YTKACELocalized(@"Home & Feed");
        case YTKACEWNTopicGeneral:
        default:
            return YTKACELocalized(@"General");
    }
}

static void YTKACEWNApplyStyle(YTKACEWNCategory *category, NSInteger sectionIndex) {
    if (sectionIndex == 2) {
        category.symbol = @"exclamationmark.triangle.fill";
        category.tint = YTKACEWNColor(1.00, 0.62, 0.04);
        return;
    }
    if (sectionIndex == 1) {
        category.symbol = @"wrench.and.screwdriver.fill";
        category.tint = YTKACEWNColor(0.19, 0.82, 0.35);
        return;
    }
    switch (category.topic) {
        case YTKACEWNTopicInterface:
            category.symbol = @"paintbrush.fill";
            category.tint = YTKACEWNColor(0.20, 0.68, 0.94);
            break;
        case YTKACEWNTopicPlayback:
            category.symbol = @"play.rectangle.fill";
            category.tint = YTKACEWNColor(0.98, 0.27, 0.25);
            break;
        case YTKACEWNTopicShorts:
            category.symbol = @"play.rectangle.fill";
            category.tint = YTKACEWNColor(1.00, 0.22, 0.37);
            break;
        case YTKACEWNTopicDownloads:
            category.symbol = @"arrow.down.circle.fill";
            category.tint = YTKACEWNColor(0.19, 0.82, 0.35);
            break;
        case YTKACEWNTopicCaptions:
            category.symbol = @"captions.bubble.fill";
            category.tint = YTKACEWNColor(0.35, 0.82, 1.00);
            break;
        case YTKACEWNTopicHomeFeed:
            category.symbol = @"square.grid.2x2.fill";
            category.tint = YTKACEWNColor(0.20, 0.68, 0.94);
            break;
        case YTKACEWNTopicGeneral:
        default:
            category.symbol = @"sparkles";
            category.tint = YTKACEWNColor(0.65, 0.52, 1.00);
            break;
    }
}

static NSString *YTKACEWNCleanDetail(NSString *text) {
    NSString *clean = [text stringByReplacingOccurrencesOfString:@"**" withString:@""];
    clean = [clean stringByReplacingOccurrencesOfString:@"`" withString:@""];
    return [clean stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static YTKACEWNRelease *YTKACEWNParseRelease(NSDictionary *dictionary) {
    YTKACEWNRelease *release = [YTKACEWNRelease new];
    release.version = YTKACEVersion.length != 0 ? YTKACEVersion : @"";
    id published = dictionary[@"published_at"];
    NSDate *date = nil;
    if ([published isKindOfClass:NSString.class] && [(NSString *)published length] != 0) {
        static NSISO8601DateFormatter *formatter;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            formatter = [NSISO8601DateFormatter new];
            formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime;
        });
        date = [formatter dateFromString:(NSString *)published];
    }
    release.date = date ?: NSDate.date;

    NSMutableArray<YTKACEWNSection *> *sections = [NSMutableArray arrayWithArray:YTKACEWNEmptySections()];
    id bodyValue = dictionary[@"body"];
    NSString *body = [bodyValue isKindOfClass:NSString.class] ? (NSString *)bodyValue : @"";
    NSInteger currentSection = 0;
    NSString *explicitCategory = nil;
    for (NSString *raw in [body componentsSeparatedByCharactersInSet:
                           NSCharacterSet.newlineCharacterSet]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:
                          NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (line.length == 0) continue;
        if ([line hasPrefix:@"###"]) {
            NSString *heading = [[line substringFromIndex:3] stringByTrimmingCharactersInSet:
                                 NSCharacterSet.whitespaceAndNewlineCharacterSet];
            while ([heading hasPrefix:@"#"]) {
                heading = [[heading substringFromIndex:1] stringByTrimmingCharactersInSet:
                           NSCharacterSet.whitespaceAndNewlineCharacterSet];
            }
            explicitCategory = heading.length != 0 ? heading : nil;
            continue;
        }
        if ([line hasPrefix:@"#"]) {
            currentSection = YTKACEWNSectionIndexForHeading(line);
            explicitCategory = nil;
            continue;
        }
        if (![line hasPrefix:@"- "] && ![line hasPrefix:@"* "]) continue;
        NSString *content = [[line substringFromIndex:2] stringByTrimmingCharactersInSet:
                             NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (YTKACEWNMetaLine(content)) continue;

        NSString *itemTitle = nil;
        NSString *detail = content;
        if ([content hasPrefix:@"**"]) {
            NSRange end = [content rangeOfString:@"**" options:0
                                           range:NSMakeRange(2, content.length - 2)];
            if (end.location != NSNotFound) {
                itemTitle = [[content substringWithRange:NSMakeRange(2, end.location - 2)]
                    stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                detail = [content substringFromIndex:NSMaxRange(end)];
                detail = [detail stringByTrimmingCharactersInSet:
                          NSCharacterSet.whitespaceAndNewlineCharacterSet];
                while (detail.length > 0 &&
                       ([detail hasPrefix:@":"] || [detail hasPrefix:@"—"] ||
                        [detail hasPrefix:@"–"] || [detail hasPrefix:@"-"])) {
                    detail = [[detail substringFromIndex:1] stringByTrimmingCharactersInSet:
                              NSCharacterSet.whitespaceAndNewlineCharacterSet];
                }
            }
        }
        itemTitle = YTKACEWNCleanDetail(itemTitle);
        detail = YTKACEWNCleanDetail(detail);
        if (detail.length == 0) {
            if (itemTitle.length == 0) continue;
            detail = itemTitle;
            itemTitle = nil;
        }

        YTKACEWNSection *section = sections[(NSUInteger)currentSection];
        NSString *haystackTitle = explicitCategory.length != 0 ? explicitCategory : itemTitle;
        YTKACEWNTopic topic = YTKACEWNTopicForText(haystackTitle, detail);
        NSString *categoryTitle = explicitCategory;
        if (categoryTitle.length == 0) {
            if (topic == YTKACEWNTopicGeneral && currentSection != 0) {
                categoryTitle = section.title;
            } else {
                categoryTitle = YTKACEWNTitleForTopic(topic);
            }
        }
        YTKACEWNCategory *category = nil;
        for (YTKACEWNCategory *existing in section.categories) {
            if ([existing.title isEqualToString:categoryTitle]) {
                category = existing;
                break;
            }
        }
        if (category == nil) {
            category = [YTKACEWNCategory new];
            category.title = categoryTitle;
            category.topic = topic;
            [section.categories addObject:category];
        }
        YTKACEWNItem *item = [YTKACEWNItem new];
        item.title = itemTitle;
        item.text = detail;
        [category.items addObject:item];
    }

    NSUInteger total = 0;
    for (NSUInteger i = 0; i < sections.count; i++) {
        YTKACEWNSection *section = sections[i];
        for (YTKACEWNCategory *category in section.categories) {
            YTKACEWNApplyStyle(category, (NSInteger)i);
            total += category.items.count;
        }
    }
    if (total == 0) {
        YTKACEWNCategory *fallback = [YTKACEWNCategory new];
        fallback.title = @"YTKACE";
        fallback.topic = YTKACEWNTopicGeneral;
        YTKACEWNItem *item = [YTKACEWNItem new];
        item.text = YTKACELocalized(@"Improvements and fixes. Thanks for updating.");
        [fallback.items addObject:item];
        YTKACEWNApplyStyle(fallback, 0);
        [sections[0].categories addObject:fallback];
    }
    release.sections = sections;
    return release;
}

static YTKACEWNRelease *YTKACEWNFallbackRelease(void) {
    return YTKACEWNParseRelease(@{});
}

#pragma mark - Small views

static void YTKACEWNPinEdges(UIView *child, UIView *parent) {
    child.translatesAutoresizingMaskIntoConstraints = NO;
    [parent addSubview:child];
    [NSLayoutConstraint activateConstraints:@[
        [child.topAnchor constraintEqualToAnchor:parent.topAnchor],
        [child.bottomAnchor constraintEqualToAnchor:parent.bottomAnchor],
        [child.leadingAnchor constraintEqualToAnchor:parent.leadingAnchor],
        [child.trailingAnchor constraintEqualToAnchor:parent.trailingAnchor],
    ]];
}

@interface YTKACEWNLogoView : UIView
@end

@implementation YTKACEWNLogoView
+ (Class)layerClass {
    return CAGradientLayer.class;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self != nil) {
        self.layer.cornerRadius = 16.0;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.masksToBounds = YES;
        self.layer.borderWidth = 1.0;
        self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.12].CGColor;
        CAGradientLayer *gradient = (CAGradientLayer *)self.layer;
        gradient.colors = @[
            (id)[UIColor colorWithWhite:0.27 alpha:1.0].CGColor,
            (id)[UIColor colorWithWhite:0.10 alpha:1.0].CGColor,
        ];
        gradient.startPoint = CGPointMake(0.5, 0.0);
        gradient.endPoint = CGPointMake(0.5, 1.0);
        UILabel *letter = [UILabel new];
        letter.translatesAutoresizingMaskIntoConstraints = NO;
        letter.text = @"Y";
        letter.textAlignment = NSTextAlignmentCenter;
        letter.textColor = UIColor.whiteColor;
        letter.font = [UIFont systemFontOfSize:38.0 weight:UIFontWeightHeavy];
        letter.layer.shadowColor = YTKACEAccentColor().CGColor;
        letter.layer.shadowRadius = 9.0;
        letter.layer.shadowOpacity = 0.85;
        letter.layer.shadowOffset = CGSizeZero;
        [self addSubview:letter];
        [NSLayoutConstraint activateConstraints:@[
            [letter.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [letter.centerYAnchor constraintEqualToAnchor:self.centerYAnchor constant:-1.0],
        ]];
    }
    return self;
}
@end

@interface YTKACEWNFadeView : UIView
@end

@implementation YTKACEWNFadeView
+ (Class)layerClass {
    return CAGradientLayer.class;
}
@end

@interface YTKACEWNIconTile : UIView
- (instancetype)initWithSymbol:(NSString *)symbol tint:(UIColor *)tint;
@end

@implementation YTKACEWNIconTile
- (instancetype)initWithSymbol:(NSString *)symbol tint:(UIColor *)tint {
    self = [super initWithFrame:CGRectZero];
    if (self != nil) {
        self.backgroundColor = tint;
        self.layer.cornerRadius = 9.0;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        UIImageView *icon = [UIImageView new];
        icon.translatesAutoresizingMaskIntoConstraints = NO;
        icon.contentMode = UIViewContentModeScaleAspectFit;
        icon.tintColor = UIColor.whiteColor;
        UIImageSymbolConfiguration *configuration = [UIImageSymbolConfiguration
            configurationWithPointSize:15.0 weight:UIImageSymbolWeightSemibold];
        icon.image = [[UIImage systemImageNamed:symbol] imageWithConfiguration:configuration];
        [self addSubview:icon];
        [NSLayoutConstraint activateConstraints:@[
            [icon.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [icon.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        ]];
    }
    return self;
}
@end

@interface YTKACEWNCardView : UIView
- (instancetype)initWithCategory:(YTKACEWNCategory *)category;
@end

@implementation YTKACEWNCardView
- (instancetype)initWithCategory:(YTKACEWNCategory *)category {
    self = [super initWithFrame:CGRectZero];
    if (self != nil) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
        self.layer.cornerRadius = 18.0;
        self.layer.cornerCurve = kCACornerCurveContinuous;

        YTKACEWNIconTile *tile = [[YTKACEWNIconTile alloc] initWithSymbol:category.symbol
                                                                      tint:category.tint];
        tile.translatesAutoresizingMaskIntoConstraints = NO;
        [NSLayoutConstraint activateConstraints:@[
            [tile.widthAnchor constraintEqualToConstant:34.0],
            [tile.heightAnchor constraintEqualToConstant:34.0],
        ]];

        UILabel *title = [UILabel new];
        title.text = category.title;
        title.font = [UIFont systemFontOfSize:16.5 weight:UIFontWeightBold];
        title.textColor = UIColor.whiteColor;
        title.numberOfLines = 2;
        [title setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                               forAxis:UILayoutConstraintAxisHorizontal];

        UILabel *count = [UILabel new];
        count.text = [NSString stringWithFormat:@"%lu", (unsigned long)category.items.count];
        count.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightMedium];
        count.textColor = [UIColor colorWithWhite:1.0 alpha:0.45];
        [count setContentCompressionResistancePriority:UILayoutPriorityRequired
                                               forAxis:UILayoutConstraintAxisHorizontal];

        UIView *spacer = [UIView new];
        [spacer setContentHuggingPriority:1.0 forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[tile, title, spacer, count]];
        header.axis = UILayoutConstraintAxisHorizontal;
        header.alignment = UIStackViewAlignmentCenter;
        header.spacing = 11.0;

        UIStackView *body = [UIStackView new];
        body.axis = UILayoutConstraintAxisVertical;
        body.spacing = 0.0;
        CGFloat hairline = 1.0 / MAX(1.0, UIScreen.mainScreen.scale);
        [category.items enumerateObjectsUsingBlock:^(YTKACEWNItem *item, NSUInteger index, BOOL *stop) {
            (void)stop;
            if (index > 0) {
                UIView *separator = [UIView new];
                separator.translatesAutoresizingMaskIntoConstraints = NO;
                separator.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
                [separator.heightAnchor constraintEqualToConstant:hairline].active = YES;
                [body addArrangedSubview:separator];
            }
            UIView *row = [UIView new];
            row.translatesAutoresizingMaskIntoConstraints = NO;
            UIView *dot = [UIView new];
            dot.translatesAutoresizingMaskIntoConstraints = NO;
            dot.backgroundColor = category.tint;
            dot.layer.cornerRadius = 3.25;
            UILabel *label = [UILabel new];
            label.translatesAutoresizingMaskIntoConstraints = NO;
            label.numberOfLines = 0;
            NSMutableParagraphStyle *paragraph = [NSMutableParagraphStyle new];
            paragraph.lineSpacing = 3.0;
            NSString *text = item.title.length != 0
                ? [NSString stringWithFormat:@"%@: %@", item.title, item.text]
                : item.text;
            NSMutableAttributedString *attributed = [[NSMutableAttributedString alloc]
                initWithString:text attributes:@{
                    NSFontAttributeName: [UIFont systemFontOfSize:15.0 weight:UIFontWeightRegular],
                    NSForegroundColorAttributeName: [UIColor colorWithWhite:1.0 alpha:0.82],
                    NSParagraphStyleAttributeName: paragraph,
                }];
            if (item.title.length != 0) {
                NSRange titleRange = NSMakeRange(0, item.title.length + 1);
                [attributed addAttribute:NSFontAttributeName
                                    value:[UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold]
                                    range:titleRange];
                [attributed addAttribute:NSForegroundColorAttributeName
                                    value:[UIColor colorWithWhite:1.0 alpha:0.95]
                                    range:titleRange];
            }
            label.attributedText = attributed;
            [row addSubview:dot];
            [row addSubview:label];
            [NSLayoutConstraint activateConstraints:@[
                [label.topAnchor constraintEqualToAnchor:row.topAnchor constant:9.0],
                [label.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:-9.0],
                [label.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:18.0],
                [label.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
                [dot.leadingAnchor constraintEqualToAnchor:row.leadingAnchor constant:1.0],
                [dot.topAnchor constraintEqualToAnchor:label.topAnchor constant:7.0],
                [dot.widthAnchor constraintEqualToConstant:6.5],
                [dot.heightAnchor constraintEqualToConstant:6.5],
            ]];
            [body addArrangedSubview:row];
        }];

        UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:@[header, body]];
        content.translatesAutoresizingMaskIntoConstraints = NO;
        content.axis = UILayoutConstraintAxisVertical;
        content.spacing = 10.0;
        [self addSubview:content];
        [NSLayoutConstraint activateConstraints:@[
            [content.topAnchor constraintEqualToAnchor:self.topAnchor constant:14.0],
            [content.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-14.0],
            [content.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:14.0],
            [content.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-14.0],
        ]];
    }
    return self;
}
@end

#pragma mark - Panel

@interface YTKACEWNPanel : UIView
@property (nonatomic, strong) YTKACEWNRelease *releaseInfo;
@property (nonatomic, strong) UIView *sheet;
@property (nonatomic, strong) UIView *logoWrap;
@property (nonatomic, strong) UIStackView *headerStack;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *forkLabel;
@property (nonatomic, strong) UILabel *subtitleLabel;
@property (nonatomic, strong) UIView *pillsWrap;
@property (nonatomic, strong) UIView *tabsView;
@property (nonatomic, strong) UIScrollView *scroll;
@property (nonatomic, strong) UIStackView *cardsStack;
@property (nonatomic, strong) NSArray<UIButton *> *tabButtons;
@property (nonatomic, strong) UIButton *continueButton;
@property (nonatomic, strong) UIButton *releasesButton;
@property (nonatomic, strong) NSLayoutConstraint *sheetWidthConstraint;
@property (nonatomic, strong) NSLayoutConstraint *sheetTopConstraint;
@property (nonatomic, strong) NSLayoutConstraint *sheetBottomConstraint;
@property (nonatomic, strong) NSLayoutConstraint *logoWidthConstraint;
@property (nonatomic, strong) NSLayoutConstraint *logoHeightConstraint;
@property (nonatomic, strong) NSLayoutConstraint *dragHeightConstraint;
@property (nonatomic, strong) NSLayoutConstraint *headerTopConstraint;
@property (nonatomic, strong) NSLayoutConstraint *scrollTopConstraint;
@property (nonatomic, strong) NSLayoutConstraint *tabsHeightConstraint;
@property (nonatomic, strong) NSLayoutConstraint *continueHeightConstraint;
@property (nonatomic, strong) NSLayoutConstraint *releasesHeightConstraint;
@property (nonatomic, strong) NSLayoutConstraint *footerTopConstraint;
@property (nonatomic, strong) NSLayoutConstraint *releasesTopConstraint;
@property (nonatomic, strong) NSLayoutConstraint *footerBottomConstraint;
@property (nonatomic, assign) NSUInteger selectedSection;
@property (nonatomic, assign) BOOL compactLayout;
@property (nonatomic, assign) BOOL dismissing;

- (instancetype)initWithFrame:(CGRect)frame release:(YTKACEWNRelease *)release;
- (UIView *)pillWithSymbol:(NSString *)symbol title:(NSString *)title color:(UIColor *)color;
- (void)animateIn;
- (void)selectSection:(NSUInteger)index;
- (void)reloadCards;
- (UIView *)emptyCardForSection:(YTKACEWNSection *)section;
- (void)dismissWithCompletion:(void (^ _Nullable)(void))completion;
- (void)handlePan:(UIPanGestureRecognizer *)pan;
- (void)updateScreenInsets;
- (void)applyCompactLayout:(BOOL)compact;
@end

@implementation YTKACEWNPanel

- (instancetype)initWithFrame:(CGRect)frame release:(YTKACEWNRelease *)release {
    self = [super initWithFrame:frame];
    if (self == nil) return nil;
    _releaseInfo = release;
    _selectedSection = 0;
    self.tag = YTKACEWhatsNewPanelTag;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.58];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

    // A floating card: 16 pt inside the window's safe area on every side,
    // capped in width and height. The internal layout is content-driven, so
    // short sections make a shorter sheet and long ones scroll.
    UIView *sheet = [UIView new];
    sheet.translatesAutoresizingMaskIntoConstraints = NO;
    const CGFloat hairline = 1.0 / MAX(1.0, UIScreen.mainScreen.scale);
    sheet.layer.cornerRadius = 32.0;
    sheet.layer.cornerCurve = kCACornerCurveContinuous;
    sheet.layer.borderWidth = hairline;
    sheet.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.08].CGColor;
    sheet.clipsToBounds = YES;
    sheet.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [self addSubview:sheet];
    _sheet = sheet;

    _sheetWidthConstraint = [sheet.widthAnchor constraintEqualToConstant:
        MIN(480.0, MAX(240.0, CGRectGetWidth(frame) - 32.0))];
    _sheetTopConstraint = [sheet.topAnchor constraintGreaterThanOrEqualToAnchor:self.topAnchor constant:16.0];
    _sheetBottomConstraint = [sheet.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-16.0];
    [NSLayoutConstraint activateConstraints:@[
        [sheet.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        _sheetWidthConstraint,
        _sheetBottomConstraint,
        _sheetTopConstraint,
        [sheet.heightAnchor constraintLessThanOrEqualToConstant:780.0],
    ]];

    // What's New always follows the selected glass style when Liquid Glass is
    // available, independent of the generic toasts toggle. The style decides
    // the glass recipe; the contrast scrim keeps the dark copy legible over
    // bright pages and video without hiding the glass.
    BOOL hasGlass = YTKACEApplyGlassBackgroundAlways(sheet, YES);
    if (hasGlass) {
        const CGFloat scrimAlpha = YTKACEDensePanelContrastScrimAlphaForStyle(
            YTKACEPlayerGlassStyle());
        UIView *scrim = [UIView new];
        scrim.tag = YTKACEContrastScrimTag;
        scrim.userInteractionEnabled = NO;
        scrim.backgroundColor = [UIColor colorWithWhite:0.0 alpha:scrimAlpha];
        YTKACEWNPinEdges(scrim, sheet);
    } else {
        sheet.backgroundColor = [UIColor colorWithWhite:0.065 alpha:1.0];
    }

    UIView *dragArea = [UIView new];
    dragArea.translatesAutoresizingMaskIntoConstraints = NO;
    [sheet addSubview:dragArea];
    UIView *grabber = [UIView new];
    grabber.translatesAutoresizingMaskIntoConstraints = NO;
    grabber.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.35];
    grabber.layer.cornerRadius = 2.25;
    [dragArea addSubview:grabber];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self
                                                                          action:@selector(handlePan:)];
    [dragArea addGestureRecognizer:pan];
    _dragHeightConstraint = [dragArea.heightAnchor constraintEqualToConstant:28.0];
    [NSLayoutConstraint activateConstraints:@[
        [dragArea.topAnchor constraintEqualToAnchor:sheet.topAnchor],
        [dragArea.leadingAnchor constraintEqualToAnchor:sheet.leadingAnchor],
        [dragArea.trailingAnchor constraintEqualToAnchor:sheet.trailingAnchor],
        _dragHeightConstraint,
        [grabber.topAnchor constraintEqualToAnchor:dragArea.topAnchor constant:9.0],
        [grabber.centerXAnchor constraintEqualToAnchor:dragArea.centerXAnchor],
        [grabber.widthAnchor constraintEqualToConstant:36.0],
        [grabber.heightAnchor constraintEqualToConstant:4.5],
    ]];

    // Header: app mark, title, version/date, counters, tabs.
    YTKACEWNLogoView *logo = [[YTKACEWNLogoView alloc] initWithFrame:CGRectZero];
    logo.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *logoWrap = [UIView new];
    logoWrap.translatesAutoresizingMaskIntoConstraints = NO;
    [logoWrap addSubview:logo];
    _logoWidthConstraint = [logo.widthAnchor constraintEqualToConstant:64.0];
    _logoHeightConstraint = [logo.heightAnchor constraintEqualToConstant:64.0];
    [NSLayoutConstraint activateConstraints:@[
        [logo.topAnchor constraintEqualToAnchor:logoWrap.topAnchor],
        [logo.bottomAnchor constraintEqualToAnchor:logoWrap.bottomAnchor],
        [logo.centerXAnchor constraintEqualToAnchor:logoWrap.centerXAnchor],
        _logoWidthConstraint,
        _logoHeightConstraint,
    ]];
    _logoWrap = logoWrap;

    UILabel *title = [UILabel new];
    title.text = YTKACELocalized(@"What's new in YTKACE");
    title.font = [UIFont systemFontOfSize:27.0 weight:UIFontWeightHeavy];
    title.textColor = UIColor.whiteColor;
    title.textAlignment = NSTextAlignmentCenter;
    title.adjustsFontSizeToFitWidth = YES;
    title.minimumScaleFactor = 0.7;
    title.numberOfLines = 1;
    _titleLabel = title;

    UILabel *fork = [UILabel new];
    fork.text = @"(Fork @PONCE54958)";
    fork.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    fork.textColor = YTKACEWNColor(0.65, 0.52, 1.00);
    fork.textAlignment = NSTextAlignmentCenter;
    fork.numberOfLines = 1;
    fork.adjustsFontSizeToFitWidth = YES;
    fork.minimumScaleFactor = 0.75;
    _forkLabel = fork;

    UILabel *subtitle = [UILabel new];
    NSDateFormatter *dateFormatter = [NSDateFormatter new];
    dateFormatter.dateStyle = NSDateFormatterMediumStyle;
    dateFormatter.timeStyle = NSDateFormatterNoStyle;
    NSString *dateText = release.date != nil ? [dateFormatter stringFromDate:release.date] : @"";
    subtitle.text = dateText.length != 0
        ? [NSString stringWithFormat:@"v%@ · %@", release.version, dateText]
        : [NSString stringWithFormat:@"v%@", release.version];
    subtitle.font = [UIFont systemFontOfSize:14.5 weight:UIFontWeightMedium];
    subtitle.textColor = [UIColor colorWithWhite:1.0 alpha:0.68];
    subtitle.textAlignment = NSTextAlignmentCenter;
    subtitle.numberOfLines = 1;
    subtitle.adjustsFontSizeToFitWidth = YES;
    subtitle.minimumScaleFactor = 0.75;
    _subtitleLabel = subtitle;

    NSArray<YTKACEWNSection *> *sections = release.sections;
    NSUInteger newCount = sections.count > 0 ? [sections[0] itemCount] : 0;
    NSUInteger fixCount = sections.count > 1 ? [sections[1] itemCount] : 0;
    UIView *pillsWrap = [UIView new];
    pillsWrap.translatesAutoresizingMaskIntoConstraints = NO;
    UIColor *purple = YTKACEWNColor(0.65, 0.52, 1.00);
    UIColor *green = YTKACEWNColor(0.19, 0.82, 0.35);
    UIStackView *pills = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self pillWithSymbol:@"sparkles"
                       title:[NSString stringWithFormat:@"%lu %@", (unsigned long)newCount,
                              YTKACELocalized(@"new")]
                       color:purple],
        [self pillWithSymbol:@"wrench.and.screwdriver.fill"
                       title:[NSString stringWithFormat:@"%lu %@", (unsigned long)fixCount,
                              YTKACELocalized(@"fixes")]
                       color:green],
    ]];
    pills.translatesAutoresizingMaskIntoConstraints = NO;
    pills.axis = UILayoutConstraintAxisHorizontal;
    pills.alignment = UIStackViewAlignmentCenter;
    pills.distribution = UIStackViewDistributionFill;
    pills.spacing = 8.0;
    [pillsWrap addSubview:pills];
    [NSLayoutConstraint activateConstraints:@[
        [pills.topAnchor constraintEqualToAnchor:pillsWrap.topAnchor],
        [pills.bottomAnchor constraintEqualToAnchor:pillsWrap.bottomAnchor],
        [pills.centerXAnchor constraintEqualToAnchor:pillsWrap.centerXAnchor],
        [pills.leadingAnchor constraintGreaterThanOrEqualToAnchor:pillsWrap.leadingAnchor],
        [pills.trailingAnchor constraintLessThanOrEqualToAnchor:pillsWrap.trailingAnchor],
    ]];
    _pillsWrap = pillsWrap;

    UIView *tabsView = [UIView new];
    tabsView.translatesAutoresizingMaskIntoConstraints = NO;
    tabsView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.06];
    tabsView.layer.cornerRadius = 14.0;
    tabsView.layer.cornerCurve = kCACornerCurveContinuous;
    NSMutableArray<UIButton *> *tabButtons = [NSMutableArray array];
    NSMutableArray<UIView *> *tabItems = [NSMutableArray array];
    for (NSUInteger i = 0; i < sections.count; i++) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
        button.tag = (NSInteger)i;
        [button setTitle:sections[i].title forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
        button.titleLabel.adjustsFontSizeToFitWidth = YES;
        button.titleLabel.minimumScaleFactor = 0.65;
        button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        button.layer.cornerRadius = 11.0;
        button.layer.cornerCurve = kCACornerCurveContinuous;
        __weak YTKACEWNPanel *weakSelf = self;
        [button addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
            YTKACEWNPanel *strongSelf = weakSelf;
            if (strongSelf != nil) [strongSelf selectSection:i];
        }] forControlEvents:UIControlEventTouchUpInside];
        [tabButtons addObject:button];
        [tabItems addObject:button];
    }
    UIStackView *tabs = [[UIStackView alloc] initWithArrangedSubviews:tabItems];
    tabs.translatesAutoresizingMaskIntoConstraints = NO;
    tabs.axis = UILayoutConstraintAxisHorizontal;
    tabs.distribution = UIStackViewDistributionFillEqually;
    tabs.spacing = 0.0;
    [tabsView addSubview:tabs];
    _tabsHeightConstraint = [tabsView.heightAnchor constraintEqualToConstant:44.0];
    [NSLayoutConstraint activateConstraints:@[
        _tabsHeightConstraint,
        [tabs.topAnchor constraintEqualToAnchor:tabsView.topAnchor constant:3.0],
        [tabs.bottomAnchor constraintEqualToAnchor:tabsView.bottomAnchor constant:-3.0],
        [tabs.leadingAnchor constraintEqualToAnchor:tabsView.leadingAnchor constant:3.0],
        [tabs.trailingAnchor constraintEqualToAnchor:tabsView.trailingAnchor constant:-3.0],
    ]];
    _tabsView = tabsView;
    _tabButtons = tabButtons;

    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[
        logoWrap, title, fork, subtitle, pillsWrap, tabsView,
    ]];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    header.axis = UILayoutConstraintAxisVertical;
    header.alignment = UIStackViewAlignmentFill;
    header.spacing = 0.0;
    [header setCustomSpacing:12.0 afterView:logoWrap];
    [header setCustomSpacing:2.0 afterView:title];
    [header setCustomSpacing:4.0 afterView:fork];
    [header setCustomSpacing:14.0 afterView:subtitle];
    [header setCustomSpacing:16.0 afterView:pillsWrap];
    [sheet addSubview:header];
    _headerStack = header;
    _headerTopConstraint = [header.topAnchor constraintEqualToAnchor:dragArea.bottomAnchor constant:8.0];
    [NSLayoutConstraint activateConstraints:@[
        _headerTopConstraint,
        [header.leadingAnchor constraintEqualToAnchor:sheet.leadingAnchor constant:18.0],
        [header.trailingAnchor constraintEqualToAnchor:sheet.trailingAnchor constant:-18.0],
    ]];

    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.showsVerticalScrollIndicator = YES;
    scroll.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    scroll.alwaysBounceVertical = NO;
    scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    [sheet addSubview:scroll];
    _scroll = scroll;
    UIStackView *cards = [UIStackView new];
    cards.translatesAutoresizingMaskIntoConstraints = NO;
    cards.axis = UILayoutConstraintAxisVertical;
    cards.spacing = 12.0;
    [scroll addSubview:cards];
    _cardsStack = cards;
    _scrollTopConstraint = [scroll.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:6.0];
    NSLayoutConstraint *fitHeight = [scroll.heightAnchor constraintEqualToAnchor:cards.heightAnchor
                                                                       constant:28.0];
    fitHeight.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        _scrollTopConstraint,
        [scroll.leadingAnchor constraintEqualToAnchor:sheet.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:sheet.trailingAnchor],
        [scroll.contentLayoutGuide.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor],
        [cards.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:8.0],
        [cards.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-20.0],
        [cards.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:16.0],
        [cards.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-16.0],
    ]];
    fitHeight.active = YES;

    // Fixed footer: the main button stays reachable while only the cards scroll.
    UIView *footer = [UIView new];
    footer.translatesAutoresizingMaskIntoConstraints = NO;
    footer.backgroundColor = UIColor.clearColor;
    [sheet addSubview:footer];
    YTKACEWNFadeView *fade = [YTKACEWNFadeView new];
    fade.userInteractionEnabled = NO;
    fade.translatesAutoresizingMaskIntoConstraints = NO;
    CAGradientLayer *fadeLayer = (CAGradientLayer *)fade.layer;
    if (hasGlass) {
        // Keep the glass visible behind the footer while still fading the
        // scrolling cards out under the Continue button. Clear uses the thin
        // clear glass without material, so it keeps a much lighter fade so the
        // footer does not turn black; Dark already has its own tinted glass.
        const CGFloat footerScrim = YTKACEDensePanelContrastScrimAlphaForStyle(
            YTKACEPlayerGlassStyle());
        const CGFloat fadeMax = YTKACEPlayerGlassStyle() == YTKACEGlassStyleClear
            ? 0.42
            : MIN(0.90, 0.60 + footerScrim * 0.50);
        fadeLayer.colors = @[
            (id)[UIColor colorWithWhite:0.0 alpha:0.0].CGColor,
            (id)[UIColor colorWithWhite:0.0 alpha:fadeMax * 0.82].CGColor,
            (id)[UIColor colorWithWhite:0.0 alpha:fadeMax].CGColor,
        ];
    } else {
        fadeLayer.colors = @[
            (id)[UIColor colorWithWhite:0.065 alpha:0.0].CGColor,
            (id)[UIColor colorWithWhite:0.065 alpha:0.94].CGColor,
            (id)[UIColor colorWithWhite:0.065 alpha:0.99].CGColor,
        ];
    }
    fadeLayer.locations = @[@0.0, @0.45, @1.0];
    fadeLayer.startPoint = CGPointMake(0.5, 0.0);
    fadeLayer.endPoint = CGPointMake(0.5, 1.0);
    [footer addSubview:fade];
    [NSLayoutConstraint activateConstraints:@[
        [fade.topAnchor constraintEqualToAnchor:footer.topAnchor],
        [fade.bottomAnchor constraintEqualToAnchor:footer.bottomAnchor],
        [fade.leadingAnchor constraintEqualToAnchor:footer.leadingAnchor],
        [fade.trailingAnchor constraintEqualToAnchor:footer.trailingAnchor],
    ]];
    UIView *separator = [UIView new];
    separator.translatesAutoresizingMaskIntoConstraints = NO;
    separator.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.08];
    [footer addSubview:separator];
    [NSLayoutConstraint activateConstraints:@[
        [separator.topAnchor constraintEqualToAnchor:footer.topAnchor],
        [separator.leadingAnchor constraintEqualToAnchor:footer.leadingAnchor],
        [separator.trailingAnchor constraintEqualToAnchor:footer.trailingAnchor],
        [separator.heightAnchor constraintEqualToConstant:hairline],
    ]];

    UIButton *continueButton = [UIButton buttonWithType:UIButtonTypeCustom];
    continueButton.translatesAutoresizingMaskIntoConstraints = NO;
    [continueButton setTitle:YTKACELocalized(@"Continue") forState:UIControlStateNormal];
    [continueButton setTitleColor:UIColor.blackColor forState:UIControlStateNormal];
    continueButton.titleLabel.font = [UIFont systemFontOfSize:17.5 weight:UIFontWeightBold];
    continueButton.backgroundColor = UIColor.whiteColor;
    continueButton.layer.cornerRadius = 25.0;
    continueButton.layer.cornerCurve = kCACornerCurveContinuous;
    __weak YTKACEWNPanel *weakPanel = self;
    [continueButton addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        [weakPanel dismissWithCompletion:nil];
    }] forControlEvents:UIControlEventTouchUpInside];
    _continueButton = continueButton;

    UIButton *releasesButton = [UIButton buttonWithType:UIButtonTypeSystem];
    releasesButton.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *releasesConfig = [UIImageSymbolConfiguration
        configurationWithPointSize:13.0 weight:UIImageSymbolWeightSemibold];
    [releasesButton setImage:[[UIImage systemImageNamed:@"clock.arrow.circlepath"]
        imageWithConfiguration:releasesConfig] forState:UIControlStateNormal];
    [releasesButton setTitle:[@"  " stringByAppendingString:YTKACELocalized(@"Releases")]
                    forState:UIControlStateNormal];
    releasesButton.tintColor = [UIColor colorWithWhite:1.0 alpha:0.68];
    releasesButton.titleLabel.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    [releasesButton setTitleColor:[UIColor colorWithWhite:1.0 alpha:0.68]
                         forState:UIControlStateNormal];
    [releasesButton addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        YTKACEWNPanel *strongSelf = weakPanel;
        if (strongSelf == nil) return;
        NSURL *page = [NSURL URLWithString:YTKACEWhatsNewReleasesPage];
        [strongSelf dismissWithCompletion:^{
            if (page != nil) {
                [UIApplication.sharedApplication openURL:page options:@{}
                                       completionHandler:nil];
            }
        }];
    }] forControlEvents:UIControlEventTouchUpInside];
    _releasesButton = releasesButton;

    [footer addSubview:continueButton];
    [footer addSubview:releasesButton];
    _footerTopConstraint = [continueButton.topAnchor constraintEqualToAnchor:footer.topAnchor constant:14.0];
    _continueHeightConstraint = [continueButton.heightAnchor constraintEqualToConstant:50.0];
    _releasesTopConstraint = [releasesButton.topAnchor constraintEqualToAnchor:continueButton.bottomAnchor
                                                                        constant:4.0];
    _releasesHeightConstraint = [releasesButton.heightAnchor constraintEqualToConstant:34.0];
    _footerBottomConstraint = [releasesButton.bottomAnchor constraintEqualToAnchor:footer.bottomAnchor
                                                                           constant:-8.0];
    [NSLayoutConstraint activateConstraints:@[
        [footer.leadingAnchor constraintEqualToAnchor:sheet.leadingAnchor],
        [footer.trailingAnchor constraintEqualToAnchor:sheet.trailingAnchor],
        [footer.bottomAnchor constraintEqualToAnchor:sheet.bottomAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:footer.topAnchor],
        _footerTopConstraint,
        [continueButton.leadingAnchor constraintEqualToAnchor:footer.leadingAnchor constant:18.0],
        [continueButton.trailingAnchor constraintEqualToAnchor:footer.trailingAnchor constant:-18.0],
        _continueHeightConstraint,
        _releasesTopConstraint,
        [releasesButton.centerXAnchor constraintEqualToAnchor:footer.centerXAnchor],
        _releasesHeightConstraint,
        _footerBottomConstraint,
    ]];

    [self applyCompactLayout:CGRectGetHeight(frame) < 600.0];
    [self selectSection:0];
    return self;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self setNeedsLayout];
}

- (void)safeAreaInsetsDidChange {
    [super safeAreaInsetsDidChange];
    [self setNeedsLayout];
}

- (void)updateScreenInsets {
    UIEdgeInsets insets = self.safeAreaInsets;
    UIWindow *window = self.window;
    if (window != nil) {
        UIEdgeInsets windowInsets = window.safeAreaInsets;
        insets.top = MAX(insets.top, windowInsets.top);
        insets.left = MAX(insets.left, windowInsets.left);
        insets.bottom = MAX(insets.bottom, windowInsets.bottom);
        insets.right = MAX(insets.right, windowInsets.right);
        UIView *rootView = window.rootViewController.view;
        if (rootView != nil) {
            UIEdgeInsets rootInsets = rootView.safeAreaInsets;
            insets.top = MAX(insets.top, rootInsets.top);
            insets.left = MAX(insets.left, rootInsets.left);
            insets.bottom = MAX(insets.bottom, rootInsets.bottom);
            insets.right = MAX(insets.right, rootInsets.right);
        }
    }
    CGFloat availableWidth = CGRectGetWidth(self.bounds) - insets.left - insets.right - 32.0;
    self.sheetWidthConstraint.constant = MAX(240.0, MIN(480.0, availableWidth));
    self.sheetTopConstraint.constant = insets.top + 16.0;
    self.sheetBottomConstraint.constant = -(insets.bottom + 16.0);
}

- (void)applyCompactLayout:(BOOL)compact {
    self.compactLayout = compact;
    self.logoWrap.hidden = compact;
    self.logoWidthConstraint.constant = compact ? 0.0 : 64.0;
    self.logoHeightConstraint.constant = compact ? 0.0 : 64.0;
    self.titleLabel.font = [UIFont systemFontOfSize:(compact ? 20.0 : 27.0)
                                             weight:UIFontWeightHeavy];
    self.forkLabel.font = [UIFont systemFontOfSize:(compact ? 12.5 : 14.0)
                                            weight:UIFontWeightSemibold];
    self.subtitleLabel.font = [UIFont systemFontOfSize:(compact ? 12.5 : 14.5)
                                                weight:UIFontWeightMedium];
    self.dragHeightConstraint.constant = compact ? 24.0 : 28.0;
    self.headerTopConstraint.constant = compact ? 2.0 : 8.0;
    self.scrollTopConstraint.constant = compact ? 4.0 : 6.0;
    self.tabsHeightConstraint.constant = compact ? 36.0 : 44.0;
    self.continueHeightConstraint.constant = compact ? 44.0 : 50.0;
    self.continueButton.layer.cornerRadius = self.continueHeightConstraint.constant / 2.0;
    self.continueButton.titleLabel.font = [UIFont systemFontOfSize:(compact ? 16.0 : 17.5)
                                                            weight:UIFontWeightBold];
    self.releasesHeightConstraint.constant = compact ? 30.0 : 34.0;
    self.releasesButton.titleLabel.font = [UIFont systemFontOfSize:(compact ? 13.0 : 14.0)
                                                            weight:UIFontWeightSemibold];
    self.footerTopConstraint.constant = compact ? 8.0 : 14.0;
    self.releasesTopConstraint.constant = compact ? 2.0 : 4.0;
    self.footerBottomConstraint.constant = compact ? -6.0 : -8.0;
    UIFont *tabFont = [UIFont systemFontOfSize:(compact ? 12.5 : 13.5)
                                       weight:UIFontWeightSemibold];
    for (UIButton *button in self.tabButtons) button.titleLabel.font = tabFont;
    [self.headerStack setCustomSpacing:(compact ? 4.0 : 12.0) afterView:self.logoWrap];
    [self.headerStack setCustomSpacing:(compact ? 1.0 : 2.0) afterView:self.titleLabel];
    [self.headerStack setCustomSpacing:(compact ? 2.0 : 4.0) afterView:self.forkLabel];
    [self.headerStack setCustomSpacing:(compact ? 8.0 : 14.0) afterView:self.subtitleLabel];
    [self.headerStack setCustomSpacing:(compact ? 8.0 : 16.0) afterView:self.pillsWrap];
    self.sheet.layer.cornerRadius = compact ? 26.0 : 32.0;
    for (UIView *subview in self.sheet.subviews) {
        if (subview.tag == YTKACEGlassViewTag || subview.tag == YTKACEMaterialViewTag) {
            subview.layer.cornerRadius = self.sheet.layer.cornerRadius;
        }
    }
}

- (UIView *)pillWithSymbol:(NSString *)symbol title:(NSString *)title color:(UIColor *)color {
    UIView *pill = [UIView new];
    pill.translatesAutoresizingMaskIntoConstraints = NO;
    pill.backgroundColor = [color colorWithAlphaComponent:0.16];
    pill.layer.cornerRadius = 15.0;
    pill.layer.cornerCurve = kCACornerCurveContinuous;
    [pill setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                          forAxis:UILayoutConstraintAxisHorizontal];
    UIImageView *icon = [UIImageView new];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.tintColor = color;
    UIImageSymbolConfiguration *configuration = [UIImageSymbolConfiguration
        configurationWithPointSize:12.0 weight:UIImageSymbolWeightSemibold];
    icon.image = [[UIImage systemImageNamed:symbol] imageWithConfiguration:configuration];
    UILabel *label = [UILabel new];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = title;
    label.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightSemibold];
    label.textColor = color;
    label.numberOfLines = 1;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.72;
    [label setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                            forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, label]];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 5.0;
    [pill addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [pill.heightAnchor constraintEqualToConstant:30.0],
        [row.topAnchor constraintEqualToAnchor:pill.topAnchor constant:6.0],
        [row.bottomAnchor constraintEqualToAnchor:pill.bottomAnchor constant:-6.0],
        [row.leadingAnchor constraintEqualToAnchor:pill.leadingAnchor constant:11.0],
        [row.trailingAnchor constraintEqualToAnchor:pill.trailingAnchor constant:-11.0],
    ]];
    return pill;
}

- (void)selectSection:(NSUInteger)index {
    if (self.releaseInfo.sections.count == 0) return;
    if (index >= self.releaseInfo.sections.count) index = 0;
    self.selectedSection = index;
    [self.tabButtons enumerateObjectsUsingBlock:^(UIButton *button, NSUInteger i, BOOL *stop) {
        (void)stop;
        BOOL selected = i == index;
        button.selected = selected;
        button.backgroundColor = selected ? [UIColor colorWithWhite:1.0 alpha:0.18] : UIColor.clearColor;
        [button setTitleColor:selected ? UIColor.whiteColor
                                     : [UIColor colorWithWhite:1.0 alpha:0.70]
                         forState:UIControlStateNormal];
    }];
    [self reloadCards];
    [self.scroll setContentOffset:CGPointMake(0.0, -self.scroll.adjustedContentInset.top) animated:NO];
    [self setNeedsLayout];
    [UIView animateWithDuration:0.22 delay:0.0
                        options:UIViewAnimationOptionCurveEaseInOut | UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        [self layoutIfNeeded];
    } completion:nil];
}

- (UIView *)emptyCardForSection:(YTKACEWNSection *)section {
    UIView *card = [UIView new];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.07];
    card.layer.cornerRadius = 18.0;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    YTKACEWNIconTile *tile = [[YTKACEWNIconTile alloc] initWithSymbol:@"checkmark.circle.fill"
                                                                 tint:YTKACEWNColor(0.19, 0.82, 0.35)];
    tile.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [tile.widthAnchor constraintEqualToConstant:34.0],
        [tile.heightAnchor constraintEqualToConstant:34.0],
    ]];
    UILabel *title = [UILabel new];
    title.text = section.title;
    title.font = [UIFont systemFontOfSize:16.5 weight:UIFontWeightBold];
    title.textColor = UIColor.whiteColor;
    UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[tile, title]];
    header.axis = UILayoutConstraintAxisHorizontal;
    header.alignment = UIStackViewAlignmentCenter;
    header.spacing = 11.0;
    UILabel *message = [UILabel new];
    message.text = YTKACELocalized(@"No changes in this section yet.");
    message.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightRegular];
    message.textColor = [UIColor colorWithWhite:1.0 alpha:0.70];
    message.numberOfLines = 0;
    UIStackView *content = [[UIStackView alloc] initWithArrangedSubviews:@[header, message]];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    content.axis = UILayoutConstraintAxisVertical;
    content.spacing = 10.0;
    [card addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.topAnchor constraintEqualToAnchor:card.topAnchor constant:14.0],
        [content.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-14.0],
        [content.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:14.0],
        [content.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-14.0],
    ]];
    return card;
}

- (void)reloadCards {
    for (UIView *view in self.cardsStack.arrangedSubviews) {
        [self.cardsStack removeArrangedSubview:view];
        [view removeFromSuperview];
    }
    if (self.releaseInfo.sections.count == 0) return;
    YTKACEWNSection *section = self.releaseInfo.sections[self.selectedSection];
    if (section.categories.count == 0) {
        [self.cardsStack addArrangedSubview:[self emptyCardForSection:section]];
    } else {
        for (YTKACEWNCategory *category in section.categories) {
            [self.cardsStack addArrangedSubview:[[YTKACEWNCardView alloc] initWithCategory:category]];
        }
    }
    [self.cardsStack setNeedsLayout];
    [self.cardsStack layoutIfNeeded];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self updateScreenInsets];
    BOOL compact = CGRectGetHeight(self.bounds) < 600.0;
    if (compact != self.compactLayout) [self applyCompactLayout:compact];
}

- (void)animateIn {
    [self updateScreenInsets];
    [self layoutIfNeeded];
    CGFloat height = CGRectGetHeight(self.sheet.bounds);
    self.sheet.transform = CGAffineTransformMakeTranslation(0.0, height > 0.0 ? height : 700.0);
    self.alpha = 0.0;
    [UIView animateWithDuration:0.52 delay:0.0 usingSpringWithDamping:0.88
          initialSpringVelocity:0.2 options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self.alpha = 1.0;
        self.sheet.transform = CGAffineTransformIdentity;
    } completion:nil];
    YTKACEDebugLog(@"whatsnew", @"sheet frame %@ bounds %@",
                   NSStringFromCGRect(self.sheet.frame), NSStringFromCGRect(self.bounds));
}

- (void)dismissWithCompletion:(void (^ _Nullable)(void))completion {
    if (self.dismissing) return;
    self.dismissing = YES;
    [UIView animateWithDuration:0.24 delay:0.0 options:UIViewAnimationOptionCurveEaseIn
                     animations:^{
        self.sheet.transform = CGAffineTransformMakeTranslation(0.0,
            MAX(CGRectGetHeight(self.sheet.bounds), 1.0) + 40.0);
        self.alpha = 0.0;
    } completion:^(__unused BOOL finished) {
        [self removeFromSuperview];
        if (completion != nil) completion();
    }];
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIGestureRecognizerState state = pan.state;
    CGPoint translation = [pan translationInView:self];
    if (state == UIGestureRecognizerStateChanged) {
        CGFloat offset = MAX(0.0, translation.y);
        self.sheet.transform = CGAffineTransformMakeTranslation(0.0, offset);
        self.backgroundColor = [UIColor colorWithWhite:0.0 alpha:MAX(0.0, 0.58 - offset / 1200.0)];
    } else if (state == UIGestureRecognizerStateEnded ||
               state == UIGestureRecognizerStateCancelled) {
        CGPoint velocity = [pan velocityInView:self];
        if (translation.y > 120.0 || velocity.y > 750.0) {
            [self dismissWithCompletion:nil];
        } else {
            [UIView animateWithDuration:0.3 delay:0.0 usingSpringWithDamping:0.85
                  initialSpringVelocity:0.0 options:0 animations:^{
                self.sheet.transform = CGAffineTransformIdentity;
                self.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.58];
            } completion:nil];
        }
    }
}

@end

#pragma mark - Presentation

static UIWindow *YTKACEWhatsNewKeyWindow(void) {
    // The main window is the largest foreground window. Some apps keep small
    // overlay windows around; presenting in one of those would clip the sheet.
    UIWindow *best = nil;
    CGFloat bestArea = 0.0;
    UIWindow *fallback = nil;
    CGFloat fallbackArea = 0.0;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState != UISceneActivationStateForegroundActive ||
            ![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.hidden || window.alpha < 0.01) continue;
            CGFloat area = CGRectGetWidth(window.bounds) * CGRectGetHeight(window.bounds);
            if (fallback == nil || area > fallbackArea) {
                fallback = window;
                fallbackArea = area;
            }
            if (window.isKeyWindow && area > bestArea) {
                bestArea = area;
                best = window;
            }
        }
    }
    return best ?: fallback;
}

static BOOL YTKACEWhatsNewPresent(YTKACEWNRelease *release) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            YTKACEWhatsNewPresent(release);
        });
        return YES;
    }
    UIWindow *window = YTKACEWhatsNewKeyWindow();
    if (window == nil) return NO;
    [[window viewWithTag:YTKACEWhatsNewPanelTag] removeFromSuperview];
    YTKACEWNPanel *panel = [[YTKACEWNPanel alloc] initWithFrame:window.bounds release:release];
    [window addSubview:panel];
    [panel animateIn];
    [NSUserDefaults.standardUserDefaults setObject:YTKACEBuild forKey:YTKACEWhatsNewBuildKey];
    YTKACEDebugLog(@"whatsnew", @"showed notes for %@ (%lu sections)",
                   YTKACEBuild, (unsigned long)release.sections.count);
    return YES;
}

static void YTKACEWhatsNewRetry(YTKACEWNRelease *release, NSInteger attempt) {
    if (YTKACEWhatsNewPresent(release)) return;
    if (attempt >= 6) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        YTKACEWhatsNewRetry(release, attempt + 1);
    });
}

static void YTKACEFetchWhatsNew(void) {
    if (!YTKACEFeatureEnabled(YTKACEWhatsNewEnabledKey) || YTKACEWhatsNewRunning) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *shown = [defaults stringForKey:YTKACEWhatsNewBuildKey];
    if (YTKACEBuild.length == 0 || [shown isEqualToString:YTKACEBuild]) return;
    // A fresh install gets the welcome; mark this build as seen so the notes do
    // not pop up on the next launch for no reason.
    if (!YTKACEFeatureEnabled(@"YTKACE.Preference.Onboarding.Shown")) {
        [defaults setObject:YTKACEBuild forKey:YTKACEWhatsNewBuildKey];
        return;
    }
    YTKACEWhatsNewRunning = YES;

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:YTKACEWhatsNewReleasesURL]];
    request.timeoutInterval = 15.0;
    [request setValue:@"YTKACE-WhatsNew" forHTTPHeaderField:@"User-Agent"];
    [request setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [[NSURLSession.sharedSession dataTaskWithRequest:request
                                   completionHandler:^(NSData *data, __unused NSURLResponse *response,
                                                       NSError *error) {
        NSDictionary *matched = nil;
        if (data != nil && error == nil) {
            id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([parsed isKindOfClass:NSArray.class]) {
                for (NSDictionary *release in (NSArray *)parsed) {
                    if (![release isKindOfClass:NSDictionary.class]) continue;
                    NSString *body = release[@"body"];
                    if ([body isKindOfClass:NSString.class] && [body containsString:YTKACEBuild]) {
                        matched = release;
                        break;
                    }
                }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            YTKACEWhatsNewRunning = NO;
            if (matched == nil) {
                YTKACEDebugLog(@"whatsnew", @"no notes for %@, using fallback", YTKACEBuild);
            }
            YTKACEWNRelease *release = matched != nil ? YTKACEWNParseRelease(matched) : YTKACEWNFallbackRelease();
            YTKACEWhatsNewRetry(release, 0);
        });
    }] resume];
}

// Reopens the What's New sheet on demand (the About row in Settings). It
// ignores the once-per-build gate and the automatic-notice toggle, fetches the
// release notes for this exact build again, and falls back to the built-in
// summary if GitHub is unreachable.
void YTKACEShowWhatsNew(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ YTKACEShowWhatsNew(); });
        return;
    }
    if (YTKACEWhatsNewManualRunning) return;
    YTKACEWhatsNewManualRunning = YES;

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:
        [NSURL URLWithString:YTKACEWhatsNewReleasesURL]];
    request.timeoutInterval = 15.0;
    [request setValue:@"YTKACE-WhatsNew" forHTTPHeaderField:@"User-Agent"];
    [request setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [[NSURLSession.sharedSession dataTaskWithRequest:request
                                   completionHandler:^(NSData *data, __unused NSURLResponse *response,
                                                       NSError *error) {
        NSDictionary *matched = nil;
        if (data != nil && error == nil) {
            id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([parsed isKindOfClass:NSArray.class]) {
                for (NSDictionary *release in (NSArray *)parsed) {
                    if (![release isKindOfClass:NSDictionary.class]) continue;
                    NSString *body = release[@"body"];
                    if ([body isKindOfClass:NSString.class] && [body containsString:YTKACEBuild]) {
                        matched = release;
                        break;
                    }
                }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            YTKACEWhatsNewManualRunning = NO;
            YTKACEWNRelease *release = matched != nil
                ? YTKACEWNParseRelease(matched) : YTKACEWNFallbackRelease();
            YTKACEDebugLog(@"whatsnew", @"manual open for %@ (%@)",
                           YTKACEBuild, matched != nil ? @"release" : @"fallback");
            YTKACEWhatsNewRetry(release, 0);
        });
    }] resume];
}

void YTKACEInstallWhatsNew(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                        object:nil
                                                         queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(__unused NSNotification *note) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ YTKACEFetchWhatsNew(); });
        }];
    });
}
