// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

#import "PCDHealthAuditSheetController.h"
#import "PCDEnvelopeEncryptor.h"
#import "PCDUploadConfig.h"

@interface PCDHealthAuditSheetController ()
@property (nonatomic, strong) PCDDiagnosticsRunner *runner;
@property (nonatomic, strong, nullable) PCDDeviceAuthSession *authSession;
@property (nonatomic, copy) NSString *prefilledRepo;

@property (nonatomic, strong, nullable) PCDUploadClient *uploadClient;
@property (nonatomic, strong, nullable) PCDUploadServerInfo *serverInfo;
@property (nonatomic, strong, nullable) PCDDeviceAuthChallenge *activeChallenge;

@property (nonatomic, copy, nullable) NSString *resolvedPublicKeyPEM;
@property (nonatomic, copy) NSString *resolvedKeyID;
@property (nonatomic, copy, nullable) NSString *configErrorMessage;
@property (nonatomic, copy, nullable) NSString *lastAuditPath;
@property (nonatomic, copy) NSString *lastAuditJSON;

@property (nonatomic, assign) BOOL isAuditing;
@property (nonatomic, assign) BOOL isUploading;
@property (nonatomic, assign) BOOL isPollingAuth;
@property (nonatomic, assign) NSInteger pollGeneration;

@property (nonatomic, strong) NSPopUpButton *windowPopup;
@property (nonatomic, strong) NSButton *runAuditButton;
@property (nonatomic, strong) NSTextField *summaryLabel;
@property (nonatomic, strong) NSTextView *jsonTextView;
@property (nonatomic, strong) NSButton *weeklyScheduleCheckbox;
@property (nonatomic, strong) NSButton *openAuditsFolderButton;

@property (nonatomic, strong) NSTextField *authStatusLabel;
@property (nonatomic, strong) NSButton *signInButton;
@property (nonatomic, strong) NSButton *openDeviceAuthButton;
@property (nonatomic, strong) NSTextField *deviceCodeField;

@property (nonatomic, strong) NSTextField *statusLabel;
@property (nonatomic, strong) NSProgressIndicator *progressBar;
@property (nonatomic, strong) NSButton *jsonCopyButton;
@property (nonatomic, strong) NSButton *saveAsButton;
@property (nonatomic, strong) NSButton *submitButton;
@property (nonatomic, strong) NSButton *closeButton;

@property (nonatomic, weak, nullable) NSWindow *hostWindow;
@property (nonatomic, copy, nullable) void (^sheetCompletion)(void);
@end

@implementation PCDHealthAuditSheetController {
    volatile BOOL _cancelRequested;
}

- (BOOL)isWorking {
    return self.isAuditing || self.isUploading;
}

- (instancetype)initWithRunner:(PCDDiagnosticsRunner *)runner
               existingSession:(nullable PCDDeviceAuthSession *)existingSession
                 prefilledRepo:(nullable NSString *)prefilledRepo {
    NSRect frame = NSMakeRect(0, 0, 660, 580);
    NSWindow *win = [[NSWindow alloc] initWithContentRect:frame
                                                styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskResizable)
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.title = @"Local Health Audit";
    win.minSize = NSMakeSize(600, 500);

    self = [super initWithWindow:win];
    if (self) {
        _runner = runner ?: [[PCDDiagnosticsRunner alloc] init];
        _authSession = (existingSession && !existingSession.isExpired) ? existingSession : nil;
        _prefilledRepo = [prefilledRepo copy] ?: @"";
        _lastAuditJSON = @"";
        _resolvedKeyID = [PCDUploadClient resolveRecipientKeyID];

        NSError *cfgErr = nil;
        NSURL *endpoint = [PCDUploadClient resolveEndpointURLWithError:&cfgErr];
        if (endpoint) {
            _uploadClient = [[PCDUploadClient alloc] initWithEndpointURL:endpoint error:&cfgErr];
        }
        if (!cfgErr) {
            _resolvedPublicKeyPEM = [PCDUploadClient resolveRecipientPublicKeyPEMWithError:&cfgErr];
        }
        if (cfgErr) {
            _configErrorMessage = cfgErr.localizedDescription;
        }

        [self buildUI];
        [self updateControlsState];
        [self fetchServerInfo];
    }
    return self;
}

- (NSTextField *)makeLabel:(NSString *)text font:(NSFont *)font color:(NSColor *)color {
    NSTextField *label = [[NSTextField alloc] initWithFrame:NSZeroRect];
    label.stringValue = text ?: @"";
    label.bezeled = NO;
    label.drawsBackground = NO;
    label.editable = NO;
    label.selectable = NO;
    label.font = font;
    label.textColor = color;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    return label;
}

