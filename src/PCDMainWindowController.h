#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

@interface PCDMainWindowController : NSWindowController
- (instancetype)init;
- (void)triggerCollectDiagnostics:(nullable id)sender;
- (void)triggerPullOpenCoreLogs:(nullable id)sender;
- (void)triggerExportRecoveryScript:(nullable id)sender;
@end

NS_ASSUME_NONNULL_END
