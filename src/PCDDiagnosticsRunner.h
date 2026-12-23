// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface PCDDiagnosticsOptions : NSObject
@property (nonatomic, copy) NSString *stage;
@property (nonatomic, copy) NSString *note;
@property (nonatomic, copy) NSString *outputDirectory;
@property (nonatomic, copy, nullable) NSString *targetVolume;
@property (nonatomic, copy) NSArray<NSString *> *attachments;
@property (nonatomic, assign) BOOL elevate;
@property (nonatomic, assign) BOOL skipUnifiedLog;
@property (nonatomic, assign) BOOL singleArchive;
@property (nonatomic, assign) BOOL redactIdentifiers;
@end

@interface PCDDiagnosticsResult : NSObject
@property (nonatomic, assign) int exitCode;
@property (nonatomic, copy) NSArray<NSString *> *bundlePaths;
@property (nonatomic, copy) NSArray<NSString *> *outputLines;
@property (nonatomic, assign) BOOL elevated;
@property (nonatomic, assign) BOOL fellBackUnprivileged;
@property (nonatomic, copy) NSString *errorMessage;
@property (nonatomic, readonly) BOOL succeeded;
@end

@interface PCDLogLocation : NSObject
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, assign) BOOL exists;
@end

@interface PCDTargetVolume : NSObject
@property (nonatomic, copy) NSString *displayTitle;
@property (nonatomic, copy, nullable) NSString *mountPath;
@property (nonatomic, copy, nullable) NSString *pairedDataMountPath;
@property (nonatomic, copy) NSString *deviceIdentifier;
@property (nonatomic, copy) NSString *containerIdentifier;
@property (nonatomic, copy) NSString *volumeGroupUUID;
@property (nonatomic, copy) NSString *busProtocol;
@property (nonatomic, copy) NSString *macOSVersion;
@property (nonatomic, assign) BOOL isInternal;
@property (nonatomic, assign) BOOL isAPFS;
@property (nonatomic, assign) BOOL isMounted;
@property (nonatomic, assign) BOOL isLocked;
@property (nonatomic, assign) BOOL isCurrentBoot;
@property (nonatomic, assign) BOOL isSelectable;
@property (nonatomic, assign) BOOL hasInstallData;
@property (nonatomic, assign) BOOL isInstallerMedia;
@end

typedef void (^PCDOutputLineHandler)(NSString *line);
typedef void (^PCDCompletionHandler)(PCDDiagnosticsResult *result);

@interface PCDDiagnosticsRunner : NSObject

+ (NSArray<NSString *> *)diagnosticStages;
+ (NSArray<NSString *> *)healthAuditWindows;
+ (NSString *)hostSummaryLine;
+ (NSString *)defaultOutputDirectory;
+ (NSString *)openCoreLogsDirectory;
+ (NSString *)healthAuditsDirectory;
+ (NSString *)healthSchedulePlistPath;
+ (BOOL)isWeeklyHealthScheduleInstalled;
+ (NSDictionary<NSString *, id> *)buildWeeklyHealthSchedulePlistForScriptPath:(NSString *)scriptPath
                                                              outputDirectory:(NSString *)outputDir;
+ (BOOL)installWeeklyHealthScheduleWithError:(NSError * _Nullable * _Nullable)error;
+ (BOOL)uninstallWeeklyHealthScheduleWithError:(NSError * _Nullable * _Nullable)error;
+ (nullable NSString *)findCollectorScript;
+ (NSArray<PCDLogLocation *> *)discoverPatcherLogDirectories;
+ (NSArray<PCDTargetVolume *> *)discoverTargetVolumes;
+ (NSArray<PCDTargetVolume *> *)parseTargetVolumesFromDiskListPlist:(nullable NSDictionary *)diskList
                                                      apfsListPlist:(nullable NSDictionary *)apfsList
                                                  volumeGroupsPlist:(nullable NSDictionary *)volGroups
                                                   diskInfoByDevice:(NSDictionary<NSString *, NSDictionary *> *)diskInfoByDevice
                                                       bootRootPath:(NSString *)bootRootPath;

+ (NSString *)sanitizeOptionValue:(NSString *)value;
+ (NSString *)escapeForAppleScript:(NSString *)value;
+ (BOOL)isElevationCancelledOutput:(NSString *)output exitCode:(int)exitCode;

+ (nullable NSString *)writeOptions:(NSDictionary<NSString *, id> *)options
                    progressLogPath:(NSString * _Nullable * _Nullable)progressLogOut
                         tempDirOut:(NSString * _Nullable * _Nullable)tempDirOut
                              error:(NSError * _Nullable * _Nullable)error;

+ (NSUInteger)drainProgressFileAtPath:(NSString *)path
                               offset:(unsigned long long *)offset
                          emittedSeen:(NSMutableSet<NSString *> *)seen
                          outputLines:(NSMutableArray<NSString *> *)lines
                               onLine:(nullable PCDOutputLineHandler)onLine;

+ (NSArray<NSString *> *)syncMountedOpenCoreLogsFromVolumesRoot:(NSString *)volumesRoot
                                                  destinationDir:(NSString *)destDir;

+ (nullable NSString *)exportStandaloneScriptToDirectory:(NSString *)destDir
                                                   error:(NSError * _Nullable * _Nullable)error;

- (void)runDiagnosticsWithOptions:(PCDDiagnosticsOptions *)options
                           onLine:(nullable PCDOutputLineHandler)onLine
                       completion:(PCDCompletionHandler)completion;

- (void)pullOpenCoreBootLogsWithElevation:(BOOL)elevate
                                   onLine:(nullable PCDOutputLineHandler)onLine
                               completion:(PCDCompletionHandler)completion;

- (void)runHealthAuditWithWindow:(NSString *)window
                 outputDirectory:(nullable NSString *)outputDirectory
                          onLine:(nullable PCDOutputLineHandler)onLine
                      completion:(PCDCompletionHandler)completion;

@end

NS_ASSUME_NONNULL_END
