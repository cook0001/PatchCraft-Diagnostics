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

typedef void (^PCDOutputLineHandler)(NSString *line);
typedef void (^PCDCompletionHandler)(PCDDiagnosticsResult *result);

@interface PCDDiagnosticsRunner : NSObject

+ (NSArray<NSString *> *)diagnosticStages;
+ (NSString *)hostSummaryLine;
+ (NSString *)defaultOutputDirectory;
+ (NSString *)openCoreLogsDirectory;
+ (nullable NSString *)findCollectorScript;
+ (NSArray<PCDLogLocation *> *)discoverPatcherLogDirectories;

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

@end

NS_ASSUME_NONNULL_END
