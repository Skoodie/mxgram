#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "Logger/Logger.h"
#import "Constants.h"

#ifdef __cplusplus
extern "C" {
#endif
BOOL mxIsSafeModeThisLaunch(void);
#ifdef __cplusplus
}
#endif

@interface TLParser : NSObject
+ (NSData *)handleResponse:(NSData *)data functionID:(NSNumber *)ios;
+ (NSData *)handleResponse:(NSData *)data functionID:(NSNumber *)ios didParse:(BOOL *)didParse;
+ (NSData *)handleResponse:(NSData *)data functionID:(NSNumber *)ios didParse:(BOOL *)didParse networkContext:(id)networkContext;
+ (BOOL)shouldKeepDeletedId:(int32_t)msgId peer:(int64_t)peer;
+ (int64_t)accountIdForNetworkContext:(id)context;
+ (NSData *)filteredContentReceiptPayload:(NSData *)payload networkContext:(id)context;
+ (void)bindNetworkContext:(id)context usagePath:(NSString *)path;
+ (BOOL)processRawDeletion:(int32_t)msgId peer:(int64_t)peer networkContext:(id)context;
+ (void)loadPersistedIds;
+ (void)flushPendingWrites;
+ (void)refreshFeatureFlags;
+ (void)importBackgroundNotificationCache;
+ (NSNumber *)getMessageId:(id)item;
+ (NSNumber *)getCurrentUserId;
+ (int64_t)confirmedActiveAccountId;
+ (NSString *)cachedAvatarForId:(int64_t)peerId accountId:(int64_t)accountId;
+ (NSString *)cachedSettingsAvatarForId:(int64_t)peerId accountId:(int64_t)accountId;
+ (void)clearPhotoPreviews;
+ (void)clearSavedMedia;
+ (NSString *)savedMediaPathForFileRef:(NSString *)fileRef;
+ (uint64_t)accountStateVersion;
+ (NSDictionary<NSString *, NSNumber *> *)journalActivityForAccountId:(int64_t)accountId;
+ (NSDictionary<NSString *, NSNumber *> *)parserActivity;
+ (void)invalidateConfirmedActiveAccountWithReason:(NSString *)reason;
+ (NSDictionary<NSString *, NSString *> *)getPeerDisplayInfoFromNode:(id)node;
+ (NSDictionary<NSString *, NSString *> *)cachedPeerInfoForId:(NSNumber *)peerId;
+ (NSDictionary<NSString *, NSString *> *)cachedPeerInfoForId:(NSNumber *)peerId accountId:(int64_t)accountId;
+ (NSArray<NSDictionary *> *)cachedPeersList;
+ (NSArray<NSDictionary *> *)cachedPeersListForAccountId:(int64_t)accountId;
+ (NSDictionary<NSString *, NSString *> *)peerInfoSummaryForId:(NSNumber *)peerId;
+ (NSArray<NSDictionary *> *)profileChangesForPeerId:(NSNumber *)peerId;
+ (NSArray<NSDictionary *> *)allProfileChanges;
+ (NSArray<NSDictionary *> *)profileChangesForAccountId:(int64_t)accountId;
+ (void)clearProfileChanges;
+ (void)clearProfileChangesForAccountId:(int64_t)accountId;
+ (NSInteger)profileTrackingModeForAccountId:(int64_t)accountId;
+ (void)setProfileTrackingMode:(NSInteger)mode forAccountId:(int64_t)accountId;
+ (void)reconcileProfileTrackingSettings;
+ (NSArray<NSNumber *> *)profileSelectedUsersForAccountId:(int64_t)accountId;
+ (void)addProfileSelectedUser:(int64_t)userId forAccountId:(int64_t)accountId;
+ (void)removeProfileSelectedUser:(int64_t)userId forAccountId:(int64_t)accountId;
+ (void)registerAccountContext:(id)context;
+ (void)inspectAndRegisterAccountContext:(id)host;
+ (BOOL)confirmVisibleAccountFromHost:(id)host;
+ (void)clearAccountMappingForUserId:(int64_t)userId;
+ (BOOL)handleLogoutForNetworkContext:(id)networkContext;
+ (void)reconcileLiveAccountsFromDisk;
+ (NSNumber *)getPeerIdFromNode:(id)node;
+ (NSNumber *)getChatPeerKeyFromController:(id)controller;
+ (id)getChatAvatarNavigationNodeFromController:(id)controller;
+ (NSArray<NSDictionary *> *)allDeletedMessagesLog;
+ (NSArray<NSDictionary *> *)deletedMessagesLogForAccountId:(int64_t)accountId;
+ (NSArray<NSDictionary *> *)deletedMessagesLogForPeer:(int64_t)peer;
+ (NSInteger)messageJournalRetentionDaysForAccountId:(int64_t)accountId;
+ (void)setMessageJournalRetentionDays:(NSInteger)days forAccountId:(int64_t)accountId;
+ (void)pruneMessageJournalForAccountId:(int64_t)accountId;
+ (void)clearMessageJournalForPeer:(int64_t)peer accountId:(int64_t)accountId;
+ (void)removeJournalEntry:(NSDictionary *)entry kind:(NSString *)kind accountId:(int64_t)accountId;
+ (NSArray<NSDictionary *> *)messageJournalEntriesForPeer:(int64_t)peer accountId:(int64_t)accountId;
+ (void)clearDeletedMessagesLog;
+ (void)clearDeletedMessagesLogForAccountId:(int64_t)accountId;
+ (void)clearDeletedMessagesLogForPeer:(int64_t)peer accountId:(int64_t)accountId;
+ (NSArray<NSDictionary *> *)allEditedMessagesLog;
+ (NSArray<NSDictionary *> *)editedMessagesLogForAccountId:(int64_t)accountId;
+ (void)clearEditedMessagesLog;
+ (void)clearEditedMessagesLogForAccountId:(int64_t)accountId;
+ (BOOL)isPeerSkippedForDeleted:(int64_t)peer;
+ (void)toggleSkipPeerForDeleted:(int64_t)peer;
+ (NSNumber *)findDcIdInObject:(id)obj forPeerId:(NSNumber *)peerId;
+ (NSString *)debugPeerCandidates:(id)node;
+ (NSNumber *)getMessageIdFromNode:(id)node;
+ (NSArray<NSNumber *> *)messageIdsForSnapshot:(id)node;
+ (NSString *)getDebugDumpFromNode:(id)node;
+ (BOOL)isDeleted:(NSNumber *)msgId peer:(NSNumber *)peer;
+ (NSData *)stripAntiSelfDestruct:(NSData *)data;
+ (NSData *)stripAntiSelfDestruct:(NSData *)data didParse:(BOOL *)didParse;
+ (NSData *)stripAntiSelfDestruct:(NSData *)data didParse:(BOOL *)didParse networkContext:(id)networkContext;
+ (void)registerVoiceUploadWithFileName:(NSString *)fileName
                               duration:(NSInteger)duration
                               waveform:(NSData *)waveform;
