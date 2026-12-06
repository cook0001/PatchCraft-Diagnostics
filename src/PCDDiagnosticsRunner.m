#import "PCDDiagnosticsRunner.h"

#include <fcntl.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>

static const unsigned long long kPCDMaxOpenCoreLogBytes = 10ULL * 1024ULL * 1024ULL;

@implementation PCDDiagnosticsOptions

- (instancetype)init {
    self = [super init];
    if (self) {
        _stage = @"";
        _note = @"";
        _outputDirectory = [PCDDiagnosticsRunner defaultOutputDirectory];
        _attachments = @[];
        _elevate = YES;
        _skipUnifiedLog = NO;
        _redactIdentifiers = NO;
    }
    return self;
}

@end

@implementation PCDDiagnosticsResult

- (instancetype)init {
    self = [super init];
    if (self) {
        _exitCode = 1;
        _bundlePaths = @[];
        _outputLines = @[];
        _errorMessage = @"";
    }
    return self;
}

- (BOOL)succeeded {
    return self.exitCode == 0;
}

@end

@implementation PCDLogLocation
@end

@implementation PCDDiagnosticsRunner

+ (NSArray<NSString *> *)diagnosticStages {
    return @[
        @"Building or installing OpenCore EFI",
        @"macOS installer download or USB creation",
        @"Installing macOS (Stage 1 installer)",
        @"macOS Update Assistant (Stage 2 installer)",
        @"Booting macOS (pre-login / kernel panic)",
        @"T2 Mac: SEP / AppleKeyStore / bridgeOS panic or hang",
        @"Post-install root patching",
        @"Graphics / Metal / OpenCL / Video acceleration",
        @"Wi-Fi / Bluetooth / Audio / USB / Hardware",
        @"GUI / Settings / Updater",
        @"Other",
    ];
}

+ (NSString *)sysctlStringForName:(const char *)name {
    size_t len = 0;
    if (sysctlbyname(name, NULL, &len, NULL, 0) != 0 || len == 0) {
        return @"";
    }
    char *buf = calloc(1, len + 1);
    if (!buf) {
        return @"";
    }
    NSString *result = @"";
    if (sysctlbyname(name, buf, &len, NULL, 0) == 0) {
        result = [NSString stringWithUTF8String:buf] ?: @"";
    }
    free(buf);
    return result;
}

+ (NSString *)hostSummaryLine {
    NSString *model = [self sysctlStringForName:"hw.model"];
    if (model.length == 0) {
        model = @"Unknown Mac";
    }
    NSString *osVer = NSProcessInfo.processInfo.operatingSystemVersionString ?: @"macOS";
    NSString *xnu = [self sysctlStringForName:"kern.osrelease"];
    if (xnu.length > 0) {
        return [NSString stringWithFormat:@"%@  •  %@  •  XNU %@", model, osVer, xnu];
    }
    return [NSString stringWithFormat:@"%@  •  %@", model, osVer];
}

+ (NSString *)defaultOutputDirectory {
    NSString *desktop = [NSHomeDirectory() stringByAppendingPathComponent:@"Desktop"];
    BOOL isDir = NO;
    if ([[NSFileManager defaultManager] fileExistsAtPath:desktop isDirectory:&isDir] && isDir) {
        return desktop;
    }
    return NSHomeDirectory();
}

+ (NSString *)openCoreLogsDirectory {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/PatchCraft/Diagnostics/opencore-logs"];
}

+ (BOOL)isRegularNonSymlinkFile:(NSString *)path {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0) {
        return NO;
    }
    return S_ISREG(st.st_mode) != 0;
}

+ (nullable NSString *)findCollectorScript {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    NSString *resPath = NSBundle.mainBundle.resourcePath;
    if (resPath.length > 0) {
        [candidates addObject:[resPath stringByAppendingPathComponent:@"Collect-PatchCraft-Diagnostics.command"]];
        [candidates addObject:[resPath stringByAppendingPathComponent:@"collector/Collect-PatchCraft-Diagnostics.command"]];
    }

    NSString *execPath = NSBundle.mainBundle.executablePath;
    if (execPath.length > 0) {
        NSString *dir = execPath.stringByDeletingLastPathComponent;
        for (int i = 0; i < 4; i++) {
            [candidates addObject:[dir stringByAppendingPathComponent:@"collector/Collect-PatchCraft-Diagnostics.command"]];
            dir = dir.stringByDeletingLastPathComponent;
        }
    }

    NSString *cwd = [[NSFileManager defaultManager] currentDirectoryPath];
    if (cwd.length > 0) {
        [candidates addObject:[cwd stringByAppendingPathComponent:@"collector/Collect-PatchCraft-Diagnostics.command"]];
    }

    for (NSString *cand in candidates) {
        if ([self isRegularNonSymlinkFile:cand]) {
            return cand.stringByStandardizingPath;
        }
    }
    return nil;
}

