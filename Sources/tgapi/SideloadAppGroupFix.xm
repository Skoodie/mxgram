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

static NSString *mxEntitledAppGroup(void) {
    static NSString *group = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSDictionary *ent = mxCurrentEntitlements();
        NSArray *groups = ent[@"com.apple.security.application-groups"];
        if ([groups isKindOfClass:[NSArray class]] && groups.count > 0 && [groups.firstObject isKindOfClass:[NSString class]]) {
            group = [groups.firstObject copy];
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
    return [NSString stringWithFormat:@"ex=%d bid=%@ groups=[%@] kc=[%@]", isEx, bid, gStr, kStr];
}

static void mxWriteNseDiag(NSString *line, NSURL *groupURL) {
    if (!groupURL || !line.length) return;
    static NSMutableSet *seen = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ seen = [NSMutableSet set]; });
    @synchronized(seen) {
        if (seen.count >= 8 || [seen containsObject:line]) return;
        [seen addObject:line];
    }
    NSURL *fileURL = [groupURL URLByAppendingPathComponent:@"mx_nse_diag.txt"];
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
    if (url) {
        if (isEx) {
            mxWriteNseDiag([NSString stringWithFormat:@"OK %@ asked=%@ -> %@", mxEntDiagSummary(), groupIdentifier, url.lastPathComponent], url);
        }
        return url;
    }

    NSString *fallback = mxEntitledAppGroup();
    if (fallback.length > 0 && ![fallback isEqualToString:groupIdentifier]) {
        NSURL *fbURL = %orig(fallback);
        NSString *msg = [NSString stringWithFormat:@"FB %@ asked=%@ -> %@(%@)",
                         mxEntDiagSummary(), groupIdentifier, fallback, fbURL ? fbURL.lastPathComponent : @"nil"];
        if (isEx && fbURL) {
            mxWriteNseDiag(msg, fbURL);
        } else if (!isEx) {
            customLog2(@"[MxAG] %@", msg);
        }
        return fbURL;
    }

    if (!isEx) {
        customLog2(@"[MxAG] NIL %@ asked=%@", mxEntDiagSummary(), groupIdentifier);
    }
    return nil;
}

%end

%end // SideloadAppGroupHooks

%ctor {
    BOOL isEx = [NSBundle.mainBundle.bundlePath hasSuffix:@".appex"];
    NSString *entGroup = mxEntitledAppGroup();
    if (!isEx) {
        customLog2(@"[MxAG] INIT %@", mxEntDiagSummary());
    }
    if (entGroup.length > 0) {
        %init(SideloadAppGroupHooks);
    }
}
