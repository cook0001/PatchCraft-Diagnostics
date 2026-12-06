#import <Foundation/Foundation.h>
#import "../src/PCDDiagnosticsRunner.h"

#include <sys/stat.h>
#include <unistd.h>

static void assertTrue(BOOL cond, const char *expr, int line) {
    if (!cond) {
        fprintf(stderr, "FAIL line %d: %s\n", line, expr);
        exit(1);
    }
}

#define CHECK(expr) assertTrue((expr), #expr, __LINE__)

int main(void) {
    @autoreleasepool {
        // 1. Sanitization and AppleScript escaping
        CHECK([[PCDDiagnosticsRunner sanitizeOptionValue:@"a\nb\r\nc  "] isEqualToString:@"a b  c"]);
        CHECK([[PCDDiagnosticsRunner escapeForAppleScript:@"foo\"bar\\baz"] isEqualToString:@"foo\\\"bar\\\\baz"]);
        CHECK([PCDDiagnosticsRunner isElevationCancelledOutput:@"execution error: User canceled. (-128)" exitCode:1]);
        CHECK(![PCDDiagnosticsRunner isElevationCancelledOutput:@"ok" exitCode:0]);

        // 2. findCollectorScript locates collector/Collect-PatchCraft-Diagnostics.command
        NSString *script = [PCDDiagnosticsRunner findCollectorScript];
        CHECK(script != nil);
        CHECK([[NSFileManager defaultManager] fileExistsAtPath:script]);

        // 3. writeOptions creates 0700 temp dir and 0600 options/progress files
        NSString *progressPath = nil;
        NSString *tmpDir = nil;
        NSError *err = nil;
        NSString *optPath = [PCDDiagnosticsRunner writeOptions:@{
            @"stage": @"Stage 2\nUpdate Assistant",
            @"note": @"Line1\r\nLine2",
            @"no_unified_log": @YES,
            @"redact_identifiers": @YES,
            @"attach": @[@"/tmp/photo.jpg"],
        } progressLogPath:&progressPath tempDirOut:&tmpDir error:&err];
        CHECK(optPath != nil && progressPath != nil && tmpDir != nil && err == nil);

        struct stat stDir, stOpt, stProg;
        CHECK(stat(tmpDir.fileSystemRepresentation, &stDir) == 0 && (stDir.st_mode & 0777) == 0700);
        CHECK(stat(optPath.fileSystemRepresentation, &stOpt) == 0 && (stOpt.st_mode & 0777) == 0600);
        CHECK(stat(progressPath.fileSystemRepresentation, &stProg) == 0 && (stProg.st_mode & 0777) == 0600);

        NSString *optText = [NSString stringWithContentsOfFile:optPath encoding:NSUTF8StringEncoding error:nil];
        CHECK([optText containsString:@"STAGE=Stage 2 Update Assistant"]);
        CHECK([optText containsString:@"NOTE=Line1  Line2"]);
        CHECK([optText containsString:@"NO_UNIFIED_LOG=1"]);
        CHECK([optText containsString:@"REDACT_IDENTIFIERS=1"]);
        CHECK([optText containsString:@"ATTACH=/tmp/photo.jpg"]);
        CHECK([optText containsString:@"PROGRESS_LOG="]);

        // 4. Live progress draining reads incremental appends cleanly
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        unsigned long long offset = 0;
        [@"Step A\nStep B\n" writeToFile:progressPath atomically:NO encoding:NSUTF8StringEncoding error:nil];
        NSUInteger n1 = [PCDDiagnosticsRunner drainProgressFileAtPath:progressPath offset:&offset emittedSeen:seen outputLines:lines onLine:nil];
        CHECK(n1 == 2 && lines.count == 2);

        NSFileHandle *wfh = [NSFileHandle fileHandleForWritingAtPath:progressPath];
        [wfh seekToEndOfFile];
        [wfh writeData:[@"Step C\n" dataUsingEncoding:NSUTF8StringEncoding]];
        [wfh closeFile];
        NSUInteger n2 = [PCDDiagnosticsRunner drainProgressFileAtPath:progressPath offset:&offset emittedSeen:seen outputLines:lines onLine:nil];
        CHECK(n2 == 1 && lines.count == 3 && [lines[2] isEqualToString:@"Step C"]);

        // 5. syncMountedOpenCoreLogs copies regular logs, skips symlinks, and deduplicates
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *fakeVols = [tmpDir stringByAppendingPathComponent:@"Volumes"];
        NSString *efiRoot = [fakeVols stringByAppendingPathComponent:@"EFI"];
        NSString *ocDir = [efiRoot stringByAppendingPathComponent:@"EFI/OC"];
        NSString *destDir = [tmpDir stringByAppendingPathComponent:@"dest"];
        CHECK([fm createDirectoryAtPath:ocDir withIntermediateDirectories:YES attributes:nil error:nil]);
        [@"OC debug log\n" writeToFile:[efiRoot stringByAppendingPathComponent:@"opencore-2026-12-06.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [@"Lilu debug log\n" writeToFile:[efiRoot stringByAppendingPathComponent:@"Lilu_1.7.0.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        CHECK(symlink("/etc/hosts", [efiRoot stringByAppendingPathComponent:@"opencore-link.txt"].fileSystemRepresentation) == 0);

        NSArray<NSString *> *copied1 = [PCDDiagnosticsRunner syncMountedOpenCoreLogsFromVolumesRoot:fakeVols destinationDir:destDir];
        CHECK(copied1.count == 2);
        NSArray<NSString *> *copied2 = [PCDDiagnosticsRunner syncMountedOpenCoreLogsFromVolumesRoot:fakeVols destinationDir:destDir];
        CHECK(copied2.count == 0);

        // 6. exportStandaloneScriptToDirectory writes 0755 copy
        NSString *exportDir = [tmpDir stringByAppendingPathComponent:@"usb"];
        NSString *exported = [PCDDiagnosticsRunner exportStandaloneScriptToDirectory:exportDir error:&err];
        CHECK(exported != nil && err == nil);
        struct stat stExp;
        CHECK(stat(exported.fileSystemRepresentation, &stExp) == 0 && (stExp.st_mode & 0777) == 0755);

        [fm removeItemAtPath:tmpDir error:nil];

        // 7. End-to-end unprivileged collector smoke test via PCDDiagnosticsRunner
        NSString *outDir = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"pcd-e2e-%u", getpid()]];
        [fm createDirectoryAtPath:outDir withIntermediateDirectories:YES attributes:nil error:nil];

        PCDDiagnosticsOptions *runOpts = [[PCDDiagnosticsOptions alloc] init];
        runOpts.outputDirectory = outDir;
        runOpts.stage = @"macOS Update Assistant (Stage 2 installer)";
        runOpts.note = @"ObjC runner smoke test";
        runOpts.elevate = NO;
        runOpts.skipUnifiedLog = YES;
        runOpts.redactIdentifiers = YES;

        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        __block PCDDiagnosticsResult *captured = nil;
        __block NSUInteger streamedCount = 0;

        PCDDiagnosticsRunner *runner = [[PCDDiagnosticsRunner alloc] init];
        [runner runDiagnosticsWithOptions:runOpts
                                   onLine:^(NSString *line) {
            if (line.length > 0) {
                streamedCount++;
            }
        }
                               completion:^(PCDDiagnosticsResult *result) {
            captured = result;
            dispatch_semaphore_signal(sem);
        }];
        dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);

        CHECK(captured != nil && captured.succeeded);
        CHECK(streamedCount >= 5);
        CHECK(captured.bundlePaths.count >= 1);
        CHECK([fm fileExistsAtPath:captured.bundlePaths.firstObject]);
        CHECK([captured.bundlePaths.firstObject.lastPathComponent hasPrefix:@"patchcraft-diag-"]);

        [fm removeItemAtPath:outDir error:nil];
        printf("ALL_OBJC_RUNNER_TESTS_PASSED (streamed %lu lines)\n", (unsigned long)streamedCount);
    }
    return 0;
}
