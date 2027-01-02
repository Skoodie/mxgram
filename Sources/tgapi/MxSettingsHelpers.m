#import "MxSettingsHelpers.h"
#import "Constants.h"
#include <math.h>
#include <limits.h>
#include <string.h>

typedef NS_ENUM(NSInteger, MxSettingValueType) {
    MxSettingTypeBool = 0,
    MxSettingTypeDownloadBoost,
    MxSettingTypeBannerStyle,
    MxSettingTypeBannerPosition,
    MxSettingTypeBannerDuration,
    MxSettingTypeNonNegativeInt64,
    MxSettingTypeLatitude,
    MxSettingTypeLongitude,
    MxSettingTypeLanguage,
    MxSettingTypeShortString,
};

static BOOL mxIsCFBoolean(id obj) {
    return [obj isKindOfClass:[NSNumber class]] &&
           CFGetTypeID((__bridge CFTypeRef)obj) == CFBooleanGetTypeID();
}

static BOOL mxIsNonBoolNumber(id obj) {
    return [obj isKindOfClass:[NSNumber class]] && !mxIsCFBoolean(obj);
}

static BOOL mxValidateExactDouble(id obj, double *outVal) {
    if (!mxIsNonBoolNumber(obj)) return NO;
    double val = [obj doubleValue];
    if (!isfinite(val)) return NO;
    if (outVal) *outVal = val;
    return YES;
}

static BOOL mxValidateExactInt64(id obj, int64_t minVal, int64_t maxVal, int64_t *outVal) {
    if (!mxIsNonBoolNumber(obj)) return NO;
    NSNumber *num = (NSNumber *)obj;
    int64_t val = 0;
    if (CFNumberIsFloatType((__bridge CFNumberRef)num)) {
        double d = [num doubleValue];
        if (!isfinite(d) || floor(d) != d) return NO;
        // 2^53 - 1 is the largest contiguous integer represented exactly in IEEE 754 double.
        if (d < -9007199254740991.0 || d > 9007199254740991.0) return NO;
        val = (int64_t)d;
    } else {
        const char *type = [num objCType];
        if (type && strcmp(type, @encode(unsigned long long)) == 0) {
            unsigned long long u = [num unsignedLongLongValue];
            if (u > (unsigned long long)LLONG_MAX) return NO;
            val = (int64_t)u;
        } else {
            val = [num longLongValue];
        }
    }
    if (val < minVal || val > maxVal) return NO;
    if (outVal) *outVal = val;
    return YES;
}

// A zero duration means until dismissed. Positive values must match the
// renderer's supported 1...30 second range; never import NaN/Inf or booleans.
static BOOL mxValidateBannerDuration(id obj, double *outVal) {
    double duration = 0.0;
    if (!mxValidateExactDouble(obj, &duration) ||
        (duration != 0.0 && (duration < 1.0 || duration > 30.0))) return NO;
    if (outVal) *outVal = duration;
    return YES;
}

BOOL mxIsValidCoordinate(double lat, double lon) {
    if (!isfinite(lat) || !isfinite(lon)) return NO;
    return CLLocationCoordinate2DIsValid(CLLocationCoordinate2DMake(lat, lon));
}

BOOL mxReadSavedFakeCoordinate(NSUserDefaults *defaults, double *outLat, double *outLon) {
    if (!defaults) return NO;
    id latObj = [defaults objectForKey:FAKE_LATITUDE_KEY];
    id lonObj = [defaults objectForKey:FAKE_LONGITUDE_KEY];
    double lat = 0.0;
    double lon = 0.0;
    if (!mxValidateExactDouble(latObj, &lat) || !mxValidateExactDouble(lonObj, &lon)) {
        return NO;
    }
    if (!mxIsValidCoordinate(lat, lon)) {
        return NO;
    }
    if (outLat) *outLat = lat;
    if (outLon) *outLon = lon;
    return YES;
}

BOOL mxSaveFakeCoordinate(NSUserDefaults *defaults, double lat, double lon) {
    if (!defaults || !mxIsValidCoordinate(lat, lon)) return NO;
    [defaults setDouble:lat forKey:FAKE_LATITUDE_KEY];
    [defaults setDouble:lon forKey:FAKE_LONGITUDE_KEY];
    return YES;
}

