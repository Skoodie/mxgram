#import <Foundation/Foundation.h>
#import "Logger/Logger.h"

@interface MxLSBundleProxy : NSObject
@property (nonatomic, readonly) NSDictionary *entitlements;
+ (instancetype)bundleProxyForCurrentProcess;
@end

static NSDictionary *mxCurrentEntitlements(void) {
    static NSDictionary *ent = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        @try {
            Class cls = NSClassFromString(@"LSBundleProxy");
            if (!cls || ![cls respondsToSelector:@selector(bundleProxyForCurrentProcess)]) return;
            MxLSBundleProxy *proxy = (MxLSBundleProxy *)[cls performSelector:@selector(bundleProxyForCurrentProcess)];
            NSDictionary *d = [proxy respondsToSelector:@selector(entitlements)] ? proxy.entitlements : nil;
            if ([d isKindOfClass:[NSDictionary class]]) {
                ent = [d copy];
            }
        } @catch (NSException *e) {}
    });
    return ent;
}

// Sort entitled groups so the main app and every .appex ALWAYS pick the exact
// same shared container even when their entitlements arrays come back in
// different orders (Feather often lists .3 before .1).
static NSString *mxEntitledAppGroup(void) {
    static NSString *group = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSDictionary *ent = mxCurrentEntitlements();
        NSArray *groups = ent[@"com.apple.security.application-groups"];
        if ([groups isKindOfClass:[NSArray class]] && groups.count > 0) {
            NSMutableArray<NSString *> *strs = [NSMutableArray array];
            for (id g in groups) {
                if ([g isKindOfClass:[NSString class]] && ((NSString *)g).length > 0) {
                    [strs addObject:g];
                }
            }
            if (strs.count > 0) {
                [strs sortUsingSelector:@selector(compare:)];
                group = [strs.firstObject copy];
            }
        }
    });
    return group;
}

// Anonymized status summary only: never logs real App Group IDs, keychain IDs,
// bundle identifiers, or container UUID paths.
static NSString *mxSanitizedStatusSummary(NSString *event, BOOL hasGroup, BOOL usedFallback, BOOL urlOk) {
    BOOL isEx = [NSBundle.mainBundle.bundlePath hasSuffix:@".appex"];
    return [NSString stringWithFormat:@"event=%@ ex=%d hasGroup=%d fallback=%d urlOk=%d",
            event ?: @"EVT", isEx ? 1 : 0, hasGroup ? 1 : 0, usedFallback ? 1 : 0, urlOk ? 1 : 0];
}

static BOOL mxShouldWriteAppGroupDiag(BOOL isEx) {
    if (isEx) {
        NSUserDefaults *shared = mxSharedAppGroupDefaults();
        if (!shared) return NO;
        BOOL enabled = [shared boolForKey:@"MxDiagSessionEnabled"];
        if (!enabled) return NO;
        id maskObj = [shared objectForKey:@"MxDiagSessionCategories"];
        uint32_t mask = maskObj ? (uint32_t)[maskObj unsignedIntValue] : MxLogCatAll;
        return (mask & MxLogCatNSE) != 0;
    }
    return MxDebugLogShouldLog(MxLogLevelInfo, MxLogCatNotifications);
}

NSString *mxSharedAppGroupId(void) {
    return mxEntitledAppGroup();
}

NSURL *mxSharedAppGroupContainerURL(void) {
    NSString *group = mxEntitledAppGroup();
    if (!group.length) return nil;
    return [[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:group];
}

NSUserDefaults *mxSharedAppGroupDefaults(void) {
    NSString *group = mxEntitledAppGroup();
    if (!group.length) return nil;
    static NSUserDefaults *cached = nil;
    static NSString *cachedGroup = nil;
    static NSObject *cacheLock = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cacheLock = [NSObject new];
    });
    @synchronized(cacheLock) {
        if (cached && [cachedGroup isEqualToString:group]) return cached;
        cached = [[NSUserDefaults alloc] initWithSuiteName:group];
        cachedGroup = [group copy];
        return cached;
    }
}

