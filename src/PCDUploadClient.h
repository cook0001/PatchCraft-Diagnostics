// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSErrorDomain const PCDUploadErrorDomain;

typedef NS_ENUM(NSInteger, PCDUploadTargetType) {
    PCDUploadTargetTypeGitHubIssue = 0,
    PCDUploadTargetTypeUploadCode = 1,
    PCDUploadTargetTypeHealthAudit = 2,
};

@interface PCDUploadTarget : NSObject
@property (nonatomic, assign) PCDUploadTargetType type;
@property (nonatomic, copy) NSString *repo;
@property (nonatomic, assign) NSInteger issueNumber;
@property (nonatomic, copy) NSString *uploadCode;

+ (BOOL)isValidRepoSlug:(NSString *)repo;
+ (BOOL)isValidUploadCode:(NSString *)code;
+ (nullable PCDUploadTarget *)gitHubTargetWithRepo:(NSString *)repo issueNumber:(NSInteger)issueNumber error:(NSError * _Nullable * _Nullable)error;
+ (nullable PCDUploadTarget *)uploadCodeTargetWithCode:(NSString *)code error:(NSError * _Nullable * _Nullable)error;
+ (PCDUploadTarget *)healthAuditTarget;
+ (nullable PCDUploadTarget *)healthAuditTargetWithRepo:(nullable NSString *)repo error:(NSError * _Nullable * _Nullable)error;
+ (nullable PCDUploadTarget *)parseGitHubIssueInput:(NSString *)input error:(NSError * _Nullable * _Nullable)error;
+ (nullable PCDUploadTarget *)parseDeepLinkURL:(NSURL *)url error:(NSError * _Nullable * _Nullable)error;
@end

@interface PCDUploadRepoInfo : NSObject
@property (nonatomic, copy) NSString *repo;
@property (nonatomic, assign) BOOL requiresNeedsLogsLabel;
@end

@interface PCDUploadServerInfo : NSObject
@property (nonatomic, assign) NSInteger apiVersion;
@property (nonatomic, assign) unsigned long long chunkSizeBytes;
@property (nonatomic, assign) unsigned long long maxUploadBytes;
@property (nonatomic, assign) NSInteger retentionDays;
@property (nonatomic, copy) NSArray<NSString *> *acceptedKeyIDs;
@property (nonatomic, copy) NSArray<PCDUploadRepoInfo *> *repos;
@property (nonatomic, assign) BOOL healthAuditEnabled;
@property (nonatomic, assign) unsigned long long healthAuditMaxBytes;
@property (nonatomic, assign) NSInteger healthAuditWeeklyUploads;
@property (nonatomic, assign) NSInteger healthAuditRetentionDays;
@end

@interface PCDDeviceAuthChallenge : NSObject
@property (nonatomic, copy) NSString *deviceSessionID;
@property (nonatomic, copy) NSString *userCode;
@property (nonatomic, copy) NSString *verificationURI;
@property (nonatomic, assign) NSInteger expiresIn;
@property (nonatomic, assign) NSInteger interval;
@end

@interface PCDDeviceAuthSession : NSObject
@property (nonatomic, copy) NSString *uploadToken;
@property (nonatomic, copy) NSString *githubLogin;
@property (nonatomic, strong) NSDate *expiresAt;
@property (nonatomic, readonly) BOOL isExpired;
@end

@interface PCDUploadMetadata : NSObject
@property (nonatomic, copy) NSString *stage;
@property (nonatomic, copy) NSString *macModel;
@property (nonatomic, assign) BOOL redactedIdentifiers;
@property (nonatomic, copy) NSString *contentType;
@property (nonatomic, copy) NSString *keyID;
@end

@interface PCDUploadCompletion : NSObject
@property (nonatomic, copy) NSString *referenceID;
@property (nonatomic, assign) unsigned long long bytesStored;
@property (nonatomic, copy) NSString *sha256Hex;
@property (nonatomic, copy) NSString *expiresAt;
@property (nonatomic, assign) BOOL githubCommentPosted;
@property (nonatomic, copy) NSString *githubCommentURL;
@property (nonatomic, copy) NSString *githubCommentError;
@end

typedef void (^PCDUploadProgressHandler)(NSUInteger chunkIndex, NSUInteger totalChunks, double fraction, NSString *statusText);

@interface PCDUploadClient : NSObject

@property (nonatomic, strong, readonly) NSURL *endpointURL;

+ (BOOL)isAllowedEndpointURL:(NSURL *)url;
+ (nullable NSURL *)resolveEndpointURLWithError:(NSError * _Nullable * _Nullable)error;
+ (NSString *)resolveRecipientKeyID;
+ (nullable NSString *)resolveRecipientPublicKeyPEMWithError:(NSError * _Nullable * _Nullable)error;
+ (NSString *)hardwareModelIdentifier;

+ (nullable NSString *)consolidateBundlePaths:(NSArray<NSString *> *)bundlePaths
                            intoTempDirectory:(NSString *)tempDir
                                        error:(NSError * _Nullable * _Nullable)error;

+ (nullable NSNumber *)inspectIdentifiersRedactedInZipAtPath:(NSString *)zipPath;

- (nullable instancetype)initWithEndpointURL:(NSURL *)endpointURL error:(NSError * _Nullable * _Nullable)error;

- (void)fetchServerInfoWithCompletion:(void (^)(PCDUploadServerInfo * _Nullable info, NSError * _Nullable error))completion;

- (void)startDeviceAuthWithCompletion:(void (^)(PCDDeviceAuthChallenge * _Nullable challenge, NSError * _Nullable error))completion;

- (void)pollDeviceAuthSessionID:(NSString *)deviceSessionID
                     completion:(void (^)(NSString * _Nullable status, PCDDeviceAuthSession * _Nullable session, NSError * _Nullable error))completion;

- (void)uploadEncryptedFileAtPath:(NSString *)pcencPath
                 originalFilename:(NSString *)filename
                       totalBytes:(unsigned long long)totalBytes
                        sha256Hex:(NSString *)sha256Hex
                           target:(PCDUploadTarget *)target
                      authSession:(nullable PCDDeviceAuthSession *)session
                         metadata:(PCDUploadMetadata *)metadata
                       cancelFlag:(nullable const volatile BOOL *)cancelFlag
                         progress:(nullable PCDUploadProgressHandler)progress
                       completion:(void (^)(PCDUploadCompletion * _Nullable result, NSError * _Nullable error))completion;

- (void)invalidate;

@end

NS_ASSUME_NONNULL_END
