#import <Foundation/Foundation.h>
#import "Logger.h"
#include <zlib.h>

// Declaration for LSBundleProxy
@interface LSBundleProxy : NSObject
@property (nonatomic, assign, readonly) NSDictionary *entitlements;
@property (nonatomic, assign, readonly) NSDictionary *groupContainerURLs;
+ (instancetype)bundleProxyForCurrentProcess;
@end

// Static function to fetch App Group info
static NSDictionary *getAppGroup() {
    static NSDictionary *cachedGroup = nil;
    static dispatch_once_t onceToken;

    dispatch_once(&onceToken, ^{
        LSBundleProxy *bundleProxy = [LSBundleProxy bundleProxyForCurrentProcess];
        NSDictionary *entitlements = bundleProxy.entitlements;

        if (entitlements) {
            NSArray *appGroups = entitlements[@"com.apple.security.application-groups"];
            if (appGroups && appGroups.count > 0) {
                NSString *appGroupName = appGroups.firstObject;
                NSURL *appGroupURL = bundleProxy.groupContainerURLs[appGroupName];
                NSString *appGroupPath = appGroupURL.path;

                if (appGroupName && appGroupPath) {
                    cachedGroup = @{
                        @"name": appGroupName,
                        @"path": appGroupPath
                    };
                } else {
                    cachedGroup = nil;
                }
            }
        }
    });

    return cachedGroup;
}

// Static function to get the log file path
static NSString *logFilePath() {
    static NSString *path = nil;
    static dispatch_once_t token;

    dispatch_once(&token, ^{
        NSDictionary *appGroup = getAppGroup();
        NSFileManager *fileManager = [NSFileManager defaultManager];

        if (appGroup) {
            NSString *bundleIdentifier = [NSBundle mainBundle].bundleIdentifier;
            NSString *mxLogDir = [appGroup[@"path"] stringByAppendingPathComponent:@"group.mx.logs"];
            NSString *logFileName = [NSString stringWithFormat:@"%@.txt", bundleIdentifier];
            path = [mxLogDir stringByAppendingPathComponent:logFileName];

            // Ensure the directory exists
            if (![fileManager fileExistsAtPath:mxLogDir]) {
                NSError *error = nil;
                [fileManager createDirectoryAtPath:mxLogDir
                       withIntermediateDirectories:YES
                                        attributes:nil
                                             error:&error];
                if (error) {
                    NSLog(@"Failed to create directory %@: %@", mxLogDir, error.localizedDescription);
                }
            }

            // Ensure the file exists
            if (![fileManager fileExistsAtPath:path]) {
                [fileManager createFileAtPath:path contents:nil attributes:nil];
            }
        } else {
            // Fallback to the Documents directory
            path = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/MxLogs.txt"];

            // Ensure the file exists
            if (![fileManager fileExistsAtPath:path]) {
                [fileManager createFileAtPath:path contents:nil attributes:nil];
            }
        }
    });

    return path;
}

// Max size per log file before rotating (512 KB)
static const unsigned long long kMxMaxLogBytes = 512ULL * 1024ULL;

static dispatch_queue_t mxLogQueue(void) {
    static dispatch_queue_t queue = nil;
    static dispatch_once_t token;
    dispatch_once(&token, ^{
        queue = dispatch_queue_create("com.mx.logs", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static NSString *debugLogFilePath(void) {
    static NSString *path = nil;
    static dispatch_once_t token;
    dispatch_once(&token, ^{
        path = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/mx_debug.txt"];
    });
    return path;
}

// Must only be called on mxLogQueue().
static void mxAppendLineToPath(NSString *path, NSString *line) {
    if (!path || !line) return;
    NSData *logData = [line dataUsingEncoding:NSUTF8StringEncoding];
    if (!logData || logData.length == 0) return;

    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path]) {
        [fm createFileAtPath:path contents:nil attributes:nil];
    } else {
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
        unsigned long long fileSize = [attrs fileSize];
        if (fileSize + logData.length > kMxMaxLogBytes) {
            // Keep the last ~128 KB so recent diagnostics survive rotation.
            NSData *existing = [NSData dataWithContentsOfFile:path];
            NSUInteger keep = 128 * 1024;
            if (existing && existing.length > keep) {
                NSData *tail = [existing subdataWithRange:NSMakeRange(existing.length - keep, keep)];
                NSMutableData *rotated = [NSMutableData dataWithCapacity:tail.length + logData.length + 32];
                NSData *marker = [@"--- [Mx log rotated] ---\n" dataUsingEncoding:NSUTF8StringEncoding];
                [rotated appendData:marker];
                [rotated appendData:tail];
                [rotated appendData:logData];
                [rotated writeToFile:path atomically:YES];
                return;
            }
            [logData writeToFile:path atomically:YES];
            return;
        }
    }

    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    if (fh) {
        [fh seekToEndOfFile];
        [fh writeData:logData];
        [fh closeFile];
    }
}

// Static logging function
void customLog(NSString *format, ...) {
    if ([NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) return;

    va_list args;
    va_start(args, format);
    NSString *formattedMessage = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    // Also log to NSLog so it appears in Console.app
    NSLog(@"%@", formattedMessage);

    NSDate *now = [NSDate date];
    dispatch_async(mxLogQueue(), ^{
        static NSDateFormatter *df = nil;
        if (!df) {
            df = [[NSDateFormatter alloc] init];
            [df setDateFormat:@"yyyy-MM-dd HH:mm:ss"];
        }
        NSString *logMessage = [NSString stringWithFormat:@"%@ - %@\n", [df stringFromDate:now], formattedMessage];
        mxAppendLineToPath(logFilePath(), logMessage);
    });
}

void customLog2(NSString *format, ...) {
    if ([NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) return;

    va_list args;
    va_start(args, format);
    NSString *formattedMessage = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    NSDate *now = [NSDate date];
    dispatch_async(mxLogQueue(), ^{
        static NSDateFormatter *df = nil;
        if (!df) {
            df = [[NSDateFormatter alloc] init];
            [df setDateFormat:@"HH:mm:ss"];
        }
        NSString *logMessage = [NSString stringWithFormat:@"%@ %@\n", [df stringFromDate:now], formattedMessage];
        mxAppendLineToPath(debugLogFilePath(), logMessage);
    });
}

NSData *decompressGzip(const void *input, size_t inputLen) {
    if (!input || inputLen < 2) return nil;

    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    strm.next_in  = (Bytef *)input;
    strm.avail_in = (uInt)inputLen;

    if (inflateInit2(&strm, 47) != Z_OK) return nil;

    NSMutableData *result = [NSMutableData dataWithCapacity:inputLen * 4];
    uint8_t buf[65536];
    int ret;
    do {
        strm.next_out  = buf;
        strm.avail_out = sizeof(buf);
        ret = inflate(&strm, Z_NO_FLUSH);
        if (ret < 0 && ret != Z_BUF_ERROR) { inflateEnd(&strm); return nil; }
        NSUInteger produced = sizeof(buf) - strm.avail_out;
        if (produced > 0) [result appendBytes:buf length:produced];
    } while (ret != Z_STREAM_END && strm.avail_in > 0);

    inflateEnd(&strm);
    return (result.length > 0) ? result : nil;
}
