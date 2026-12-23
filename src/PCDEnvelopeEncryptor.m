// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

#import "PCDEnvelopeEncryptor.h"

#import <CommonCrypto/CommonCryptor.h>
#import <CommonCrypto/CommonDigest.h>
#import <CommonCrypto/CommonHMAC.h>

#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

NSErrorDomain const PCDEnvelopeErrorDomain = @"dev.patchcraft.diagnostics.envelope";

static const uint8_t kPCDMagic[8] = {'P', 'C', 'E', 'N', 'C', '0', '1', '\0'};
static const uint16_t kPCDEnvelopeVersion = 1;
static const uint16_t kPCDCipherSuiteV1 = 1;
static const size_t kPCDStreamChunkSize = 65536;

@implementation PCDEnvelopeEncryptionResult
@end

@implementation PCDEnvelopeEncryptor

+ (NSError *)errorWithCode:(NSInteger)code message:(NSString *)message {
    return [NSError errorWithDomain:PCDEnvelopeErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"Encryption failed."}];
}

+ (BOOL)isValidKeyID:(NSString *)keyID {
    if (keyID.length < 1 || keyID.length > 64) {
        return NO;
    }
    if ([keyID isEqualToString:@"."] || [keyID isEqualToString:@".."]) {
        return NO;
    }
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"];
    return [keyID rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}

+ (nullable NSString *)bundledRecipientPublicKeyPath {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    NSString *resPath = NSBundle.mainBundle.resourcePath;
    if (resPath.length > 0) {
        [candidates addObject:[resPath stringByAppendingPathComponent:@"upload_recipient_pub.pem"]];
        [candidates addObject:[resPath stringByAppendingPathComponent:@"resources/upload_recipient_pub.pem"]];
    }
    NSString *execPath = NSBundle.mainBundle.executablePath;
    if (execPath.length > 0) {
        NSString *dir = execPath.stringByDeletingLastPathComponent;
        for (int i = 0; i < 4; i++) {
            [candidates addObject:[dir stringByAppendingPathComponent:@"resources/upload_recipient_pub.pem"]];
            dir = dir.stringByDeletingLastPathComponent;
        }
    }
    NSString *cwd = [[NSFileManager defaultManager] currentDirectoryPath];
    if (cwd.length > 0) {
        [candidates addObject:[cwd stringByAppendingPathComponent:@"resources/upload_recipient_pub.pem"]];
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *cand in candidates) {
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:cand isDirectory:&isDir] && !isDir) {
            return cand.stringByStandardizingPath;
        }
    }
    return nil;
}

+ (nullable NSString *)loadPublicKeyPEMFromPath:(NSString *)path error:(NSError **)error {
    if (path.length == 0) {
        if (error) {
            *error = [self errorWithCode:1 message:@"Recipient public key path is empty."];
        }
        return nil;
    }
    NSError *readErr = nil;
    NSString *raw = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&readErr];
    if (!raw) {
        if (error) {
            *error = [self errorWithCode:2
                                 message:[NSString stringWithFormat:@"Could not read recipient public key at %@: %@", path, readErr.localizedDescription ?: @"read error"]];
        }
        return nil;
    }

    NSRange beginRange = [raw rangeOfString:@"-----BEGIN PUBLIC KEY-----"];
    NSRange endRange = [raw rangeOfString:@"-----END PUBLIC KEY-----"];
    if (beginRange.location == NSNotFound || endRange.location == NSNotFound || endRange.location <= beginRange.location) {
        if (error) {
            *error = [self errorWithCode:3
                                 message:@"Recipient public key is not configured in this build (expected an RSA SPKI PEM block). Configure resources/upload_recipient_pub.pem or set PATCHCRAFT_UPLOAD_PUBKEY for testing."];
        }
        return nil;
    }

    NSUInteger endIdx = endRange.location + endRange.length;
    NSString *pemBlock = [[raw substringWithRange:NSMakeRange(beginRange.location, endIdx - beginRange.location)] stringByAppendingString:@"\n"];
    return pemBlock;
}

