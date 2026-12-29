// Direct Objective-C regression harness for MxSettingsHelpers.m
// Covers:
//   1. Export allowlist excludes MxEditHistoryByPeer, logs, caches, personal data, migration flags.
//   2. Import allowlist & strict type validation reject unknown keys, wrong types, and partial/invalid coords.
//   3. Reset preserves MxEditHistoryByPeer, logs, MxDefaultsMigratedFromLead, MxLanguage, Lead*, and non-Mx keys.
//   4. Lead -> Mx -> Reset -> Restart scenario does not re-migrate old Lead settings.
//   5. Fake Location coordinate validation: all 7 coordinate scenarios, double precision, legacy float compatibility.
//   6. Fake Location cannot stay enabled without a valid saved coordinate (import, reset, upgrade sync).
//
// Compile & run on macOS (or Linux with GNUstep + CoreLocation shim):
//   clang -fobjc-arc -framework Foundation -framework CoreLocation \
//     -I../Sources/tgapi \
//     ../Sources/tgapi/MxSettingsHelpers.m test_settings_and_location.m \
//     -o test_settings_and_location && ./test_settings_and_location

#import <CoreLocation/CoreLocation.h>
#import <Foundation/Foundation.h>
#include <assert.h>
#include <math.h>
#include <stdio.h>
#import "Constants.h"
#import "MxSettingsHelpers.h"

static void runLeadMigrationMirror(NSUserDefaults *defaults) {
    NSString *doneKey = @"MxDefaultsMigratedFromLead";
    if ([defaults boolForKey:doneKey]) return;
    NSDictionary *all = [defaults dictionaryRepresentation];
    for (NSString *oldKey in all) {
        if (![oldKey hasPrefix:@"Lead"]) continue;
        NSString *newKey = [@"Mx" stringByAppendingString:[oldKey substringFromIndex:4]];
        if ([defaults objectForKey:newKey] != nil) continue;
        id value = all[oldKey];
        if (value) [defaults setObject:value forKey:newKey];
    }
    [defaults setBool:YES forKey:doneKey];
}

static NSUserDefaults *freshSuite(NSString *name) {
    NSUserDefaults *d = [[NSUserDefaults alloc] initWithSuiteName:name];
    [d removePersistentDomainForName:name];
    return d;
}