BOOL mxIsFakeLocationEffectivelyEnabled(NSUserDefaults *defaults) {
    if (!defaults || ![defaults boolForKey:FAKE_LOCATION_ENABLED_KEY]) return NO;
    return mxReadSavedFakeCoordinate(defaults, NULL, NULL);
}

BOOL mxSyncFakeLocationFlagWithSavedCoordinate(NSUserDefaults *defaults) {
    if (!defaults) return NO;
    if ([defaults boolForKey:FAKE_LOCATION_ENABLED_KEY] &&
        !mxReadSavedFakeCoordinate(defaults, NULL, NULL)) {
        [defaults setBool:NO forKey:FAKE_LOCATION_ENABLED_KEY];
        return YES;
    }
    return NO;
}

static NSDictionary<NSString *, NSNumber *> *mxSettingsSchema(void) {
    static NSDictionary<NSString *, NSNumber *> *schema = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        schema = @{
            // Ghost Mode & sub-features
            kGhostModeEnabled: @(MxSettingTypeBool),
            kGhostDetailsToggle: @(MxSettingTypeBool),
            kDisableOnlineStatus: @(MxSettingTypeBool),
            kDisableTypingStatus: @(MxSettingTypeBool),
            kDisableRecordingVideoStatus: @(MxSettingTypeBool),
            kDisableUploadingVideoStatus: @(MxSettingTypeBool),
            kDisableRecordingVoiceStatus: @(MxSettingTypeBool),
            kDisableUploadingVoiceStatus: @(MxSettingTypeBool),
            kDisableUploadingPhotoStatus: @(MxSettingTypeBool),
            kDisableUploadingFileStatus: @(MxSettingTypeBool),
            kDisableChoosingLocationStatus: @(MxSettingTypeBool),
            kDisableChoosingContactStatus: @(MxSettingTypeBool),
            kDisablePlayingGameStatus: @(MxSettingTypeBool),
            kDisableRecordingRoundVideoStatus: @(MxSettingTypeBool),
            kDisableUploadingRoundVideoStatus: @(MxSettingTypeBool),
            kDisableSpeakingInGroupCallStatus: @(MxSettingTypeBool),
            kDisableChoosingStickerStatus: @(MxSettingTypeBool),
            kDisableEmojiInteractionStatus: @(MxSettingTypeBool),
            kDisableEmojiAcknowledgementStatus: @(MxSettingTypeBool),
            kDisableMessageReadReceipt: @(MxSettingTypeBool),
            kDisableStoriesReadReceipt: @(MxSettingTypeBool),
            kReadOnReply: @(MxSettingTypeBool),
            kKeepVoiceUnplayed: @(MxSettingTypeBool),

            // Messages & privacy
            kAntiRevoke: @(MxSettingTypeBool),
            kAntiRevokePrivate: @(MxSettingTypeBool),
            kAntiRevokeGroups: @(MxSettingTypeBool),
            kAntiRevokeChannels: @(MxSettingTypeBool),
            // Background cache requires consent on this device, never via import.
            kAntiEdit: @(MxSettingTypeBool),
            kAntiAutoDelete: @(MxSettingTypeBool),
            kAntiSelfDestruct: @(MxSettingTypeBool),
            kHideDisappearingLabel: @(MxSettingTypeBool),
            kDisableForwardRestriction: @(MxSettingTypeBool),
            kForwardDropAuthor: @(MxSettingTypeBool),
            kDisableScreenshotNotification: @(MxSettingTypeBool),
            kDeleteBanner: @(MxSettingTypeBool),
            kStartupBanner: @(MxSettingTypeBool),
            kEditBanner: @(MxSettingTypeBool),
            kBannerPosition: @(MxSettingTypeBannerPosition),
            @"MxDeleteBannerStyle": @(MxSettingTypeBannerStyle),
            @"MxDeleteBannerDuration": @(MxSettingTypeBannerDuration),
            kShowDeletedPill: @(MxSettingTypeBool),
            // Resettable keys are derived from this schema as well.
            kHideAllOverlays: @(MxSettingTypeBool),
            kHideChatShieldButton: @(MxSettingTypeBool),
            kChatButtonsCompact: @(MxSettingTypeBool),
            kChatButtonsOnLeft: @(MxSettingTypeBool),
            kHideProfileIdBadge: @(MxSettingTypeBool),
            kHideProfileGhostButton: @(MxSettingTypeBool),
            kHideMxDuringCapture: @(MxSettingTypeBool),
            kProtectMxMenuCapture: @(MxSettingTypeBool),
            kProtectMxButtonsCapture: @(MxSettingTypeBool),
            kSavePhotoPreviews: @(MxSettingTypeBool),
            kSaveProtectedMedia: @(MxSettingTypeBool),

            // Content & profiles
            kDisableAllAds: @(MxSettingTypeBool),
            kShowSensitiveContent: @(MxSettingTypeBool),
            kShowBlockedChats: @(MxSettingTypeBool),
            kHideStories: @(MxSettingTypeBool),
            kShowPeerInfo: @(MxSettingTypeBool),
            kProfileChangesLog: @(MxSettingTypeBool),

            // Media & calls
            kDownloadSpeedBoost: @(MxSettingTypeDownloadBoost),
            kVideoToVoice: @(MxSettingTypeBool),
            kSendAsVoice: @(MxSettingTypeBool),
            kConfirmCalls: @(MxSettingTypeBool),
            kDownloadStories: @(MxSettingTypeBool),
            kCustomStarsEnabled: @(MxSettingTypeBool),
            kCustomStarsValue: @(MxSettingTypeNonNegativeInt64),

            // Tools & UI preferences
            FILE_PICKER_FIX_KEY: @(MxSettingTypeBool),
            FAKE_LOCATION_ENABLED_KEY: @(MxSettingTypeBool),
            FAKE_LATITUDE_KEY: @(MxSettingTypeLatitude),
            FAKE_LONGITUDE_KEY: @(MxSettingTypeLongitude),
            kFakeDeviceEnabled: @(MxSettingTypeBool),
            kFakeDeviceName: @(MxSettingTypeShortString),
            kMonochromeIcons: @(MxSettingTypeBool),
            kHideMxBadge: @(MxSettingTypeBool),
            kHapticFeedback: @(MxSettingTypeBool),
            @"MxLanguage": @(MxSettingTypeLanguage),
            @"MxMessagesExpanded": @(MxSettingTypeBool),
            @"MxContentExpanded": @(MxSettingTypeBool),
            @"MxMediaExpanded": @(MxSettingTypeBool),
            @"MxToolsExpanded": @(MxSettingTypeBool),
        };
    });
    return schema;
}

