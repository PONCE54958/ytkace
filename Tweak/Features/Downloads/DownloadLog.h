#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT void YTKACEDownloadLog(NSString *identifier,
                                         NSString *format, ...)
    NS_FORMAT_FUNCTION(2, 3);
FOUNDATION_EXPORT BOOL YTKACEDebugLogsEnabled(void);
FOUNDATION_EXPORT void YTKACESetDebugLogsEnabled(BOOL enabled);
FOUNDATION_EXPORT void YTKACEDebugLogWrite(NSString *identifier,
                                           NSString *format, ...)
    NS_FORMAT_FUNCTION(2, 3);
FOUNDATION_EXPORT NSString *YTKACEDownloadLogContents(void);
FOUNDATION_EXPORT void YTKACEClearDownloadLog(void);

// Writes the crash (exception or signal stack) to its own 0600, backup-excluded
// file while diagnostic debug logs are enabled, so a crash on a tap leaves a
// trace the diagnostic log can show next launch. No-op (and removes any crash
// file) while debug logs are off.
FOUNDATION_EXPORT void YTKACEInstallCrashLogHandler(void);

NS_ASSUME_NONNULL_END

// Debug lines cost nothing while debug logging is off: the check comes first,
// so the message and its arguments are never built.
#define YTKACEDebugLog(identifier, ...) \
    do { \
        if (YTKACEDebugLogsEnabled()) YTKACEDebugLogWrite(identifier, __VA_ARGS__); \
    } while (0)
