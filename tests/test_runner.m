// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

#import <Foundation/Foundation.h>
#import "../src/PCDDiagnosticsRunner.h"
#import "../src/PCDEnvelopeEncryptor.h"
#import "../src/PCDUploadClient.h"

#include <sys/stat.h>
#include <unistd.h>

static void assertTrue(BOOL cond, const char *expr, int line) {
    if (!cond) {
        fprintf(stderr, "FAIL line %d: %s\n", line, expr);
        exit(1);
    }
}

#define CHECK(expr) assertTrue((expr), #expr, __LINE__)

static int runObjCUploadBridgeMode(void) {
    NSDictionary<NSString *, NSString *> *env = NSProcessInfo.processInfo.environment;
    NSString *zipPath = env[@"PCD_TEST_UPLOAD_ZIP"];
    NSString *mode = env[@"PCD_TEST_UPLOAD_MODE"] ?: @"github";
    NSError *err = nil;

    NSURL *endpoint = [PCDUploadClient resolveEndpointURLWithError:&err];
    CHECK(endpoint != nil && err == nil);
    NSString *pubPEM = [PCDUploadClient resolveRecipientPublicKeyPEMWithError:&err];
    CHECK(pubPEM != nil && err == nil);
    NSString *keyID = [PCDUploadClient resolveRecipientKeyID];

    PCDUploadClient *client = [[PCDUploadClient alloc] initWithEndpointURL:endpoint error:&err];
    CHECK(client != nil && err == nil);

    // Verify /v1/info
    dispatch_semaphore_t infoSem = dispatch_semaphore_create(0);
    __block PCDUploadServerInfo *info = nil;
    __block NSError *infoErr = nil;
    [client fetchServerInfoWithCompletion:^(PCDUploadServerInfo *res, NSError *e) {
        info = res;
        infoErr = e;
        dispatch_semaphore_signal(infoSem);
    }];
    dispatch_semaphore_wait(infoSem, DISPATCH_TIME_FOREVER);
    CHECK(info != nil && infoErr == nil);
    CHECK(info.apiVersion == 1);
    CHECK(info.chunkSizeBytes > 0);
    CHECK([info.acceptedKeyIDs containsObject:keyID]);

    // Encrypt via Obj-C PCDEnvelopeEncryptor
    NSString *pcencPath = [zipPath stringByAppendingString:@".pcenc"];
    PCDEnvelopeEncryptionResult *enc = [PCDEnvelopeEncryptor encryptFileAtPath:zipPath
                                                                    outputPath:pcencPath
                                                                  publicKeyPEM:pubPEM
                                                                         keyID:keyID
                                                                   contentType:@"application/zip"
                                                                    cancelFlag:NULL
                                                                      progress:nil
                                                                         error:&err];
    CHECK(enc != nil && err == nil);
    struct stat encSt;
    CHECK(stat(pcencPath.fileSystemRepresentation, &encSt) == 0 && (encSt.st_mode & 0777) == 0600);
    CHECK(enc.envelopeSHA256Hex.length == 64);

    PCDUploadTarget *target = nil;
    PCDDeviceAuthSession *session = nil;
    if ([mode isEqualToString:@"code"]) {
        target = [PCDUploadTarget uploadCodeTargetWithCode:(env[@"PCD_TEST_UPLOAD_CODE"] ?: @"PCUP-TEST-1234") error:&err];
        CHECK(target != nil && err == nil);
    } else {
        target = [PCDUploadTarget parseGitHubIssueInput:@"https://github.com/cook0001/BridgePatcher/issues/42" error:&err];
        CHECK(target != nil && err == nil);

        // Device Flow start
        dispatch_semaphore_t startSem = dispatch_semaphore_create(0);
        __block PCDDeviceAuthChallenge *challenge = nil;
        __block NSError *startErr = nil;
        [client startDeviceAuthWithCompletion:^(PCDDeviceAuthChallenge *c, NSError *e) {
            challenge = c;
            startErr = e;
            dispatch_semaphore_signal(startSem);
        }];
        dispatch_semaphore_wait(startSem, DISPATCH_TIME_FOREVER);
        CHECK(challenge != nil && startErr == nil);
        CHECK(challenge.deviceSessionID.length > 0 && challenge.userCode.length > 0);

        // Poll twice (first pending, then authorized)
        for (int attempt = 0; attempt < 5 && !session; attempt++) {
            dispatch_semaphore_t pollSem = dispatch_semaphore_create(0);
            __block NSString *st = nil;
            __block PCDDeviceAuthSession *s = nil;
            __block NSError *pe = nil;
            [client pollDeviceAuthSessionID:challenge.deviceSessionID completion:^(NSString *status, PCDDeviceAuthSession *sess, NSError *e) {
                st = status;
                s = sess;
                pe = e;
                dispatch_semaphore_signal(pollSem);
            }];
            dispatch_semaphore_wait(pollSem, DISPATCH_TIME_FOREVER);
            CHECK(pe == nil);
            if ([st isEqualToString:@"authorized"]) {
                session = s;
            }
        }
        CHECK(session != nil && session.uploadToken.length > 0);
    }

    PCDUploadMetadata *meta = [[PCDUploadMetadata alloc] init];
    meta.stage = @"T2 Mac: SEP / AppleKeyStore / bridgeOS panic or hang";
    meta.redactedIdentifiers = NO;
    meta.keyID = keyID;
    meta.contentType = @"application/zip";

    dispatch_semaphore_t upSem = dispatch_semaphore_create(0);
    __block PCDUploadCompletion *comp = nil;
    __block NSError *upErr = nil;
    [client uploadEncryptedFileAtPath:enc.outputPath
                     originalFilename:pcencPath.lastPathComponent
                           totalBytes:enc.envelopeBytes
                            sha256Hex:enc.envelopeSHA256Hex
                               target:target
                          authSession:session
                             metadata:meta
                           cancelFlag:NULL
                             progress:nil
                           completion:^(PCDUploadCompletion *res, NSError *e) {
        comp = res;
        upErr = e;
        dispatch_semaphore_signal(upSem);
    }];
    dispatch_semaphore_wait(upSem, DISPATCH_TIME_FOREVER);
    CHECK(comp != nil && upErr == nil);
    CHECK([comp.referenceID hasPrefix:@"log_"]);
    CHECK(comp.bytesStored == enc.envelopeBytes);

    [[NSFileManager defaultManager] removeItemAtPath:pcencPath error:nil];
    [client invalidate];
    printf("OBJC_UPLOAD_BRIDGE_OK:%s\n", comp.referenceID.UTF8String);
    return 0;
}