+ (NSArray<PCDLogLocation *> *)discoverPatcherLogDirectories {
    NSString *home = NSHomeDirectory();
    NSArray<NSArray<NSString *> *> *specs = @[
        @[@"OpenCore Boot Logs (Archived)", [self openCoreLogsDirectory]],
        @[@"BridgePatcher App Logs", [home stringByAppendingPathComponent:@"Library/Logs/albert-mueller/BridgePatcher"]],
        @[@"OpenCore Legacy Patcher Logs", [home stringByAppendingPathComponent:@"Library/Logs/Dortania"]],
        @[@"macOS System Logs (/var/log)", @"/private/var/log"],
        @[@"Diagnostic & Panic Reports", @"/Library/Logs/DiagnosticReports"],
    ];

    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<PCDLogLocation *> *result = [NSMutableArray arrayWithCapacity:specs.count];
    for (NSArray<NSString *> *pair in specs) {
        PCDLogLocation *loc = [[PCDLogLocation alloc] init];
        loc.label = pair[0];
        loc.path = pair[1];
        BOOL isDir = NO;
        loc.exists = [fm fileExistsAtPath:loc.path isDirectory:&isDir] && isDir;
        [result addObject:loc];
    }
    return result;
}

+ (NSString *)sanitizeOptionValue:(NSString *)value {
    if (!value) {
        return @"";
    }
    NSString *s = [value stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
}

+ (NSString *)escapeForAppleScript:(NSString *)value {
    NSString *s = [value stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
    s = [s stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    return s;
}

+ (BOOL)isElevationCancelledOutput:(NSString *)output exitCode:(int)exitCode {
    if (exitCode == 128 || exitCode == -128) {
        return YES;
    }
    NSString *lower = output.lowercaseString ?: @"";
    return [lower containsString:@"user canceled"] || [lower containsString:@"(-128)"];
}

+ (nullable NSString *)writeOptions:(NSDictionary<NSString *, id> *)options
                    progressLogPath:(NSString * _Nullable * _Nullable)progressLogOut
                         tempDirOut:(NSString * _Nullable * _Nullable)tempDirOut
                              error:(NSError * _Nullable * _Nullable)error {
    NSString *tmpTemplate = [NSTemporaryDirectory() stringByAppendingPathComponent:@"patchcraft-diag-XXXXXX"];
    char *dirBuf = strdup(tmpTemplate.fileSystemRepresentation);
    if (!dirBuf) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOMEM userInfo:nil];
        }
        return nil;
    }
    char *created = mkdtemp(dirBuf);
    if (!created) {
        int savedErr = errno;
        free(dirBuf);
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:savedErr userInfo:nil];
        }
        return nil;
    }
    chmod(created, 0700);
    NSString *tmpDir = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:created length:strlen(created)];
    free(dirBuf);

    NSString *progressPath = [tmpDir stringByAppendingPathComponent:@"progress.log"];
    int pfd = open(progressPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (pfd < 0) {
        int savedErr = errno;
        [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:savedErr userInfo:nil];
        }
        return nil;
    }
    close(pfd);

    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSDictionary<NSString *, NSString *> *scalarMap = @{
        @"out": @"OUT",
        @"target": @"TARGET",
        @"stage": @"STAGE",
        @"note": @"NOTE",
        @"screenshot_mode": @"SCREENSHOT_MODE",
        @"log_window": @"LOG_WINDOW",
        @"opencore_logs_only": @"OPENCORE_LOGS_ONLY",
        @"opencore_logs_owner": @"OPENCORE_LOGS_OWNER",
        @"owner_uid_gid": @"OWNER_UID_GID",
        @"caller_user": @"CALLER_USER",
        @"caller_home": @"CALLER_HOME",
    };
    NSDictionary<NSString *, NSString *> *boolMap = @{
        @"no_unified_log": @"NO_UNIFIED_LOG",
        @"no_sudo": @"NO_SUDO",
        @"sudo": @"SUDO",
        @"no_reveal": @"NO_REVEAL",
        @"no_split": @"NO_SPLIT",
        @"redact_identifiers": @"REDACT_IDENTIFIERS",
    };

    for (NSString *k in [scalarMap.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        id val = options[k];
        if ([val isKindOfClass:[NSString class]] && ((NSString *)val).length > 0) {
            [lines addObject:[NSString stringWithFormat:@"%@=%@", scalarMap[k], [self sanitizeOptionValue:val]]];
        }
    }
    for (NSString *k in [boolMap.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        id val = options[k];
        if ([val respondsToSelector:@selector(boolValue)] && [val boolValue]) {
            [lines addObject:[NSString stringWithFormat:@"%@=1", boolMap[k]]];
        }
    }
    [lines addObject:[NSString stringWithFormat:@"PROGRESS_LOG=%@", progressPath]];

    NSArray *attachments = options[@"attach"];
    if ([attachments isKindOfClass:[NSArray class]]) {
        for (id item in attachments) {
            if ([item isKindOfClass:[NSString class]]) {
                NSString *clean = [self sanitizeOptionValue:item];
                if (clean.length > 0) {
                    [lines addObject:[NSString stringWithFormat:@"ATTACH=%@", clean]];
                }
            }
        }
    }

    NSString *optPath = [tmpDir stringByAppendingPathComponent:@"options.txt"];
    NSString *payload = [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
    NSData *data = [payload dataUsingEncoding:NSUTF8StringEncoding];

    int ofd = open(optPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (ofd < 0) {
        int savedErr = errno;
        [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:savedErr userInfo:nil];
        }
        return nil;
    }
    ssize_t written = write(ofd, data.bytes, data.length);
    int writeErr = errno;
    close(ofd);
    if (written < 0 || (NSUInteger)written != data.length) {
        [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:writeErr userInfo:nil];
        }
        return nil;
    }

    if (progressLogOut) {
        *progressLogOut = progressPath;
    }
    if (tempDirOut) {
        *tempDirOut = tmpDir;
    }
    return optPath;
}

+ (NSUInteger)drainProgressFileAtPath:(NSString *)path
                               offset:(unsigned long long *)offset
                          emittedSeen:(NSMutableSet<NSString *> *)seen
                          outputLines:(NSMutableArray<NSString *> *)lines
                               onLine:(nullable PCDOutputLineHandler)onLine {
    if (!path || !offset) {
        return 0;
    }
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!fh) {
        return 0;
    }
    [fh seekToFileOffset:*offset];
    NSData *chunk = [fh readDataToEndOfFile];
    unsigned long long newOffset = fh.offsetInFile;
    [fh closeFile];

    if (chunk.length == 0) {
        return 0;
    }
    *offset = newOffset;

    NSString *text = [[NSString alloc] initWithData:chunk encoding:NSUTF8StringEncoding];
    if (!text) {
        text = [[NSString alloc] initWithData:chunk encoding:NSISOLatin1StringEncoding] ?: @"";
    }
    NSUInteger count = 0;
    for (NSString *raw in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        if (raw.length == 0) {
            continue;
        }
        [seen addObject:raw];
        [lines addObject:raw];
        count++;
        if (onLine) {
            onLine(raw);
        }
    }
    return count;
}