+ (NSData *)rewriteVoiceUpload:(NSData *)data;
+ (BOOL)isMessageSelfDestructing:(NSNumber *)msgId peer:(NSNumber *)peer accountId:(int64_t)accountId;
+ (BOOL)hasEditHistoryForId:(NSNumber *)msgId peer:(NSNumber *)peer;
+ (NSArray<NSString *> *)editHistoryForId:(NSNumber *)msgId peer:(NSNumber *)peer;
+ (NSNumber *)getMessagePeerKeyFromNode:(id)node;
+ (BOOL)handleForwardRequest:(NSData *)data;
+ (NSData *)fakeUpdatesResponse;
+ (id)parseMessagesResponse:(NSData *)data;
+ (NSData *)createGetMessagesRequest:(NSData *)data;
+ (NSArray *)createSendMediaRequests:(NSData *)response originalForwardData:(NSData *)original;
@end

@interface MTRpcError : NSObject
- (id)initWithErrorCode:(int)code errorDescription:(id)desc;
@end

@interface MTRequestResponseInfo : NSObject
- (id)initWithNetworkType:(int)a  timestamp:(CGFloat)b  duration:(CGFloat)c;
@end

@interface MTRequest : NSObject
@property (nonatomic, strong) NSNumber *functionID;
@property (nonatomic, strong) NSData *fakeData;
@property (nonatomic, strong) NSData *payload;
@property (nonatomic, copy) void (^completed)(id boxedResponse, MTRequestResponseInfo *info, MTRpcError *error);
@property (nonatomic, strong, readonly) id (^responseParser)(NSData *);
@property (nonatomic, copy) id metadata;
@property (nonatomic, copy) id shortMetadata;
- (void)setPayload:(NSData *)payload metadata:(id)metadata shortMetadata:(id)shortMetadata responseParser:(id (^)(NSData *))responseParser;
@end

