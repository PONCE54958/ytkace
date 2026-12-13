#import "../../YTKACE.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/Notice.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>

// What's New: after a build update, show the release notes for this exact
// commit once. The notes come from GitHub; the commit hash is compiled into the
// tweak so a build is only greeted once, even though several builds share the
// same 1.2.0 version number.

static NSString * const YTKACEWhatsNewEnabledKey = @"YTKACE.Preference.App.WhatsNew";
static NSString * const YTKACEWhatsNewBuildKey = @"YTKACE.State.WhatsNewBuild";
static NSString * const YTKACEWhatsNewReleasesURL =
    @"https://api.github.com/repos/PONCE54958/ytkace/releases?per_page=10";
static const CGFloat YTKACEWhatsNewMaxLines = 9.0;

static BOOL YTKACEWhatsNewRunning;

static NSString *YTKACEWhatsNewFallback(void) {
    return YTKACELocalized(@"Improvements and fixes. Thanks for updating.");
}

static NSString *YTKACEWhatsNewFormat(NSString *body) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *raw in [body componentsSeparatedByCharactersInSet:
                               NSCharacterSet.newlineCharacterSet]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:
                          NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (line.length == 0) continue;
        if ([line hasPrefix:@"Build "] || [line hasPrefix:@"Commit:"] ||
            [line hasPrefix:@"Stable download"] || [line hasPrefix:@"Tweak:"] ||
            [line hasPrefix:@"YouTube base:"] || [line hasPrefix:@"Update SideStore source"] ||
            [line hasPrefix:@"Merge branch"] || [line hasPrefix:@"Merge pull request"]) continue;
        if ([line hasPrefix:@"## "]) line = [line substringFromIndex:3];
        if ([line hasPrefix:@"- "] || [line hasPrefix:@"* "]) {
            line = [@"\u2022 " stringByAppendingString:[line substringFromIndex:2]];
        }
        // The notes come as Markdown; the panel shows plain text.
        line = [line stringByReplacingOccurrencesOfString:@"**" withString:@""];
        line = [line stringByReplacingOccurrencesOfString:@"`" withString:@""];
        if ([line hasPrefix:@"\u2022 "] || [line hasPrefix:@"##"] || [line hasPrefix:@"# "]) {
            [lines addObject:line];
        }
    }
    if (lines.count == 0) return YTKACEWhatsNewFallback();
    if (lines.count > YTKACEWhatsNewMaxLines) {
        lines = [[lines subarrayWithRange:NSMakeRange(0, (NSUInteger)YTKACEWhatsNewMaxLines)] mutableCopy];
    }
    return [lines componentsJoinedByString:@"\n"];
}

static void YTKACEWhatsNewPresent(NSString *notes, NSInteger attempt) {
    NSString *title = YTKACELocalized(@"What's New");
    NSString *message = notes.length != 0 ? notes : YTKACEWhatsNewFallback();
    // Our own glass panel inside the app window: YouTube's alert window has no
    // backdrop for the glass to blur, so its notes looked like plain text over
    // the video. The alert below stays as a fallback.
    if (YTKACEShowGlassPanel(title, message, YTKACELocalized(@"Continue"), ^{})) {
        [NSUserDefaults.standardUserDefaults setObject:YTKACEBuild
                                                forKey:YTKACEWhatsNewBuildKey];
        YTKACEDebugLog(@"whatsnew", @"showed glass notes for %@", YTKACEBuild);
        return;
    }
    if (YTKACEShowYouTubeConfirmation(title, message, YTKACELocalized(@"Continue"), ^{})) {
        [NSUserDefaults.standardUserDefaults setObject:YTKACEBuild
                                                forKey:YTKACEWhatsNewBuildKey];
        YTKACEDebugLog(@"whatsnew", @"showed notes for %@", YTKACEBuild);
        return;
    }
    if (attempt >= 6) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        YTKACEWhatsNewPresent(notes, attempt + 1);
    });
}

static void YTKACEFetchWhatsNew(void) {
    if (!YTKACEMasterEnabled() || !YTKACEFeatureEnabled(YTKACEWhatsNewEnabledKey) ||
        YTKACEWhatsNewRunning) return;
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
        NSArray *releases = nil;
        if (data != nil && error == nil) {
            id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([parsed isKindOfClass:NSArray.class]) releases = parsed;
        }
        __block NSString *notes = nil;
        for (NSDictionary *release in releases) {
            if (![release isKindOfClass:NSDictionary.class]) continue;
            NSString *body = release[@"body"];
            if (![body isKindOfClass:NSString.class]) continue;
            if ([body containsString:YTKACEBuild]) {
                notes = YTKACEWhatsNewFormat(body);
                break;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            YTKACEWhatsNewRunning = NO;
            if (notes.length == 0) {
                YTKACEDebugLog(@"whatsnew", @"no notes for %@, using fallback", YTKACEBuild);
                notes = YTKACEWhatsNewFallback();
            }
            YTKACEWhatsNewPresent(notes, 0);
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