NSArray<NSString *> *mxExportableSettingKeys(void) {
    static NSArray<NSString *> *keys = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        keys = [[mxSettingsSchema() allKeys] sortedArrayUsingSelector:@selector(compare:)];
    });
    return keys;
}

NSArray<NSString *> *mxResettableSettingKeys(void) {
    static NSArray<NSString *> *keys = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSMutableArray<NSString *> *arr = [NSMutableArray array];
        for (NSString *key in mxExportableSettingKeys()) {
            // Keep the user's selected UI language on reset.
            if ([key isEqualToString:@"MxLanguage"]) continue;
            [arr addObject:key];
        }
        // Per-user / per-chat exclusions are reset (prompt promises exceptions are cleared),
        // while never being exported and never deleting message/profile logs or migration flags.
        [arr addObject:kBackgroundNotificationCache];
        [arr addObject:kGhostExceptions];
        [arr addObject:kGhostExceptionsByAccount];
        [arr addObject:@"MxGhostCustomSelection"];
        [arr addObject:kSkipDeletedPeers];
        // Profile tracking is per-account; reset must clear the maps with the
        // legacy global gate so the UI and recorder stay consistent.
        [arr addObject:@"MxProfileChangesLog"];
        [arr addObject:@"MxProfileChangesMode"];
        [arr addObject:@"MxProfileChangesModeByAccount"];
        [arr addObject:@"MxProfileChangesSelectedUsersByAccount"];
        keys = [arr copy];
    });
    return keys;
}