- (void)buildUI {
    NSView *content = self.window.contentView;
    content.translatesAutoresizingMaskIntoConstraints = YES;

    NSTextField *titleLabel = [self makeLabel:@"Local Health Audit"
                                         font:[NSFont systemFontOfSize:16 weight:NSFontWeightSemibold]
                                        color:NSColor.labelColor];
    NSTextField *subtitleLabel = [self makeLabel:@"Generates a small, PII-free structured summary locally (no raw logs, usernames, serials, or paths). Review every line before sharing."
                                            font:[NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular]
                                           color:NSColor.secondaryLabelColor];
    subtitleLabel.lineBreakMode = NSLineBreakByWordWrapping;
    subtitleLabel.usesSingleLineMode = NO;
    subtitleLabel.preferredMaxLayoutWidth = 620;

    NSTextField *winTitle = [self makeLabel:@"Log Window:"
                                       font:[NSFont systemFontOfSize:12 weight:NSFontWeightMedium]
                                      color:NSColor.labelColor];
    self.windowPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.windowPopup.translatesAutoresizingMaskIntoConstraints = NO;
    [self.windowPopup addItemsWithTitles:[PCDDiagnosticsRunner healthAuditWindows]];
    [self.windowPopup selectItemWithTitle:@"24h"];

    self.runAuditButton = [NSButton buttonWithTitle:@"Run Health Audit" target:self action:@selector(onRunAudit:)];
    self.runAuditButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.summaryLabel = [self makeLabel:@"Click \"Run Health Audit\" to scan local Fault/Error templates, DiagnosticReports headers, and Sandbox denials."
                                   font:[NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium]
                                  color:NSColor.secondaryLabelColor];
    self.summaryLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    NSScrollView *scrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scrollView.hasVerticalScroller = YES;
    scrollView.hasHorizontalScroller = YES;
    scrollView.borderType = NSBezelBorder;
    scrollView.translatesAutoresizingMaskIntoConstraints = NO;

    self.jsonTextView = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 620, 220)];
    self.jsonTextView.editable = NO;
    self.jsonTextView.selectable = YES;
    self.jsonTextView.richText = NO;
    self.jsonTextView.usesFindBar = YES;
    self.jsonTextView.font = [NSFont userFixedPitchFontOfSize:11.0];
    self.jsonTextView.textColor = NSColor.labelColor;
    self.jsonTextView.backgroundColor = NSColor.textBackgroundColor;
    self.jsonTextView.autoresizingMask = NSViewWidthSizable;
    self.jsonTextView.textContainer.widthTracksTextView = NO;
    self.jsonTextView.textContainer.containerSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    scrollView.documentView = self.jsonTextView;

    // Weekly local schedule box (strictly local, opt-in)
    self.weeklyScheduleCheckbox = [NSButton checkboxWithTitle:@"Run weekly local health audit (Sundays 10:00, saved locally only — never uploads automatically)"
                                                       target:self
                                                       action:@selector(onToggleWeeklySchedule:)];
    self.weeklyScheduleCheckbox.state = [PCDDiagnosticsRunner isWeeklyHealthScheduleInstalled] ? NSControlStateValueOn : NSControlStateValueOff;
    self.weeklyScheduleCheckbox.translatesAutoresizingMaskIntoConstraints = NO;

    self.openAuditsFolderButton = [NSButton buttonWithTitle:@"Open Folder" target:self action:@selector(onOpenAuditsFolder:)];
    self.openAuditsFolderButton.translatesAutoresizingMaskIntoConstraints = NO;

    // Optional volunteer submission box
    NSBox *uploadBox = [[NSBox alloc] initWithFrame:NSZeroRect];
    uploadBox.boxType = NSBoxCustom;
    uploadBox.cornerRadius = 5.0;
    uploadBox.borderWidth = 1.0;
    if (@available(macOS 10.14, *)) {
        uploadBox.borderColor = [NSColor separatorColor];
    } else {
        uploadBox.borderColor = [NSColor gridColor];
    }
    uploadBox.fillColor = [NSColor controlBackgroundColor];
    uploadBox.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField *authTitle = [self makeLabel:@"Volunteer Upload (Optional):"
                                        font:[NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium]
                                       color:NSColor.labelColor];
    self.authStatusLabel = [self makeLabel:@"Not signed in (ephemeral GitHub session kept in memory only)"
                                      font:[NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular]
                                     color:NSColor.secondaryLabelColor];
    self.authStatusLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    self.signInButton = [NSButton buttonWithTitle:@"Sign in with GitHub" target:self action:@selector(onSignInOrOut:)];
    self.signInButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.deviceCodeField = [self makeLabel:@""
                                      font:[NSFont userFixedPitchFontOfSize:12.0]
                                     color:NSColor.labelColor];
    self.deviceCodeField.selectable = YES;
    self.deviceCodeField.hidden = YES;

    self.openDeviceAuthButton = [NSButton buttonWithTitle:@"Open github.com/login/device" target:self action:@selector(onOpenDeviceAuth:)];
    self.openDeviceAuthButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.openDeviceAuthButton.hidden = YES;

    for (NSView *v in @[authTitle, self.authStatusLabel, self.signInButton, self.deviceCodeField, self.openDeviceAuthButton]) {
        [uploadBox addSubview:v];
    }

    self.statusLabel = [self makeLabel:@"Ready"
                                  font:[NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular]
                                 color:NSColor.secondaryLabelColor];
    self.statusLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    self.progressBar = [[NSProgressIndicator alloc] initWithFrame:NSZeroRect];
    self.progressBar.style = NSProgressIndicatorStyleBar;
    self.progressBar.indeterminate = NO;
    self.progressBar.minValue = 0.0;
    self.progressBar.maxValue = 100.0;
    self.progressBar.doubleValue = 0.0;
    self.progressBar.translatesAutoresizingMaskIntoConstraints = NO;

    self.jsonCopyButton = [NSButton buttonWithTitle:@"Copy JSON" target:self action:@selector(onCopyJSON:)];
    self.jsonCopyButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.saveAsButton = [NSButton buttonWithTitle:@"Save As..." target:self action:@selector(onSaveAs:)];
    self.saveAsButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.submitButton = [NSButton buttonWithTitle:@"Submit Encrypted Summary" target:self action:@selector(onSubmitSummary:)];
    self.submitButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.closeButton = [NSButton buttonWithTitle:@"Close" target:self action:@selector(onClose:)];
    self.closeButton.keyEquivalent = @"\x1b";
    self.closeButton.translatesAutoresizingMaskIntoConstraints = NO;

    for (NSView *v in @[
        titleLabel, subtitleLabel,
        winTitle, self.windowPopup, self.runAuditButton,
        self.summaryLabel, scrollView,
        self.weeklyScheduleCheckbox, self.openAuditsFolderButton,
        uploadBox, self.statusLabel, self.progressBar,
        self.jsonCopyButton, self.saveAsButton, self.submitButton, self.closeButton,
    ]) {
        [content addSubview:v];
    }

    CGFloat pad = 18.0;
    [NSLayoutConstraint activateConstraints:@[
        [titleLabel.topAnchor constraintEqualToAnchor:content.topAnchor constant:pad],
        [titleLabel.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:content.trailingAnchor constant:-pad],

        [subtitleLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:4],
        [subtitleLabel.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [subtitleLabel.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        [winTitle.topAnchor constraintEqualToAnchor:subtitleLabel.bottomAnchor constant:12],
        [winTitle.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.windowPopup.centerYAnchor constraintEqualToAnchor:winTitle.centerYAnchor],
        [self.windowPopup.leadingAnchor constraintEqualToAnchor:winTitle.trailingAnchor constant:8],
        [self.windowPopup.widthAnchor constraintEqualToConstant:90],
        [self.runAuditButton.centerYAnchor constraintEqualToAnchor:winTitle.centerYAnchor],
        [self.runAuditButton.leadingAnchor constraintEqualToAnchor:self.windowPopup.trailingAnchor constant:10],

        [self.summaryLabel.topAnchor constraintEqualToAnchor:winTitle.bottomAnchor constant:10],
        [self.summaryLabel.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.summaryLabel.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        [scrollView.topAnchor constraintEqualToAnchor:self.summaryLabel.bottomAnchor constant:8],
        [scrollView.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [scrollView.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],
        [scrollView.heightAnchor constraintGreaterThanOrEqualToConstant:200],

        [self.weeklyScheduleCheckbox.topAnchor constraintEqualToAnchor:scrollView.bottomAnchor constant:12],
        [self.weeklyScheduleCheckbox.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.openAuditsFolderButton.centerYAnchor constraintEqualToAnchor:self.weeklyScheduleCheckbox.centerYAnchor],
        [self.openAuditsFolderButton.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.weeklyScheduleCheckbox.trailingAnchor constant:8],
        [self.openAuditsFolderButton.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        [uploadBox.topAnchor constraintEqualToAnchor:self.weeklyScheduleCheckbox.bottomAnchor constant:12],
        [uploadBox.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [uploadBox.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        [authTitle.topAnchor constraintEqualToAnchor:uploadBox.topAnchor constant:8],
        [authTitle.leadingAnchor constraintEqualToAnchor:uploadBox.leadingAnchor constant:10],
        [self.signInButton.centerYAnchor constraintEqualToAnchor:authTitle.centerYAnchor],
        [self.signInButton.trailingAnchor constraintEqualToAnchor:uploadBox.trailingAnchor constant:-10],

        [self.authStatusLabel.topAnchor constraintEqualToAnchor:authTitle.bottomAnchor constant:4],
        [self.authStatusLabel.leadingAnchor constraintEqualToAnchor:uploadBox.leadingAnchor constant:10],
        [self.authStatusLabel.trailingAnchor constraintEqualToAnchor:uploadBox.trailingAnchor constant:-10],

        [self.deviceCodeField.topAnchor constraintEqualToAnchor:self.authStatusLabel.bottomAnchor constant:4],
        [self.deviceCodeField.leadingAnchor constraintEqualToAnchor:uploadBox.leadingAnchor constant:10],
        [self.openDeviceAuthButton.centerYAnchor constraintEqualToAnchor:self.deviceCodeField.centerYAnchor],
        [self.openDeviceAuthButton.leadingAnchor constraintEqualToAnchor:self.deviceCodeField.trailingAnchor constant:10],
        [self.openDeviceAuthButton.bottomAnchor constraintEqualToAnchor:uploadBox.bottomAnchor constant:-8],

        [self.statusLabel.topAnchor constraintEqualToAnchor:uploadBox.bottomAnchor constant:10],
        [self.statusLabel.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.statusLabel.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        [self.progressBar.topAnchor constraintEqualToAnchor:self.statusLabel.bottomAnchor constant:6],
        [self.progressBar.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.progressBar.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        [self.jsonCopyButton.topAnchor constraintEqualToAnchor:self.progressBar.bottomAnchor constant:12],
        [self.jsonCopyButton.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.jsonCopyButton.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-pad],

        [self.saveAsButton.centerYAnchor constraintEqualToAnchor:self.jsonCopyButton.centerYAnchor],
        [self.saveAsButton.leadingAnchor constraintEqualToAnchor:self.jsonCopyButton.trailingAnchor constant:8],

        [self.closeButton.centerYAnchor constraintEqualToAnchor:self.jsonCopyButton.centerYAnchor],
        [self.closeButton.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        [self.submitButton.centerYAnchor constraintEqualToAnchor:self.jsonCopyButton.centerYAnchor],
        [self.submitButton.trailingAnchor constraintEqualToAnchor:self.closeButton.leadingAnchor constant:-8],
    ]];
}

- (void)beginSheetModalForWindow:(NSWindow *)parentWindow completion:(nullable void (^)(void))completion {
    self.hostWindow = parentWindow;
    self.sheetCompletion = completion;
    [parentWindow beginSheet:self.window completionHandler:^(NSModalResponse returnCode) {
        (void)returnCode;
        self->_cancelRequested = YES;
        self.pollGeneration++;
        [self.uploadClient invalidate];
        if (self.sheetCompletion) {
            void (^cb)(void) = self.sheetCompletion;
            self.sheetCompletion = nil;
            cb();
        }
    }];
}

- (void)fetchServerInfo {
    if (!self.uploadClient) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    [self.uploadClient fetchServerInfoWithCompletion:^(PCDUploadServerInfo * _Nullable info, NSError * _Nullable error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            if (info && !error) {
                strongSelf.serverInfo = info;
                [strongSelf updateControlsState];
            }
        });
    }];
}

- (void)updateControlsState {
    BOOL hasAudit = (self.lastAuditJSON.length > 0 && self.lastAuditPath.length > 0);
    BOOL signedIn = (self.authSession != nil && !self.authSession.isExpired);
    BOOL serverAllows = (self.serverInfo == nil || self.serverInfo.healthAuditEnabled);

    BOOL working = self.isWorking;
    self.windowPopup.enabled = !working;
    self.runAuditButton.enabled = !working;
    self.weeklyScheduleCheckbox.enabled = !working;
    self.jsonCopyButton.enabled = (!working && hasAudit);
    self.saveAsButton.enabled = (!working && hasAudit);
    self.signInButton.enabled = (!working && !self.isPollingAuth && self.uploadClient != nil && serverAllows);
    self.submitButton.enabled = (!working && hasAudit && signedIn && serverAllows && self.configErrorMessage.length == 0);
    self.closeButton.enabled = !self.isAuditing;
    self.closeButton.title = self.isUploading ? @"Cancel" : @"Close";

    if (signedIn) {
        self.authStatusLabel.stringValue = [NSString stringWithFormat:@"Signed in as @%@ (ephemeral in-memory session; encrypted .pcenc v1 upload)",
                                            self.authSession.githubLogin.length > 0 ? self.authSession.githubLogin : @"github-user"];
        self.signInButton.title = @"Sign Out";
        self.deviceCodeField.hidden = YES;
        self.openDeviceAuthButton.hidden = YES;
    } else if (self.isPollingAuth && self.activeChallenge) {
        self.authStatusLabel.stringValue = @"Enter this code on GitHub to authorize your ephemeral upload session:";
        self.deviceCodeField.stringValue = [NSString stringWithFormat:@"Code: %@", self.activeChallenge.userCode];
        self.deviceCodeField.hidden = NO;
        self.openDeviceAuthButton.hidden = NO;
        self.signInButton.title = @"Cancel Sign-In";
    } else if (!serverAllows) {
        self.authStatusLabel.stringValue = @"Volunteer health-audit intake is currently disabled on the server. Use Copy JSON or Save As instead.";
        self.signInButton.title = @"Sign in with GitHub";
        self.deviceCodeField.hidden = YES;
        self.openDeviceAuthButton.hidden = YES;
    } else if (self.configErrorMessage.length > 0) {
        self.authStatusLabel.stringValue = [NSString stringWithFormat:@"Upload unavailable: %@", self.configErrorMessage];
        self.signInButton.title = @"Sign in with GitHub";
        self.deviceCodeField.hidden = YES;
        self.openDeviceAuthButton.hidden = YES;
    } else {
        NSInteger weeklyLimit = self.serverInfo ? self.serverInfo.healthAuditWeeklyUploads : kPCDDefaultHealthAuditWeeklyUploads;
        NSInteger retention = self.serverInfo ? self.serverInfo.healthAuditRetentionDays : kPCDDefaultHealthAuditRetentionDays;
        self.authStatusLabel.stringValue = [NSString stringWithFormat:@"Sign in with GitHub to submit encrypted summary (max %ld/week, auto-deletes after %ld days).",
                                            (long)weeklyLimit, (long)retention];
        self.signInButton.title = @"Sign in with GitHub";
        self.deviceCodeField.hidden = YES;
        self.openDeviceAuthButton.hidden = YES;
    }
}

- (void)loadAuditSummaryFromJSONString:(NSString *)jsonText path:(NSString *)path {
    self.lastAuditJSON = jsonText ?: @"";
    self.lastAuditPath = path;
    self.jsonTextView.string = self.lastAuditJSON;

    NSData *data = [self.lastAuditJSON dataUsingEncoding:NSUTF8StringEncoding];
    id parsed = data.length > 0 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if ([parsed isKindOfClass:[NSDictionary class]]) {
        NSDictionary *summary = ((NSDictionary *)parsed)[@"summary"];
        if ([summary isKindOfClass:[NSDictionary class]]) {
            long long faults = [summary[@"total_faults"] longLongValue];
            long long errors = [summary[@"total_errors"] longLongValue];
            long long crashes = [summary[@"crash_reports_7d"] longLongValue];
            long long panics = [summary[@"kernel_panics_7d"] longLongValue];
            long long sbx = [summary[@"sandbox_denials"] longLongValue];
            double kb = (double)data.length / 1024.0;
            self.summaryLabel.stringValue = [NSString stringWithFormat:@"Faults: %lld  |  Errors: %lld  |  Crashes (7d): %lld  |  Panics (7d): %lld  |  Sandbox denials: %lld  (%.1f KB)",
                                             faults, errors, crashes, panics, sbx, kb];
            return;
        }
    }
    self.summaryLabel.stringValue = [NSString stringWithFormat:@"Loaded %lu bytes from %@", (unsigned long)data.length, path.lastPathComponent ?: @"health audit"];
}

- (void)onRunAudit:(id)sender {
    (void)sender;
    if (self.isWorking) {
        return;
    }
    NSString *win = self.windowPopup.titleOfSelectedItem ?: @"24h";
    self.isAuditing = YES;
    self.statusLabel.stringValue = [NSString stringWithFormat:@"Scanning local Fault/Error templates (%@) and DiagnosticReports...", win];
    self.progressBar.indeterminate = YES;
    [self.progressBar startAnimation:nil];
    [self updateControlsState];

    __weak typeof(self) weakSelf = self;
    [self.runner runHealthAuditWithWindow:win
                          outputDirectory:[PCDDiagnosticsRunner healthAuditsDirectory]
                                   onLine:^(NSString *line) {
        if (weakSelf.onOutputLogLine) {
            weakSelf.onOutputLogLine(line);
        }
    }
                               completion:^(PCDDiagnosticsResult *result) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf.progressBar stopAnimation:nil];
            strongSelf.progressBar.indeterminate = NO;
            strongSelf.isAuditing = NO;

            if (result.succeeded && result.bundlePaths.count > 0) {
                NSString *jsonPath = result.bundlePaths.firstObject;
                NSError *readErr = nil;
                NSString *jsonText = [NSString stringWithContentsOfFile:jsonPath encoding:NSUTF8StringEncoding error:&readErr];
                if (jsonText.length > 0) {
                    [strongSelf loadAuditSummaryFromJSONString:jsonText path:jsonPath];
                    strongSelf.progressBar.doubleValue = 100.0;
                    strongSelf.statusLabel.stringValue = [NSString stringWithFormat:@"Saved local audit: %@", jsonPath.lastPathComponent];
                } else {
                    strongSelf.progressBar.doubleValue = 0.0;
                    strongSelf.statusLabel.stringValue = readErr.localizedDescription ?: @"Could not read generated health audit JSON.";
                }
            } else {
                strongSelf.progressBar.doubleValue = 0.0;
                strongSelf.statusLabel.stringValue = result.errorMessage.length > 0 ? result.errorMessage : @"Health audit failed.";
            }
            [strongSelf updateControlsState];
        });
    }];
}

- (void)onToggleWeeklySchedule:(id)sender {
    (void)sender;
    BOOL enable = (self.weeklyScheduleCheckbox.state == NSControlStateValueOn);
    NSError *err = nil;
    BOOL ok = enable
        ? [PCDDiagnosticsRunner installWeeklyHealthScheduleWithError:&err]
        : [PCDDiagnosticsRunner uninstallWeeklyHealthScheduleWithError:&err];
    if (!ok) {
        self.weeklyScheduleCheckbox.state = enable ? NSControlStateValueOff : NSControlStateValueOn;
        self.statusLabel.stringValue = err.localizedDescription ?: @"Could not update weekly schedule.";
        return;
    }
    self.statusLabel.stringValue = enable
        ? @"Weekly local schedule enabled (Sundays 10:00, saved locally only)."
        : @"Weekly local schedule removed.";
}

- (void)onOpenAuditsFolder:(id)sender {
    (void)sender;
    NSString *dir = [PCDDiagnosticsRunner healthAuditsDirectory];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:dir]];
}

- (void)onCopyJSON:(id)sender {
    (void)sender;
    if (self.lastAuditJSON.length == 0) {
        return;
    }
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb setString:self.lastAuditJSON forType:NSPasteboardTypeString];
    self.statusLabel.stringValue = @"Copied structured health audit JSON to clipboard.";
}