+ (nullable SecKeyRef)createPublicKeyFromPEM:(NSString *)pem error:(NSError **)error {
    NSData *pemData = [pem dataUsingEncoding:NSUTF8StringEncoding];
    if (pemData.length == 0) {
        if (error) {
            *error = [self errorWithCode:4 message:@"Public key PEM is empty."];
        }
        return nil;
    }

    SecExternalFormat format = kSecFormatOpenSSL;
    SecExternalItemType itemType = kSecItemTypePublicKey;
    CFArrayRef items = NULL;
    OSStatus status = SecItemImport((__bridge CFDataRef)pemData,
                                    NULL,
                                    &format,
                                    &itemType,
                                    0,
                                    NULL,
                                    NULL,
                                    &items);
    if (status != errSecSuccess || items == NULL || CFArrayGetCount(items) == 0) {
        if (items) {
            CFRelease(items);
        }
        if (error) {
            *error = [self errorWithCode:5
                                 message:[NSString stringWithFormat:@"Failed to import RSA SPKI public key (OSStatus %d).", (int)status]];
        }
        return nil;
    }

    SecKeyRef pubKey = (SecKeyRef)CFArrayGetValueAtIndex(items, 0);
    if (pubKey == NULL || CFGetTypeID(pubKey) != SecKeyGetTypeID()) {
        CFRelease(items);
        if (error) {
            *error = [self errorWithCode:6 message:@"Imported PEM object is not a valid SecKey."];
        }
        return nil;
    }

    CFRetain(pubKey);
    CFRelease(items);

    if (!SecKeyIsAlgorithmSupported(pubKey, kSecKeyOperationTypeEncrypt, kSecKeyAlgorithmRSAEncryptionOAEPSHA256)) {
        CFRelease(pubKey);
        if (error) {
            *error = [self errorWithCode:7 message:@"Recipient public key does not support RSA-OAEP-SHA256."];
        }
        return nil;
    }
    return pubKey;
}

static BOOL writeAllFD(int fd, const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t remaining = len;
    while (remaining > 0) {
        ssize_t n = write(fd, p, remaining);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return NO;
        }
        p += (size_t)n;
        remaining -= (size_t)n;
    }
    return YES;
}

static void appendUInt16BE(NSMutableData *data, uint16_t value) {
    uint8_t bytes[2];
    bytes[0] = (uint8_t)((value >> 8) & 0xFF);
    bytes[1] = (uint8_t)(value & 0xFF);
    [data appendBytes:bytes length:2];
}

static NSString *hexStringFromBytes(const uint8_t *bytes, size_t len) {
    static const char hexChars[] = "0123456789abcdef";
    char *out = malloc(len * 2 + 1);
    if (!out) {
        return @"";
    }
    for (size_t i = 0; i < len; i++) {
        out[i * 2] = hexChars[(bytes[i] >> 4) & 0x0F];
        out[i * 2 + 1] = hexChars[bytes[i] & 0x0F];
    }
    out[len * 2] = '\0';
    NSString *str = [[NSString alloc] initWithBytesNoCopy:out length:len * 2 encoding:NSASCIIStringEncoding freeWhenDone:YES];
    return str ?: @"";
}

