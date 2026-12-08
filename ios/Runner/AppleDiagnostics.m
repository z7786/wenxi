#import "AppleDiagnostics.h"
#import <CrashReporter/CrashReporter.h>

@implementation AppleDiagnostics {
    dispatch_queue_t _queue;
    NSString *_root;
    NSString *_archive;
    NSString *_capture;
    PLCrashReporter *_reporter;
    BOOL _enabled;
    BOOL _installed;
    BOOL _available;
    BOOL _captureFailed;
}
- (instancetype)init {
    if ((self = [super init])) {
        _queue = dispatch_queue_create("com.asterlink.diagnostics", DISPATCH_QUEUE_SERIAL);
        NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
        _root = [support stringByAppendingPathComponent:@"AsterLink/diagnostics"];
        _archive = [_root stringByAppendingPathComponent:@"apple"];
        _capture = [_root stringByAppendingPathComponent:@"apple-pending"];
        _enabled = ![[NSFileManager defaultManager] fileExistsAtPath:[_root stringByAppendingPathComponent:@"disabled"]];
    }
    return self;
}
- (void)start {
    // Install before the Flutter engine/plugins. Parsing old reports is queued.
    [self configure];
}
- (void)safelyRecover {
    @try { [self recover]; }
    @catch (NSException *exception) { _available = NO; }
}
- (void)configure {
    @try { [self configureReporter]; }
    @catch (NSException *exception) { _available = NO; _captureFailed = YES; }
}
- (void)configureReporter {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:_root withIntermediateDirectories:YES attributes:nil error:nil];
    NSURL *url = [NSURL fileURLWithPath:_root];
    [url setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    if (!_enabled) { [fm removeItemAtPath:_capture error:nil]; _available = NO; return; }
    if (!_reporter) {
        PLCrashReporterConfig *config = [[PLCrashReporterConfig alloc]
            initWithSignalHandlerType:PLCrashReporterSignalHandlerTypeBSD
            symbolicationStrategy:PLCrashReporterSymbolicationStrategyNone
            shouldRegisterUncaughtExceptionHandler:YES basePath:_capture maxReportBytes:256 * 1024];
        _reporter = [[PLCrashReporter alloc] initWithConfiguration:config];
    }
    if (_reporter.hasPendingCrashReport) {
        if ([[fm attributesOfItemAtPath:_reporter.crashReportPath error:nil][NSFileSize] unsignedLongLongValue] > 256 * 1024) {
            _available = NO; _captureFailed = YES; return;
        }
        NSData *previous = [_reporter loadPendingCrashReportDataAndReturnError:nil];
        // Preserve before enabling capture for this run. Never overwrite an old report.
        [fm createDirectoryAtPath:_archive withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *pending = [_archive stringByAppendingPathComponent:
            [NSString stringWithFormat:@"pending-%@.plcrash", NSUUID.UUID.UUIDString]];
        if (previous && previous.length <= 256 * 1024 && [previous writeToFile:pending atomically:YES]) {
            [_reporter purgePendingCrashReport];
        } else {
            // Keep the previous crash if storage is full. Optional diagnostics
            // must not break app startup or overwrite the only surviving report.
            _available = NO;
            _captureFailed = YES;
            return;
        }
    }
    // PLCrashReporter opens this path only at crash time. Removing this owned
    // directory on opt-out prevents writes without replacing its signal chain.
    [fm createDirectoryAtPath:_reporter.crashReportPath.stringByDeletingLastPathComponent
        withIntermediateDirectories:YES attributes:nil error:nil];
    if (!_installed && !_captureFailed) {
        _available = [_reporter enableCrashReporterAndReturnError:nil];
        _installed = _available;
        _captureFailed = !_available;
    } else if (_installed) {
        _available = [fm fileExistsAtPath:_reporter.crashReportPath.stringByDeletingLastPathComponent];
    }
    dispatch_async(_queue, ^{ [self safelyRecover]; });
}
- (NSArray<NSString *> *)files:(NSString *)extension {
    NSArray *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:_archive error:nil] ?: @[];
    return [[names filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *name, NSDictionary *bindings) {
        return [name.pathExtension isEqualToString:extension] &&
            ([name hasPrefix:@"pending-"] || [name hasPrefix:@"crash-"]);
    }]] sortedArrayUsingSelector:@selector(compare:)];
}
- (NSString *)safeTrace:(NSString *)text {
    // Keep stack addresses, image UUIDs and signal information, excluding user
    // paths and hardware identifiers from the crash reporter's general header.
    NSMutableArray *lines = [NSMutableArray array];
    BOOL crashingThread = NO;
    BOOL images = NO;
    NSRegularExpression *frame = [NSRegularExpression regularExpressionWithPattern:@"^[0-9]+\\s+\\S+\\s+0x[0-9a-fA-F]+" options:0 error:nil];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if ([line hasPrefix:@"Thread "]) crashingThread = [line hasSuffix:@" Crashed:"];
        if ([line isEqualToString:@"Binary Images:"]) images = YES;
        BOOL header = [line hasPrefix:@"Exception Type:"] || [line hasPrefix:@"Exception Codes:"] ||
            [line hasPrefix:@"Code Type:"] || [line hasPrefix:@"Crashed Thread:"] || [line hasPrefix:@"Version:"];
        BOOL stack = crashingThread && [frame firstMatchInString:line options:0 range:NSMakeRange(0, line.length)] != nil;
        BOOL binary = images && [[line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] hasPrefix:@"0x"];
        if (!header && !stack && !binary) continue;
        NSString *clean = line;
        NSRange path = [clean rangeOfString:@" /" options:NSBackwardsSearch];
        if (path.location != NSNotFound) {
            clean = [[clean substringToIndex:path.location + 1] stringByAppendingString:
                [clean substringFromIndex:path.location + 1].lastPathComponent];
        }
        if (clean.length > 500) clean = [clean substringToIndex:500];
        [lines addObject:clean];
        if (lines.count >= 240) break;
    }
    return [lines componentsJoinedByString:@"\n"];
}
- (void)recover {
    if (!_enabled) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *name in [self files:@"plcrash"]) {
        NSString *path = [_archive stringByAppendingPathComponent:name];
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
        if ([attrs[NSFileSize] unsignedLongLongValue] > 256 * 1024) { [fm removeItemAtPath:path error:nil]; continue; }
        NSData *data = [NSData dataWithContentsOfFile:path];
        PLCrashReport *report = data ? [[PLCrashReport alloc] initWithData:data error:nil] : nil;
        if (!report) continue;
        NSString *trace = [PLCrashReportTextFormatter stringValueForCrashReport:report withTextFormat:PLCrashReportTextFormatiOS];
        NSDictionary *content = @{@"time": @([report.systemInfo.timestamp timeIntervalSince1970] * 1000),
            @"event": @"ios.native_crash", @"level": @"fatal", @"trace": [self safeTrace:trace ?: @""],
            @"source": @"PLCrashReporter-1.12.2"};
        NSData *encoded = [NSJSONSerialization dataWithJSONObject:content options:0 error:nil];
        NSString *target = [_archive stringByAppendingPathComponent:
            [NSString stringWithFormat:@"crash-%@.json", [name substringFromIndex:8].stringByDeletingPathExtension]];
        if (encoded && [encoded writeToFile:target atomically:YES]) {
            [fm setAttributes:@{NSFileModificationDate: report.systemInfo.timestamp} ofItemAtPath:target error:nil];
            [fm removeItemAtPath:path error:nil];
        }
    }
    [self prune];
}
- (void)prune {
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *extension in @[@"json", @"plcrash"]) {
        NSArray *files = [[self files:extension] sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            NSDate *left = [fm attributesOfItemAtPath:[self->_archive stringByAppendingPathComponent:a] error:nil][NSFileModificationDate];
            NSDate *right = [fm attributesOfItemAtPath:[self->_archive stringByAppendingPathComponent:b] error:nil][NSFileModificationDate];
            return [right compare:left];
        }];
        [files enumerateObjectsUsingBlock:^(NSString *name, NSUInteger index, BOOL *stop) {
            NSString *path = [self->_archive stringByAppendingPathComponent:name];
            NSDate *date = [fm attributesOfItemAtPath:path error:nil][NSFileModificationDate];
            if (index >= 8 || -date.timeIntervalSinceNow > 7 * 86400) [fm removeItemAtPath:path error:nil];
        }];
    }
}
- (BOOL)handle:(FlutterMethodCall *)call result:(FlutterResult)result {
    if (![call.method hasPrefix:@"diagnostic"]) return NO;
    dispatch_async(_queue, ^{
        id value = nil;
        @try {
        NSFileManager *fm = NSFileManager.defaultManager;
        if ([call.method isEqualToString:@"diagnosticPaths"]) {
            value = @{@"logs": self->_root, @"enabled": @(self->_enabled), @"pid": @(NSProcessInfo.processInfo.processIdentifier)};
        } else if ([call.method isEqualToString:@"diagnosticSnapshot"]) {
            [self recover]; [self prune];
            NSMutableArray *reports = [NSMutableArray array];
            for (NSString *name in [self files:@"json"]) {
                NSString *path = [self->_archive stringByAppendingPathComponent:name];
                if ([[fm attributesOfItemAtPath:path error:nil][NSFileSize] unsignedLongLongValue] > 256 * 1024) continue;
                NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
                if (text) [reports addObject:@{@"name": name, @"content": text}];
            }
            value = @{@"enabled": @(self->_enabled), @"nativeCaptureAvailable": @(self->_available), @"reports": reports};
        } else if ([call.method isEqualToString:@"diagnosticEnabled"]) {
            BOOL enabled = [call.arguments[@"enabled"] boolValue];
            NSString *flag = [self->_root stringByAppendingPathComponent:@"disabled"];
            NSError *error = nil;
            if (enabled) { if ([fm fileExistsAtPath:flag]) [fm removeItemAtPath:flag error:&error]; }
            else { [@"disabled" writeToFile:flag atomically:YES encoding:NSUTF8StringEncoding error:&error]; }
            if (error) value = [FlutterError errorWithCode:@"diagnostics" message:@"无法保存日志设置" details:nil];
            else {
                self->_enabled = enabled;
                [self configure];
                if (!enabled && [fm fileExistsAtPath:self->_capture]) {
                    value = [FlutterError errorWithCode:@"diagnostics" message:@"无法关闭原生记录，请重启应用后重试" details:nil];
                }
            }
        } else if ([call.method isEqualToString:@"diagnosticClear"]) {
            NSError *error = nil;
            if ([fm fileExistsAtPath:self->_archive]) [fm removeItemAtPath:self->_archive error:&error];
            if (!error && self->_reporter.hasPendingCrashReport) [self->_reporter purgePendingCrashReportAndReturnError:&error];
            if (error) value = [FlutterError errorWithCode:@"diagnostics" message:@"部分故障记录未能清除，请重试" details:nil];
        } else value = FlutterMethodNotImplemented;
        } @catch (NSException *exception) {
            value = [FlutterError errorWithCode:@"diagnostics" message:@"系统诊断暂时不可用" details:nil];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ result(value); });
    });
    return YES;
}
@end
