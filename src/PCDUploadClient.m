// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

#import "PCDUploadClient.h"
#import "PCDEnvelopeEncryptor.h"
#import "PCDUploadConfig.h"

#import <CommonCrypto/CommonDigest.h>

#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>

NSErrorDomain const PCDUploadErrorDomain = @"dev.patchcraft.diagnostics.upload";

static NSString *pcdHexSHA256OfData(NSData *data) {
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    static const char hex[] = "0123456789abcdef";
    char out[CC_SHA256_DIGEST_LENGTH * 2 + 1];
    for (size_t i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        out[i * 2] = hex[(digest[i] >> 4) & 0x0F];
        out[i * 2 + 1] = hex[digest[i] & 0x0F];
    }
    out[CC_SHA256_DIGEST_LENGTH * 2] = '\0';
    return [NSString stringWithUTF8String:out] ?: @"";
}

static NSError *pcdUploadError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:PCDUploadErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"Upload error."}];
}

static NSString *pcdTrimmedString(NSString *s) {
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

static NSString *pcdJSONStringField(NSDictionary *dict, NSString *key) {
    if (![dict isKindOfClass:[NSDictionary class]]) {
        return @"";
    }
    id val = dict[key];
    return [val isKindOfClass:[NSString class]] ? (NSString *)val : @"";
}

static long long pcdJSONLongField(NSDictionary *dict, NSString *key, long long defVal) {
    if (![dict isKindOfClass:[NSDictionary class]]) {
        return defVal;
    }
    id val = dict[key];
    if ([val isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)val longLongValue];
    }
    return defVal;
}

static BOOL pcdJSONBoolField(NSDictionary *dict, NSString *key, BOOL defVal) {
    if (![dict isKindOfClass:[NSDictionary class]]) {
        return defVal;
    }
    id val = dict[key];
    if ([val isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)val boolValue];
    }
    return defVal;
}

@implementation PCDUploadTarget

+ (BOOL)isValidRepoSlug:(NSString *)repo {
    NSArray<NSString *> *parts = [repo componentsSeparatedByString:@"/"];
    if (parts.count != 2) {
        return NO;
    }
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-"];
    for (NSString *part in parts) {
        if (part.length == 0 || part.length > 100) {
            return NO;
        }
        if ([part isEqualToString:@"."] || [part isEqualToString:@".."]) {
            return NO;
        }
        if ([part rangeOfCharacterFromSet:allowed.invertedSet].location != NSNotFound) {
            return NO;
        }
    }
    return YES;
}

