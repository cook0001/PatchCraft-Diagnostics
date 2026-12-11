#import <Foundation/Foundation.h>

static NSString * const kPCDDefaultUploadEndpoint = @"https://logs.patchcraft.dev";
static NSString * const kPCDDefaultRecipientKeyID = @"pc-log-2026-01";
static NSString * const kPCDUploadClientName = @"patchcraft-diagnostics-app";
static NSString * const kPCDUploadClientVersion = @"1.3.0";

static NSString * const kPCDUploadEnvEndpoint = @"PATCHCRAFT_UPLOAD_ENDPOINT";
static NSString * const kPCDUploadEnvPubKeyPath = @"PATCHCRAFT_UPLOAD_PUBKEY";
static NSString * const kPCDUploadEnvKeyID = @"PATCHCRAFT_UPLOAD_KEY_ID";

static NSString * const kPCDDeepLinkScheme = @"patchcraft-diag";
static NSString * const kPCDDeepLinkHostSendLogs = @"send-logs";

static const unsigned long long kPCDDefaultChunkSizeBytes = 16ULL * 1024ULL * 1024ULL;
static const unsigned long long kPCDDefaultMaxUploadBytes = 262144000ULL;
static const NSInteger kPCDDefaultRetentionDays = 14;