static void testExportExcludesSyntheticMessagesAndPrivateData(void) {
    NSUserDefaults *d = freshSuite(@"com.mx.test.export");
    [d setBool:YES forKey:kAntiRevoke];
    [d setInteger:2 forKey:kDownloadSpeedBoost];
    [d setObject:@"ru" forKey:@"MxLanguage"];
    [d setObject:@{@"123:1": @[@"SYNTHETIC_ORIG_7741", @"SYNTHETIC_EDIT_9920"]}
          forKey:@"MxEditHistoryByPeer"];
    [d setObject:@{@"1": @[@"LEGACY_SYNTHETIC_3312"]} forKey:@"MxEditHistory"];
    [d setObject:@{@"1": @123} forKey:@"MxEditHistoryPeers"];
    [d setObject:@[@{@"text": @"SYNTHETIC_DELETED_5519"}] forKey:@"MxDeletedMessagesLog"];
    [d setObject:@[@{@"oldText": @"SYNTHETIC_OLD_8831"}] forKey:@"MxEditedMessagesLog"];
    [d setObject:@{@"1": @{@"text": @"SYNTHETIC_SNAP_1142"}} forKey:@"MxMsgSnapshots"];
    [d setObject:@{@"1": @[@0]} forKey:@"MxDeletedMsgIds"];
    [d setObject:@{@"100": @{@"name": @"Synthetic User"}} forKey:@"MxProfileSnapshots"];
    [d setObject:@[@{@"detail": @"SYNTHETIC_PROFILE_DIFF"}] forKey:@"MxProfileChanges"];
    [d setObject:@{@"100": @{@"name": @"Cached Contact"}} forKey:@"MxPeerNamesCache"];
    [d setObject:@[@{@"id": @42, @"name": @"Alice Synthetic", @"username": @"alice_test"}]
          forKey:kGhostExceptions];
    [d setObject:@[@42] forKey:kSkipDeletedPeers];
    [d setBool:YES forKey:@"MxDefaultsMigratedFromLead"];
    [d setInteger:1234567 forKey:@"MxLastKnownUserId"];
    [d setBool:YES forKey:@"MxWelcomeShown"];
    [d setObject:@"custom-value" forKey:@"SwiftgramSomeKey"];
    [d setBool:YES forKey:@"disableUnknownThirdParty"];

    [d setBool:YES forKey:FAKE_LOCATION_ENABLED_KEY];
    mxSaveFakeCoordinate(d, 55.7558, 37.6173);

    NSDictionary *exported = mxExportSettingsDictionary(d);
    assert([exported[kAntiRevoke] isEqual:@YES]);
    assert([exported[kDownloadSpeedBoost] isEqual:@2]);
    assert([exported[@"MxLanguage"] isEqual:@"ru"]);
    assert(exported[FAKE_LOCATION_ENABLED_KEY] == nil);
    assert(exported[FAKE_LATITUDE_KEY] == nil);
    assert(exported[FAKE_LONGITUDE_KEY] == nil);

    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:exported options:0 error:nil];
    assert(jsonData != nil);
    NSString *json = [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding];
    assert([json rangeOfString:@"SYNTHETIC_"].location == NSNotFound);
    assert([json rangeOfString:@"LEGACY_SYNTHETIC_"].location == NSNotFound);
    assert([json rangeOfString:@"Alice Synthetic"].location == NSNotFound);
    assert(exported[@"MxEditHistoryByPeer"] == nil);
    assert(exported[@"MxEditHistory"] == nil);
    assert(exported[@"MxEditHistoryPeers"] == nil);
    assert(exported[@"MxDeletedMessagesLog"] == nil);
    assert(exported[@"MxEditedMessagesLog"] == nil);
    assert(exported[@"MxMsgSnapshots"] == nil);
    assert(exported[@"MxDeletedMsgIds"] == nil);
    assert(exported[@"MxProfileSnapshots"] == nil);
    assert(exported[@"MxProfileChanges"] == nil);
    assert(exported[@"MxPeerNamesCache"] == nil);
    assert(exported[kGhostExceptions] == nil);
    assert(exported[kSkipDeletedPeers] == nil);
    assert(exported[@"MxDefaultsMigratedFromLead"] == nil);
    assert(exported[@"MxLastKnownUserId"] == nil);
    assert(exported[@"MxWelcomeShown"] == nil);
    assert(exported[@"SwiftgramSomeKey"] == nil);
    assert(exported[@"disableUnknownThirdParty"] == nil);
    printf("PASS testExportExcludesSyntheticMessagesAndPrivateData\n");
}