+ (BOOL)isValidUploadCode:(NSString *)code {
    NSString *trimmed = pcdTrimmedString(code);
    if (trimmed.length < 6 || trimmed.length > 128) {
        return NO;
    }
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"];
    return [trimmed rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}

+ (nullable PCDUploadTarget *)gitHubTargetWithRepo:(NSString *)repo issueNumber:(NSInteger)issueNumber error:(NSError **)error {
    NSString *cleanRepo = pcdTrimmedString(repo);
    if (![self isValidRepoSlug:cleanRepo]) {
        if (error) {
            *error = pcdUploadError(100, @"Invalid repository name (expected owner/repo).");
        }
        return nil;
    }
    if (issueNumber <= 0) {
        if (error) {
            *error = pcdUploadError(101, @"Issue or PR number must be a positive integer.");
        }
        return nil;
    }
    PCDUploadTarget *target = [[PCDUploadTarget alloc] init];
    target.type = PCDUploadTargetTypeGitHubIssue;
    target.repo = cleanRepo;
    target.issueNumber = issueNumber;
    target.uploadCode = @"";
    return target;
}

+ (nullable PCDUploadTarget *)uploadCodeTargetWithCode:(NSString *)code error:(NSError **)error {
    NSString *clean = pcdTrimmedString(code);
    if (![self isValidUploadCode:clean]) {
        if (error) {
            *error = pcdUploadError(102, @"Invalid upload code format.");
        }
        return nil;
    }
    PCDUploadTarget *target = [[PCDUploadTarget alloc] init];
    target.type = PCDUploadTargetTypeUploadCode;
    target.repo = @"";
    target.issueNumber = 0;
    target.uploadCode = clean;
    return target;
}

+ (PCDUploadTarget *)healthAuditTarget {
    PCDUploadTarget *target = [[PCDUploadTarget alloc] init];
    target.type = PCDUploadTargetTypeHealthAudit;
    target.repo = @"";
    target.issueNumber = 0;
    target.uploadCode = @"";
    return target;
}

+ (nullable PCDUploadTarget *)healthAuditTargetWithRepo:(nullable NSString *)repo error:(NSError **)error {
    NSString *clean = pcdTrimmedString(repo ?: @"");
    if (clean.length > 0 && ![self isValidRepoSlug:clean]) {
        if (error) {
            *error = pcdUploadError(109, @"Invalid optional repository slug for health audit.");
        }
        return nil;
    }
    PCDUploadTarget *target = [self healthAuditTarget];
    target.repo = clean;
    return target;
}

+ (nullable PCDUploadTarget *)parseGitHubIssueInput:(NSString *)input error:(NSError **)error {
    NSString *trimmed = pcdTrimmedString(input);
    if (trimmed.length == 0) {
        if (error) {
            *error = pcdUploadError(103, @"Enter a GitHub Issue/PR URL or owner/repo#number.");
        }
        return nil;
    }

    // Format 1: https://github.com/<owner>/<repo>/(issues|pull)/<number>
    if ([trimmed hasPrefix:@"https://"] || [trimmed hasPrefix:@"http://"]) {
        NSURLComponents *comps = [NSURLComponents componentsWithString:trimmed];
        NSString *host = comps.host.lowercaseString;
        if (![host isEqualToString:@"github.com"] && ![host isEqualToString:@"www.github.com"]) {
            if (error) {
                *error = pcdUploadError(104, @"Only github.com Issue or Pull Request URLs are supported.");
            }
            return nil;
        }
        NSArray<NSString *> *rawParts = [comps.path componentsSeparatedByString:@"/"];
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        for (NSString *p in rawParts) {
            if (p.length > 0) {
                [parts addObject:p];
            }
        }
        if (parts.count < 4 || (![parts[2] isEqualToString:@"issues"] && ![parts[2] isEqualToString:@"pull"])) {
            if (error) {
                *error = pcdUploadError(105, @"Expected a GitHub URL like https://github.com/owner/repo/issues/123.");
            }
            return nil;
        }
        NSString *numStr = parts[3];
        NSCharacterSet *digits = [NSCharacterSet decimalDigitCharacterSet];
        if (numStr.length == 0 || [numStr rangeOfCharacterFromSet:digits.invertedSet].location != NSNotFound) {
            if (error) {
                *error = pcdUploadError(106, @"Invalid issue or PR number in GitHub URL.");
            }
            return nil;
        }
        NSInteger num = [numStr integerValue];
        NSString *repo = [NSString stringWithFormat:@"%@/%@", parts[0], parts[1]];
        return [self gitHubTargetWithRepo:repo issueNumber:num error:error];
    }

    // Format 2: owner/repo#123
    NSRange hashRange = [trimmed rangeOfString:@"#"];
    if (hashRange.location != NSNotFound) {
        NSString *repoPart = [trimmed substringToIndex:hashRange.location];
        NSString *numPart = [trimmed substringFromIndex:hashRange.location + 1];
        NSCharacterSet *digits = [NSCharacterSet decimalDigitCharacterSet];
        if (numPart.length == 0 || [numPart rangeOfCharacterFromSet:digits.invertedSet].location != NSNotFound) {
            if (error) {
                *error = pcdUploadError(107, @"Invalid issue number after '#'.");
            }
            return nil;
        }
        return [self gitHubTargetWithRepo:repoPart issueNumber:[numPart integerValue] error:error];
    }

    if (error) {
        *error = pcdUploadError(108, @"Enter a GitHub Issue/PR URL (https://github.com/owner/repo/issues/123) or owner/repo#123.");
    }
    return nil;
}

+ (nullable PCDUploadTarget *)parseDeepLinkURL:(NSURL *)url error:(NSError **)error {
    if (!url) {
        if (error) {
            *error = pcdUploadError(110, @"Deep-link URL is missing.");
        }
        return nil;
    }
    NSURLComponents *comps = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (![comps.scheme.lowercaseString isEqualToString:kPCDDeepLinkScheme]) {
        if (error) {
            *error = pcdUploadError(111, @"Unsupported URL scheme.");
        }
        return nil;
    }
    NSString *action = comps.host.lowercaseString ?: @"";
    if ([action isEqualToString:kPCDDeepLinkHostHealthAudit]) {
        NSString *repoParam = nil;
        for (NSURLQueryItem *item in comps.queryItems) {
            if ([item.name.lowercaseString isEqualToString:@"repo"] && item.value.length > 0) {
                repoParam = item.value;
            }
        }
        return [self healthAuditTargetWithRepo:repoParam error:error];
    }
    if (![action isEqualToString:kPCDDeepLinkHostSendLogs]) {
        if (error) {
            *error = pcdUploadError(112, [NSString stringWithFormat:@"Unsupported deep-link action: %@", action]);
        }
        return nil;
    }

    // Security invariant: only parse target parameters; ignore any endpoint/pubkey parameters.
    NSString *repoParam = nil;
    NSString *issueParam = nil;
    NSString *urlParam = nil;
    NSString *codeParam = nil;
    for (NSURLQueryItem *item in comps.queryItems) {
        NSString *name = item.name.lowercaseString;
        if ([name isEqualToString:@"repo"] && item.value.length > 0) {
            repoParam = item.value;
        } else if ([name isEqualToString:@"issue"] && item.value.length > 0) {
            issueParam = item.value;
        } else if ([name isEqualToString:@"url"] && item.value.length > 0) {
            urlParam = item.value;
        } else if ([name isEqualToString:@"code"] && item.value.length > 0) {
            codeParam = item.value;
        }
    }

    if (codeParam.length > 0) {
        return [self uploadCodeTargetWithCode:codeParam error:error];
    }
    if (urlParam.length > 0) {
        return [self parseGitHubIssueInput:urlParam error:error];
    }
    if (repoParam.length > 0 && issueParam.length > 0) {
        NSCharacterSet *digits = [NSCharacterSet decimalDigitCharacterSet];
        if ([issueParam rangeOfCharacterFromSet:digits.invertedSet].location != NSNotFound) {
            if (error) {
                *error = pcdUploadError(113, @"Deep-link issue parameter must be a positive integer.");
            }
            return nil;
        }
        return [self gitHubTargetWithRepo:repoParam issueNumber:[issueParam integerValue] error:error];
    }

    if (error) {
        *error = pcdUploadError(114, @"Deep-link must specify code, url, or repo and issue.");
    }
    return nil;
}

@end

@implementation PCDUploadRepoInfo
@end

@implementation PCDUploadServerInfo
@end

@implementation PCDDeviceAuthChallenge
@end

@implementation PCDDeviceAuthSession

- (BOOL)isExpired {
    if (!self.expiresAt) {
        return YES;
    }
    return [self.expiresAt timeIntervalSinceNow] <= 30.0;
}

@end

@implementation PCDUploadMetadata

- (instancetype)init {
    self = [super init];
    if (self) {
        _stage = @"";
        _macModel = [PCDUploadClient hardwareModelIdentifier];
        _contentType = @"application/zip";
        _keyID = [PCDUploadClient resolveRecipientKeyID];
    }
    return self;
}

@end

@implementation PCDUploadCompletion
@end

@interface PCDUploadClient ()
@property (nonatomic, strong, readwrite) NSURL *endpointURL;
@property (nonatomic, strong) NSURLSession *urlSession;
@property (nonatomic, strong) dispatch_queue_t workQueue;
@end

@implementation PCDUploadClient

+ (BOOL)isAllowedEndpointURL:(NSURL *)url {
    if (!url) {
        return NO;
    }
    NSURLComponents *comps = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    NSString *scheme = comps.scheme.lowercaseString;
    NSString *host = comps.host.lowercaseString;
    if (host.length == 0 || comps.user.length > 0 || comps.password.length > 0) {
        return NO;
    }
    if ([scheme isEqualToString:@"https"]) {
        return YES;
    }
    if ([scheme isEqualToString:@"http"]) {
        return [host isEqualToString:@"127.0.0.1"] || [host isEqualToString:@"localhost"] || [host isEqualToString:@"::1"];
    }
    return NO;
}

+ (nullable NSURL *)resolveEndpointURLWithError:(NSError **)error {
    NSString *raw = NSProcessInfo.processInfo.environment[kPCDUploadEnvEndpoint];
    raw = raw.length > 0 ? pcdTrimmedString(raw) : kPCDDefaultUploadEndpoint;
    while ([raw hasSuffix:@"/"]) {
        raw = [raw substringToIndex:raw.length - 1];
    }
    NSURL *url = [NSURL URLWithString:raw];
    if (![self isAllowedEndpointURL:url]) {
        if (error) {
            *error = pcdUploadError(200, [NSString stringWithFormat:@"Upload endpoint must use HTTPS (or http://127.0.0.1 / localhost for local testing): %@", raw]);
        }
        return nil;
    }
    return url;
}

+ (NSString *)resolveRecipientKeyID {
    NSString *override = pcdTrimmedString(NSProcessInfo.processInfo.environment[kPCDUploadEnvKeyID] ?: @"");
    return override.length > 0 ? override : kPCDDefaultRecipientKeyID;
}

+ (nullable NSString *)resolveRecipientPublicKeyPEMWithError:(NSError **)error {
    NSString *overridePath = pcdTrimmedString(NSProcessInfo.processInfo.environment[kPCDUploadEnvPubKeyPath] ?: @"");
    NSString *path = overridePath.length > 0 ? overridePath : [PCDEnvelopeEncryptor bundledRecipientPublicKeyPath];
    if (path.length == 0) {
        if (error) {
            *error = pcdUploadError(201, @"Recipient public key file upload_recipient_pub.pem was not found in the app bundle.");
        }
        return nil;
    }
    return [PCDEnvelopeEncryptor loadPublicKeyPEMFromPath:path error:error];
}

+ (NSString *)hardwareModelIdentifier {
    size_t len = 0;
    if (sysctlbyname("hw.model", NULL, &len, NULL, 0) != 0 || len == 0) {
        return @"Unknown";
    }
    char *buf = calloc(1, len + 1);
    if (!buf) {
        return @"Unknown";
    }
    NSString *model = @"Unknown";
    if (sysctlbyname("hw.model", buf, &len, NULL, 0) == 0) {
        model = [NSString stringWithUTF8String:buf] ?: @"Unknown";
    }
    free(buf);
    return model;
}

+ (nullable NSString *)consolidateBundlePaths:(NSArray<NSString *> *)bundlePaths
                            intoTempDirectory:(NSString *)tempDir
                                        error:(NSError **)error {
    if (bundlePaths.count == 0) {
        if (error) {
            *error = pcdUploadError(205, @"No bundle archives were provided.");
        }
        return nil;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    if (bundlePaths.count == 1) {
        NSString *single = bundlePaths.firstObject;
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:single isDirectory:&isDir] || isDir) {
            if (error) {
                *error = pcdUploadError(206, [NSString stringWithFormat:@"Bundle archive not found: %@", single]);
            }
            return nil;
        }
        return single;
    }

    NSString *stageDir = [tempDir stringByAppendingPathComponent:@"consolidated_stage"];
    if (![fm createDirectoryAtPath:stageDir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:error]) {
        return nil;
    }

    for (NSString *partPath in bundlePaths) {
        NSTask *unzip = [[NSTask alloc] init];
        unzip.launchPath = @"/usr/bin/unzip";
        unzip.arguments = @[@"-q", @"-o", partPath, @"-d", stageDir];
        unzip.standardOutput = [NSFileHandle fileHandleWithNullDevice];
        unzip.standardError = [NSFileHandle fileHandleWithNullDevice];
        @try {
            [unzip launch];
            [unzip waitUntilExit];
        } @catch (NSException *ex) {
            if (error) {
                *error = pcdUploadError(207, [NSString stringWithFormat:@"Failed extracting split bundle part: %@", ex.reason]);
            }
            return nil;
        }
        if (unzip.terminationStatus != 0) {
            if (error) {
                *error = pcdUploadError(208, [NSString stringWithFormat:@"Could not extract split archive part %@", partPath.lastPathComponent]);
            }
            return nil;
        }
    }

    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:stageDir error:error];
    if (entries.count == 0) {
        if (error) {
            *error = pcdUploadError(209, @"Merged split archive directory is empty.");
        }
        return nil;
    }

    NSString *baseName = entries.firstObject;
    NSString *mergedZip = [tempDir stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.zip", baseName]];
    [fm removeItemAtPath:mergedZip error:nil];

    NSTask *zipTask = [[NSTask alloc] init];
    zipTask.launchPath = @"/usr/bin/zip";
    zipTask.currentDirectoryPath = stageDir;
    NSMutableArray<NSString *> *zipArgs = [NSMutableArray arrayWithObjects:@"-rq", mergedZip, nil];
    [zipArgs addObjectsFromArray:entries];
    zipTask.arguments = zipArgs;
    zipTask.standardOutput = [NSFileHandle fileHandleWithNullDevice];
    zipTask.standardError = [NSFileHandle fileHandleWithNullDevice];
    @try {
        [zipTask launch];
        [zipTask waitUntilExit];
    } @catch (NSException *ex) {
        if (error) {
            *error = pcdUploadError(210, [NSString stringWithFormat:@"Failed creating consolidated zip: %@", ex.reason]);
        }
        return nil;
    }
    [fm removeItemAtPath:stageDir error:nil];

    if (zipTask.terminationStatus != 0 || ![fm fileExistsAtPath:mergedZip]) {
        if (error) {
            *error = pcdUploadError(211, @"Failed to consolidate split .zip parts into a single archive.");
        }
        return nil;
    }
    return mergedZip;
}