+ (NSArray<NSString *> *)syncMountedOpenCoreLogsFromVolumesRoot:(NSString *)volumesRoot
                                                  destinationDir:(NSString *)destDir {
    NSMutableArray<NSString *> *copied = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:volumesRoot error:nil];
    if (!entries) {
        return copied;
    }

    for (NSString *volName in [entries sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *volPath = [volumesRoot stringByAppendingPathComponent:volName];
        struct stat vst;
        if (lstat(volPath.fileSystemRepresentation, &vst) != 0 || !S_ISDIR(vst.st_mode)) {
            continue;
        }
        NSString *ocDir = [volPath stringByAppendingPathComponent:@"EFI/OC"];
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:ocDir isDirectory:&isDir] || !isDir) {
            continue;
        }

        NSArray<NSString *> *volFiles = [fm contentsOfDirectoryAtPath:volPath error:nil];
        if (!volFiles) {
            continue;
        }
        NSCharacterSet *invalidChars = [[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"] invertedSet];
        NSString *volTag = [[volName componentsSeparatedByCharactersInSet:invalidChars] componentsJoinedByString:@"_"];
        if (volTag.length == 0) {
            volTag = @"efi";
        }

        for (NSString *fname in [volFiles sortedArrayUsingSelector:@selector(compare:)]) {
            BOOL matches = ([fname hasPrefix:@"opencore-"] || [fname hasPrefix:@"Lilu_"]) && [fname hasSuffix:@".txt"];
            if (!matches) {
                continue;
            }
            NSString *src = [volPath stringByAppendingPathComponent:fname];
            struct stat st;
            if (lstat(src.fileSystemRepresentation, &st) != 0 || !S_ISREG(st.st_mode)) {
                continue;
            }
            if (st.st_size <= 0 || (unsigned long long)st.st_size > kPCDMaxOpenCoreLogBytes) {
                continue;
            }

            [fm createDirectoryAtPath:destDir withIntermediateDirectories:YES attributes:nil error:nil];
            NSString *dst = [destDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@_%@", volTag, fname]];
            struct stat dstSt;
            if (lstat(dst.fileSystemRepresentation, &dstSt) == 0 && S_ISREG(dstSt.st_mode)) {
                if (dstSt.st_size == st.st_size && dstSt.st_mtime == st.st_mtime) {
                    continue;
                }
                [fm removeItemAtPath:dst error:nil];
            }
            if ([fm copyItemAtPath:src toPath:dst error:nil]) {
                chmod(dst.fileSystemRepresentation, 0644);
                [copied addObject:dst];
            }
        }
    }
    return copied;
}

+ (nullable NSString *)exportStandaloneScriptToDirectory:(NSString *)destDir
                                                   error:(NSError * _Nullable * _Nullable)error {
    NSString *src = [self findCollectorScript];
    if (!src) {
        if (error) {
            *error = [NSError errorWithDomain:@"dev.patchcraft.diagnostics"
                                         code:1
                                     userInfo:@{NSLocalizedDescriptionKey: @"Bundled collector script was not found."}];
        }
        return nil;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm createDirectoryAtPath:destDir withIntermediateDirectories:YES attributes:nil error:error]) {
        return nil;
    }
    NSString *dst = [destDir stringByAppendingPathComponent:@"Collect-PatchCraft-Diagnostics.command"];
    if ([fm fileExistsAtPath:dst]) {
        if (![fm removeItemAtPath:dst error:error]) {
            return nil;
        }
    }
    if (![fm copyItemAtPath:src toPath:dst error:error]) {
        return nil;
    }
    chmod(dst.fileSystemRepresentation, 0755);
    return dst;
}

