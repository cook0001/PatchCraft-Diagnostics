// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

@interface PCDMainWindowController : NSWindowController
@property (nonatomic, assign, readonly) BOOL isBusy;
- (instancetype)init;
- (void)triggerCollectDiagnostics:(nullable id)sender;
- (void)triggerSendPrivateLogs:(nullable id)sender;
- (void)triggerHealthAudit:(nullable id)sender;
- (void)triggerPullOpenCoreLogs:(nullable id)sender;
- (void)triggerExportRecoveryScript:(nullable id)sender;
- (void)onRefreshVolumes:(nullable id)sender;
- (void)handleDeepLinkURL:(NSURL *)url;
@end

NS_ASSUME_NONNULL_END
