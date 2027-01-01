/* Compile-only research harness. No runtime symbol lookup or hook installation.
 * Uses freestanding scalar types: no Apple SDK, Foundation or Swift object definitions.
 * The attribute names mirror Clang's documented Swift ABI interoperability surface.
 */
#if !__has_attribute(swiftcall) || !__has_attribute(swift_context)
#error "Compiler must support the inspected Swift calling convention attributes"
#endif
#define SWIFTCALL __attribute__((swiftcall))
#define SWIFTCONTEXT __attribute__((swift_context))
typedef unsigned long long U64;
typedef unsigned int U32;
_Static_assert(sizeof(U64) == 8 && sizeof(U32) == 4 && sizeof(void *) == 8, "arm64 word widths");
typedef struct { U64 first; U64 second; } StringWords;
_Static_assert(sizeof(StringWords) == 16, "String register envelope only; no content decoding");

/* Scalar register envelope: no assumed C MessageId aggregate layout.
 * Raw pointers do not provide ARC: owned Message, Swift String second word and
 * bridged NSString cleanup must be validated separately on the real runtime.
 */
typedef void * SWIFTCALL (*ReadMessage)(U32 peerNamespace, U64 peerId, U64 messageNamespaceAndId,
                                      void *transaction SWIFTCONTEXT);
typedef StringWords SWIFTCALL (*GetString)(void *instance SWIFTCONTEXT);
typedef void * SWIFTCALL (*BridgeString)(U64 first, U64 second);
typedef void SWIFTCALL (*DeleteMessages)(void *transaction, void *mediaBox, void *ids,
                                       _Bool deleteMedia, void *callbackFunction, void *callbackContext);

__attribute__((noinline)) void *probe_read(ReadMessage fn, void *transaction, U32 pn, U64 pi, U64 mnmi) {
    return fn(pn, pi, mnmi, transaction);
}
__attribute__((noinline)) StringWords probe_getter(GetString fn, void *object) {
    return fn(object);
}
__attribute__((noinline)) void *probe_bridge(BridgeString fn, StringWords words) {
    return fn(words.first, words.second);
}
__attribute__((noinline)) void probe_delete(DeleteMessages fn, void *tx, void *box, void *ids,
                                          _Bool media, void *callbackFn, void *callbackCtx) {
    fn(tx, box, ids, media, callbackFn, callbackCtx);
}
/* A candidate replacement must itself use Swift calling convention, not only orig typedef. */
void observer(void *, void *, void *);
DeleteMessages orig_delete;
SWIFTCALL __attribute__((noinline)) void candidate_replacement(void *tx, void *box, void *ids,
    _Bool media, void *callbackFn, void *callbackCtx) {
    observer(tx, box, ids);
    orig_delete(tx, box, ids, media, callbackFn, callbackCtx);
}