- (int)runUnprivilegedScript:(NSString *)script
                 optionsPath:(NSString *)optPath
                 outputLines:(NSMutableArray<NSString *> *)lines
                      onLine:(nullable PCDOutputLineHandler)onLine {
    NSTask *task = [[NSTask alloc] init];
    task.launchPath = @"/bin/zsh";
    task.arguments = @[@"--", script, @"--non-interactive", @"--no-sudo", @"--options-file", optPath];

    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = pipe;

    NSMutableString *buffer = [NSMutableString string];
    NSObject *lock = [[NSObject alloc] init];

    pipe.fileHandleForReading.readabilityHandler = ^(NSFileHandle *handle) {
        NSData *chunk = [handle availableData];
        if (chunk.length == 0) {
            handle.readabilityHandler = nil;
            return;
        }
        NSString *str = [[NSString alloc] initWithData:chunk encoding:NSUTF8StringEncoding];
        if (!str) {
            str = [[NSString alloc] initWithData:chunk encoding:NSISOLatin1StringEncoding] ?: @"";
        }
        @synchronized (lock) {
            [buffer appendString:str];
            NSRange nl;
            while ((nl = [buffer rangeOfString:@"\n"]).location != NSNotFound) {
                NSString *line = [[buffer substringToIndex:nl.location] stringByReplacingOccurrencesOfString:@"\r" withString:@""];
                [buffer deleteCharactersInRange:NSMakeRange(0, nl.location + 1)];
                [lines addObject:line];
                if (onLine) {
                    onLine(line);
                }
            }
        }
    };

    NSError *launchErr = nil;
    @try {
        [task launch];
    } @catch (NSException *ex) {
        pipe.fileHandleForReading.readabilityHandler = nil;
        NSString *msg = [NSString stringWithFormat:@"Failed to launch collector: %@", ex.reason ?: ex.name];
        [lines addObject:msg];
        if (onLine) {
            onLine(msg);
        }
        return 1;
    }
    (void)launchErr;

    [task waitUntilExit];
    pipe.fileHandleForReading.readabilityHandler = nil;

    NSData *tailData = [pipe.fileHandleForReading readDataToEndOfFile];
    if (tailData.length > 0) {
        NSString *tailStr = [[NSString alloc] initWithData:tailData encoding:NSUTF8StringEncoding] ?: @"";
        @synchronized (lock) {
            [buffer appendString:tailStr];
        }
    }
    @synchronized (lock) {
        if (buffer.length > 0) {
            for (NSString *raw in [buffer componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
                if (raw.length > 0) {
                    [lines addObject:raw];
                    if (onLine) {
                        onLine(raw);
                    }
                }
            }
            [buffer setString:@""];
        }
    }
    return task.terminationStatus;
}

- (int)runElevatedScript:(NSString *)script
             optionsPath:(NSString *)optPath
         progressLogPath:(NSString *)progressPath
             outputLines:(NSMutableArray<NSString *> *)lines
                  onLine:(nullable PCDOutputLineHandler)onLine {
    if (geteuid() == 0) {
        return [self runUnprivilegedScript:script optionsPath:optPath outputLines:lines onLine:onLine];
    }

    NSString *safeScript = [PCDDiagnosticsRunner escapeForAppleScript:script];
    NSString *safeOpts = [PCDDiagnosticsRunner escapeForAppleScript:optPath];
    NSString *appleScript = [NSString stringWithFormat:
        @"do shell script \"/bin/zsh \" & quoted form of \"%@\" & \" --non-interactive --options-file \" & quoted form of \"%@\" with administrator privileges",
        safeScript, safeOpts];

    NSTask *task = [[NSTask alloc] init];
    task.launchPath = @"/usr/bin/osascript";
    task.arguments = @[@"-e", appleScript];

    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = pipe;

    NSMutableData *stdoutAccum = [NSMutableData data];
    pipe.fileHandleForReading.readabilityHandler = ^(NSFileHandle *handle) {
        NSData *d = [handle availableData];
        if (d.length == 0) {
            handle.readabilityHandler = nil;
            return;
        }
        @synchronized (stdoutAccum) {
            [stdoutAccum appendData:d];
        }
    };

    @try {
        [task launch];
    } @catch (NSException *ex) {
        pipe.fileHandleForReading.readabilityHandler = nil;
        NSString *msg = [NSString stringWithFormat:@"Failed to invoke osascript: %@", ex.reason ?: ex.name];
        [lines addObject:msg];
        if (onLine) {
            onLine(msg);
        }
        return 1;
    }

    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    unsigned long long offset = 0;
    while (task.isRunning) {
        [PCDDiagnosticsRunner drainProgressFileAtPath:progressPath
                                               offset:&offset
                                          emittedSeen:seen
                                          outputLines:lines
                                               onLine:onLine];
        usleep(150000);
    }

    [task waitUntilExit];
    pipe.fileHandleForReading.readabilityHandler = nil;
    NSData *tail = [pipe.fileHandleForReading readDataToEndOfFile];
    if (tail.length > 0) {
        @synchronized (stdoutAccum) {
            [stdoutAccum appendData:tail];
        }
    }

    [PCDDiagnosticsRunner drainProgressFileAtPath:progressPath
                                           offset:&offset
                                      emittedSeen:seen
                                      outputLines:lines
                                           onLine:onLine];

    NSString *fullOut = nil;
    @synchronized (stdoutAccum) {
        fullOut = [[NSString alloc] initWithData:stdoutAccum encoding:NSUTF8StringEncoding];
        if (!fullOut) {
            fullOut = [[NSString alloc] initWithData:stdoutAccum encoding:NSISOLatin1StringEncoding] ?: @"";
        }
    }
    for (NSString *raw in [fullOut componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        if (raw.length == 0 || [seen containsObject:raw]) {
            continue;
        }
        [lines addObject:raw];
        if (onLine) {
            onLine(raw);
        }
    }
    return task.terminationStatus;
}

- (void)runDiagnosticsWithOptions:(PCDDiagnosticsOptions *)options
                           onLine:(nullable PCDOutputLineHandler)onLine
                       completion:(PCDCompletionHandler)completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        PCDDiagnosticsResult *result = [[PCDDiagnosticsResult alloc] init];
        NSMutableArray<NSString *> *lines = [NSMutableArray array];

        NSString *script = [PCDDiagnosticsRunner findCollectorScript];
        if (!script) {
            result.errorMessage = @"Bundled collector script (Collect-PatchCraft-Diagnostics.command) was not found.";
            completion(result);
            return;
        }

        NSMutableDictionary<NSString *, id> *optDict = [NSMutableDictionary dictionary];
        optDict[@"out"] = options.outputDirectory.length > 0 ? options.outputDirectory : [PCDDiagnosticsRunner defaultOutputDirectory];
        optDict[@"stage"] = options.stage ?: @"";
        optDict[@"note"] = options.note ?: @"";
        optDict[@"screenshot_mode"] = @"none";
        optDict[@"no_reveal"] = @YES;
        optDict[@"no_unified_log"] = @(options.skipUnifiedLog);
        optDict[@"redact_identifiers"] = @(options.redactIdentifiers);
        optDict[@"caller_user"] = NSUserName() ?: @"";
        optDict[@"caller_home"] = NSHomeDirectory() ?: @"";
        optDict[@"owner_uid_gid"] = [NSString stringWithFormat:@"%u:%u", getuid(), getgid()];
        if (options.targetVolume.length > 0) {
            optDict[@"target"] = options.targetVolume;
        }
        if (options.attachments.count > 0) {
            optDict[@"attach"] = options.attachments;
        }

        NSString *progressPath = nil;
        NSString *tmpDir = nil;
        NSError *optErr = nil;
        NSString *optPath = [PCDDiagnosticsRunner writeOptions:optDict
                                               progressLogPath:&progressPath
                                                    tempDirOut:&tmpDir
                                                         error:&optErr];
        if (!optPath) {
            result.errorMessage = optErr.localizedDescription ?: @"Could not create temporary options file.";
            completion(result);
            return;
        }

        @try {
            if (options.elevate) {
                NSString *msg = @"Requesting administrator privileges for full EFI / Preboot / dmesg capture...";
                [lines addObject:msg];
                if (onLine) {
                    onLine(msg);
                }
                int rc = [self runElevatedScript:script
                                     optionsPath:optPath
                                 progressLogPath:progressPath
                                     outputLines:lines
                                          onLine:onLine];
                if (rc == 0) {
                    result.elevated = YES;
                    result.exitCode = 0;
                } else if ([PCDDiagnosticsRunner isElevationCancelledOutput:[lines componentsJoinedByString:@"\n"] exitCode:rc]) {
                    NSString *fb = @"Administrator prompt cancelled; falling back to unprivileged diagnostics capture...";
                    [lines addObject:fb];
                    if (onLine) {
                        onLine(fb);
                    }
                    result.fellBackUnprivileged = YES;
                    result.exitCode = [self runUnprivilegedScript:script optionsPath:optPath outputLines:lines onLine:onLine];
                } else {
                    result.exitCode = rc;
                }
            } else {
                result.exitCode = [self runUnprivilegedScript:script optionsPath:optPath outputLines:lines onLine:onLine];
            }

            NSMutableArray<NSString *> *archives = [NSMutableArray array];
            NSFileManager *fm = [NSFileManager defaultManager];
            for (NSString *line in lines) {
                if ([line hasPrefix:@"OUTPUT_ARCHIVE: "]) {
                    NSString *p = [[line substringFromIndex:[@"OUTPUT_ARCHIVE: " length]] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if (p.length > 0 && [fm fileExistsAtPath:p] && ![archives containsObject:p]) {
                        [archives addObject:p];
                    }
                }
            }
            result.bundlePaths = archives;
            result.outputLines = lines;
            if (result.exitCode != 0 && result.errorMessage.length == 0) {
                result.errorMessage = [NSString stringWithFormat:@"Collector exited with status %d.", result.exitCode];
            }
        } @finally {
            if (tmpDir.length > 0) {
                [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
            }
        }

        completion(result);
    });
}

- (void)pullOpenCoreBootLogsWithElevation:(BOOL)elevate
                                   onLine:(nullable PCDOutputLineHandler)onLine
                               completion:(PCDCompletionHandler)completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        PCDDiagnosticsResult *result = [[PCDDiagnosticsResult alloc] init];
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        NSMutableArray<NSString *> *found = [NSMutableArray array];

        NSString *destDir = [PCDDiagnosticsRunner openCoreLogsDirectory];
        [[NSFileManager defaultManager] createDirectoryAtPath:destDir withIntermediateDirectories:YES attributes:nil error:nil];

        NSArray<NSString *> *mounted = [PCDDiagnosticsRunner syncMountedOpenCoreLogsFromVolumesRoot:@"/Volumes" destinationDir:destDir];
        for (NSString *p in mounted) {
            [found addObject:p];
            NSString *m = [NSString stringWithFormat:@"Archived from mounted EFI: %@", p.lastPathComponent];
            [lines addObject:m];
            if (onLine) {
                onLine(m);
            }
        }

        if (!elevate) {
            result.exitCode = 0;
            result.bundlePaths = found;
            result.outputLines = lines;
            completion(result);
            return;
        }

        NSString *script = [PCDDiagnosticsRunner findCollectorScript];
        if (!script) {
            result.exitCode = 1;
            result.errorMessage = @"Bundled collector script was not found.";
            result.bundlePaths = found;
            result.outputLines = lines;
            completion(result);
            return;
        }

        NSString *progressPath = nil;
        NSString *tmpDir = nil;
        NSError *optErr = nil;
        NSString *optPath = [PCDDiagnosticsRunner writeOptions:@{
            @"opencore_logs_only": destDir,
            @"opencore_logs_owner": [NSString stringWithFormat:@"%u:%u", getuid(), getgid()],
        }
                                               progressLogPath:&progressPath
                                                    tempDirOut:&tmpDir
                                                         error:&optErr];
        if (!optPath) {
            result.exitCode = 1;
            result.errorMessage = optErr.localizedDescription ?: @"Could not create options file.";
            result.bundlePaths = found;
            result.outputLines = lines;
            completion(result);
            return;
        }

        @try {
            NSString *startMsg = @"Scanning unmounted EFI partitions read-only for OpenCore/Lilu boot logs...";
            [lines addObject:startMsg];
            if (onLine) {
                onLine(startMsg);
            }
            int rc = [self runElevatedScript:script
                                 optionsPath:optPath
                             progressLogPath:progressPath
                                 outputLines:lines
                                      onLine:onLine];
            if (rc == 0) {
                result.elevated = YES;
                result.exitCode = 0;
            } else if ([PCDDiagnosticsRunner isElevationCancelledOutput:[lines componentsJoinedByString:@"\n"] exitCode:rc]) {
                NSString *cancelMsg = @"Administrator prompt cancelled; kept logs from mounted EFI volumes only.";
                [lines addObject:cancelMsg];
                if (onLine) {
                    onLine(cancelMsg);
                }
                result.fellBackUnprivileged = YES;
                result.exitCode = 0;
            } else {
                result.exitCode = rc;
                result.errorMessage = [NSString stringWithFormat:@"EFI log pull exited with status %d.", rc];
            }

            NSFileManager *fm = [NSFileManager defaultManager];
            for (NSString *line in lines) {
                if ([line hasPrefix:@"COPIED_OC_LOG: "]) {
                    NSString *p = [[line substringFromIndex:[@"COPIED_OC_LOG: " length]] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if (p.length > 0 && [fm fileExistsAtPath:p] && ![found containsObject:p]) {
                        [found addObject:p];
                    }
                }
            }
            result.bundlePaths = found;
            result.outputLines = lines;
        } @finally {
            if (tmpDir.length > 0) {
                [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
            }
        }

        completion(result);
    });
}

@end