NSDictionary<NSString *, id> *mxExportSettingsDictionary(NSUserDefaults *defaults) {
    if (!defaults) return @{};
    NSDictionary<NSString *, NSNumber *> *schema = mxSettingsSchema();
    NSMutableDictionary<NSString *, id> *out = [NSMutableDictionary dictionary];

    for (NSString *key in mxExportableSettingKeys()) {
        id raw = [defaults objectForKey:key];
        if (!raw) continue;

        MxSettingValueType type = (MxSettingValueType)[schema[key] integerValue];
        switch (type) {
        case MxSettingTypeBool: {
            if (![raw isKindOfClass:[NSNumber class]]) continue;
            // Keep fake location toggle out of normal exports alongside coordinates.
            if ([key isEqualToString:FAKE_LOCATION_ENABLED_KEY]) continue;
            out[key] = @([raw boolValue]);
            break;
        }
        case MxSettingTypeDownloadBoost: {
            int64_t boost = 0;
            if (mxValidateExactInt64(raw, 0, 2, &boost)) {
                out[key] = @(boost);
            }
            break;
        }
        case MxSettingTypeBannerPosition:
        case MxSettingTypeBannerStyle: {
            int64_t style = 0;
            if (mxValidateExactInt64(raw, 0, 1, &style)) out[key] = @(style);
            break;
        }
        case MxSettingTypeBannerDuration: {
            double duration = 0.0;
            if (mxValidateBannerDuration(raw, &duration)) out[key] = @(duration);
            break;
        }
        case MxSettingTypeNonNegativeInt64: {
            int64_t amount = 0;
            if (mxValidateExactInt64(raw, 0, LLONG_MAX, &amount)) {
                out[key] = @(amount);
            }
            break;
        }
        case MxSettingTypeLatitude:
        case MxSettingTypeLongitude:
            // Excluded from normal settings export for privacy; still resettable
            // and accepted as a validated pair on import.
            break;
        case MxSettingTypeLanguage:
            if ([raw isKindOfClass:[NSString class]] &&
                ([raw isEqualToString:@"en"] || [raw isEqualToString:@"ru"])) {
                out[key] = raw;
            }
            break;
        case MxSettingTypeShortString:
            if ([raw isKindOfClass:[NSString class]] && [(NSString *)raw length] <= 128) {
                out[key] = raw;
            }
            break;
        }
    }
    return [out copy];
}

