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
        printf("ALL_OBJC_RUNNER_TESTS_PASSED (streamed %lu lines)\n", (unsigned long)streamedCount);
    }
    return 0;
}
