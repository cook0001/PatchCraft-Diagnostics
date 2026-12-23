// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

#import "PCDDiagnosticsRunner.h"
#import "PCDUploadConfig.h"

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
        _singleArchive = NO;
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

@implementation PCDTargetVolume

- (instancetype)init {
    self = [super init];
    if (self) {
        _displayTitle = @"";
        _deviceIdentifier = @"";
        _containerIdentifier = @"";
        _volumeGroupUUID = @"";
        _busProtocol = @"";
        _macOSVersion = @"";
    }
    return self;
}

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

+ (NSArray<NSString *> *)healthAuditWindows {
    return @[@"1h", @"6h", @"24h", @"7d"];
}

+ (NSString *)openCoreLogsDirectory {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/PatchCraft/Diagnostics/opencore-logs"];
}

+ (NSString *)healthAuditsDirectory {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/PatchCraft/Diagnostics/health-audits"];
}

+ (NSString *)healthSchedulePlistPath {
    NSString *name = [NSString stringWithFormat:@"%@.plist", kPCDHealthScheduleLabel];
    return [[NSHomeDirectory() stringByAppendingPathComponent:@"Library/LaunchAgents"] stringByAppendingPathComponent:name];
}

+ (BOOL)isWeeklyHealthScheduleInstalled {
    return [[NSFileManager defaultManager] fileExistsAtPath:[self healthSchedulePlistPath]];
}

+ (NSDictionary<NSString *, id> *)buildWeeklyHealthSchedulePlistForScriptPath:(NSString *)scriptPath
                                                              outputDirectory:(NSString *)outputDir {
    NSString *logPath = [outputDir stringByAppendingPathComponent:@"schedule.log"];
    return @{
        @"Label": kPCDHealthScheduleLabel,
        @"ProgramArguments": @[
            @"/bin/zsh",
            scriptPath,
            @"--health-audit",
            @"--health-window",
            @"7d",
            @"--out",
            outputDir,
            @"--non-interactive",
            @"--no-reveal",
        ],
        @"StartCalendarInterval": @{
            @"Weekday": @(0),
            @"Hour": @(10),
            @"Minute": @(0),
        },
        @"LowPriorityIO": @YES,
        @"ProcessType": @"Background",
        @"RunAtLoad": @NO,
        @"StandardOutPath": logPath,
        @"StandardErrorPath": logPath,
    };
}

+ (void)runLaunchctlWithArguments:(NSArray<NSString *> *)arguments {
    NSTask *task = [[NSTask alloc] init];
    task.launchPath = @"/bin/launchctl";
    task.arguments = arguments;
    task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    @try {
        [task launch];
        [task waitUntilExit];
    } @catch (NSException *ignored) {
        (void)ignored;
    }
}