NSUInteger mxImportSettingsDictionary(NSDictionary *dict,
                                      NSUserDefaults *defaults,
                                      NSUInteger *outRejectedCount,
                                      BOOL *outFakeLocationBlockedMissingCoords) {
    NSUInteger imported = 0;
    NSUInteger rejected = 0;
    BOOL fakeLocBlocked = NO;

    if (![dict isKindOfClass:[NSDictionary class]] || !defaults) {
        if (outRejectedCount) *outRejectedCount = 0;
        if (outFakeLocationBlockedMissingCoords) *outFakeLocationBlockedMissingCoords = NO;
        return 0;
    }

    NSDictionary<NSString *, NSNumber *> *schema = mxSettingsSchema();

    // Validate latitude and longitude atomically as a pair before touching FAKE_LOCATION_ENABLED_KEY.
    BOOL coordImportFailed = NO;
    BOOL hasLatKey = (dict[FAKE_LATITUDE_KEY] != nil);
    BOOL hasLonKey = (dict[FAKE_LONGITUDE_KEY] != nil);
    if (hasLatKey || hasLonKey) {
        double lat = 0.0;
        double lon = 0.0;
        if (hasLatKey && hasLonKey &&
            mxValidateExactDouble(dict[FAKE_LATITUDE_KEY], &lat) &&
            mxValidateExactDouble(dict[FAKE_LONGITUDE_KEY], &lon) &&
            mxSaveFakeCoordinate(defaults, lat, lon)) {
            imported += 2;
        } else {
            coordImportFailed = YES;
            rejected += (hasLatKey ? 1 : 0) + (hasLonKey ? 1 : 0);
        }
    }

    BOOL hasFakeLocToggle = NO;
    BOOL requestedFakeLocEnabled = NO;

    for (id rawKey in dict) {
        if (![rawKey isKindOfClass:[NSString class]]) {
            rejected++;
            continue;
        }
        NSString *key = (NSString *)rawKey;
        if ([key isEqualToString:FAKE_LATITUDE_KEY] ||
            [key isEqualToString:FAKE_LONGITUDE_KEY]) {
            continue;
        }
        NSNumber *typeNum = schema[key];
        if (!typeNum) {
            rejected++;
            continue;
        }

        id rawVal = dict[key];
        MxSettingValueType type = (MxSettingValueType)[typeNum integerValue];
        switch (type) {
        case MxSettingTypeBool: {
            if (!mxIsCFBoolean(rawVal)) {
                rejected++;
                break;
            }
            BOOL b = [rawVal boolValue];
            if ([key isEqualToString:FAKE_LOCATION_ENABLED_KEY]) {
                hasFakeLocToggle = YES;
                requestedFakeLocEnabled = b;
            } else {
                [defaults setBool:b forKey:key];
                imported++;
            }
            break;
        }
        case MxSettingTypeDownloadBoost: {
            int64_t boost = 0;
            if (!mxValidateExactInt64(rawVal, 0, 2, &boost)) {
                rejected++;
                break;
            }
            [defaults setInteger:(NSInteger)boost forKey:key];
            imported++;
            break;
        }
        case MxSettingTypeBannerPosition:
        case MxSettingTypeBannerStyle: {
            int64_t style = 0;
            if (!mxValidateExactInt64(rawVal, 0, 1, &style)) {
                rejected++;
                break;
            }
            [defaults setInteger:(NSInteger)style forKey:key];
            imported++;
            break;
        }
        case MxSettingTypeBannerDuration: {
            double duration = 0.0;
            if (!mxValidateBannerDuration(rawVal, &duration)) {
                rejected++;
                break;
            }
            [defaults setDouble:duration forKey:key];
            imported++;
            break;
        }
        case MxSettingTypeNonNegativeInt64: {
            int64_t amount = 0;
            if (!mxValidateExactInt64(rawVal, 0, LLONG_MAX, &amount)) {
                rejected++;
                break;
            }
            [defaults setObject:@(amount) forKey:key];
            imported++;
            break;
        }
        case MxSettingTypeLanguage:
            if (![rawVal isKindOfClass:[NSString class]] ||
                (![rawVal isEqualToString:@"en"] && ![rawVal isEqualToString:@"ru"])) {
                rejected++;
                break;
            }
            [defaults setObject:rawVal forKey:key];
            imported++;
            break;
        case MxSettingTypeShortString: {
            if (![rawVal isKindOfClass:[NSString class]] || [(NSString *)rawVal length] > 128) {
                rejected++;
                break;
            }
            NSString *trimmed = [(NSString *)rawVal stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            [defaults setObject:trimmed forKey:key];
            imported++;
            break;
        }
        case MxSettingTypeLatitude:
        case MxSettingTypeLongitude:
            break;
        }
    }

    if (hasFakeLocToggle) {
        if (requestedFakeLocEnabled &&
            (coordImportFailed || !mxReadSavedFakeCoordinate(defaults, NULL, NULL))) {
            [defaults setBool:NO forKey:FAKE_LOCATION_ENABLED_KEY];
            fakeLocBlocked = YES;
            rejected++;
        } else {
            [defaults setBool:requestedFakeLocEnabled forKey:FAKE_LOCATION_ENABLED_KEY];
            imported++;
        }
    }

    mxSyncFakeLocationFlagWithSavedCoordinate(defaults);

    if (outRejectedCount) *outRejectedCount = rejected;
    if (outFakeLocationBlockedMissingCoords) *outFakeLocationBlockedMissingCoords = fakeLocBlocked;
    return imported;
}

void mxResetUserSettings(NSUserDefaults *defaults) {
    if (!defaults) return;
    for (NSString *key in mxResettableSettingKeys()) {
        [defaults removeObjectForKey:key];
    }
    [defaults setBool:YES forKey:kConfirmCalls];
    [defaults setBool:YES forKey:kHideMxBadge];
}