+ (nullable PCDEnvelopeEncryptionResult *)encryptFileAtPath:(NSString *)inputPath
                                                 outputPath:(NSString *)outputPath
                                               publicKeyPEM:(NSString *)publicKeyPEM
                                                      keyID:(NSString *)keyID
                                                contentType:(NSString *)contentType
                                                 cancelFlag:(nullable const volatile BOOL *)cancelFlag
                                                   progress:(nullable void (^)(double fraction))progress
                                                      error:(NSError **)error {
    if (![self isValidKeyID:keyID]) {
        if (error) {
            *error = [self errorWithCode:10 message:@"Invalid recipient key_id."];
        }
        return nil;
    }
    NSString *ct = contentType.length > 0 ? contentType : @"application/zip";
    NSData *keyIDData = [keyID dataUsingEncoding:NSASCIIStringEncoding];
    NSData *ctData = [ct dataUsingEncoding:NSASCIIStringEncoding];
    if (keyIDData.length == 0 || keyIDData.length > 64 || ctData.length == 0 || ctData.length > 64) {
        if (error) {
            *error = [self errorWithCode:11 message:@"Invalid key_id or content_type encoding/length."];
        }
        return nil;
    }

    struct stat inSt;
    if (stat(inputPath.fileSystemRepresentation, &inSt) != 0 || !S_ISREG(inSt.st_mode)) {
        if (error) {
            *error = [self errorWithCode:12 message:[NSString stringWithFormat:@"Input file not readable: %@", inputPath]];
        }
        return nil;
    }
    unsigned long long plaintextSize = (unsigned long long)inSt.st_size;

    SecKeyRef pubKey = [self createPublicKeyFromPEM:publicKeyPEM error:error];
    if (!pubKey) {
        return nil;
    }

    uint8_t keyBlob[64];
    uint8_t iv[16];
    memset(keyBlob, 0, sizeof(keyBlob));
    memset(iv, 0, sizeof(iv));

    int r1 = SecRandomCopyBytes(kSecRandomDefault, sizeof(keyBlob), keyBlob);
    int r2 = SecRandomCopyBytes(kSecRandomDefault, sizeof(iv), iv);
    if (r1 != errSecSuccess || r2 != errSecSuccess) {
        CFRelease(pubKey);
        memset_s(keyBlob, sizeof(keyBlob), 0, sizeof(keyBlob));
        memset_s(iv, sizeof(iv), 0, sizeof(iv));
        if (error) {
            *error = [self errorWithCode:13 message:@"Failed to generate random encryption keys."];
        }
        return nil;
    }

    NSData *keyBlobData = [NSData dataWithBytes:keyBlob length:sizeof(keyBlob)];
    CFErrorRef cfErr = NULL;
    NSData *wrappedKey = (__bridge_transfer NSData *)SecKeyCreateEncryptedData(
        pubKey,
        kSecKeyAlgorithmRSAEncryptionOAEPSHA256,
        (__bridge CFDataRef)keyBlobData,
        &cfErr);
    CFRelease(pubKey);

    if (!wrappedKey || wrappedKey.length < 256 || wrappedKey.length > 1024) {
        NSString *msg = cfErr ? [(__bridge NSError *)cfErr localizedDescription] : @"RSA-OAEP-SHA256 key wrap failed.";
        if (cfErr) {
            CFRelease(cfErr);
        }
        memset_s(keyBlob, sizeof(keyBlob), 0, sizeof(keyBlob));
        memset_s(iv, sizeof(iv), 0, sizeof(iv));
        if (error) {
            *error = [self errorWithCode:14 message:msg];
        }
        return nil;
    }

    NSMutableData *header = [NSMutableData dataWithCapacity:64 + keyIDData.length + ctData.length + wrappedKey.length];
    [header appendBytes:kPCDMagic length:sizeof(kPCDMagic)];
    appendUInt16BE(header, kPCDEnvelopeVersion);
    appendUInt16BE(header, kPCDCipherSuiteV1);
    appendUInt16BE(header, (uint16_t)keyIDData.length);
    [header appendData:keyIDData];
    appendUInt16BE(header, (uint16_t)ctData.length);
    [header appendData:ctData];
    appendUInt16BE(header, (uint16_t)wrappedKey.length);
    [header appendData:wrappedKey];
    [header appendBytes:iv length:sizeof(iv)];

    int inFD = open(inputPath.fileSystemRepresentation, O_RDONLY);
    if (inFD < 0) {
        memset_s(keyBlob, sizeof(keyBlob), 0, sizeof(keyBlob));
        memset_s(iv, sizeof(iv), 0, sizeof(iv));
        if (error) {
            *error = [self errorWithCode:15 message:[NSString stringWithFormat:@"Failed to open input file: %s", strerror(errno)]];
        }
        return nil;
    }

    int outFD = open(outputPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (outFD < 0) {
        close(inFD);
        memset_s(keyBlob, sizeof(keyBlob), 0, sizeof(keyBlob));
        memset_s(iv, sizeof(iv), 0, sizeof(iv));
        if (error) {
            *error = [self errorWithCode:16 message:[NSString stringWithFormat:@"Failed to create output file: %s", strerror(errno)]];
        }
        return nil;
    }

    CCCryptorRef cryptor = NULL;
    CCCryptorStatus ccStatus = CCCryptorCreate(kCCEncrypt,
                                               kCCAlgorithmAES,
                                               kCCOptionPKCS7Padding,
                                               keyBlob,
                                               kCCKeySizeAES256,
                                               iv,
                                               &cryptor);
    if (ccStatus != kCCSuccess || !cryptor) {
        close(inFD);
        close(outFD);
        unlink(outputPath.fileSystemRepresentation);
        memset_s(keyBlob, sizeof(keyBlob), 0, sizeof(keyBlob));
        memset_s(iv, sizeof(iv), 0, sizeof(iv));
        if (error) {
            *error = [self errorWithCode:17 message:[NSString stringWithFormat:@"Failed to initialize AES-256-CBC cryptor (%d).", (int)ccStatus]];
        }
        return nil;
    }

    CCHmacContext hmacCtx;
    CCHmacInit(&hmacCtx, kCCHmacAlgSHA256, keyBlob + 32, 32);

    CC_SHA256_CTX shaCtx;
    CC_SHA256_Init(&shaCtx);

    uint8_t *inBuf = malloc(kPCDStreamChunkSize);
    uint8_t *outBuf = malloc(kPCDStreamChunkSize + kCCBlockSizeAES128);
    BOOL ok = (inBuf != NULL && outBuf != NULL);
    NSError *localErr = nil;
    unsigned long long totalWritten = 0;
    unsigned long long totalRead = 0;

    if (!ok) {
        localErr = [self errorWithCode:18 message:@"Out of memory allocating encryption buffers."];
    }

    if (ok) {
        if (!writeAllFD(outFD, header.bytes, header.length)) {
            ok = NO;
            localErr = [self errorWithCode:19 message:@"Failed writing .pcenc header."];
        } else {
            CCHmacUpdate(&hmacCtx, header.bytes, header.length);
            CC_SHA256_Update(&shaCtx, header.bytes, (CC_LONG)header.length);
            totalWritten += header.length;
        }
    }

    while (ok) {
        if (cancelFlag && *cancelFlag) {
            ok = NO;
            localErr = [self errorWithCode:NSUserCancelledError message:@"Encryption cancelled."];
            break;
        }
        ssize_t n = read(inFD, inBuf, kPCDStreamChunkSize);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            ok = NO;
            localErr = [self errorWithCode:20 message:[NSString stringWithFormat:@"Read error while encrypting: %s", strerror(errno)]];
            break;
        }
        if (n == 0) {
            break;
        }

        size_t dataOutMoved = 0;
        ccStatus = CCCryptorUpdate(cryptor, inBuf, (size_t)n, outBuf, kPCDStreamChunkSize + kCCBlockSizeAES128, &dataOutMoved);
        if (ccStatus != kCCSuccess) {
            ok = NO;
            localErr = [self errorWithCode:21 message:[NSString stringWithFormat:@"AES encryption failed (%d).", (int)ccStatus]];
            break;
        }
        if (dataOutMoved > 0) {
            if (!writeAllFD(outFD, outBuf, dataOutMoved)) {
                ok = NO;
                localErr = [self errorWithCode:22 message:@"Failed writing encrypted payload."];
                break;
            }
            CCHmacUpdate(&hmacCtx, outBuf, dataOutMoved);
            CC_SHA256_Update(&shaCtx, outBuf, (CC_LONG)dataOutMoved);
            totalWritten += dataOutMoved;
        }

        totalRead += (unsigned long long)n;
        if (progress && plaintextSize > 0) {
            double frac = (double)totalRead / (double)plaintextSize;
            if (frac > 0.99) {
                frac = 0.99;
            }
            progress(frac);
        }
    }

    if (ok) {
        size_t finalOutMoved = 0;
        ccStatus = CCCryptorFinal(cryptor, outBuf, kPCDStreamChunkSize + kCCBlockSizeAES128, &finalOutMoved);
        if (ccStatus != kCCSuccess) {
            ok = NO;
            localErr = [self errorWithCode:23 message:[NSString stringWithFormat:@"AES finalization failed (%d).", (int)ccStatus]];
        } else if (finalOutMoved > 0) {
            if (!writeAllFD(outFD, outBuf, finalOutMoved)) {
                ok = NO;
                localErr = [self errorWithCode:24 message:@"Failed writing final AES block."];
            } else {
                CCHmacUpdate(&hmacCtx, outBuf, finalOutMoved);
                CC_SHA256_Update(&shaCtx, outBuf, (CC_LONG)finalOutMoved);
                totalWritten += finalOutMoved;
            }
        }
    }

    uint8_t hmacTag[CC_SHA256_DIGEST_LENGTH];
    uint8_t shaDigest[CC_SHA256_DIGEST_LENGTH];
    memset(hmacTag, 0, sizeof(hmacTag));
    memset(shaDigest, 0, sizeof(shaDigest));

    if (ok) {
        CCHmacFinal(&hmacCtx, hmacTag);
        if (!writeAllFD(outFD, hmacTag, sizeof(hmacTag))) {
            ok = NO;
            localErr = [self errorWithCode:25 message:@"Failed writing .pcenc HMAC trailer."];
        } else {
            CC_SHA256_Update(&shaCtx, hmacTag, (CC_LONG)sizeof(hmacTag));
            CC_SHA256_Final(shaDigest, &shaCtx);
            totalWritten += sizeof(hmacTag);
        }
    }

    CCCryptorRelease(cryptor);
    free(inBuf);
    free(outBuf);
    close(inFD);
    if (close(outFD) != 0 && ok) {
        ok = NO;
        localErr = [self errorWithCode:26 message:@"Failed closing encrypted output file."];
    }

    memset_s(keyBlob, sizeof(keyBlob), 0, sizeof(keyBlob));
    memset_s(iv, sizeof(iv), 0, sizeof(iv));
    memset_s(&hmacCtx, sizeof(hmacCtx), 0, sizeof(hmacCtx));

    if (!ok) {
        unlink(outputPath.fileSystemRepresentation);
        if (error) {
            *error = localErr ?: [self errorWithCode:27 message:@"Encryption failed."];
        }
        return nil;
    }

    if (progress) {
        progress(1.0);
    }

    PCDEnvelopeEncryptionResult *result = [[PCDEnvelopeEncryptionResult alloc] init];
    result.outputPath = outputPath;
    result.keyID = keyID;
    result.contentType = ct;
    result.plaintextBytes = plaintextSize;
    result.envelopeBytes = totalWritten;
    result.envelopeSHA256Hex = hexStringFromBytes(shaDigest, sizeof(shaDigest));
    return result;
}

@end