+ (BOOL)installWeeklyHealthScheduleWithError:(NSError **)error {
    NSString *srcScript = [self findCollectorScript];
    if (!srcScript) {
        if (error) {
            *error = [NSError errorWithDomain:@"dev.patchcraft.diagnostics.runner"
                                         code:501
                                     userInfo:@{NSLocalizedDescriptionKey: @"Bundled collector script was not found."}];
        }
        return NO;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *outDir = [self healthAuditsDirectory];
    NSString *plistPath = [self healthSchedulePlistPath];
    NSString *launchAgentsDir = plistPath.stringByDeletingLastPathComponent;

    if (![fm createDirectoryAtPath:outDir withIntermediateDirectories:YES attributes:nil error:error] ||
        ![fm createDirectoryAtPath:launchAgentsDir withIntermediateDirectories:YES attributes:nil error:error]) {
        return NO;
    }

    NSString *targetScript = srcScript;
    if (![srcScript hasPrefix:@"/Applications/PatchCraft Diagnostics.app/Contents/Resources/"]) {
        NSString *appSupportDir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/PatchCraft/Diagnostics"];
        if (![fm createDirectoryAtPath:appSupportDir withIntermediateDirectories:YES attributes:nil error:error]) {
            return NO;
        }
        targetScript = [appSupportDir stringByAppendingPathComponent:@"Collect-PatchCraft-Diagnostics.command"];
        [fm removeItemAtPath:targetScript error:nil];
        if (![fm copyItemAtPath:srcScript toPath:targetScript error:error]) {
            return NO;
        }
        [fm setAttributes:@{NSFilePosixPermissions: @(0755)} ofItemAtPath:targetScript error:nil];
    }

    NSDictionary<NSString *, id> *plistObj = [self buildWeeklyHealthSchedulePlistForScriptPath:targetScript outputDirectory:outDir];
    NSData *plistData = [NSPropertyListSerialization dataWithPropertyList:plistObj
                                                                   format:NSPropertyListXMLFormat_v1_0
                                                                  options:0
                                                                    error:error];
    if (!plistData) {
        return NO;
    }
    if (![plistData writeToFile:plistPath options:NSDataWritingAtomic error:error]) {
        return NO;
    }
    [fm setAttributes:@{NSFilePosixPermissions: @(0644)} ofItemAtPath:plistPath error:nil];

    NSString *guiDomain = [NSString stringWithFormat:@"gui/%u", getuid()];
    NSString *serviceTarget = [NSString stringWithFormat:@"%@/%@", guiDomain, kPCDHealthScheduleLabel];
    [self runLaunchctlWithArguments:@[@"bootout", serviceTarget]];
    [self runLaunchctlWithArguments:@[@"bootstrap", guiDomain, plistPath]];
    return YES;
}

+ (BOOL)uninstallWeeklyHealthScheduleWithError:(NSError **)error {
    NSString *plistPath = [self healthSchedulePlistPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:plistPath]) {
        return YES;
    }
    NSString *serviceTarget = [NSString stringWithFormat:@"gui/%u/%@", getuid(), kPCDHealthScheduleLabel];
    [self runLaunchctlWithArguments:@[@"bootout", serviceTarget]];
    [self runLaunchctlWithArguments:@[@"unload", plistPath]];
    return [fm removeItemAtPath:plistPath error:error];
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

+ (nullable NSDictionary *)runDiskutilPlistWithArguments:(NSArray<NSString *> *)arguments {
    NSTask *task = [[NSTask alloc] init];
    task.launchPath = @"/usr/sbin/diskutil";
    task.arguments = arguments;
    NSPipe *outPipe = [NSPipe pipe];
    task.standardOutput = outPipe;
    task.standardError = [NSFileHandle fileHandleWithNullDevice];

    @try {
        [task launch];
    } @catch (NSException *ex) {
        (void)ex;
        return nil;
    }

    NSData *data = [outPipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    if (task.terminationStatus != 0 || data.length == 0) {
        return nil;
    }
    id parsed = [NSPropertyListSerialization propertyListWithData:data
                                                          options:NSPropertyListImmutable
                                                           format:NULL
                                                            error:NULL];
    return [parsed isKindOfClass:[NSDictionary class]] ? (NSDictionary *)parsed : nil;
}

+ (NSString *)stringValueForKey:(NSString *)key inDict:(nullable NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) {
        return @"";
    }
    id val = dict[key];
    return [val isKindOfClass:[NSString class]] ? (NSString *)val : @"";
}

+ (BOOL)boolValueForKey:(NSString *)key inDict:(nullable NSDictionary *)dict defaultValue:(BOOL)defVal {
    if (![dict isKindOfClass:[NSDictionary class]]) {
        return defVal;
    }
    id val = dict[key];
    if ([val respondsToSelector:@selector(boolValue)]) {
        return [val boolValue];
    }
    return defVal;
}

+ (NSString *)macOSVersionAtMountPath:(nullable NSString *)mountPath {
    if (mountPath.length == 0) {
        return @"";
    }
    NSString *svPath = [mountPath stringByAppendingPathComponent:@"System/Library/CoreServices/SystemVersion.plist"];
    NSDictionary *plist = [NSDictionary dictionaryWithContentsOfFile:svPath];
    if (![plist isKindOfClass:[NSDictionary class]]) {
        return @"";
    }
    NSString *ver = [self stringValueForKey:@"ProductVersion" inDict:plist];
    NSString *build = [self stringValueForKey:@"ProductBuildVersion" inDict:plist];
    if (ver.length > 0 && build.length > 0) {
        return [NSString stringWithFormat:@"%@ (%@)", ver, build];
    }
    return ver;
}

+ (BOOL)hasInstallDataAtMountPath:(nullable NSString *)mountPath {
    if (mountPath.length == 0) {
        return NO;
    }
    NSString *installDir = [mountPath stringByAppendingPathComponent:@"macOS Install Data"];
    BOOL isDir = NO;
    return [[NSFileManager defaultManager] fileExistsAtPath:installDir isDirectory:&isDir] && isDir;
}

+ (BOOL)hasInstallerAppAtMountPath:(nullable NSString *)mountPath {
    if (mountPath.length == 0) {
        return NO;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *iaMarker = [mountPath stringByAppendingPathComponent:@".IAPhysicalMedia"];
    if ([fm fileExistsAtPath:iaMarker]) {
        return YES;
    }
    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:mountPath error:nil];
    for (NSString *entry in entries) {
        if ([entry hasPrefix:@"Install macOS"] && [entry hasSuffix:@".app"]) {
            return YES;
        }
    }
    return NO;
}

+ (NSString *)busTagForInternal:(BOOL)isInternal protocol:(NSString *)protocol {
    if (!isInternal) {
        if (protocol.length > 0 && ![protocol isEqualToString:@"Generic"]) {
            if ([protocol isEqualToString:@"USB"]) {
                return @"USB";
            }
            return [NSString stringWithFormat:@"External %@", protocol];
        }
        return @"External";
    }
    if (protocol.length > 0 && ![protocol isEqualToString:@"Generic"]) {
        return [NSString stringWithFormat:@"Internal %@", protocol];
    }
    return @"Internal";
}

+ (BOOL)isExcludedAPFSRole:(NSArray *)roles {
    static NSSet<NSString *> *excluded = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        excluded = [NSSet setWithArray:@[
            @"Preboot", @"Recovery", @"VM", @"Update", @"xART",
            @"Hardware", @"iSCPreboot", @"Baseband Data", @"Backup",
            @"Installer", @"Enterprise", @"Sidecar", @"Diagnostics",
        ]];
    });
    if (![roles isKindOfClass:[NSArray class]]) {
        return NO;
    }
    for (id role in roles) {
        if ([role isKindOfClass:[NSString class]] && [excluded containsObject:role]) {
            return YES;
        }
    }
    return NO;
}

