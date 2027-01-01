#import "Headers.h"
#include <string.h>

bool shouldFixFilePicker() {
	return [[NSUserDefaults standardUserDefaults] boolForKey:FILE_PICKER_FIX_KEY];
}

%group FilePickerHooks

%hook LegacyMediaPickerDocumentViewController 

- (id)initForOpeningContentTypes:(id)types  asCopy:(BOOL)copy {
	if (!shouldFixFilePicker()) {
		return %orig;
	}
	
	return %orig(types, YES);
}

- (id)initWithDocumentTypes:(id)types  inMode:(NSUInteger)mode {
	if (!shouldFixFilePicker()) {
		return %orig;
	}
	
	return %orig(types, 0); // Copy Mode
}

%end

%hook LegacyMediaPickerUIICloudFileController

- (void)documentPicker:(id)picker didPickDocumentAtURL:(NSURL *)docUrl {
	
	if (!shouldFixFilePicker()) {
		%orig;
		return;
	}
		
    if (!docUrl) return;
    
    NSURL *url = docUrl;
    
    NSString *customFolderName = [NSString stringWithFormat:@"mx-%@", [[NSUUID UUID] UUIDString]];
	NSString *uglyHackPath = [NSTemporaryDirectory() stringByAppendingPathComponent:FILE_PICKER_PATH];
	NSString *ourPath = [uglyHackPath stringByAppendingPathComponent:customFolderName];
		
    
    NSFileManager *manager = [NSFileManager defaultManager];
    if (![manager fileExistsAtPath:ourPath]) {
        [manager createDirectoryAtPath:ourPath
           withIntermediateDirectories:YES
                            attributes:nil
                                 error:nil];
    }
    
    NSString *fileName = [url lastPathComponent];
    if (!fileName.length) fileName = @"file";
    NSString *destinationPath = [ourPath stringByAppendingPathComponent:fileName];
    if ([manager fileExistsAtPath:destinationPath]) {
        destinationPath = [ourPath stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%@-%@", [[NSUUID UUID] UUIDString], fileName]];
    }
    NSURL *destinationURL = [NSURL fileURLWithPath:destinationPath];
    
    BOOL accessed = [url startAccessingSecurityScopedResource];
    BOOL ok = [manager copyItemAtURL:url toURL:destinationURL error:nil];
    if (accessed) {
        [url stopAccessingSecurityScopedResource];
    }
    
    %orig(picker, ok ? destinationURL : url);
}

- (void)documentPicker:(id)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
	if (!shouldFixFilePicker()) {
		%orig;
		return;
	}
	
    NSMutableArray *newURLs = [NSMutableArray array];
	
    if (urls.count > 0) {
        NSString *customFolderName = [NSString stringWithFormat:@"mx-%@", [[NSUUID UUID] UUIDString]];
        NSString *uglyHackPath = [NSTemporaryDirectory() stringByAppendingPathComponent:FILE_PICKER_PATH];
		NSString *ourPath = [uglyHackPath stringByAppendingPathComponent:customFolderName];
        
        NSFileManager *manager = [NSFileManager defaultManager];
        if (![manager fileExistsAtPath:ourPath]) {
            [manager createDirectoryAtPath:ourPath
               withIntermediateDirectories:YES
                                attributes:nil
                                     error:nil];
        }

        for (NSURL *url in urls) {
            NSString *fileName = [url lastPathComponent];
            if (!fileName.length) fileName = @"file";
            NSString *destinationPath = [ourPath stringByAppendingPathComponent:fileName];
            if ([manager fileExistsAtPath:destinationPath]) {
                destinationPath = [ourPath stringByAppendingPathComponent:
                    [NSString stringWithFormat:@"%@-%@", [[NSUUID UUID] UUIDString], fileName]];
            }
            NSURL *destinationURL = [NSURL fileURLWithPath:destinationPath];
			
            BOOL accessed = [url startAccessingSecurityScopedResource];
            BOOL ok = [manager copyItemAtURL:url toURL:destinationURL error:nil];
            if (accessed) {
                [url stopAccessingSecurityScopedResource];
            }
            [newURLs addObject:(ok ? destinationURL : url)];
        }
    }
	
    %orig(picker, newURLs);
}

%end


%hook NSURL

- (BOOL)startAccessingSecurityScopedResource {
	if (!shouldFixFilePicker()) {
		return %orig;
	}
		
    if ([self.path containsString:FILE_PICKER_PATH]) {
        NSFileManager *fm = [NSFileManager defaultManager];
        if ([fm fileExistsAtPath:self.path]) {
            return YES;
        } else {
            return NO;
        }
    }
    return %orig;
}

%end

%end // FilePickerHooks

__attribute__((constructor))
static void initFileHooks() {
	if ([NSBundle.mainBundle.bundlePath hasSuffix:@".appex"]) {
		return;
	}
	if (mxIsSafeModeThisLaunch()) {
		return;
	}
	// Outside safe mode, install regardless of the toggle. Each hook checks
	// shouldFixFilePicker() so enabling it later works without restarting.

	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		int numClasses = objc_getClassList(NULL, 0);
		if (numClasses <= 0) return;
		Class *classes = (__unsafe_unretained Class *)malloc(sizeof(Class) * numClasses);
		if (!classes) return;
		numClasses = objc_getClassList(classes, numClasses);

		Class DocumentPickerViewController = Nil;
		Class LegacyICloudFileController = Nil;

		for (int i = 0; i < numClasses; i++) {
			const char *name = class_getName(classes[i]);
			if (!name || !strstr(name, "LegacyMediaPickerUI")) continue;
			if (strstr(name, "DocumentPickerViewController")) {
				DocumentPickerViewController = classes[i];
			} else if (strstr(name, "LegacyICloudFileController")) {
				LegacyICloudFileController = classes[i];
			}
			if (DocumentPickerViewController && LegacyICloudFileController) break;
		}

		free(classes);

		if (DocumentPickerViewController && LegacyICloudFileController) {
			dispatch_async(dispatch_get_main_queue(), ^{
				%init(FilePickerHooks,
					LegacyMediaPickerDocumentViewController = DocumentPickerViewController,
					LegacyMediaPickerUIICloudFileController = LegacyICloudFileController
				);
				MxDebugLogSetModuleStatus("FilePickerFix", YES, "installed");
				MX_LOG_INFO(MxLogCatFilePicker, "FilePickerFix installed");
			});
		} else {
			MxDebugLogSetModuleStatus("FilePickerFix", NO, "required classes missing");
			MX_LOG_WARN(MxLogCatFilePicker, "FilePickerFix unavailable", "class_missing");
		}
	});
}