@interface MTRequestMessageService : NSObject
- (void)addRequest:(MTRequest *)request;
@end

// Function Handlers
#ifdef __cplusplus
extern "C" {
#endif
void handleOnlineStatus(MTRequest *request, NSData *payload);
void handleSetTyping(MTRequest *request, NSData *payload);
void handleSetTypingForContext(MTRequest *request, NSData *payload, id accountContext);
void handleMessageReadReceipt(MTRequest *request, NSData *payload, id accountContext, MTRequestMessageService *service);
void mxAllowReadReceiptRequest(MTRequest *request);
void mxResetReadReceiptDecision(MTRequest *request);
void mxWrapReplyRequest(MTRequest *request, id accountContext, MTRequestMessageService *service);
void mxClearAllPendingReadReceipts(void);
void read_Input_Peer(NSData *data, int *offset, int64_t *outUserId);
void handleStoriesReadReceipt(MTRequest *request, NSData *payload);
void handleGetSponsoredMessages(MTRequest *request, NSData *payload);
void handleChannelsReadReceipt(MTRequest *request, NSData *payload);
void handleSendScreenshotNotification(MTRequest *request, NSData *payload);
BOOL mxSetMenuCaptureProtection(CALayer *layer, BOOL enabled);
void handleReadMessageContents(MTRequest *request, NSData *payload, id accountContext);
void handleChannelsReadMessageContents(MTRequest *request, NSData *payload, id accountContext);
BOOL mxIsRewritingContentReceiptPayload(MTRequest *request);
BOOL mxContentReceiptExplicitlyAllowed(MTRequest *request);
void mxResetContentReceiptDecision(MTRequest *request);
void mxMarkPeerReplied(NSData *payload);
NSInteger mxNetworkRequestsCount(void);
NSInteger mxOutgoingFilteredCount(void);
NSInteger mxVoiceBlockedCount(void);
NSInteger mxParserResponsesCount(void);

typedef NS_ENUM(NSUInteger, MxRequestFeature) {
  MxRequestOnline, MxRequestRead, MxRequestStory, MxRequestScreenshot, MxRequestContents,
  MxRequestAds, MxRequestFeatureCount
};
typedef struct {
  NSUInteger blocked;
  NSUInteger forwarded;
  NSUInteger unexpected;
} MxRequestActivity;
BOOL mxReadReceiptExplicitlyAllowed(MTRequest *request);
MxRequestActivity mxRequestActivity(MxRequestFeature feature);
NSUInteger mxBannersShown(void);
NSDictionary<NSString *, NSNumber *> *mxGhostActionCounts(void);
NSUInteger mxReadExceptionsAllowed(void);
NSUInteger mxReadOnReplyReplays(void);
NSUInteger mxScreenshotNotificationsSuppressed(void);
NSUInteger mxProfileButtonsAttached(void);
NSUInteger mxForwardAuthorChanges(void);
NSUInteger mxBannersDismissedManually(void);
NSString *mxRecentFunctionIDs(void);
void MxHapticLight(void);
void MxHapticMedium(void);
NSData *decompressGzip(const void *input, size_t inputLen);
#ifdef __cplusplus
}
#endif