+ (NSArray<PCDTargetVolume *> *)parseTargetVolumesFromDiskListPlist:(nullable NSDictionary *)diskList
                                                      apfsListPlist:(nullable NSDictionary *)apfsList
                                                  volumeGroupsPlist:(nullable NSDictionary *)volGroups
                                                   diskInfoByDevice:(NSDictionary<NSString *, NSDictionary *> *)diskInfoByDevice
                                                       bootRootPath:(NSString *)bootRootPath {
    NSMutableArray<PCDTargetVolume *> *results = [NSMutableArray array];

    PCDTargetVolume *currentItem = [[PCDTargetVolume alloc] init];
    currentItem.displayTitle = @"Current macOS (this boot) — all EFIs & Preboots auto-scanned";
    currentItem.isCurrentBoot = YES;
    currentItem.isSelectable = YES;
    currentItem.isMounted = YES;
    currentItem.mountPath = nil;
    [results addObject:currentItem];

    NSMutableDictionary<NSString *, NSDictionary *> *diskListEntryByDev = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *bootDevices = [NSMutableSet set];
    NSMutableSet<NSString *> *bootGroupUUIDs = [NSMutableSet set];

    NSArray *allDisks = [diskList[@"AllDisksAndPartitions"] isKindOfClass:[NSArray class]]
        ? (NSArray *)diskList[@"AllDisksAndPartitions"] : @[];
    for (id diskObj in allDisks) {
        if (![diskObj isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *diskDict = (NSDictionary *)diskObj;
        NSString *wholeId = [self stringValueForKey:@"DeviceIdentifier" inDict:diskDict];
        if (wholeId.length > 0) {
            diskListEntryByDev[wholeId] = diskDict;
        }
        for (NSString *childKey in @[@"Partitions", @"APFSVolumes"]) {
            NSArray *children = [diskDict[childKey] isKindOfClass:[NSArray class]] ? (NSArray *)diskDict[childKey] : @[];
            for (id childObj in children) {
                if (![childObj isKindOfClass:[NSDictionary class]]) {
                    continue;
                }
                NSDictionary *child = (NSDictionary *)childObj;
                NSString *cid = [self stringValueForKey:@"DeviceIdentifier" inDict:child];
                if (cid.length == 0) {
                    continue;
                }
                diskListEntryByDev[cid] = child;
                NSString *mp = [self stringValueForKey:@"MountPoint" inDict:child];
                if ([mp isEqualToString:bootRootPath] || [mp isEqualToString:@"/System/Volumes/Data"]) {
                    [bootDevices addObject:cid];
                }
                NSArray *snaps = [child[@"MountedSnapshots"] isKindOfClass:[NSArray class]] ? (NSArray *)child[@"MountedSnapshots"] : @[];
                for (id sObj in snaps) {
                    if ([sObj isKindOfClass:[NSDictionary class]]) {
                        NSString *smp = [self stringValueForKey:@"SnapshotMountPoint" inDict:(NSDictionary *)sObj];
                        if ([smp isEqualToString:bootRootPath]) {
                            [bootDevices addObject:cid];
                        }
                    }
                }
            }
        }
    }

    for (NSString *bdev in bootDevices) {
        NSString *gid = [self stringValueForKey:@"APFSVolumeGroupID" inDict:diskInfoByDevice[bdev]];
        if (gid.length > 0) {
            [bootGroupUUIDs addObject:gid];
        }
    }

    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *groupsByContainer = [NSMutableDictionary dictionary];
    NSArray *vgContainers = [volGroups[@"Containers"] isKindOfClass:[NSArray class]] ? (NSArray *)volGroups[@"Containers"] : @[];
    for (id cObj in vgContainers) {
        if (![cObj isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *cDict = (NSDictionary *)cObj;
        NSString *cref = [self stringValueForKey:@"ContainerReference" inDict:cDict];
        NSArray *groups = [cDict[@"VolumeGroups"] isKindOfClass:[NSArray class]] ? (NSArray *)cDict[@"VolumeGroups"] : @[];
        if (cref.length == 0) {
            continue;
        }
        NSMutableArray<NSDictionary *> *arr = [NSMutableArray array];
        for (id gObj in groups) {
            if (![gObj isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            NSDictionary *gDict = (NSDictionary *)gObj;
            NSString *guuid = [self stringValueForKey:@"APFSVolumeGroupUUID" inDict:gDict];
            NSArray *gVols = [gDict[@"Volumes"] isKindOfClass:[NSArray class]] ? (NSArray *)gDict[@"Volumes"] : @[];
            for (id gv in gVols) {
                if ([gv isKindOfClass:[NSDictionary class]]) {
                    NSString *gdev = [self stringValueForKey:@"DeviceIdentifier" inDict:(NSDictionary *)gv];
                    if ([bootDevices containsObject:gdev] && guuid.length > 0) {
                        [bootGroupUUIDs addObject:guuid];
                    }
                }
            }
            [arr addObject:gDict];
        }
        groupsByContainer[cref] = arr;
    }

    NSMutableSet<NSString *> *handledDevices = [NSMutableSet set];
    NSMutableSet<NSString *> *handledMountPaths = [NSMutableSet set];

    // 1. APFS containers (grouped System+Data pairs first, then standalone APFS volumes)
    NSArray *apfsContainers = [apfsList[@"Containers"] isKindOfClass:[NSArray class]] ? (NSArray *)apfsList[@"Containers"] : @[];
    for (id cObj in apfsContainers) {
        if (![cObj isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *container = (NSDictionary *)cObj;
        NSString *cref = [self stringValueForKey:@"ContainerReference" inDict:container];
        if (cref.length == 0) {
            continue;
        }
        NSDictionary *cInfo = diskInfoByDevice[cref];
        NSString *physStore = [self stringValueForKey:@"DesignatedPhysicalStore" inDict:container];
        NSDictionary *physInfo = physStore.length > 0 ? diskInfoByDevice[physStore] : nil;

        NSString *busProto = [self stringValueForKey:@"BusProtocol" inDict:cInfo];
        if (busProto.length == 0) {
            busProto = [self stringValueForKey:@"BusProtocol" inDict:physInfo];
        }
        BOOL osInternal = [self boolValueForKey:@"OSInternalMedia" inDict:cInfo defaultValue:NO]
            || [self boolValueForKey:@"OSInternalMedia" inDict:physInfo defaultValue:NO]
            || [self boolValueForKey:@"OSInternal" inDict:diskListEntryByDev[cref] defaultValue:NO];
        if ([busProto isEqualToString:@"Disk Image"] || osInternal) {
            continue;
        }
        BOOL isInternal = [self boolValueForKey:@"Internal" inDict:cInfo
                                   defaultValue:[self boolValueForKey:@"Internal" inDict:physInfo defaultValue:YES]];
        NSString *busTag = [self busTagForInternal:isInternal protocol:busProto];

        NSMutableDictionary<NSString *, NSDictionary *> *apfsVolByDev = [NSMutableDictionary dictionary];
        NSArray *cVols = [container[@"Volumes"] isKindOfClass:[NSArray class]] ? (NSArray *)container[@"Volumes"] : @[];
        for (id vObj in cVols) {
            if ([vObj isKindOfClass:[NSDictionary class]]) {
                NSString *vdev = [self stringValueForKey:@"DeviceIdentifier" inDict:(NSDictionary *)vObj];
                if (vdev.length > 0) {
                    apfsVolByDev[vdev] = (NSDictionary *)vObj;
                }
            }
        }

        // 1a. Volume Groups in this container
        for (NSDictionary *gDict in groupsByContainer[cref] ?: @[]) {
            NSString *guuid = [self stringValueForKey:@"APFSVolumeGroupUUID" inDict:gDict];
            NSString *sysDev = @"";
            NSString *dataDev = @"";
            NSArray *gVols = [gDict[@"Volumes"] isKindOfClass:[NSArray class]] ? (NSArray *)gDict[@"Volumes"] : @[];
            for (id gv in gVols) {
                if (![gv isKindOfClass:[NSDictionary class]]) {
                    continue;
                }
                NSString *role = [self stringValueForKey:@"Role" inDict:(NSDictionary *)gv];
                NSString *gdev = [self stringValueForKey:@"DeviceIdentifier" inDict:(NSDictionary *)gv];
                if (gdev.length == 0) {
                    continue;
                }
                [handledDevices addObject:gdev];
                if ([role isEqualToString:@"System"]) {
                    sysDev = gdev;
                } else if ([role isEqualToString:@"Data"]) {
                    dataDev = gdev;
                }
            }
            if (guuid.length > 0 && [bootGroupUUIDs containsObject:guuid]) {
                continue;
            }
            if ((sysDev.length > 0 && [bootDevices containsObject:sysDev]) ||
                (dataDev.length > 0 && [bootDevices containsObject:dataDev])) {
                continue;
            }

            NSString *primaryDev = sysDev.length > 0 ? sysDev : dataDev;
            if (primaryDev.length == 0) {
                continue;
            }
            NSDictionary *sysApfs = sysDev.length > 0 ? apfsVolByDev[sysDev] : nil;
            NSDictionary *dataApfs = dataDev.length > 0 ? apfsVolByDev[dataDev] : nil;

            NSString *sysMount = [self stringValueForKey:@"MountPoint" inDict:diskListEntryByDev[sysDev]];
            if (sysMount.length == 0) {
                sysMount = [self stringValueForKey:@"MountPoint" inDict:diskInfoByDevice[sysDev]];
            }
            NSString *dataMount = [self stringValueForKey:@"MountPoint" inDict:diskListEntryByDev[dataDev]];
            if (dataMount.length == 0) {
                dataMount = [self stringValueForKey:@"MountPoint" inDict:diskInfoByDevice[dataDev]];
            }

            BOOL locked = [self boolValueForKey:@"Locked" inDict:sysApfs defaultValue:NO]
                || [self boolValueForKey:@"Locked" inDict:dataApfs defaultValue:NO]
                || [self boolValueForKey:@"Locked" inDict:diskInfoByDevice[sysDev] defaultValue:NO]
                || [self boolValueForKey:@"Locked" inDict:diskInfoByDevice[dataDev] defaultValue:NO];

            NSString *name = [self stringValueForKey:@"Name" inDict:sysApfs];
            if (name.length == 0) {
                name = [self stringValueForKey:@"Name" inDict:dataApfs];
            }
            if (name.length == 0) {
                name = primaryDev;
            }

            NSString *effectiveMount = sysMount.length > 0 ? sysMount : dataMount;
            NSString *ver = [self macOSVersionAtMountPath:sysMount];
            BOOL hasInstallData = [self hasInstallDataAtMountPath:sysMount] || [self hasInstallDataAtMountPath:dataMount];

            PCDTargetVolume *tv = [[PCDTargetVolume alloc] init];
            tv.deviceIdentifier = primaryDev;
            tv.containerIdentifier = cref;
            tv.volumeGroupUUID = guuid;
            tv.busProtocol = busProto;
            tv.isInternal = isInternal;
            tv.isAPFS = YES;
            tv.isLocked = locked;
            tv.isMounted = (effectiveMount.length > 0);
            tv.mountPath = effectiveMount.length > 0 ? effectiveMount : nil;
            tv.pairedDataMountPath = dataMount.length > 0 ? dataMount : nil;
            tv.macOSVersion = ver;
            tv.hasInstallData = hasInstallData;

            if (locked || effectiveMount.length == 0) {
                tv.isSelectable = NO;
                NSString *stateStr = locked ? @"Locked (FileVault)" : @"Unmounted";
                tv.displayTitle = [NSString stringWithFormat:@"%@ — %@ (%@, APFS %@ — mount/unlock in Disk Utility)",
                                   name, stateStr, busTag, primaryDev];
            } else {
                tv.isSelectable = YES;
                NSString *desc = ver.length > 0
                    ? [NSString stringWithFormat:@"macOS %@", ver]
                    : (hasInstallData ? @"Stage 1/2 Install Data" : @"APFS Volume Group");
                if (ver.length > 0 && hasInstallData) {
                    desc = [desc stringByAppendingString:@" • Stage 1/2 Install Data"];
                }
                tv.displayTitle = [NSString stringWithFormat:@"%@ — %@ (%@, APFS %@)",
                                   name, desc, busTag, primaryDev];
                if (sysMount.length > 0) {
                    [handledMountPaths addObject:sysMount];
                }
                if (dataMount.length > 0) {
                    [handledMountPaths addObject:dataMount];
                }
            }
            [results addObject:tv];
        }

        // 1b. Standalone APFS volumes in this container
        for (id vObj in cVols) {
            if (![vObj isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            NSDictionary *vDict = (NSDictionary *)vObj;
            NSString *vdev = [self stringValueForKey:@"DeviceIdentifier" inDict:vDict];
            if (vdev.length == 0 || [handledDevices containsObject:vdev] || [bootDevices containsObject:vdev]) {
                continue;
            }
            if ([self isExcludedAPFSRole:vDict[@"Roles"]]) {
                continue;
            }
            NSDictionary *dlEntry = diskListEntryByDev[vdev];
            NSDictionary *vInfo = diskInfoByDevice[vdev];
            if ([self boolValueForKey:@"OSInternal" inDict:dlEntry defaultValue:NO] ||
                [self boolValueForKey:@"OSInternalMedia" inDict:vInfo defaultValue:NO]) {
                continue;
            }

            NSString *mp = [self stringValueForKey:@"MountPoint" inDict:dlEntry];
            if (mp.length == 0) {
                mp = [self stringValueForKey:@"MountPoint" inDict:vInfo];
            }
            if ([mp isEqualToString:bootRootPath] || [mp isEqualToString:@"/System/Volumes/Data"] ||
                [mp isEqualToString:@"/Volumes/macOS Base System"] ||
                (mp.length > 0 && [handledMountPaths containsObject:mp])) {
                continue;
            }

            BOOL locked = [self boolValueForKey:@"Locked" inDict:vDict defaultValue:NO]
                || [self boolValueForKey:@"Locked" inDict:vInfo defaultValue:NO];
            NSString *name = [self stringValueForKey:@"Name" inDict:vDict];
            if (name.length == 0) {
                name = vdev;
            }

            NSString *ver = [self macOSVersionAtMountPath:mp];
            BOOL hasInstallData = [self hasInstallDataAtMountPath:mp];
            BOOL isInstaller = [self hasInstallerAppAtMountPath:mp];

            PCDTargetVolume *tv = [[PCDTargetVolume alloc] init];
            tv.deviceIdentifier = vdev;
            tv.containerIdentifier = cref;
            tv.busProtocol = busProto;
            tv.isInternal = isInternal;
            tv.isAPFS = YES;
            tv.isLocked = locked;
            tv.isMounted = (mp.length > 0);
            tv.mountPath = mp.length > 0 ? mp : nil;
            tv.macOSVersion = ver;
            tv.hasInstallData = hasInstallData;
            tv.isInstallerMedia = isInstaller;

            if (isInstaller && ver.length == 0) {
                tv.isSelectable = NO;
                tv.displayTitle = [NSString stringWithFormat:@"%@ — macOS Installer Media (auto-captured, %@, APFS %@)",
                                   name, busTag, vdev];
            } else if (locked || mp.length == 0) {
                tv.isSelectable = NO;
                NSString *stateStr = locked ? @"Locked (FileVault)" : @"Unmounted";
                tv.displayTitle = [NSString stringWithFormat:@"%@ — %@ (%@, APFS %@ — mount/unlock in Disk Utility)",
                                   name, stateStr, busTag, vdev];
            } else {
                tv.isSelectable = YES;
                NSString *desc = @"APFS volume";
                if (ver.length > 0) {
                    desc = [NSString stringWithFormat:@"macOS %@", ver];
                    if (hasInstallData) {
                        desc = [desc stringByAppendingString:@" • Stage 1/2 Install Data"];
                    }
                } else if (hasInstallData) {
                    desc = @"Stage 1/2 Install Data";
                }
                tv.displayTitle = [NSString stringWithFormat:@"%@ — %@ (%@, APFS %@)",
                                   name, desc, busTag, vdev];
                [handledMountPaths addObject:mp];
            }
            [handledDevices addObject:vdev];
            [results addObject:tv];
        }
    }

    // 2. Non-APFS mounted partitions (HFS+ USB macOS Installers, HFS+ macOS installs, Stage 1/2 targets)
    for (id diskObj in allDisks) {
        if (![diskObj isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *diskDict = (NSDictionary *)diskObj;
        NSString *wholeId = [self stringValueForKey:@"DeviceIdentifier" inDict:diskDict];
        NSDictionary *wholeInfo = diskInfoByDevice[wholeId];
        NSString *busProto = [self stringValueForKey:@"BusProtocol" inDict:wholeInfo];
        BOOL osInternal = [self boolValueForKey:@"OSInternal" inDict:diskDict defaultValue:NO]
            || [self boolValueForKey:@"OSInternalMedia" inDict:wholeInfo defaultValue:NO];
        if ([busProto isEqualToString:@"Disk Image"] || osInternal) {
            continue;
        }
        BOOL isInternal = [self boolValueForKey:@"Internal" inDict:wholeInfo defaultValue:YES];
        NSString *busTag = [self busTagForInternal:isInternal protocol:busProto];

        NSArray *parts = [diskDict[@"Partitions"] isKindOfClass:[NSArray class]] ? (NSArray *)diskDict[@"Partitions"] : @[];
        for (id pObj in parts) {
            if (![pObj isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            NSDictionary *part = (NSDictionary *)pObj;
            NSString *pdev = [self stringValueForKey:@"DeviceIdentifier" inDict:part];
            NSString *content = [self stringValueForKey:@"Content" inDict:part];
            if (pdev.length == 0 || [handledDevices containsObject:pdev] || [bootDevices containsObject:pdev]) {
                continue;
            }
            if ([content isEqualToString:@"EFI"] || [content isEqualToString:@"Apple_APFS"] || [content isEqualToString:@"Apple_Boot"]) {
                continue;
            }
            NSString *mp = [self stringValueForKey:@"MountPoint" inDict:part];
            if (mp.length == 0 || [mp isEqualToString:bootRootPath] || [mp isEqualToString:@"/Volumes/macOS Base System"] || [handledMountPaths containsObject:mp]) {
                continue;
            }
            NSString *ver = [self macOSVersionAtMountPath:mp];
            BOOL hasInstallData = [self hasInstallDataAtMountPath:mp];
            BOOL isInstaller = [self hasInstallerAppAtMountPath:mp];
            if (ver.length == 0 && !hasInstallData && !isInstaller) {
                continue;
            }

            NSString *name = [self stringValueForKey:@"VolumeName" inDict:part];
            if (name.length == 0) {
                name = mp.lastPathComponent;
            }

            PCDTargetVolume *tv = [[PCDTargetVolume alloc] init];
            tv.deviceIdentifier = pdev;
            tv.busProtocol = busProto;
            tv.isInternal = isInternal;
            tv.isAPFS = NO;
            tv.isMounted = YES;
            tv.mountPath = mp;
            tv.macOSVersion = ver;
            tv.hasInstallData = hasInstallData;
            tv.isInstallerMedia = isInstaller;

            if (isInstaller && ver.length == 0) {
                tv.isSelectable = NO;
                tv.displayTitle = [NSString stringWithFormat:@"%@ — macOS Installer Media (auto-captured, %@, %@)",
                                   name, busTag, pdev];
            } else {
                tv.isSelectable = YES;
                NSString *desc = ver.length > 0
                    ? [NSString stringWithFormat:@"macOS %@", ver]
                    : @"Stage 1/2 Install Data";
                tv.displayTitle = [NSString stringWithFormat:@"%@ — %@ (%@, %@)",
                                   name, desc, busTag, pdev];
            }
            [handledMountPaths addObject:mp];
            [results addObject:tv];
        }
    }

    return results;
}

+ (NSArray<PCDTargetVolume *> *)discoverTargetVolumes {
    NSDictionary *diskList = [self runDiskutilPlistWithArguments:@[@"list", @"-plist"]];
    NSDictionary *apfsList = [self runDiskutilPlistWithArguments:@[@"apfs", @"list", @"-plist"]];
    NSDictionary *volGroups = [self runDiskutilPlistWithArguments:@[@"apfs", @"listVolumeGroups", @"-plist"]];

    NSMutableSet<NSString *> *devsToQuery = [NSMutableSet set];
    NSArray *allDisks = [diskList[@"AllDisksAndPartitions"] isKindOfClass:[NSArray class]]
        ? (NSArray *)diskList[@"AllDisksAndPartitions"] : @[];
    for (id dObj in allDisks) {
        if (![dObj isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *wholeId = [self stringValueForKey:@"DeviceIdentifier" inDict:(NSDictionary *)dObj];
        if (wholeId.length > 0) {
            [devsToQuery addObject:wholeId];
        }
    }

    NSArray *apfsContainers = [apfsList[@"Containers"] isKindOfClass:[NSArray class]] ? (NSArray *)apfsList[@"Containers"] : @[];
    for (id cObj in apfsContainers) {
        if (![cObj isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *cDict = (NSDictionary *)cObj;
        NSString *cref = [self stringValueForKey:@"ContainerReference" inDict:cDict];
        NSString *phys = [self stringValueForKey:@"DesignatedPhysicalStore" inDict:cDict];
        if (cref.length > 0) {
            [devsToQuery addObject:cref];
        }
        if (phys.length > 0) {
            [devsToQuery addObject:phys];
        }
        NSArray *cVols = [cDict[@"Volumes"] isKindOfClass:[NSArray class]] ? (NSArray *)cDict[@"Volumes"] : @[];
        for (id vObj in cVols) {
            if (![vObj isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            if ([self isExcludedAPFSRole:((NSDictionary *)vObj)[@"Roles"]]) {
                continue;
            }
            NSString *vdev = [self stringValueForKey:@"DeviceIdentifier" inDict:(NSDictionary *)vObj];
            if (vdev.length > 0) {
                [devsToQuery addObject:vdev];
            }
        }
    }

    NSMutableDictionary<NSString *, NSDictionary *> *infoByDev = [NSMutableDictionary dictionary];
    for (NSString *dev in devsToQuery) {
        NSDictionary *info = [self runDiskutilPlistWithArguments:@[@"info", @"-plist", dev]];
        if (info) {
            infoByDev[dev] = info;
        }
    }

    return [self parseTargetVolumesFromDiskListPlist:diskList
                                       apfsListPlist:apfsList
                                   volumeGroupsPlist:volGroups
                                    diskInfoByDevice:infoByDev
                                        bootRootPath:@"/"];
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
        @"health_window": @"HEALTH_WINDOW",
        @"health_out": @"HEALTH_OUT",
    };
    NSDictionary<NSString *, NSString *> *boolMap = @{
        @"no_unified_log": @"NO_UNIFIED_LOG",
        @"no_sudo": @"NO_SUDO",
        @"sudo": @"SUDO",
        @"no_reveal": @"NO_REVEAL",
        @"no_split": @"NO_SPLIT",
        @"redact_identifiers": @"REDACT_IDENTIFIERS",
        @"health_audit": @"HEALTH_AUDIT",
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
    [fh closeFile];

    if (chunk.length == 0) {
        return 0;
    }

    // Only consume up to the last newline so partial writes never split a line in half.
    const unsigned char *bytes = (const unsigned char *)chunk.bytes;
    NSUInteger consumeLen = 0;
    for (NSUInteger i = chunk.length; i > 0; i--) {
        if (bytes[i - 1] == '\n' || bytes[i - 1] == '\r') {
            consumeLen = i;
            break;
        }
    }
    if (consumeLen == 0) {
        return 0;
    }
    *offset += (unsigned long long)consumeLen;

    NSData *completeChunk = [chunk subdataWithRange:NSMakeRange(0, consumeLen)];
    NSString *text = [[NSString alloc] initWithData:completeChunk encoding:NSUTF8StringEncoding];
    if (!text) {
        text = [[NSString alloc] initWithData:completeChunk encoding:NSISOLatin1StringEncoding] ?: @"";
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

        NSCharacterSet *invalidChars = [[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"] invertedSet];
        NSString *volTag = [[volName componentsSeparatedByCharactersInSet:invalidChars] componentsJoinedByString:@"_"];
        if (volTag.length == 0) {
            volTag = @"efi";
        }

        NSArray<NSString *> *searchDirs = @[
            volPath,
            [volPath stringByAppendingPathComponent:@"EFI"],
            ocDir,
        ];
        for (NSString *searchDir in searchDirs) {
            NSArray<NSString *> *volFiles = [fm contentsOfDirectoryAtPath:searchDir error:nil];
            if (!volFiles) {
                continue;
            }
            for (NSString *fname in [volFiles sortedArrayUsingSelector:@selector(compare:)]) {
                BOOL matches = ([fname hasPrefix:@"opencore-"] || [fname hasPrefix:@"Lilu_"]) && [fname hasSuffix:@".txt"];
                if (!matches) {
                    continue;
                }
                NSString *src = [searchDir stringByAppendingPathComponent:fname];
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
        optDict[@"no_split"] = @(options.singleArchive);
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

- (void)runHealthAuditWithWindow:(NSString *)window
                 outputDirectory:(nullable NSString *)outputDirectory
                          onLine:(nullable PCDOutputLineHandler)onLine
                      completion:(PCDCompletionHandler)completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        PCDDiagnosticsResult *result = [[PCDDiagnosticsResult alloc] init];
        NSMutableArray<NSString *> *lines = [NSMutableArray array];

        NSString *script = [PCDDiagnosticsRunner findCollectorScript];
        if (!script) {
            result.exitCode = 1;
            result.errorMessage = @"Bundled collector script (Collect-PatchCraft-Diagnostics.command) was not found.";
            completion(result);
            return;
        }

        NSString *cleanWindow = [[PCDDiagnosticsRunner healthAuditWindows] containsObject:window] ? window : @"24h";
        NSString *destDir = outputDirectory.length > 0 ? outputDirectory : [PCDDiagnosticsRunner healthAuditsDirectory];
        [[NSFileManager defaultManager] createDirectoryAtPath:destDir withIntermediateDirectories:YES attributes:nil error:nil];

        NSString *progressPath = nil;
        NSString *tmpDir = nil;
        NSError *optErr = nil;
        NSString *optPath = [PCDDiagnosticsRunner writeOptions:@{
            @"health_audit": @YES,
            @"health_window": cleanWindow,
            @"out": destDir,
            @"no_reveal": @YES,
            @"caller_user": NSUserName() ?: @"",
            @"caller_home": NSHomeDirectory() ?: @"",
        }
                                               progressLogPath:&progressPath
                                                    tempDirOut:&tmpDir
                                                         error:&optErr];
        if (!optPath) {
            result.exitCode = 1;
            result.errorMessage = optErr.localizedDescription ?: @"Could not create temporary options file.";
            completion(result);
            return;
        }

        @try {
            result.exitCode = [self runUnprivilegedScript:script optionsPath:optPath outputLines:lines onLine:onLine];
            NSMutableArray<NSString *> *paths = [NSMutableArray array];
            NSFileManager *fm = [NSFileManager defaultManager];
            for (NSString *line in lines) {
                if ([line hasPrefix:@"OUTPUT_HEALTH_JSON: "]) {
                    NSString *p = [[line substringFromIndex:[@"OUTPUT_HEALTH_JSON: " length]] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                    if (p.length > 0 && [fm fileExistsAtPath:p] && ![paths containsObject:p]) {
                        [paths addObject:p];
                    }
                }
            }
            result.bundlePaths = paths;
            result.outputLines = lines;
            if (result.exitCode != 0 && result.errorMessage.length == 0) {
                result.errorMessage = [NSString stringWithFormat:@"Health audit exited with status %d.", result.exitCode];
            }
        } @finally {
            if (tmpDir.length > 0) {
                [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
            }
        }

        completion(result);
    });
}

@end