static void testImportAllowlistAndTypeValidation(void) {
    NSUserDefaults *d = freshSuite(@"com.mx.test.import");
    [d setObject:@{@"10:5": @[@"KEEP_ME"]} forKey:@"MxEditHistoryByPeer"];
    [d setBool:YES forKey:@"MxDefaultsMigratedFromLead"];

    NSDictionary *payload = @{
        kAntiRevoke: @YES,
        kDisableTypingStatus: @"true",          // wrong type -> reject
        kDisableOnlineStatus: @123,             // int instead of bool -> reject
        kDownloadSpeedBoost: @2,                // valid
        kCustomStarsValue: @(-5),               // negative -> reject
        @"MxLanguage": @"fr",                   // unsupported -> reject
        @"MxEditHistoryByPeer": @{@"1:1": @[@"POISON"]}, // disallowed -> reject
        @"MxDefaultsMigratedFromLead": @NO,     // disallowed -> reject
        @"MxGhostExceptions": @[@{@"id": @9}],  // disallowed -> reject
        FAKE_LOCATION_ENABLED_KEY: @YES,        // no coords -> force NO & flag
        FAKE_LATITUDE_KEY: @55.7558,            // partial pair -> reject
    };

    NSUInteger rejected = 0;
    BOOL fakeLocBlocked = NO;
    NSUInteger imported = mxImportSettingsDictionary(payload, d, &rejected, &fakeLocBlocked);
    assert(imported == 2); // kAntiRevoke + kDownloadSpeedBoost
    assert(rejected >= 8);
    assert(fakeLocBlocked == YES);
    assert([d boolForKey:kAntiRevoke] == YES);
    assert([d integerForKey:kDownloadSpeedBoost] == 2);
    assert([d objectForKey:kDisableTypingStatus] == nil);
    assert([d objectForKey:kDisableOnlineStatus] == nil);
    assert([d objectForKey:kCustomStarsValue] == nil);
    assert([d objectForKey:@"MxLanguage"] == nil);
    assert([d objectForKey:FAKE_LATITUDE_KEY] == nil);
    assert([d boolForKey:FAKE_LOCATION_ENABLED_KEY] == NO);
    assert([d boolForKey:@"MxDefaultsMigratedFromLead"] == YES);
    assert([d dictionaryForKey:@"MxEditHistoryByPeer"][@"10:5"] != nil);

    // Invalid or incomplete coordinate pair must NOT activate spoofing using old saved coords.
    NSUserDefaults *d2 = freshSuite(@"com.mx.test.import.stale_coords");
    mxSaveFakeCoordinate(d2, 55.7558, 37.6173);
    [d2 setBool:NO forKey:FAKE_LOCATION_ENABLED_KEY];

    NSUInteger rejIncomplete = 0;
    BOOL blockedIncomplete = NO;
    mxImportSettingsDictionary(@{
        FAKE_LOCATION_ENABLED_KEY: @YES,
        FAKE_LATITUDE_KEY: @51.5074,
    }, d2, &rejIncomplete, &blockedIncomplete);
    assert(blockedIncomplete == YES);
    assert(rejIncomplete >= 2);
    assert([d2 boolForKey:FAKE_LOCATION_ENABLED_KEY] == NO);
    double keptLat = 0.0, keptLon = 0.0;
    assert(mxReadSavedFakeCoordinate(d2, &keptLat, &keptLon) == YES);
    assert(fabs(keptLat - 55.7558) < 1e-9 && fabs(keptLon - 37.6173) < 1e-9);

    NSUInteger rejInvalid = 0;
    BOOL blockedInvalid = NO;
    mxImportSettingsDictionary(@{
        FAKE_LOCATION_ENABLED_KEY: @YES,
        FAKE_LATITUDE_KEY: @91.0,
        FAKE_LONGITUDE_KEY: @0.0,
    }, d2, &rejInvalid, &blockedInvalid);
    assert(blockedInvalid == YES);
    assert(rejInvalid >= 3);
    assert([d2 boolForKey:FAKE_LOCATION_ENABLED_KEY] == NO);
    printf("PASS testImportAllowlistAndTypeValidation\n");
}

static void testResetAndLeadMigrationDoNotRerun(void) {
    NSUserDefaults *d = freshSuite(@"com.mx.test.reset");
    [d setBool:YES forKey:@"LeadAntiRevoke"];
    [d setBool:YES forKey:@"LeadFakeLocation"];
    runLeadMigrationMirror(d);
    assert([d boolForKey:@"MxDefaultsMigratedFromLead"] == YES);
    assert([d boolForKey:kAntiRevoke] == YES);

    [d setObject:@{@"5:9": @[@"SYNTHETIC_ORIG", @"SYNTHETIC_EDIT"]}
          forKey:@"MxEditHistoryByPeer"];
    [d setObject:@{@"9": @[@"LEGACY"]} forKey:@"MxEditHistory"];
    [d setObject:@{@"9": @5} forKey:@"MxEditHistoryPeers"];
    [d setObject:@[@{@"text": @"DEL"}] forKey:@"MxDeletedMessagesLog"];
    [d setObject:@[@{@"id": @42}] forKey:kGhostExceptions];
    [d setObject:@"en" forKey:@"MxLanguage"];
    [d setObject:@"keep" forKey:@"SwiftgramAppPref"];
    mxSaveFakeCoordinate(d, 55.7558, 37.6173);
    [d setBool:YES forKey:FAKE_LOCATION_ENABLED_KEY];

    mxResetUserSettings(d);
    assert([d boolForKey:kAntiRevoke] == NO);
    assert([d boolForKey:FAKE_LOCATION_ENABLED_KEY] == NO);
    assert([d objectForKey:FAKE_LATITUDE_KEY] == nil);
    assert([d objectForKey:FAKE_LONGITUDE_KEY] == nil);
    assert([d objectForKey:kGhostExceptions] == nil);
    assert([d boolForKey:kConfirmCalls] == YES);
    assert([d boolForKey:kHideMxBadge] == YES);
    assert([d dictionaryForKey:@"MxEditHistoryByPeer"][@"5:9"] != nil);
    assert([d dictionaryForKey:@"MxEditHistory"][@"9"] != nil);
    assert([d dictionaryForKey:@"MxEditHistoryPeers"][@"9"] != nil);
    assert([d arrayForKey:@"MxDeletedMessagesLog"].count == 1);
    assert([d boolForKey:@"MxDefaultsMigratedFromLead"] == YES);
    assert([d boolForKey:@"LeadAntiRevoke"] == YES);
    assert([[d stringForKey:@"MxLanguage"] isEqualToString:@"en"]);
    assert([[d stringForKey:@"SwiftgramAppPref"] isEqualToString:@"keep"]);

    // Simulated restart: Lead migration must NOT restore LeadAntiRevoke.
    runLeadMigrationMirror(d);
    assert([d boolForKey:kAntiRevoke] == NO);
    assert([d boolForKey:FAKE_LOCATION_ENABLED_KEY] == NO);
    printf("PASS testResetAndLeadMigrationDoNotRerun\n");
}

