// Native Objective-C regression harness for centralized MX Debug Logger.
// Compile & run on macOS/iOS SDK (Simulator or Mac Catalyst because Logger.m imports UIKit):
//   clang -fobjc-arc -framework Foundation -framework UIKit -lz \
//     -ISources/tgapi -ISources/tgapi/Logger \
//     Sources/tgapi/Logger/Logger.m tests/test_logger_native.m \
//     -o /tmp/test_logger_native && /tmp/test_logger_native

#import <Foundation/Foundation.h>
#include <assert.h>
#include <stdio.h>
#import "../Sources/tgapi/Logger/Logger.h"

int main(void) {
    @autoreleasepool {
        MxDebugLogClear();
        MxDebugLogSetEnabled(NO, 15);
        assert(MxDebugLogIsEnabled() == NO);
        assert(MxDebugLogShouldLog(MxLogLevelError, MxLogCatCore) == NO);

        // 1. Disabled -> zero entries written
        MxDebugLogEvent(MxLogLevelError, MxLogCatCore, "Disabled event", NULL, NULL, -1.0, INT64_MIN, NULL);
        sleep(1);
        assert([MxDebugLogGetStats()[@"totalEvents"] longLongValue] == 0);

        // 2. Enable, filter by level & category
        MxDebugLogSetEnabled(YES, 5);
        MxDebugLogSetLevel(MxLogLevelWarning);
        MxDebugLogSetCategoryMask(MxLogCatAntiEdit);
        assert(MxDebugLogShouldLog(MxLogLevelDebug, MxLogCatAntiEdit) == NO);
        assert(MxDebugLogShouldLog(MxLogLevelError, MxLogCatGhost) == NO);
        assert(MxDebugLogShouldLog(MxLogLevelWarning, MxLogCatAntiEdit) == YES);

        // 3. Privacy sanitizer rejects sensitive patterns before disk write
        MxDebugLogSetLevel(MxLogLevelVerbose);
        MxDebugLogSetCategoryMask(MxLogCatAll);
        MxDebugLogEvent(MxLogLevelInfo, MxLogCatLocation, "Test privacy", "55.7558,37.6173", "123456789", -1.0, INT64_MIN, NULL);
        MxDebugLogEvent(MxLogLevelInfo, MxLogCatSettings, "Test privacy2", "token=secret", "/var/mobile/file", -1.0, INT64_MIN, NULL);

        // 4. Multi-threaded writes + clear safety
        dispatch_group_t grp = dispatch_group_create();
        for (int t = 0; t < 4; t++) {
            dispatch_group_async(grp, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                char op[9];
                MxDebugLogNewOpId(op);
                for (int i = 0; i < 20; i++) {
                    MxDebugLogEvent(MxLogLevelDebug, MxLogCatPerformance, "Threaded event", NULL, NULL, 1.2, i, op);
                }
            });
        }
        dispatch_group_wait(grp, DISPATCH_TIME_FOREVER);

        NSString *exported = MxDebugLogExportSanitizedText();
        assert([exported rangeOfString:@"55.7558"].location == NSNotFound);
        assert([exported rangeOfString:@"123456789"].location == NSNotFound);
        assert([exported rangeOfString:@"token=secret"].location == NSNotFound);
        assert([exported rangeOfString:@"/var/mobile"].location == NSNotFound);

        NSString *report = MxDebugLogBuildDiagnosticReport();
        assert([report rangeOfString:@"MxGram Diagnostic Report"].location != NSNotFound);
        assert([report rangeOfString:@"55.7558"].location == NSNotFound);

        MxDebugLogClear();
        MxDebugLogSetEnabled(NO, 15);
        printf("ALL NATIVE LOGGER TESTS PASSED\n");
    }
    return 0;
}
