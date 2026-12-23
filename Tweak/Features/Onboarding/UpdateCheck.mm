#import "../../YTKACE.h"
#import "../../Runtime/Localization.h"
#import "../../Runtime/Preferences.h"
#import "../../UI/Notice.h"
#import "../Downloads/DownloadLog.h"

#import <UIKit/UIKit.h>

// Update Alerts: once a day, read this fork's SideStore/AltStore source and say
// so when its newest version is newer than this build. Fork release tags are
// build-YYYYMMDD-HHMM-N, so the version comes from altstore-source.json and the
// alert opens the fork's latest release page.

static NSString * const YTKACEUpdateAlertsKey = @"YTKACE.Preference.App.UpdateAlerts";
static NSString * const YTKACEUpdateLastCheckKey = @"YTKACE.State.UpdateLastCheck";
static NSString * const YTKACEUpdateShownVersionKey = @"YTKACE.State.UpdateShownVersion";
static NSString * const YTKACESourceURL = @"https://raw.githubusercontent.com/PONCE54958/ytkace/main/altstore-source.json";
static NSString * const YTKACELatestReleaseURL = @"https://github.com/PONCE54958/ytkace/releases/latest";
static const NSTimeInterval YTKACEUpdateCheckInterval = 24.0 * 60.0 * 60.0;

static BOOL YTKACEUpdateCheckRunning;

static void YTKACEShowUpdateAlert(NSString *latest, NSURL *page, NSInteger attempt) {
    NSString *title = YTKACELocalized(@"Update Available");
    NSString *message = [NSString stringWithFormat:YTKACELocalized(@"YTKACE %@ is out. You have %@."),
                         latest, YTKACEVersion];
    BOOL shown = YTKACEShowYouTubeConfirmation(title, message, YTKACELocalized(@"View"), ^{
        [UIApplication.sharedApplication openURL:page options:@{} completionHandler:nil];
    });
    if (shown) {
        [NSUserDefaults.standardUserDefaults setObject:latest forKey:YTKACEUpdateShownVersionKey];
        YTKACEDebugLog(@"update", @"showed alert for %@", latest);
        return;
    }
    // YouTube's dialog isn't ready yet right after launch; try a few more times.
    if (attempt >= 5) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        YTKACEShowUpdateAlert(latest, page, attempt + 1);
    });
}

static void YTKACECheckForUpdate(void) {
    if (!YTKACEFeatureEnabled(YTKACEUpdateAlertsKey) || YTKACEUpdateCheckRunning) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSDate *last = [defaults objectForKey:YTKACEUpdateLastCheckKey];
    if ([last isKindOfClass:NSDate.class] && -last.timeIntervalSinceNow < YTKACEUpdateCheckInterval) return;
    YTKACEUpdateCheckRunning = YES;

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:YTKACESourceURL]];
    request.HTTPMethod = @"GET";
    request.timeoutInterval = 15.0;
    request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [[NSURLSession.sharedSession dataTaskWithRequest:request
                                   completionHandler:^(NSData *data, __unused NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            YTKACEUpdateCheckRunning = NO;
            NSDictionary *source = nil;
            if (error == nil && data.length != 0) {
                id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                if ([object isKindOfClass:NSDictionary.class]) source = object;
            }
            NSArray *apps = [source[@"apps"] isKindOfClass:NSArray.class] ? source[@"apps"] : nil;
            NSDictionary *app = apps.count != 0 && [apps.firstObject isKindOfClass:NSDictionary.class]
                ? apps.firstObject : nil;
            NSArray *versions = [app[@"versions"] isKindOfClass:NSArray.class] ? app[@"versions"] : nil;
            NSDictionary *release = versions.count != 0 && [versions.firstObject isKindOfClass:NSDictionary.class]
                ? versions.firstObject : nil;
            NSString *latest = [release[@"version"] isKindOfClass:NSString.class] ? release[@"version"] : nil;
            if (latest.length == 0) {
                YTKACEDebugLog(@"update", @"check failed: %@", error.localizedDescription ?: @"no version in source");
                return;
            }
            [defaults setObject:NSDate.date forKey:YTKACEUpdateLastCheckKey];
            BOOL newer = [latest compare:YTKACEVersion options:NSNumericSearch] == NSOrderedDescending;
            BOOL alreadyShown = [[defaults stringForKey:YTKACEUpdateShownVersionKey] isEqualToString:latest];
            YTKACEDebugLog(@"update", @"latest=%@ current=%@ newer=%d shown=%d", latest, YTKACEVersion, newer, alreadyShown);
            NSURL *page = [NSURL URLWithString:YTKACELatestReleaseURL];
            if (newer && !alreadyShown && page != nil) YTKACEShowUpdateAlert(latest, page, 0);
        });
    }] resume];
}

void YTKACEInstallUpdateCheck(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                        object:nil
                                                         queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(__unused NSNotification *note) {
            // Give the home screen a moment before any alert.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ YTKACECheckForUpdate(); });
        }];
    });
}
