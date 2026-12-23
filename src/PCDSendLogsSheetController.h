// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

#import <Cocoa/Cocoa.h>
#import "PCDDiagnosticsRunner.h"
#import "PCDUploadClient.h"

NS_ASSUME_NONNULL_BEGIN

typedef void (^PCDSendLogsCollectHandler)(void (^done)(PCDDiagnosticsResult *result));
typedef void (^PCDSendLogsSessionChangedHandler)(PCDDeviceAuthSession * _Nullable session);

@interface PCDSendLogsSheetController : NSWindowController

@property (nonatomic, assign, readonly) BOOL isWorking;
@property (nonatomic, copy, nullable) PCDSendLogsCollectHandler collectSingleArchiveHandler;
@property (nonatomic, copy, nullable) PCDSendLogsSessionChangedHandler onAuthSessionChanged;
@property (nonatomic, copy, nullable) void (^onOutputLogLine)(NSString *line);

- (instancetype)initWithBundlePaths:(NSArray<NSString *> *)bundlePaths
             currentOptionsSnapshot:(PCDDiagnosticsOptions *)optionsSnapshot
                    existingSession:(nullable PCDDeviceAuthSession *)existingSession
                    prefilledTarget:(nullable PCDUploadTarget *)prefilledTarget;

- (void)beginSheetModalForWindow:(NSWindow *)parentWindow completion:(nullable void (^)(void))completion;

@end

NS_ASSUME_NONNULL_END
