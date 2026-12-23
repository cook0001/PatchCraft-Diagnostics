// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

#import <Foundation/Foundation.h>
#import <Security/Security.h>

NS_ASSUME_NONNULL_BEGIN

extern NSErrorDomain const PCDEnvelopeErrorDomain;

@interface PCDEnvelopeEncryptionResult : NSObject
@property (nonatomic, copy) NSString *outputPath;
@property (nonatomic, copy) NSString *keyID;
@property (nonatomic, copy) NSString *contentType;
@property (nonatomic, assign) unsigned long long plaintextBytes;
@property (nonatomic, assign) unsigned long long envelopeBytes;
@property (nonatomic, copy) NSString *envelopeSHA256Hex;
@end

@interface PCDEnvelopeEncryptor : NSObject

+ (BOOL)isValidKeyID:(NSString *)keyID;
+ (nullable NSString *)bundledRecipientPublicKeyPath;
+ (nullable NSString *)loadPublicKeyPEMFromPath:(NSString *)path error:(NSError * _Nullable * _Nullable)error;
+ (nullable SecKeyRef)createPublicKeyFromPEM:(NSString *)pem error:(NSError * _Nullable * _Nullable)error CF_RETURNS_RETAINED;

+ (nullable PCDEnvelopeEncryptionResult *)encryptFileAtPath:(NSString *)inputPath
                                                 outputPath:(NSString *)outputPath
                                               publicKeyPEM:(NSString *)publicKeyPEM
                                                      keyID:(NSString *)keyID
                                                contentType:(NSString *)contentType
                                                 cancelFlag:(nullable const volatile BOOL *)cancelFlag
                                                   progress:(nullable void (^)(double fraction))progress
                                                      error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