- (void)onSaveAs:(id)sender {
    (void)sender;
    if (self.lastAuditJSON.length == 0) {
        return;
    }
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.nameFieldStringValue = self.lastAuditPath.lastPathComponent ?: @"patchcraft-health-audit.json";
    panel.canCreateDirectories = YES;
    if ([panel runModal] == NSModalResponseOK && panel.URL) {
        NSError *err = nil;
        if ([self.lastAuditJSON writeToURL:panel.URL atomically:YES encoding:NSUTF8StringEncoding error:&err]) {
            self.statusLabel.stringValue = [NSString stringWithFormat:@"Saved copy to %@", panel.URL.path];
        } else {
            self.statusLabel.stringValue = err.localizedDescription ?: @"Failed to save file.";
        }
    }
}

- (void)onSignInOrOut:(id)sender {
    (void)sender;
    if (self.isPollingAuth) {
        self.isPollingAuth = NO;
        self.pollGeneration++;
        self.activeChallenge = nil;
        self.statusLabel.stringValue = @"GitHub sign-in cancelled.";
        [self updateControlsState];
        return;
    }
    if (self.authSession && !self.authSession.isExpired) {
        self.authSession = nil;
        if (self.onAuthSessionChanged) {
            self.onAuthSessionChanged(nil);
        }
        self.statusLabel.stringValue = @"Signed out (in-memory session cleared).";
        [self updateControlsState];
        return;
    }
    if (!self.uploadClient) {
        return;
    }

    self.isPollingAuth = YES;
    NSInteger myGen = ++self.pollGeneration;
    self.statusLabel.stringValue = @"Requesting GitHub Device Flow code...";
    [self updateControlsState];

    __weak typeof(self) weakSelf = self;
    [self.uploadClient startDeviceAuthWithCompletion:^(PCDDeviceAuthChallenge * _Nullable challenge, NSError * _Nullable error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.pollGeneration != myGen) {
                return;
            }
            if (error || !challenge) {
                strongSelf.isPollingAuth = NO;
                strongSelf.statusLabel.stringValue = error.localizedDescription ?: @"Failed to start GitHub Device Flow.";
                [strongSelf updateControlsState];
                return;
            }
            strongSelf.activeChallenge = challenge;
            NSPasteboard *pb = [NSPasteboard generalPasteboard];
            [pb clearContents];
            [pb setString:challenge.userCode forType:NSPasteboardTypeString];
            strongSelf.statusLabel.stringValue = [NSString stringWithFormat:@"Code %@ copied to clipboard. Authorize in browser...", challenge.userCode];
            [strongSelf updateControlsState];
            [strongSelf scheduleDevicePollWithGeneration:myGen delaySeconds:(NSTimeInterval)MAX(challenge.interval, 2)];
        });
    }];
}

