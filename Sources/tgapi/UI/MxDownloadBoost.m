#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdatomic.h>
#import "../Constants.h"
#import "../Logger/Logger.h"

static atomic_long sMxDownloadBoostLevel = 0;

static void mxRefreshDownloadBoostPref(void) {
    long level = (long)[[NSUserDefaults standardUserDefaults] integerForKey:kDownloadSpeedBoost];
    atomic_store(&sMxDownloadBoostLevel, level);
    MX_LOG(MxLogLevelDebug, MxLogCatDownload, "Download boost level updated", NULL, NULL, -1.0, (int64_t)level, NULL);
}

// ============================================================
// MxDownloadBoost
//
// Swiftgram modifies defaultPartSize and maxPendingParts at the
// Swift object level before TL serialization. We replicate this
// by finding the FetchingState init method at runtime and
// intercepting it to boost the parameters.
//
// FetchingState is a private nested class inside FetchImpl inside
// TelegramCore. Its mangled ObjC name contains a module hash that
// changes between Telegram builds, so we scan all registered
// classes at runtime to find it by name pattern.
//
// The init signature (from source):
//   initWithFetchLocation:partSize:minPartSize:maxPartSize:
//   partAlignment:partDivision:maxPendingParts:decryptionState:
// ============================================================

@interface MxDownloadBoost : NSObject
+ (void)install;
@end

typedef id (*FetchingStateInitIMP)(id, SEL, id, long long, long long, long long, long long, long long, int, id);
static FetchingStateInitIMP originalFetchingStateInit = NULL;

static id boostedFetchingStateInit(id self, SEL _cmd,
                                   id fetchLocation,
                                   long long partSize,
                                   long long minPartSize,
                                   long long maxPartSize,
                                   long long partAlignment,
                                   long long partDivision,
                                   int maxPendingParts,
                                   id decryptionState) {
    NSInteger boost = (NSInteger)atomic_load(&sMxDownloadBoostLevel);
    if (boost > 0 && partSize > 4096) {
        long long newPartSize = (boost == 1) ? 512 * 1024 : 1024 * 1024;
        int newPendingParts   = (boost == 1) ? 8 : 12;
        if (newPartSize > maxPartSize) newPartSize = maxPartSize;
        if (newPartSize < minPartSize) newPartSize = minPartSize;
        partSize       = newPartSize;
        maxPendingParts = newPendingParts;
    }
    return originalFetchingStateInit(self, _cmd, fetchLocation, partSize,
                                     minPartSize, maxPartSize, partAlignment,
                                     partDivision, maxPendingParts, decryptionState);
}

@implementation MxDownloadBoost

+ (void)install {
    static dispatch_once_t installOnce;
    dispatch_once(&installOnce, ^{
        // Class scan runs off the main thread; only the swizzle itself is applied on main.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            int classCount = objc_getClassList(NULL, 0);
            if (classCount <= 0) return;

            Class *classes = (__unsafe_unretained Class *)malloc(sizeof(Class) * classCount);
            if (!classes) return;
            classCount = objc_getClassList(classes, classCount);

            Class target = nil;
            for (int i = 0; i < classCount; i++) {
                const char *name = class_getName(classes[i]);
                if (!name) continue;
                if (strstr(name, "TelegramCore") &&
                    strstr(name, "FetchImpl") &&
                    strstr(name, "FetchingState")) {
                    target = classes[i];
                    MX_LOG_DEBUG(MxLogCatDownload, "FetchingState class found");
                    break;
                }
            }
            free(classes);

            if (!target) {
                MxDebugLogSetModuleStatus("DownloadBoost", NO, "FetchingState missing");
                MX_LOG_WARN(MxLogCatDownload, "Download boost unavailable", "class_missing");
                return;
            }

            SEL initSel = @selector(initWithFetchLocation:partSize:minPartSize:maxPartSize:partAlignment:partDivision:maxPendingParts:decryptionState:);
            Method m = class_getInstanceMethod(target, initSel);
            if (!m || method_getNumberOfArguments(m) != 10) {
                // Never guess by arity: a different 8-argument initializer has a
                // different ABI and would corrupt arguments.
                MxDebugLogSetModuleStatus("DownloadBoost", NO, "init selector missing");
                MX_LOG_WARN(MxLogCatDownload, "Download boost unavailable", "selector_missing");
                return;
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                mxRefreshDownloadBoostPref();
                static dispatch_once_t obsOnce;
                dispatch_once(&obsOnce, ^{
                    [[NSNotificationCenter defaultCenter]
                        addObserverForName:NSUserDefaultsDidChangeNotification
                                    object:nil
                                     queue:nil
                                usingBlock:^(NSNotification *note) {
                                    mxRefreshDownloadBoostPref();
                                }];
                });
                IMP current = method_getImplementation(m);
                if (current == (IMP)boostedFetchingStateInit) {
                    MxDebugLogSetModuleStatus("DownloadBoost", YES, "already_installed");
                    return;
                }
                originalFetchingStateInit = (FetchingStateInitIMP)current;
                method_setImplementation(m, (IMP)boostedFetchingStateInit);
                MxDebugLogSetModuleStatus("DownloadBoost", YES, "installed");
                MX_LOG_INFO(MxLogCatDownload, "Download boost installed");
            });
        });
    });
}

@end
