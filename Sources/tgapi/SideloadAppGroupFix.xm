#import <Foundation/Foundation.h>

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

static NSString *mxEntDiagSummary(void) {
    NSDictionary *ent = mxCurrentEntitlements();
    NSArray *groups = ent[@"com.apple.security.application-groups"];
    NSArray *kc = ent[@"keychain-access-groups"];
    NSString *bid = NSBundle.mainBundle.bundleIdentifier ?: @"?";
    NSString *gStr = [groups isKindOfClass:[NSArray class]] ? [groups componentsJoinedByString:@","] : @"none";
    NSString *kStr = [kc isKindOfClass:[NSArray class]] ? [kc componentsJoinedByString:@","] : @"none";
    BOOL isEx = [NSBundle.mainBundle.bundlePath hasSuffix:@".appex"];
    return [NSString stringWithFormat:@"ex=%d bid=%@ chosen=%@ groups=[%@] kc=[%@]",
            isEx, bid, mxEntitledAppGroup() ?: @"nil", gStr, kStr];
}

static void mxWriteDiagToURL(NSString *line, NSURL *fileURL) {
    if (!fileURL || !line.length) return;
    static NSMutableSet *seen = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ seen = [NSMutableSet set]; });
    @synchronized(seen) {
        if (seen.count >= 12 || [seen containsObject:line]) return;
        [seen addObject:line];
    }
    NSString *prev = [NSString stringWithContentsOfURL:fileURL encoding:NSUTF8StringEncoding error:nil] ?: @"";
    NSString *out = [prev stringByAppendingFormat:@"%@\n", line];
    if (out.length > 2000) out = [out substringFromIndex:out.length - 2000];
    [out writeToURL:fileURL atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

%group SideloadAppGroupHooks

%hook NSFileManager

- (NSURL *)containerURLForSecurityApplicationGroupIdentifier:(NSString *)groupIdentifier {
    NSURL *url = %orig(groupIdentifier);
    BOOL isEx = [NSBundle.mainBundle.bundlePath hasSuffix:@".appex"];
    NSString *fallback = mxEntitledAppGroup();
    if (url) {
        if (isEx && fallback.length > 0) {
            NSURL *diagURL = %orig(fallback);
            if (diagURL) {
                mxWriteDiagToURL([NSString stringWithFormat:@"OK %@ asked=%@ -> %@",
                                  mxEntDiagSummary(), groupIdentifier, url.lastPathComponent],
                                 [diagURL URLByAppendingPathComponent:@"mx_nse_diag.txt"]);
            }
        }
        return url;
    }

    if (fallback.length > 0 && ![fallback isEqualToString:groupIdentifier]) {
        NSURL *fbURL = %orig(fallback);
        NSString *msg = [NSString stringWithFormat:@"FB %@ asked=%@ -> %@(%@)",
                         mxEntDiagSummary(), groupIdentifier, fallback, fbURL ? fbURL.lastPathComponent : @"nil"];
        if (isEx && fbURL) {
            mxWriteDiagToURL(msg, [fbURL URLByAppendingPathComponent:@"mx_nse_diag.txt"]);
        } else if (!isEx) {
            NSURL *appDoc = [[NSURL fileURLWithPath:NSHomeDirectory()] URLByAppendingPathComponent:@"Documents/mx_ag_diag.txt"];
            mxWriteDiagToURL(msg, appDoc);
        }
        return fbURL;
    }

    if (!isEx) {
        NSURL *appDoc = [[NSURL fileURLWithPath:NSHomeDirectory()] URLByAppendingPathComponent:@"Documents/mx_ag_diag.txt"];
        mxWriteDiagToURL([NSString stringWithFormat:@"NIL %@ asked=%@", mxEntDiagSummary(), groupIdentifier], appDoc);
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
    BOOL isEx = [NSBundle.mainBundle.bundlePath hasSuffix:@".appex"];
    NSString *entGroup = mxEntitledAppGroup();
    if (entGroup.length > 0) {
        %init(SideloadAppGroupHooks);
        NSURL *gURL = [[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:entGroup];
        if (isEx && gURL) {
            mxWriteDiagToURL([NSString stringWithFormat:@"CTOR %@", mxEntDiagSummary()],
                             [gURL URLByAppendingPathComponent:@"mx_nse_diag.txt"]);
        } else if (!isEx) {
            NSURL *appDoc = [[NSURL fileURLWithPath:NSHomeDirectory()] URLByAppendingPathComponent:@"Documents/mx_ag_diag.txt"];
            mxWriteDiagToURL([NSString stringWithFormat:@"CTOR %@ gURL=%@",
                              mxEntDiagSummary(), gURL ? gURL.lastPathComponent : @"nil"], appDoc);
        }
    }
}
