#import <Foundation/Foundation.h>

// Account-scoped per-peer opt-out from Ghost Mode.
//
// A peer on this list keeps seeing your real typing indicators and read
// receipts, while Ghost Mode stays in force for everyone else.
//
// Scope is deliberately limited to *user* peers. Two reasons:
//   1. account.updateStatus (online status) carries no peer at the protocol
//      level, so an "exception" there would broadcast your online state to
//      everybody — the exact opposite of what Ghost Mode is for.
//   2. Restricting to users keeps peer IDs unambiguous: TelegramCore's
//      CloudUser namespace is 0, so a user's client-side PeerId equals the raw
//      MTProto user_id. Channels pack a namespace into the high bits and would
//      need normalisation to match.
//
// Thread safety: account-explicit lookups run from MTRequestMessageService
// on the MTProto queue rather than the main thread. The backing set
// is cached in memory and every access goes through one lock, so the hot path
// never touches NSUserDefaults.

// Entry dictionary keys.
extern NSString *const kMxGhostExceptionId;       // NSNumber (int64_t)
extern NSString *const kMxGhostExceptionName;     // NSString, from the profile
extern NSString *const kMxGhostExceptionUsername; // NSString, without "@"
extern NSString *const kMxGhostExceptionCustom;   // NSString, user-supplied rename

// Posted on the main thread whenever the list changes.
extern NSString *const kMxGhostExceptionsChangedNotification;

@interface MxGhostExceptions : NSObject

// UI wrappers use the confirmed foreground account on main only.
+ (BOOL)containsPeerId:(int64_t)peerId;
// Network callers must always supply the transport owner; unknown fails closed.
+ (BOOL)containsPeerId:(int64_t)peerId accountId:(int64_t)accountId;
+ (void)addPeerId:(int64_t)peerId accountId:(int64_t)accountId
             name:(NSString *)name username:(NSString *)username;

+ (void)addPeerId:(int64_t)peerId
             name:(NSString *)name
         username:(NSString *)username;

+ (void)removePeerId:(int64_t)peerId;
// UI actions carry the account that owned their displayed snapshot. Stale or
// off-main actions fail closed instead of mutating the new foreground account.
+ (void)removePeerId:(int64_t)peerId accountId:(int64_t)accountId;

// Passing nil or an empty string clears the rename and falls back to the
// profile name.
+ (void)setCustomName:(NSString *)customName forPeerId:(int64_t)peerId;
+ (void)setCustomName:(NSString *)customName forPeerId:(int64_t)peerId accountId:(int64_t)accountId;

+ (NSArray<NSDictionary *> *)all;
// Immutable snapshot for an explicit owner; the caller retains this account
// alongside the rows and invalidates them when the UI account changes.
+ (NSArray<NSDictionary *> *)allForAccountId:(int64_t)accountId;

// Clears both the in-memory cache and persisted NSUserDefaults entry.
+ (void)resetAll;

// customName → name → @username → the raw ID, whichever comes first.
+ (NSString *)displayNameForEntry:(NSDictionary *)entry;

@end