static void testCoordinateCasesAndDoublePrecision(void) {
    NSUserDefaults *d = freshSuite(@"com.mx.test.coords");
    double outLat = 0.0, outLon = 0.0;

    // Missing keys
    assert(mxReadSavedFakeCoordinate(d, &outLat, &outLon) == NO);
    [d setBool:YES forKey:FAKE_LOCATION_ENABLED_KEY];
    assert(mxIsFakeLocationEffectivelyEnabled(d) == NO);
    assert(mxSyncFakeLocationFlagWithSavedCoordinate(d) == YES);
    assert([d boolForKey:FAKE_LOCATION_ENABLED_KEY] == NO);

    const double cases[][2] = {
        {55.7558123456, 37.6173123456},
        {0.0, 37.6173},
        {51.4779, 0.0},
        {0.0, 0.0},
        {-33.8688, 151.2093},
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        assert(mxSaveFakeCoordinate(d, cases[i][0], cases[i][1]) == YES);
        [d setBool:YES forKey:FAKE_LOCATION_ENABLED_KEY];
        assert(mxReadSavedFakeCoordinate(d, &outLat, &outLon) == YES);
        assert(fabs(outLat - cases[i][0]) < 1e-12);
        assert(fabs(outLon - cases[i][1]) < 1e-12);
        assert(mxIsFakeLocationEffectivelyEnabled(d) == YES);
    }

    // Legacy float compatibility
    [d setFloat:55.7558f forKey:FAKE_LATITUDE_KEY];
    [d setFloat:37.6173f forKey:FAKE_LONGITUDE_KEY];
    assert(mxReadSavedFakeCoordinate(d, &outLat, &outLon) == YES);
    assert(fabs(outLat - 55.7558) < 1e-4);
    assert(fabs(outLon - 37.6173) < 1e-4);

    // Invalid coordinates
    assert(mxIsValidCoordinate(91.0, 0.0) == NO);
    assert(mxIsValidCoordinate(0.0, 181.0) == NO);
    assert(mxIsValidCoordinate(NAN, 0.0) == NO);
    assert(mxIsValidCoordinate(0.0, INFINITY) == NO);
    assert(mxSaveFakeCoordinate(d, 91.0, 0.0) == NO);
    printf("PASS testCoordinateCasesAndDoublePrecision\n");
}

int main(void) {
    @autoreleasepool {
        testExportExcludesSyntheticMessagesAndPrivateData();
        testImportAllowlistAndTypeValidation();
        testResetAndLeadMigrationDoNotRerun();
        testCoordinateCasesAndDoublePrecision();
    }
    printf("ALL 4 OBJC TEST GROUPS PASSED\n");
    return 0;
}
