#import <Foundation/Foundation.h>
#import <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

NSData *decompressGzip(const void *input, size_t inputLen);

// Centralized MX Debug Logger C bridge for Swift (`import tgapiC`).
BOOL MxDebugLogIsEnabled(void);
BOOL MxDebugLogShouldLog(int32_t level, uint32_t category);
void MxDebugLogEvent(int32_t level,
                     uint32_t category,
                     const char *event,
                     const char *reason,
                     const char *code,
                     double durationMs,
                     int64_t count,
                     const char *opId);
void MxDebugLogNewOpId(char outBuf[9]);
void MxDebugLogSetModuleStatus(const char *moduleName, BOOL ok, const char *detail);
void MxDebugLogRecordTLStat(int32_t outcome,
                            uint32_t ctor,
                            const char *typeName,
                            const char *reason,
                            const char *source);
void MxDebugLogTLParserEvent(int32_t level,
                             uint32_t ctor,
                             const char *typeName,
                             const char *reason,
                             const char *source,
                             int64_t occurrences);

#ifdef __cplusplus
}
#endif