+ (nullable NSNumber *)inspectIdentifiersRedactedInZipAtPath:(NSString *)zipPath {
    if (zipPath.length == 0) {
        return nil;
    }
    NSTask *listTask = [[NSTask alloc] init];
    listTask.launchPath = @"/usr/bin/unzip";
    listTask.arguments = @[@"-Z1", zipPath];
    NSPipe *listPipe = [NSPipe pipe];
    listTask.standardOutput = listPipe;
    listTask.standardError = [NSFileHandle fileHandleWithNullDevice];
    @try {
        [listTask launch];
    } @catch (NSException *ex) {
        (void)ex;
        return nil;
    }
    NSData *listData = [listPipe.fileHandleForReading readDataToEndOfFile];
    [listTask waitUntilExit];
    if (listTask.terminationStatus != 0 || listData.length == 0) {
        return nil;
    }

    NSString *listStr = [[NSString alloc] initWithData:listData encoding:NSUTF8StringEncoding];
    NSString *manifestEntry = nil;
    for (NSString *line in [listStr componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        if ([line isEqualToString:@"manifest.json"]) {
            manifestEntry = line;
            break;
        }
        NSArray<NSString *> *parts = [line componentsSeparatedByString:@"/"];
        if (parts.count == 2 && [parts[1] isEqualToString:@"manifest.json"]) {
            manifestEntry = line;
            break;
        }
    }
    if (manifestEntry.length == 0) {
        return nil;
    }

    NSTask *task = [[NSTask alloc] init];
    task.launchPath = @"/usr/bin/unzip";
    task.arguments = @[@"-p", zipPath, manifestEntry];
    NSPipe *outPipe = [NSPipe pipe];
    task.standardOutput = outPipe;
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    @try {
        [task launch];
    } @catch (NSException *ex) {
        (void)ex;
        return nil;
    }
    NSData *data = [outPipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    if (task.terminationStatus != 0 || data.length == 0) {
        return nil;
    }
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![json isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSDictionary *redaction = json[@"redaction"];
    if (![redaction isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    id flag = redaction[@"identifiers_redacted"];
    return [flag isKindOfClass:[NSNumber class]] ? (NSNumber *)flag : nil;
}

- (nullable instancetype)initWithEndpointURL:(NSURL *)endpointURL error:(NSError **)error {
    if (![PCDUploadClient isAllowedEndpointURL:endpointURL]) {
        if (error) {
            *error = pcdUploadError(200, @"Upload endpoint URL is not allowed.");
        }
        return nil;
    }
    self = [super init];
    if (self) {
        _endpointURL = endpointURL;
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 60.0;
        cfg.timeoutIntervalForResource = 180.0;
        cfg.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyNever;
        cfg.HTTPShouldSetCookies = NO;
        _urlSession = [NSURLSession sessionWithConfiguration:cfg];
        _workQueue = dispatch_queue_create("dev.patchcraft.diagnostics.upload", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)invalidate {
    [self.urlSession invalidateAndCancel];
}

- (NSURL *)urlForRelativePath:(NSString *)relPath {
    NSString *base = self.endpointURL.absoluteString;
    while ([base hasSuffix:@"/"]) {
        base = [base substringToIndex:base.length - 1];
    }
    return [NSURL URLWithString:[base stringByAppendingString:relPath]];
}

- (void)applyAuthHeadersToRequest:(NSMutableURLRequest *)request
                           target:(PCDUploadTarget *)target
                      authSession:(nullable PCDDeviceAuthSession *)session {
    if (target.type == PCDUploadTargetTypeUploadCode) {
        [request setValue:target.uploadCode forHTTPHeaderField:@"X-Upload-Code"];
    } else if (session.uploadToken.length > 0) {
        [request setValue:[NSString stringWithFormat:@"Bearer %@", session.uploadToken] forHTTPHeaderField:@"Authorization"];
    }
}

- (NSString *)serverErrorMessageFromData:(nullable NSData *)data statusCode:(NSInteger)statusCode {
    if (data.length > 0) {
        id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([json isKindOfClass:[NSDictionary class]]) {
            NSString *errMsg = pcdJSONStringField(json, @"error");
            NSString *errCode = pcdJSONStringField(json, @"code");
            if (errMsg.length > 0 && errCode.length > 0) {
                return [NSString stringWithFormat:@"%@ (%@)", errMsg, errCode];
            }
            if (errMsg.length > 0) {
                return errMsg;
            }
            if (errCode.length > 0) {
                return errCode;
            }
        }
    }
    return [NSString stringWithFormat:@"Server returned HTTP %ld.", (long)statusCode];
}

- (nullable NSDictionary *)performSyncRequest:(NSURLRequest *)request
                                   statusCode:(NSInteger *)statusCodeOut
                                      rawData:(NSData * _Nullable * _Nullable)rawDataOut
                                        error:(NSError **)error {
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSData *respData = nil;
    __block NSURLResponse *respObj = nil;
    __block NSError *respErr = nil;

    NSURLSessionDataTask *task = [self.urlSession dataTaskWithRequest:request
                                                    completionHandler:^(NSData *data, NSURLResponse *response, NSError *err) {
        respData = data;
        respObj = response;
        respErr = err;
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);

    if (rawDataOut) {
        *rawDataOut = respData;
    }
    if (respErr) {
        if (error) {
            *error = respErr;
        }
        return nil;
    }

    NSInteger status = 0;
    if ([respObj isKindOfClass:[NSHTTPURLResponse class]]) {
        status = [(NSHTTPURLResponse *)respObj statusCode];
    }
    if (statusCodeOut) {
        *statusCodeOut = status;
    }

    if (respData.length == 0) {
        return @{};
    }
    id json = [NSJSONSerialization JSONObjectWithData:respData options:0 error:nil];
    return [json isKindOfClass:[NSDictionary class]] ? (NSDictionary *)json : @{};
}

- (void)fetchServerInfoWithCompletion:(void (^)(PCDUploadServerInfo * _Nullable, NSError * _Nullable))completion {
    dispatch_async(self.workQueue, ^{
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[self urlForRelativePath:@"/v1/info"]];
        req.HTTPMethod = @"GET";
        [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];

        NSInteger status = 0;
        NSData *raw = nil;
        NSError *err = nil;
        NSDictionary *json = [self performSyncRequest:req statusCode:&status rawData:&raw error:&err];
        if (err) {
            completion(nil, err);
            return;
        }
        if (status != 200) {
            completion(nil, pcdUploadError(status, [self serverErrorMessageFromData:raw statusCode:status]));
            return;
        }

        PCDUploadServerInfo *info = [[PCDUploadServerInfo alloc] init];
        info.apiVersion = (NSInteger)pcdJSONLongField(json, @"api_version", 1);
        long long chunkSz = pcdJSONLongField(json, @"chunk_size_bytes", (long long)kPCDDefaultChunkSizeBytes);
        info.chunkSizeBytes = chunkSz > 0 ? (unsigned long long)chunkSz : kPCDDefaultChunkSizeBytes;
        long long maxSz = pcdJSONLongField(json, @"max_upload_bytes", (long long)kPCDDefaultMaxUploadBytes);
        info.maxUploadBytes = maxSz > 0 ? (unsigned long long)maxSz : kPCDDefaultMaxUploadBytes;
        info.retentionDays = (NSInteger)pcdJSONLongField(json, @"retention_days", kPCDDefaultRetentionDays);

        NSMutableArray<NSString *> *keyIDs = [NSMutableArray array];
        id rawKeys = json[@"accepted_key_ids"];
        if ([rawKeys isKindOfClass:[NSArray class]]) {
            for (id item in (NSArray *)rawKeys) {
                if ([item isKindOfClass:[NSString class]] && ((NSString *)item).length > 0) {
                    [keyIDs addObject:item];
                }
            }
        }
        info.acceptedKeyIDs = keyIDs;

        NSMutableArray<PCDUploadRepoInfo *> *repos = [NSMutableArray array];
        id rawRepos = json[@"repos"];
        if ([rawRepos isKindOfClass:[NSArray class]]) {
            for (id item in (NSArray *)rawRepos) {
                if ([item isKindOfClass:[NSDictionary class]]) {
                    NSString *slug = pcdJSONStringField(item, @"repo");
                    if ([PCDUploadTarget isValidRepoSlug:slug]) {
                        PCDUploadRepoInfo *ri = [[PCDUploadRepoInfo alloc] init];
                        ri.repo = slug;
                        ri.requiresNeedsLogsLabel = pcdJSONBoolField(item, @"requires_needs_logs_label", NO);
                        [repos addObject:ri];
                    }
                }
            }
        }
        info.repos = repos;

        id rawHealth = json[@"health_audit"];
        if ([rawHealth isKindOfClass:[NSDictionary class]]) {
            NSDictionary *hd = (NSDictionary *)rawHealth;
            info.healthAuditEnabled = pcdJSONBoolField(hd, @"enabled", YES);
            long long hMax = pcdJSONLongField(hd, @"max_bytes", (long long)kPCDDefaultHealthAuditMaxBytes);
            info.healthAuditMaxBytes = hMax > 0 ? (unsigned long long)hMax : kPCDDefaultHealthAuditMaxBytes;
            info.healthAuditWeeklyUploads = (NSInteger)pcdJSONLongField(hd, @"weekly_uploads", kPCDDefaultHealthAuditWeeklyUploads);
            info.healthAuditRetentionDays = (NSInteger)pcdJSONLongField(hd, @"retention_days", kPCDDefaultHealthAuditRetentionDays);
        } else {
            info.healthAuditEnabled = YES;
            info.healthAuditMaxBytes = kPCDDefaultHealthAuditMaxBytes;
            info.healthAuditWeeklyUploads = kPCDDefaultHealthAuditWeeklyUploads;
            info.healthAuditRetentionDays = kPCDDefaultHealthAuditRetentionDays;
        }
        completion(info, nil);
    });
}

- (void)startDeviceAuthWithCompletion:(void (^)(PCDDeviceAuthChallenge * _Nullable, NSError * _Nullable))completion {
    dispatch_async(self.workQueue, ^{
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[self urlForRelativePath:@"/v1/auth/device/start"]];
        req.HTTPMethod = @"POST";
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        NSDictionary *body = @{
            @"client": kPCDUploadClientName,
            @"client_version": kPCDUploadClientVersion,
        };
        req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];

        NSInteger status = 0;
        NSData *raw = nil;
        NSError *err = nil;
        NSDictionary *json = [self performSyncRequest:req statusCode:&status rawData:&raw error:&err];
        if (err) {
            completion(nil, err);
            return;
        }
        if (status != 200) {
            completion(nil, pcdUploadError(status, [self serverErrorMessageFromData:raw statusCode:status]));
            return;
        }

        NSString *sessionID = pcdJSONStringField(json, @"device_session_id");
        NSString *userCode = pcdJSONStringField(json, @"user_code");
        NSString *verifyURI = pcdJSONStringField(json, @"verification_uri");
        if (sessionID.length == 0 || userCode.length == 0 || verifyURI.length == 0) {
            completion(nil, pcdUploadError(220, @"Server returned an incomplete GitHub Device Flow response."));
            return;
        }

        PCDDeviceAuthChallenge *challenge = [[PCDDeviceAuthChallenge alloc] init];
        challenge.deviceSessionID = sessionID;
        challenge.userCode = userCode;
        challenge.verificationURI = verifyURI;
        challenge.expiresIn = (NSInteger)pcdJSONLongField(json, @"expires_in", 900);
        challenge.interval = (NSInteger)pcdJSONLongField(json, @"interval", 5);
        if (challenge.interval < 1) {
            challenge.interval = 5;
        }
        completion(challenge, nil);
    });
}

- (void)pollDeviceAuthSessionID:(NSString *)deviceSessionID
                     completion:(void (^)(NSString * _Nullable, PCDDeviceAuthSession * _Nullable, NSError * _Nullable))completion {
    dispatch_async(self.workQueue, ^{
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[self urlForRelativePath:@"/v1/auth/device/poll"]];
        req.HTTPMethod = @"POST";
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        req.HTTPBody = [NSJSONSerialization dataWithJSONObject:@{@"device_session_id": deviceSessionID ?: @""} options:0 error:nil];

        NSInteger status = 0;
        NSData *raw = nil;
        NSError *err = nil;
        NSDictionary *json = [self performSyncRequest:req statusCode:&status rawData:&raw error:&err];
        if (err) {
            completion(nil, nil, err);
            return;
        }
        if (status != 200) {
            completion(nil, nil, pcdUploadError(status, [self serverErrorMessageFromData:raw statusCode:status]));
            return;
        }

        NSString *pollStatus = pcdJSONStringField(json, @"status");
        if ([pollStatus isEqualToString:@"authorized"]) {
            NSString *token = pcdJSONStringField(json, @"upload_token");
            NSString *login = pcdJSONStringField(json, @"github_login");
            long long expSec = pcdJSONLongField(json, @"expires_in", 3600);
            if (token.length == 0) {
                completion(nil, nil, pcdUploadError(221, @"Authorized response was missing upload_token."));
                return;
            }
            PCDDeviceAuthSession *sess = [[PCDDeviceAuthSession alloc] init];
            sess.uploadToken = token;
            sess.githubLogin = login;
            sess.expiresAt = [NSDate dateWithTimeIntervalSinceNow:(NSTimeInterval)expSec];
            completion(pollStatus, sess, nil);
            return;
        }

        completion(pollStatus.length > 0 ? pollStatus : @"authorization_pending", nil, nil);
    });
}

static NSData * _Nullable readExactSliceFromFD(int fd, unsigned long long offset, unsigned long long length, NSError **error) {
    if (length == 0) {
        return [NSData data];
    }
    NSMutableData *buf = [NSMutableData dataWithLength:(NSUInteger)length];
    if (!buf) {
        if (error) {
            *error = pcdUploadError(230, @"Out of memory reading upload chunk.");
        }
        return nil;
    }
    uint8_t *dst = (uint8_t *)buf.mutableBytes;
    unsigned long long done = 0;
    while (done < length) {
        ssize_t n = pread(fd, dst + done, (size_t)(length - done), (off_t)(offset + done));
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            if (error) {
                *error = pcdUploadError(231, [NSString stringWithFormat:@"Failed reading encrypted file chunk: %s", strerror(errno)]);
            }
            return nil;
        }
        if (n == 0) {
            if (error) {
                *error = pcdUploadError(232, @"Unexpected EOF reading encrypted file chunk.");
            }
            return nil;
        }
        done += (unsigned long long)n;
    }
    return buf;
}

- (void)uploadEncryptedFileAtPath:(NSString *)pcencPath
                 originalFilename:(NSString *)filename
                       totalBytes:(unsigned long long)totalBytes
                        sha256Hex:(NSString *)sha256Hex
                           target:(PCDUploadTarget *)target
                      authSession:(nullable PCDDeviceAuthSession *)session
                         metadata:(PCDUploadMetadata *)metadata
                       cancelFlag:(nullable const volatile BOOL *)cancelFlag
                         progress:(nullable PCDUploadProgressHandler)progress
                       completion:(void (^)(PCDUploadCompletion * _Nullable, NSError * _Nullable))completion {
    dispatch_async(self.workQueue, ^{
        if (cancelFlag && *cancelFlag) {
            completion(nil, pcdUploadError(NSUserCancelledError, @"Upload cancelled."));
            return;
        }
        if ((target.type == PCDUploadTargetTypeGitHubIssue || target.type == PCDUploadTargetTypeHealthAudit) &&
            (!session || session.uploadToken.length == 0)) {
            completion(nil, pcdUploadError(401, @"Sign in with GitHub before uploading."));
            return;
        }

        // Step 1: POST /v1/uploads (init or resume)
        NSDictionary *targetDict = nil;
        if (target.type == PCDUploadTargetTypeUploadCode) {
            targetDict = @{@"type": @"upload_code"};
        } else if (target.type == PCDUploadTargetTypeHealthAudit) {
            if (target.repo.length > 0) {
                targetDict = @{
                    @"type": @"health_audit",
                    @"repo": target.repo,
                };
            } else {
                targetDict = @{@"type": @"health_audit"};
            }
        } else {
            targetDict = @{
                @"type": @"github_issue",
                @"repo": target.repo ?: @"",
                @"number": @(target.issueNumber),
            };
        }

        NSString *effectiveContentType = metadata.contentType.length > 0
            ? metadata.contentType
            : (target.type == PCDUploadTargetTypeHealthAudit ? kPCDHealthAuditContentType : @"application/zip");
        BOOL effectiveRedacted = (target.type == PCDUploadTargetTypeHealthAudit) ? YES : metadata.redactedIdentifiers;

        NSDictionary *initPayload = @{
            @"target": targetDict,
            @"filename": filename.length > 0 ? filename : pcencPath.lastPathComponent,
            @"total_bytes": @(totalBytes),
            @"sha256": sha256Hex ?: @"",
            @"content_type": effectiveContentType,
            @"envelope_version": @(1),
            @"key_id": metadata.keyID.length > 0 ? metadata.keyID : [PCDUploadClient resolveRecipientKeyID],
            @"redacted_identifiers": @(effectiveRedacted),
            @"client": kPCDUploadClientName,
            @"client_version": kPCDUploadClientVersion,
            @"stage": metadata.stage ?: @"",
            @"mac_model": metadata.macModel.length > 0 ? metadata.macModel : [PCDUploadClient hardwareModelIdentifier],
        };

        NSMutableURLRequest *initReq = [NSMutableURLRequest requestWithURL:[self urlForRelativePath:@"/v1/uploads"]];
        initReq.HTTPMethod = @"POST";
        [initReq setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        [initReq setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        [self applyAuthHeadersToRequest:initReq target:target authSession:session];
        initReq.HTTPBody = [NSJSONSerialization dataWithJSONObject:initPayload options:0 error:nil];

        if (progress) {
            progress(0, 1, 0.0, @"Initializing private upload...");
        }

        NSInteger status = 0;
        NSData *raw = nil;
        NSError *err = nil;
        NSDictionary *initResp = [self performSyncRequest:initReq statusCode:&status rawData:&raw error:&err];
        if (err) {
            completion(nil, err);
            return;
        }
        if (status != 200 && status != 201) {
            completion(nil, pcdUploadError(status, [self serverErrorMessageFromData:raw statusCode:status]));
            return;
        }

        NSString *uploadID = pcdJSONStringField(initResp, @"upload_id");
        unsigned long long chunkSize = (unsigned long long)pcdJSONLongField(initResp, @"chunk_size_bytes", (long long)kPCDDefaultChunkSizeBytes);
        NSUInteger totalChunks = (NSUInteger)pcdJSONLongField(initResp, @"total_chunks", 0);
        if (uploadID.length == 0 || chunkSize == 0) {
            completion(nil, pcdUploadError(240, @"Server returned invalid upload session metadata."));
            return;
        }
        if (totalChunks == 0) {
            totalChunks = (NSUInteger)((totalBytes + chunkSize - 1) / chunkSize);
        }

        NSMutableSet<NSNumber *> *receivedSet = [NSMutableSet set];
        id rawReceived = initResp[@"received_chunks"];
        if ([rawReceived isKindOfClass:[NSArray class]]) {
            for (id item in (NSArray *)rawReceived) {
                if ([item isKindOfClass:[NSNumber class]]) {
                    [receivedSet addObject:(NSNumber *)item];
                }
            }
        }

        int fd = open(pcencPath.fileSystemRepresentation, O_RDONLY);
        if (fd < 0) {
            completion(nil, pcdUploadError(241, [NSString stringWithFormat:@"Could not open encrypted bundle: %s", strerror(errno)]));
            return;
        }

        // Step 2: PUT /v1/uploads/{upload_id}/chunks/{index}
        NSString *encodedUploadID = [uploadID stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLPathAllowedCharacterSet]] ?: uploadID;
        for (NSUInteger idx = 0; idx < totalChunks; idx++) {
            if (cancelFlag && *cancelFlag) {
                close(fd);
                completion(nil, pcdUploadError(NSUserCancelledError, @"Upload cancelled."));
                return;
            }
            if ([receivedSet containsObject:@(idx)]) {
                if (progress) {
                    double frac = (double)(idx + 1) / (double)totalChunks;
                    progress(idx + 1, totalChunks, frac * 0.95, [NSString stringWithFormat:@"Resuming — chunk %lu/%lu already received", (unsigned long)(idx + 1), (unsigned long)totalChunks]);
                }
                continue;
            }

            unsigned long long offset = (unsigned long long)idx * chunkSize;
            unsigned long long remaining = (offset < totalBytes) ? (totalBytes - offset) : 0;
            unsigned long long thisLen = remaining < chunkSize ? remaining : chunkSize;
            NSError *readErr = nil;
            NSData *chunkData = readExactSliceFromFD(fd, offset, thisLen, &readErr);
            if (!chunkData) {
                close(fd);
                completion(nil, readErr);
                return;
            }
            NSString *chunkSHA = pcdHexSHA256OfData(chunkData);

            NSString *chunkPath = [NSString stringWithFormat:@"/v1/uploads/%@/chunks/%lu", encodedUploadID, (unsigned long)idx];
            BOOL chunkOK = NO;
            NSError *lastChunkErr = nil;

            for (int attempt = 1; attempt <= 3; attempt++) {
                if (cancelFlag && *cancelFlag) {
                    close(fd);
                    completion(nil, pcdUploadError(NSUserCancelledError, @"Upload cancelled."));
                    return;
                }
                if (progress) {
                    double baseFrac = (double)idx / (double)totalChunks;
                    NSString *msg = attempt == 1
                        ? [NSString stringWithFormat:@"Uploading encrypted chunk %lu of %lu...", (unsigned long)(idx + 1), (unsigned long)totalChunks]
                        : [NSString stringWithFormat:@"Retrying chunk %lu of %lu (attempt %d/3)...", (unsigned long)(idx + 1), (unsigned long)totalChunks, attempt];
                    progress(idx, totalChunks, baseFrac * 0.95, msg);
                }

                NSMutableURLRequest *putReq = [NSMutableURLRequest requestWithURL:[self urlForRelativePath:chunkPath]];
                putReq.HTTPMethod = @"PUT";
                [putReq setValue:@"application/octet-stream" forHTTPHeaderField:@"Content-Type"];
                [putReq setValue:@"application/json" forHTTPHeaderField:@"Accept"];
                [putReq setValue:chunkSHA forHTTPHeaderField:@"X-Chunk-SHA256"];
                [putReq setValue:[NSString stringWithFormat:@"%llu", thisLen] forHTTPHeaderField:@"Content-Length"];
                [self applyAuthHeadersToRequest:putReq target:target authSession:session];
                putReq.HTTPBody = chunkData;

                NSInteger putStatus = 0;
                NSData *putRaw = nil;
                NSError *putErr = nil;
                [self performSyncRequest:putReq statusCode:&putStatus rawData:&putRaw error:&putErr];

                if (!putErr && (putStatus == 200 || putStatus == 201 || putStatus == 204)) {
                    chunkOK = YES;
                    break;
                }

                if (putErr) {
                    lastChunkErr = putErr;
                } else {
                    lastChunkErr = pcdUploadError(putStatus, [self serverErrorMessageFromData:putRaw statusCode:putStatus]);
                    // Non-retryable client rejections (except 400 checksum mismatch, 408, 429)
                    BOOL checksumMismatch = (putStatus == 400 && putRaw.length > 0 &&
                                             [[[NSString alloc] initWithData:putRaw encoding:NSUTF8StringEncoding] containsString:@"chunk_checksum_mismatch"]);
                    if (putStatus >= 400 && putStatus < 500 && putStatus != 408 && putStatus != 429 && !checksumMismatch) {
                        break;
                    }
                }

                if (attempt < 3) {
                    usleep((useconds_t)(attempt * 750000));
                }
            }

            if (!chunkOK) {
                close(fd);
                completion(nil, lastChunkErr ?: pcdUploadError(245, @"Chunk upload failed."));
                return;
            }

            if (progress) {
                double frac = (double)(idx + 1) / (double)totalChunks;
                progress(idx + 1, totalChunks, frac * 0.95, [NSString stringWithFormat:@"Uploaded chunk %lu of %lu", (unsigned long)(idx + 1), (unsigned long)totalChunks]);
            }
        }
        close(fd);

        if (cancelFlag && *cancelFlag) {
            completion(nil, pcdUploadError(NSUserCancelledError, @"Upload cancelled."));
            return;
        }

        // Step 3: POST /v1/uploads/{upload_id}/complete
        if (progress) {
            progress(totalChunks, totalChunks, 0.97, @"Verifying and finalizing upload...");
        }
        NSString *completePath = [NSString stringWithFormat:@"/v1/uploads/%@/complete", encodedUploadID];
        NSMutableURLRequest *compReq = [NSMutableURLRequest requestWithURL:[self urlForRelativePath:completePath]];
        compReq.HTTPMethod = @"POST";
        [compReq setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        [compReq setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        [self applyAuthHeadersToRequest:compReq target:target authSession:session];
        compReq.HTTPBody = [@"{}" dataUsingEncoding:NSUTF8StringEncoding];

        NSInteger compStatus = 0;
        NSData *compRaw = nil;
        NSError *compErr = nil;
        NSDictionary *compResp = [self performSyncRequest:compReq statusCode:&compStatus rawData:&compRaw error:&compErr];
        if (compErr) {
            completion(nil, compErr);
            return;
        }
        if (compStatus != 200 && compStatus != 201) {
            completion(nil, pcdUploadError(compStatus, [self serverErrorMessageFromData:compRaw statusCode:compStatus]));
            return;
        }

        NSString *refID = pcdJSONStringField(compResp, @"reference_id");
        if (refID.length == 0) {
            completion(nil, pcdUploadError(250, @"Upload completed without returning reference_id."));
            return;
        }

        PCDUploadCompletion *result = [[PCDUploadCompletion alloc] init];
        result.referenceID = refID;
        result.bytesStored = (unsigned long long)pcdJSONLongField(compResp, @"bytes_stored", (long long)totalBytes);
        result.sha256Hex = pcdJSONStringField(compResp, @"sha256");
        if (result.sha256Hex.length == 0) {
            result.sha256Hex = sha256Hex ?: @"";
        }
        result.expiresAt = pcdJSONStringField(compResp, @"expires_at");
        result.githubCommentPosted = pcdJSONBoolField(compResp, @"github_comment_posted", NO);
        result.githubCommentURL = pcdJSONStringField(compResp, @"github_comment_url");
        result.githubCommentError = pcdJSONStringField(compResp, @"github_comment_error");

        if (progress) {
            progress(totalChunks, totalChunks, 1.0, [NSString stringWithFormat:@"Upload complete (%@)", result.referenceID]);
        }
        completion(result, nil);
    });
}

@end
