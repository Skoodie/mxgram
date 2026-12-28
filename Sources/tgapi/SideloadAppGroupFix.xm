#import <Foundation/Foundation.h>

@interface MxLSBundleProxy : NSObject
@property (nonatomic, readonly) NSDictionary *entitlements;
+ (instancetype)bundleProxyForCurrentProcess;
@end

static NSString *mxEntitledAppGroup(void) {
    static NSString *group = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        @try {
            Class cls = NSClassFromString(@"LSBundleProxy");
            if (!cls || ![cls respondsToSelector:@selector(bundleProxyForCurrentProcess)]) return;
            MxLSBundleProxy *proxy = (MxLSBundleProxy *)[cls performSelector:@selector(bundleProxyForCurrentProcess)];
            NSDictionary *ent = [proxy respondsToSelector:@selector(entitlements)] ? proxy.entitlements : nil;
            NSArray *groups = [ent isKindOfClass:[NSDictionary class]] ? ent[@"com.apple.security.application-groups"] : nil;
            if ([groups isKindOfClass:[NSArray class]] && groups.count > 0 && [groups.firstObject isKindOfClass:[NSString class]]) {
                group = [groups.firstObject copy];
            }
        } @catch (NSException *e) {}
    });
    return group;
}

%group SideloadAppGroupHooks

%hook NSFileManager

- (NSURL *)containerURLForSecurityApplicationGroupIdentifier:(NSString *)groupIdentifier {
    NSURL *url = %orig(groupIdentifier);
    if (url) return url;

    NSString *fallback = mxEntitledAppGroup();
    if (fallback.length > 0 && ![fallback isEqualToString:groupIdentifier]) {
        return %orig(fallback);
    }
    return nil;
}

%end

%end // SideloadAppGroupHooks

%ctor {
    // Only install when this process actually owns a real App Group entitlement
    // so we never interfere with normal App Store or jailbreak builds.
    if (mxEntitledAppGroup().length > 0) {
        %init(SideloadAppGroupHooks);
    }
}