- (void)scheduleDevicePollWithGeneration:(NSInteger)gen delaySeconds:(NSTimeInterval)delay {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.isPollingAuth || strongSelf.pollGeneration != gen || !strongSelf.activeChallenge) {
            return;
        }
        NSString *sessID = strongSelf.activeChallenge.deviceSessionID;
        NSInteger baseInterval = MAX(strongSelf.activeChallenge.interval, 2);
        [strongSelf.uploadClient pollDeviceAuthSessionID:sessID completion:^(NSString * _Nullable status, PCDDeviceAuthSession * _Nullable session, NSError * _Nullable error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) inner = weakSelf;
                if (!inner || !inner.isPollingAuth || inner.pollGeneration != gen) {
                    return;
                }
                if (error) {
                    inner.isPollingAuth = NO;
                    inner.activeChallenge = nil;
                    inner.statusLabel.stringValue = error.localizedDescription ?: @"GitHub auth polling failed.";
                    [inner updateControlsState];
                    return;
                }
                if ([status isEqualToString:@"authorized"] && session) {
                    inner.isPollingAuth = NO;
                    inner.activeChallenge = nil;
                    inner.authSession = session;
                    if (inner.onAuthSessionChanged) {
                        inner.onAuthSessionChanged(session);
                    }
                    inner.statusLabel.stringValue = [NSString stringWithFormat:@"Signed in as @%@.", session.githubLogin ?: @"github-user"];
                    [inner updateControlsState];
                    return;
                }
                if ([status isEqualToString:@"expired_token"] || [status isEqualToString:@"access_denied"]) {
                    inner.isPollingAuth = NO;
                    inner.activeChallenge = nil;
                    inner.statusLabel.stringValue = [status isEqualToString:@"access_denied"] ? @"GitHub authorization was denied." : @"Device code expired; try signing in again.";
                    [inner updateControlsState];
                    return;
                }
                NSTimeInterval nextDelay = [status isEqualToString:@"slow_down"] ? (NSTimeInterval)(baseInterval + 5) : (NSTimeInterval)baseInterval;
                [inner scheduleDevicePollWithGeneration:gen delaySeconds:nextDelay];
            });
        }];
    });
}