static void mxSyncBoolIfChanged(NSUserDefaults *std, NSUserDefaults *shared, NSString *key) {
    BOOL v = [std boolForKey:key];
    if ([shared objectForKey:key] == nil || [shared boolForKey:key] != v) {
        [shared setBool:v forKey:key];
    }
}

void mxSyncSettingsToSharedGroup(void) {
    if ([NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) return;
    NSUserDefaults *shared = mxSharedAppGroupDefaults();
    if (!shared) return;
    NSUserDefaults *std = [NSUserDefaults standardUserDefaults];
    // Sync ONLY minimal non-personal flags needed by NotificationServiceExtension,
    // and only write when changed to avoid redundant NSUserDefaultsDidChange cycles.
    mxSyncBoolIfChanged(std, shared, @"MxBackgroundNotificationCache");
    mxSyncBoolIfChanged(std, shared, @"MxAntiRevoke");
    mxSyncBoolIfChanged(std, shared, @"MxAntiAutoDelete");
    mxSyncBoolIfChanged(std, shared, @"MxAntiEdit");
    mxSyncBoolIfChanged(std, shared, @"MxDiagSessionEnabled");
    NSInteger lvl = [std integerForKey:@"MxDiagSessionLevel"];
    if ([shared objectForKey:@"MxDiagSessionLevel"] == nil ||
        [shared integerForKey:@"MxDiagSessionLevel"] != lvl) {
        [shared setInteger:lvl forKey:@"MxDiagSessionLevel"];
    }
    id maskObj = [std objectForKey:@"MxDiagSessionCategories"];
    if (maskObj) {
        id curMask = [shared objectForKey:@"MxDiagSessionCategories"];
        if (!curMask || ![curMask isEqual:maskObj]) {
            [shared setObject:maskObj forKey:@"MxDiagSessionCategories"];
        }
    } else if ([shared objectForKey:@"MxDiagSessionCategories"] != nil) {
        [shared removeObjectForKey:@"MxDiagSessionCategories"];
    }
    id protPolicy = [std objectForKey:@"MxAccountProtectionPolicy"];
    if (protPolicy) {
        id curPol = [shared objectForKey:@"MxAccountProtectionPolicy"];
        if (!curPol || ![curPol isEqual:protPolicy]) {
            [shared setObject:protPolicy forKey:@"MxAccountProtectionPolicy"];
        }
    } else if ([shared objectForKey:@"MxAccountProtectionPolicy"] != nil) {
        [shared removeObjectForKey:@"MxAccountProtectionPolicy"];
    }
    id accMap = [std objectForKey:@"MxAccountMappingTable"];
    if (accMap) {
        id curMap = [shared objectForKey:@"MxAccountMappingTable"];
        if (!curMap || ![curMap isEqual:accMap]) {
            [shared setObject:accMap forKey:@"MxAccountMappingTable"];
        }
    } else if ([shared objectForKey:@"MxAccountMappingTable"] != nil) {
        [shared removeObjectForKey:@"MxAccountMappingTable"];
    }
}

static void mxWriteDiagToURL(NSString *line, NSURL *fileURL, BOOL isEx) {
    if (!fileURL || !line.length || !mxShouldWriteAppGroupDiag(isEx)) return;
    static NSMutableSet *seen = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ seen = [NSMutableSet set]; });
    @synchronized(seen) {
        if (seen.count >= 12 || [seen containsObject:line]) return;
        [seen addObject:line];
    }
    NSString *prev = [NSString stringWithContentsOfURL:fileURL encoding:NSUTF8StringEncoding error:nil] ?: @"";
    NSString *out = [prev stringByAppendingFormat:@"%@\n", line];
    if (out.length > 1000) out = [out substringFromIndex:out.length - 1000];
    [out writeToURL:fileURL atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

%group SideloadAppGroupHooks

%hook NSFileManager

- (NSURL *)containerURLForSecurityApplicationGroupIdentifier:(NSString *)groupIdentifier {
    NSURL *url = %orig(groupIdentifier);
    BOOL isEx = [NSBundle.mainBundle.bundlePath hasSuffix:@".appex"];
    NSString *fallback = mxEntitledAppGroup();
    if (url) {
        if (isEx && fallback.length > 0 && mxShouldWriteAppGroupDiag(YES)) {
            NSURL *diagURL = %orig(fallback);
            if (diagURL) {
                mxWriteDiagToURL(mxSanitizedStatusSummary(@"OK", YES, NO, YES),
                                 [diagURL URLByAppendingPathComponent:@"mx_nse_diag.txt"], YES);
            }
        }
        return url;
    }

    if (fallback.length > 0 && ![fallback isEqualToString:groupIdentifier]) {
        NSURL *fbURL = %orig(fallback);
        NSString *msg = mxSanitizedStatusSummary(@"FB", YES, YES, fbURL != nil);
        if (isEx && fbURL) {
            mxWriteDiagToURL(msg, [fbURL URLByAppendingPathComponent:@"mx_nse_diag.txt"], YES);
        } else if (!isEx) {
            NSURL *appDoc = [[NSURL fileURLWithPath:NSHomeDirectory()] URLByAppendingPathComponent:@"Documents/mx_ag_diag.txt"];
            mxWriteDiagToURL(msg, appDoc, NO);
        }
        return fbURL;
    }

    if (!isEx) {
        NSURL *appDoc = [[NSURL fileURLWithPath:NSHomeDirectory()] URLByAppendingPathComponent:@"Documents/mx_ag_diag.txt"];
        mxWriteDiagToURL(mxSanitizedStatusSummary(@"NIL", fallback.length > 0, NO, NO), appDoc, NO);
    }
    return nil;
}

%end

%hook NSUserDefaults

- (instancetype)initWithSuiteName:(NSString *)suitename {
    if (suitename.length > 0 && [suitename hasPrefix:@"group."]) {
        NSString *fallback = mxEntitledAppGroup();
        NSDictionary *ent = mxCurrentEntitlements();
        NSArray *groups = ent[@"com.apple.security.application-groups"];
        if (fallback.length > 0 &&
            [groups isKindOfClass:[NSArray class]] &&
            ![groups containsObject:suitename]) {
            return %orig(fallback);
        }
    }
    return %orig(suitename);
}

%end

%end // SideloadAppGroupHooks

%ctor {
    // Required sideload/Feather compatibility, including safe-mode launches.
    // Do not gate App Group redirection on mxIsSafeModeThisLaunch().
    BOOL isEx = [NSBundle.mainBundle.bundlePath hasSuffix:@".appex"];
    NSString *entGroup = mxEntitledAppGroup();
    if (entGroup.length > 0) {
        %init(SideloadAppGroupHooks);
        NSURL *gURL = [[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:entGroup];
        if (!isEx) {
            mxSyncSettingsToSharedGroup();
            MxDebugLogSetModuleStatus("AppGroup", gURL != nil, gURL ? "accessible" : "container_nil");
            MX_LOG(gURL ? MxLogLevelInfo : MxLogLevelWarning,
                   MxLogCatNotifications,
                   "AppGroup checked",
                   gURL ? "accessible" : "container_nil",
                   NULL, -1.0, INT64_MIN, NULL);
        }
        if (isEx && gURL) {
            mxWriteDiagToURL(mxSanitizedStatusSummary(@"CTOR", YES, NO, YES),
                             [gURL URLByAppendingPathComponent:@"mx_nse_diag.txt"], YES);
        } else if (!isEx) {
            NSURL *appDoc = [[NSURL fileURLWithPath:NSHomeDirectory()] URLByAppendingPathComponent:@"Documents/mx_ag_diag.txt"];
            mxWriteDiagToURL(mxSanitizedStatusSummary(@"CTOR", YES, NO, gURL != nil), appDoc, NO);
        }
    } else if (!isEx) {
        MxDebugLogSetModuleStatus("AppGroup", NO, "no_entitlement");
        MX_LOG_WARN(MxLogCatNotifications, "AppGroup unavailable", "no_entitlement");
    }
}
