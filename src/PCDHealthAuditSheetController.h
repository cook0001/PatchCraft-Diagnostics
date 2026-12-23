// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

#import <Cocoa/Cocoa.h>
#import "PCDDiagnosticsRunner.h"
#import "PCDUploadClient.h"

NS_ASSUME_NONNULL_BEGIN

@interface PCDHealthAuditSheetController : NSWindowController

@property (nonatomic, assign, readonly) BOOL isWorking;
@property (nonatomic, copy, nullable) void (^onAuthSessionChanged)(PCDDeviceAuthSession * _Nullable session);
@property (nonatomic, copy, nullable) void (^onOutputLogLine)(NSString *line);

- (instancetype)initWithRunner:(PCDDiagnosticsRunner *)runner
               existingSession:(nullable PCDDeviceAuthSession *)existingSession
                 prefilledRepo:(nullable NSString *)prefilledRepo;

- (void)beginSheetModalForWindow:(NSWindow *)parentWindow completion:(nullable void (^)(void))completion;

@end

NS_ASSUME_NONNULL_END