- (void)onOpenDeviceAuth:(id)sender {
    (void)sender;
    NSString *uri = self.activeChallenge.verificationURI.length > 0 ? self.activeChallenge.verificationURI : @"https://github.com/login/device";
    NSURL *url = [NSURL URLWithString:uri];
    if (url && ([url.scheme.lowercaseString isEqualToString:@"https"])) {
        [[NSWorkspace sharedWorkspace] openURL:url];
    }
}

- (void)onSubmitSummary:(id)sender {
    (void)sender;
    if (self.isWorking || self.lastAuditPath.length == 0 || !self.authSession || self.authSession.isExpired) {
        return;
    }
    if (!self.uploadClient || self.resolvedPublicKeyPEM.length == 0) {
        self.statusLabel.stringValue = self.configErrorMessage ?: @"Upload configuration unavailable.";
        return;
    }

    NSError *targetErr = nil;
    PCDUploadTarget *target = [PCDUploadTarget healthAuditTargetWithRepo:self.prefilledRepo error:&targetErr];
    if (!target) {
        self.statusLabel.stringValue = targetErr.localizedDescription ?: @"Invalid health-audit target.";
        return;
    }

    _cancelRequested = NO;
    self.isUploading = YES;
    self.progressBar.indeterminate = NO;
    self.progressBar.doubleValue = 5.0;
    self.statusLabel.stringValue = @"Encrypting health audit locally (.pcenc v1)...";
    [self updateControlsState];

    NSString *jsonPath = self.lastAuditPath;
    NSString *pubPEM = self.resolvedPublicKeyPEM;
    NSString *keyID = self.resolvedKeyID;
    NSString *windowTag = [NSString stringWithFormat:@"health-audit-%@", self.windowPopup.titleOfSelectedItem ?: @"24h"];
    PCDDeviceAuthSession *session = self.authSession;
    unsigned long long maxBytes = self.serverInfo ? self.serverInfo.healthAuditMaxBytes : kPCDDefaultHealthAuditMaxBytes;

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"pcd-health-up-%@", [NSUUID UUID].UUIDString]];
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @(0700)} error:nil];

        NSString *pcencName = [jsonPath.lastPathComponent stringByAppendingString:@".pcenc"];
        NSString *pcencPath = [tmpDir stringByAppendingPathComponent:pcencName];

        NSError *encErr = nil;
        PCDEnvelopeEncryptionResult *enc = [PCDEnvelopeEncryptor encryptFileAtPath:jsonPath
                                                                        outputPath:pcencPath
                                                                      publicKeyPEM:pubPEM
                                                                             keyID:keyID
                                                                       contentType:kPCDHealthAuditContentType
                                                                        cancelFlag:&self->_cancelRequested
                                                                          progress:nil
                                                                             error:&encErr];
        if (!enc) {
            [fm removeItemAtPath:tmpDir error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                strongSelf.isUploading = NO;
                strongSelf.progressBar.doubleValue = 0.0;
                strongSelf.statusLabel.stringValue = encErr.localizedDescription ?: @"Encryption failed.";
                [strongSelf updateControlsState];
            });
            return;
        }

        if (enc.envelopeBytes > maxBytes) {
            [fm removeItemAtPath:tmpDir error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                strongSelf.isUploading = NO;
                strongSelf.progressBar.doubleValue = 0.0;
                strongSelf.statusLabel.stringValue = [NSString stringWithFormat:@"Encrypted health audit (%llu bytes) exceeds %llu byte cap.", enc.envelopeBytes, maxBytes];
                [strongSelf updateControlsState];
            });
            return;
        }

        PCDUploadMetadata *meta = [[PCDUploadMetadata alloc] init];
        meta.stage = windowTag;
        meta.macModel = [PCDUploadClient hardwareModelIdentifier];
        meta.redactedIdentifiers = YES;
        meta.contentType = kPCDHealthAuditContentType;
        meta.keyID = keyID;

        [self.uploadClient uploadEncryptedFileAtPath:pcencPath
                                    originalFilename:pcencName
                                          totalBytes:enc.envelopeBytes
                                           sha256Hex:enc.envelopeSHA256Hex
                                              target:target
                                         authSession:session
                                            metadata:meta
                                          cancelFlag:&self->_cancelRequested
                                            progress:^(NSUInteger chunkIndex, NSUInteger totalChunks, double fraction, NSString *statusText) {
            (void)chunkIndex;
            (void)totalChunks;
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                strongSelf.progressBar.doubleValue = MIN(100.0, MAX(5.0, fraction * 100.0));
                if (statusText.length > 0) {
                    strongSelf.statusLabel.stringValue = statusText;
                }
            });
        }
                                          completion:^(PCDUploadCompletion * _Nullable completion, NSError * _Nullable upErr) {
            [fm removeItemAtPath:tmpDir error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                strongSelf.isUploading = NO;
                if (completion && !upErr) {
                    strongSelf.progressBar.doubleValue = 100.0;
                    strongSelf.statusLabel.stringValue = [NSString stringWithFormat:@"Submitted encrypted health audit (%@).", completion.referenceID];
                    if (strongSelf.onOutputLogLine) {
                        strongSelf.onOutputLogLine([NSString stringWithFormat:@"Submitted encrypted health audit: %@", completion.referenceID]);
                    }
                } else {
                    strongSelf.progressBar.doubleValue = 0.0;
                    strongSelf.statusLabel.stringValue = upErr.localizedDescription ?: @"Health audit upload failed.";
                }
                [strongSelf updateControlsState];
            });
        }];
    });
}

- (void)onClose:(id)sender {
    (void)sender;
    if (self.isAuditing) {
        return;
    }
    if (self.isUploading) {
        _cancelRequested = YES;
        self.statusLabel.stringValue = @"Cancelling...";
        return;
    }
    if (self.hostWindow) {
        [self.hostWindow endSheet:self.window returnCode:NSModalResponseOK];
    } else {
        [self.window close];
    }
}

@end