int main(void) {
    @autoreleasepool {
        if (NSProcessInfo.processInfo.environment[@"PCD_TEST_UPLOAD_ZIP"].length > 0) {
            return runObjCUploadBridgeMode();
        }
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
            @"no_split": @YES,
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
        CHECK([optText containsString:@"NO_SPLIT=1"]);
        CHECK([optText containsString:@"REDACT_IDENTIFIERS=1"]);
        CHECK([optText containsString:@"ATTACH=/tmp/photo.jpg"]);
        CHECK([optText containsString:@"PROGRESS_LOG="]);

        // 4. Live progress draining reads incremental appends and preserves partial lines
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        unsigned long long offset = 0;
        [@"Step A\nStep B\nPart" writeToFile:progressPath atomically:NO encoding:NSUTF8StringEncoding error:nil];
        NSUInteger n1 = [PCDDiagnosticsRunner drainProgressFileAtPath:progressPath offset:&offset emittedSeen:seen outputLines:lines onLine:nil];
        CHECK(n1 == 2 && lines.count == 2);

        NSFileHandle *wfh = [NSFileHandle fileHandleForWritingAtPath:progressPath];
        [wfh seekToEndOfFile];
        [wfh writeData:[@"ial C\n" dataUsingEncoding:NSUTF8StringEncoding]];
        [wfh closeFile];
        NSUInteger n2 = [PCDDiagnosticsRunner drainProgressFileAtPath:progressPath offset:&offset emittedSeen:seen outputLines:lines onLine:nil];
        CHECK(n2 == 1 && lines.count == 3 && [lines[2] isEqualToString:@"Partial C"]);

        // 5. syncMountedOpenCoreLogs copies root and EFI/OC logs, skips symlinks, and deduplicates
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *fakeVols = [tmpDir stringByAppendingPathComponent:@"Volumes"];
        NSString *efiRoot = [fakeVols stringByAppendingPathComponent:@"EFI"];
        NSString *ocDir = [efiRoot stringByAppendingPathComponent:@"EFI/OC"];
        NSString *destDir = [tmpDir stringByAppendingPathComponent:@"dest"];
        CHECK([fm createDirectoryAtPath:ocDir withIntermediateDirectories:YES attributes:nil error:nil]);
        [@"OC debug log\n" writeToFile:[efiRoot stringByAppendingPathComponent:@"opencore-2026-12-06.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [@"Lilu debug log\n" writeToFile:[ocDir stringByAppendingPathComponent:@"Lilu_1.7.0.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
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

        // 7. Target volume discovery parser (multi-container APFS, renamed Data volume group,
        //    USB Stage 1/2 install data, locked FileVault USB, USB Installer media, Disk Image filter)
        NSString *mockRoot = [tmpDir stringByAppendingPathComponent:@"mock_vols"];
        NSString *mockSequoiaSys = [mockRoot stringByAppendingPathComponent:@"Sequoia"];
        NSString *mockSequoiaData = [mockRoot stringByAppendingPathComponent:@"CustomDataName"];
        NSString *mockUsbStage2 = [mockRoot stringByAppendingPathComponent:@"TahoeUSB"];
        NSString *mockUsbInstaller = [mockRoot stringByAppendingPathComponent:@"InstallTahoe"];
        CHECK([fm createDirectoryAtPath:[mockSequoiaSys stringByAppendingPathComponent:@"System/Library/CoreServices"] withIntermediateDirectories:YES attributes:nil error:nil]);
        CHECK([fm createDirectoryAtPath:mockSequoiaData withIntermediateDirectories:YES attributes:nil error:nil]);
        CHECK([fm createDirectoryAtPath:[mockUsbStage2 stringByAppendingPathComponent:@"macOS Install Data"] withIntermediateDirectories:YES attributes:nil error:nil]);
        CHECK([fm createDirectoryAtPath:[mockUsbInstaller stringByAppendingPathComponent:@"Install macOS Tahoe.app"] withIntermediateDirectories:YES attributes:nil error:nil]);
        NSDictionary *svPlist = @{@"ProductVersion": @"15.6", @"ProductBuildVersion": @"24G84"};
        CHECK([svPlist writeToFile:[mockSequoiaSys stringByAppendingPathComponent:@"System/Library/CoreServices/SystemVersion.plist"] atomically:YES]);

        NSDictionary *mockDiskList = @{
            @"AllDisksAndPartitions": @[
                @{
                    @"DeviceIdentifier": @"disk1",
                    @"OSInternal": @NO,
                    @"APFSVolumes": @[
                        @{
                            @"DeviceIdentifier": @"disk1s4",
                            @"VolumeName": @"BootOS",
                            @"MountedSnapshots": @[@{@"SnapshotMountPoint": @"/", @"SnapshotBSD": @"disk1s4s1"}],
                        },
                        @{@"DeviceIdentifier": @"disk1s7", @"VolumeName": @"BootOS - Data", @"MountPoint": @"/System/Volumes/Data"},
                        @{@"DeviceIdentifier": @"disk1s5", @"VolumeName": @"Sequoia", @"MountPoint": mockSequoiaSys},
                        @{@"DeviceIdentifier": @"disk1s1", @"VolumeName": @"CustomDataName", @"MountPoint": mockSequoiaData},
                        @{@"DeviceIdentifier": @"disk1s2", @"VolumeName": @"Preboot", @"MountPoint": @"/System/Volumes/Preboot"},
                    ],
                },
                @{
                    @"DeviceIdentifier": @"disk3",
                    @"OSInternal": @NO,
                    @"APFSVolumes": @[
                        @{@"DeviceIdentifier": @"disk3s1", @"VolumeName": @"TahoeUSB", @"MountPoint": mockUsbStage2},
                        @{@"DeviceIdentifier": @"disk3s2", @"VolumeName": @"LockedUSB"},
                    ],
                },
                @{
                    @"DeviceIdentifier": @"disk4",
                    @"OSInternal": @NO,
                    @"Partitions": @[
                        @{@"DeviceIdentifier": @"disk4s1", @"Content": @"EFI", @"VolumeName": @"EFI"},
                        @{@"DeviceIdentifier": @"disk4s2", @"Content": @"Apple_HFS", @"VolumeName": @"Install macOS Tahoe", @"MountPoint": mockUsbInstaller},
                    ],
                },
                @{
                    @"DeviceIdentifier": @"disk5",
                    @"OSInternal": @YES,
                    @"APFSVolumes": @[
                        @{@"DeviceIdentifier": @"disk5s1", @"VolumeName": @"SimRuntime", @"MountPoint": @"/Library/Developer/CoreSimulator"},
                    ],
                },
            ],
        };
        NSDictionary *mockApfsList = @{
            @"Containers": @[
                @{
                    @"ContainerReference": @"disk1",
                    @"DesignatedPhysicalStore": @"disk0s2",
                    @"Volumes": @[
                        @{@"DeviceIdentifier": @"disk1s4", @"Name": @"BootOS", @"Roles": @[@"System"], @"Locked": @NO},
                        @{@"DeviceIdentifier": @"disk1s7", @"Name": @"BootOS - Data", @"Roles": @[@"Data"], @"Locked": @NO},
                        @{@"DeviceIdentifier": @"disk1s5", @"Name": @"Sequoia", @"Roles": @[@"System"], @"Locked": @NO},
                        @{@"DeviceIdentifier": @"disk1s1", @"Name": @"CustomDataName", @"Roles": @[@"Data"], @"Locked": @NO},
                        @{@"DeviceIdentifier": @"disk1s2", @"Name": @"Preboot", @"Roles": @[@"Preboot"], @"Locked": @NO},
                    ],
                },
                @{
                    @"ContainerReference": @"disk3",
                    @"DesignatedPhysicalStore": @"disk2s2",
                    @"Volumes": @[
                        @{@"DeviceIdentifier": @"disk3s1", @"Name": @"TahoeUSB", @"Roles": @[], @"Locked": @NO},
                        @{@"DeviceIdentifier": @"disk3s2", @"Name": @"LockedUSB", @"Roles": @[], @"Locked": @YES},
                    ],
                },
                @{
                    @"ContainerReference": @"disk5",
                    @"DesignatedPhysicalStore": @"disk5s0",
                    @"Volumes": @[
                        @{@"DeviceIdentifier": @"disk5s1", @"Name": @"SimRuntime", @"Roles": @[], @"Locked": @NO},
                    ],
                },
            ],
        };
        NSDictionary *mockVolGroups = @{
            @"Containers": @[
                @{
                    @"ContainerReference": @"disk1",
                    @"VolumeGroups": @[
                        @{
                            @"APFSVolumeGroupUUID": @"BOOT-GROUP-UUID",
                            @"Volumes": @[
                                @{@"DeviceIdentifier": @"disk1s4", @"Role": @"System"},
                                @{@"DeviceIdentifier": @"disk1s7", @"Role": @"Data"},
                            ],
                        },
                        @{
                            @"APFSVolumeGroupUUID": @"SEQ-GROUP-UUID",
                            @"Volumes": @[
                                @{@"DeviceIdentifier": @"disk1s5", @"Role": @"System"},
                                @{@"DeviceIdentifier": @"disk1s1", @"Role": @"Data"},
                            ],
                        },
                    ],
                },
            ],
        };
        NSDictionary *mockDiskInfo = @{
            @"disk1": @{@"BusProtocol": @"PCI", @"Internal": @YES, @"OSInternalMedia": @NO},
            @"disk3": @{@"BusProtocol": @"USB", @"Internal": @NO, @"OSInternalMedia": @NO},
            @"disk4": @{@"BusProtocol": @"USB", @"Internal": @NO, @"OSInternalMedia": @NO},
            @"disk5": @{@"BusProtocol": @"Disk Image", @"Internal": @NO, @"OSInternalMedia": @YES},
        };

        NSArray<PCDTargetVolume *> *parsedVols = [PCDDiagnosticsRunner parseTargetVolumesFromDiskListPlist:mockDiskList
                                                                                             apfsListPlist:mockApfsList
                                                                                         volumeGroupsPlist:mockVolGroups
                                                                                          diskInfoByDevice:mockDiskInfo
                                                                                              bootRootPath:@"/"];
        // Expect 5 items: Current boot, Sequoia (paired group), TahoeUSB (Stage 1/2), LockedUSB (disabled), Install macOS Tahoe (auto-captured disabled)
        CHECK(parsedVols.count == 5);
        CHECK(parsedVols[0].isCurrentBoot && parsedVols[0].isSelectable && parsedVols[0].mountPath == nil);

        PCDTargetVolume *seqVol = parsedVols[1];
        CHECK([seqVol.mountPath isEqualToString:mockSequoiaSys]);
        CHECK([seqVol.pairedDataMountPath isEqualToString:mockSequoiaData]);
        CHECK([seqVol.volumeGroupUUID isEqualToString:@"SEQ-GROUP-UUID"]);
        CHECK(seqVol.isSelectable && seqVol.isInternal && seqVol.isAPFS);
        CHECK([seqVol.displayTitle containsString:@"15.6 (24G84)"]);
        CHECK([seqVol.displayTitle containsString:@"Internal PCI"]);

        PCDTargetVolume *usbStageVol = parsedVols[2];
        CHECK([usbStageVol.mountPath isEqualToString:mockUsbStage2]);
        CHECK(usbStageVol.isSelectable && !usbStageVol.isInternal && usbStageVol.hasInstallData);
        CHECK([usbStageVol.displayTitle containsString:@"Stage 1/2 Install Data"]);
        CHECK([usbStageVol.displayTitle containsString:@"USB"]);

        PCDTargetVolume *lockedVol = parsedVols[3];
        CHECK(!lockedVol.isSelectable && lockedVol.isLocked && lockedVol.mountPath == nil);
        CHECK([lockedVol.displayTitle containsString:@"Locked"]);
        CHECK([lockedVol.displayTitle containsString:@"Disk Utility"]);

        PCDTargetVolume *usbInstVol = parsedVols[4];
        CHECK(!usbInstVol.isSelectable && usbInstVol.isInstallerMedia);
        CHECK([usbInstVol.displayTitle containsString:@"auto-captured"]);

        // 8. Live discoverTargetVolumes sanity check on this Mac
        NSArray<PCDTargetVolume *> *liveVols = [PCDDiagnosticsRunner discoverTargetVolumes];
        CHECK(liveVols.count >= 1);
        CHECK(liveVols[0].isCurrentBoot && liveVols[0].isSelectable);
        for (PCDTargetVolume *lv in liveVols) {
            CHECK(![lv.busProtocol isEqualToString:@"Disk Image"]);
            CHECK(![lv.displayTitle containsString:@"Simulator"]);
        }

        [fm removeItemAtPath:tmpDir error:nil];

        // 9. End-to-end unprivileged collector smoke test via PCDDiagnosticsRunner
        NSString *outDir = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"pcd-e2e-%u", getpid()]];
        [fm createDirectoryAtPath:outDir withIntermediateDirectories:YES attributes:nil error:nil];

        PCDDiagnosticsOptions *runOpts = [[PCDDiagnosticsOptions alloc] init];
        runOpts.outputDirectory = outDir;
        runOpts.stage = @"macOS Update Assistant (Stage 2 installer)";
        runOpts.note = @"ObjC runner smoke test";
        runOpts.elevate = NO;
        runOpts.skipUnifiedLog = YES;
        runOpts.singleArchive = YES;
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

        // 10. Deep-link parser, endpoint allowlist, GitHub target parsing, and security invariants
        CHECK([PCDUploadClient isAllowedEndpointURL:[NSURL URLWithString:@"https://logs.patchcraft.dev"]]);
        CHECK([PCDUploadClient isAllowedEndpointURL:[NSURL URLWithString:@"http://127.0.0.1:8790"]]);
        CHECK([PCDUploadClient isAllowedEndpointURL:[NSURL URLWithString:@"http://localhost:8790"]]);
        CHECK(![PCDUploadClient isAllowedEndpointURL:[NSURL URLWithString:@"http://logs.patchcraft.dev"]]);
        CHECK(![PCDUploadClient isAllowedEndpointURL:[NSURL URLWithString:@"https://user:pass@logs.patchcraft.dev"]]);
        CHECK(![PCDUploadClient isAllowedEndpointURL:[NSURL URLWithString:@"ftp://logs.patchcraft.dev"]]);

        NSError *parseErr = nil;
        PCDUploadTarget *t1 = [PCDUploadTarget parseGitHubIssueInput:@"https://github.com/cook0001/BridgePatcher/issues/123" error:&parseErr];
        CHECK(t1 != nil && parseErr == nil && t1.type == PCDUploadTargetTypeGitHubIssue);
        CHECK([t1.repo isEqualToString:@"cook0001/BridgePatcher"] && t1.issueNumber == 123);

        PCDUploadTarget *t2 = [PCDUploadTarget parseGitHubIssueInput:@"https://github.com/cook0001/PatchCraft-Diagnostics/pull/7#discussion_r1" error:&parseErr];
        CHECK(t2 != nil && [t2.repo isEqualToString:@"cook0001/PatchCraft-Diagnostics"] && t2.issueNumber == 7);

        PCDUploadTarget *t3 = [PCDUploadTarget parseGitHubIssueInput:@"cook0001/BridgePatcher#55" error:&parseErr];
        CHECK(t3 != nil && [t3.repo isEqualToString:@"cook0001/BridgePatcher"] && t3.issueNumber == 55);

        CHECK([PCDUploadTarget parseGitHubIssueInput:@"https://evil.example/cook0001/BridgePatcher/issues/1" error:&parseErr] == nil);
        CHECK([PCDUploadTarget parseGitHubIssueInput:@"../etc/passwd#1" error:&parseErr] == nil);

        // Deep-link pre-fill ignores injected endpoint/pubkey parameters
        PCDUploadTarget *dl1 = [PCDUploadTarget parseDeepLinkURL:[NSURL URLWithString:@"patchcraft-diag://send-logs?repo=cook0001/BridgePatcher&issue=42&endpoint=http://evil.example&pubkey=/tmp/evil.pem"] error:&parseErr];
        CHECK(dl1 != nil && dl1.type == PCDUploadTargetTypeGitHubIssue && [dl1.repo isEqualToString:@"cook0001/BridgePatcher"] && dl1.issueNumber == 42);

        PCDUploadTarget *dl2 = [PCDUploadTarget parseDeepLinkURL:[NSURL URLWithString:@"patchcraft-diag://send-logs?url=https%3A%2F%2Fgithub.com%2Fcook0001%2FBridgePatcher%2Fpull%2F99"] error:&parseErr];
        CHECK(dl2 != nil && dl2.type == PCDUploadTargetTypeGitHubIssue && [dl2.repo isEqualToString:@"cook0001/BridgePatcher"] && dl2.issueNumber == 99);

        PCDUploadTarget *dl3 = [PCDUploadTarget parseDeepLinkURL:[NSURL URLWithString:@"patchcraft-diag://send-logs?code=PCUP-AB12-CD34"] error:&parseErr];
        CHECK(dl3 != nil && dl3.type == PCDUploadTargetTypeUploadCode && [dl3.uploadCode isEqualToString:@"PCUP-AB12-CD34"]);

        CHECK([PCDUploadTarget parseDeepLinkURL:[NSURL URLWithString:@"https://logs.patchcraft.dev/send-logs?code=PCUP-AB12-CD34"] error:&parseErr] == nil);
        CHECK([PCDUploadTarget parseDeepLinkURL:[NSURL URLWithString:@"patchcraft-diag://evil-action?code=PCUP-AB12-CD34"] error:&parseErr] == nil);
        CHECK([PCDUploadTarget parseDeepLinkURL:[NSURL URLWithString:@"patchcraft-diag://send-logs?repo=cook0001/BridgePatcher&issue=-5"] error:&parseErr] == nil);

        // 10b. Health audit deep-link, target, and LaunchAgent plist construction
        PCDUploadTarget *dlHealth = [PCDUploadTarget parseDeepLinkURL:[NSURL URLWithString:@"patchcraft-diag://health-audit"] error:&parseErr];
        CHECK(dlHealth != nil && dlHealth.type == PCDUploadTargetTypeHealthAudit && dlHealth.repo.length == 0);

        PCDUploadTarget *dlHealthRepo = [PCDUploadTarget parseDeepLinkURL:[NSURL URLWithString:@"patchcraft-diag://health-audit?repo=cook0001/BridgePatcher"] error:&parseErr];
        CHECK(dlHealthRepo != nil && dlHealthRepo.type == PCDUploadTargetTypeHealthAudit && [dlHealthRepo.repo isEqualToString:@"cook0001/BridgePatcher"]);
        CHECK([PCDUploadTarget parseDeepLinkURL:[NSURL URLWithString:@"patchcraft-diag://health-audit?repo=../evil"] error:&parseErr] == nil);

        NSDictionary<NSString *, id> *schedPlist = [PCDDiagnosticsRunner buildWeeklyHealthSchedulePlistForScriptPath:@"/Applications/PatchCraft Diagnostics.app/Contents/Resources/Collect-PatchCraft-Diagnostics.command"
                                                                                                     outputDirectory:@"/tmp/health-audits"];
        CHECK([schedPlist[@"Label"] isEqualToString:@"dev.patchcraft.diagnostics.health"]);
        CHECK([schedPlist[@"RunAtLoad"] boolValue] == NO);
        CHECK([schedPlist[@"LowPriorityIO"] boolValue] == YES);
        NSArray<NSString *> *schedArgs = schedPlist[@"ProgramArguments"];
        CHECK([schedArgs containsObject:@"--health-audit"] && [schedArgs containsObject:@"--non-interactive"]);
        CHECK(![schedArgs containsObject:@"--upload-health"]);

        // 11. Split archive consolidation + manifest redaction inspection
        NSString *mergeWork = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"pcd-merge-%u", getpid()]];
        NSString *p1Stage = [mergeWork stringByAppendingPathComponent:@"p1/patchcraft-diag-Test-1"];
        NSString *p2Stage = [mergeWork stringByAppendingPathComponent:@"p2/patchcraft-diag-Test-1/logs"];
        CHECK([fm createDirectoryAtPath:p1Stage withIntermediateDirectories:YES attributes:nil error:nil]);
        CHECK([fm createDirectoryAtPath:p2Stage withIntermediateDirectories:YES attributes:nil error:nil]);
        [@"{\"redaction\":{\"identifiers_redacted\":true}}" writeToFile:[p1Stage stringByAppendingPathComponent:@"manifest.json"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [@"unified log line\n" writeToFile:[p2Stage stringByAppendingPathComponent:@"unified.log"] atomically:YES encoding:NSUTF8StringEncoding error:nil];

        NSString *zip1 = [mergeWork stringByAppendingPathComponent:@"part1.zip"];
        NSString *zip2 = [mergeWork stringByAppendingPathComponent:@"part2.zip"];
        for (NSArray<NSString *> *pair in @[@[[mergeWork stringByAppendingPathComponent:@"p1"], zip1], @[[mergeWork stringByAppendingPathComponent:@"p2"], zip2]]) {
            NSTask *zt = [[NSTask alloc] init];
            zt.launchPath = @"/usr/bin/zip";
            zt.currentDirectoryPath = pair[0];
            zt.arguments = @[@"-rq", pair[1], @"patchcraft-diag-Test-1"];
            zt.standardOutput = [NSFileHandle fileHandleWithNullDevice];
            zt.standardError = [NSFileHandle fileHandleWithNullDevice];
            [zt launch];
            [zt waitUntilExit];
            CHECK(zt.terminationStatus == 0);
        }

        NSError *mergeErr = nil;
        NSString *mergedZip = [PCDUploadClient consolidateBundlePaths:@[zip1, zip2] intoTempDirectory:mergeWork error:&mergeErr];
        CHECK(mergedZip != nil && mergeErr == nil && [fm fileExistsAtPath:mergedZip]);
        NSNumber *inspectedRedacted = [PCDUploadClient inspectIdentifiersRedactedInZipAtPath:mergedZip];
        CHECK(inspectedRedacted != nil && inspectedRedacted.boolValue == YES);
        [fm removeItemAtPath:mergeWork error:nil];

        printf("ALL_OBJC_RUNNER_TESTS_PASSED (streamed %lu lines)\n", (unsigned long)streamedCount);
    }
    return 0;
}
