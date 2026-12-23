// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

#import "PCDSendLogsSheetController.h"
#import "PCDEnvelopeEncryptor.h"
#import "PCDUploadConfig.h"

#include <sys/stat.h>

@interface PCDSendLogsSheetController () <NSTextFieldDelegate>
@property (nonatomic, copy) NSArray<NSString *> *bundlePaths;
@property (nonatomic, strong) PCDDiagnosticsOptions *optionsSnapshot;
@property (nonatomic, strong, nullable) PCDDeviceAuthSession *authSession;
@property (nonatomic, strong, nullable) PCDUploadTarget *prefilledTarget;

@property (nonatomic, strong, nullable) PCDUploadClient *uploadClient;
@property (nonatomic, strong, nullable) PCDUploadServerInfo *serverInfo;
@property (nonatomic, strong, nullable) PCDDeviceAuthChallenge *activeChallenge;
@property (nonatomic, strong, nullable) PCDUploadCompletion *lastCompletion;

@property (nonatomic, copy, nullable) NSString *resolvedPublicKeyPEM;
@property (nonatomic, copy) NSString *resolvedKeyID;
@property (nonatomic, copy, nullable) NSString *configErrorMessage;

@property (nonatomic, assign, readwrite) BOOL isWorking;
@property (nonatomic, assign) BOOL isPollingAuth;
@property (nonatomic, assign) NSInteger pollGeneration;

@property (nonatomic, strong) NSTextField *subtitleLabel;
@property (nonatomic, strong) NSTextField *sourceLabel;
@property (nonatomic, strong) NSButton *chooseZipButton;
@property (nonatomic, strong) NSButton *collectFreshCheckbox;
@property (nonatomic, strong) NSTextField *privacySummaryLabel;

@property (nonatomic, strong) NSSegmentedControl *targetSegment;
@property (nonatomic, strong) NSView *githubContainer;
@property (nonatomic, strong) NSPopUpButton *repoPopup;
@property (nonatomic, strong) NSTextField *issueInputField;
@property (nonatomic, strong) NSTextField *authStatusLabel;
@property (nonatomic, strong) NSButton *signInButton;
@property (nonatomic, strong) NSButton *openDeviceAuthButton;
@property (nonatomic, strong) NSTextField *deviceCodeField;

@property (nonatomic, strong) NSView *codeContainer;
@property (nonatomic, strong) NSTextField *uploadCodeField;

@property (nonatomic, strong) NSTextField *statusLabel;
@property (nonatomic, strong) NSProgressIndicator *progressBar;
@property (nonatomic, strong) NSView *resultRow;
@property (nonatomic, strong) NSTextField *referenceIDField;
@property (nonatomic, strong) NSButton *referenceCopyButton;
@property (nonatomic, strong) NSButton *openCommentButton;

@property (nonatomic, strong) NSButton *cancelButton;
@property (nonatomic, strong) NSButton *sendButton;

@property (nonatomic, weak, nullable) NSWindow *hostWindow;
@property (nonatomic, copy, nullable) void (^sheetCompletion)(void);
@end

@implementation PCDSendLogsSheetController {
    volatile BOOL _cancelRequested;
}

- (instancetype)initWithBundlePaths:(NSArray<NSString *> *)bundlePaths
             currentOptionsSnapshot:(PCDDiagnosticsOptions *)optionsSnapshot
                    existingSession:(nullable PCDDeviceAuthSession *)existingSession
                    prefilledTarget:(nullable PCDUploadTarget *)prefilledTarget {
    NSRect frame = NSMakeRect(0, 0, 580, 520);
    NSWindow *win = [[NSWindow alloc] initWithContentRect:frame
                                                styleMask:NSWindowStyleMaskTitled
                                                  backing:NSBackingStoreBuffered
                                                    defer:NO];
    win.title = @"Send Private Logs";

    self = [super initWithWindow:win];
    if (self) {
        _bundlePaths = [bundlePaths copy] ?: @[];
        _optionsSnapshot = optionsSnapshot ?: [[PCDDiagnosticsOptions alloc] init];
        _authSession = (existingSession && !existingSession.isExpired) ? existingSession : nil;
        _prefilledTarget = prefilledTarget;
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
        [self applyInitialState];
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

    NSTextField *titleLabel = [self makeLabel:@"Send Private Logs"
                                         font:[NSFont systemFontOfSize:16 weight:NSFontWeightSemibold]
                                        color:NSColor.labelColor];
    self.subtitleLabel = [self makeLabel:@"End-to-end encrypted before upload"
                                    font:[NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular]
                                   color:NSColor.secondaryLabelColor];
    self.subtitleLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    // Source section
    NSTextField *sourceTitle = [self makeLabel:@"Bundle:"
                                          font:[NSFont systemFontOfSize:12 weight:NSFontWeightMedium]
                                         color:NSColor.labelColor];
    self.sourceLabel = [self makeLabel:@""
                                  font:[NSFont systemFontOfSize:12 weight:NSFontWeightRegular]
                                 color:NSColor.labelColor];
    self.sourceLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    self.chooseZipButton = [NSButton buttonWithTitle:@"Choose .zip..." target:self action:@selector(onChooseZip:)];
    self.chooseZipButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.collectFreshCheckbox = [NSButton checkboxWithTitle:@"Collect a fresh single-archive bundle using current settings before sending"
                                                     target:self
                                                     action:@selector(onToggleCollectFresh:)];
    self.collectFreshCheckbox.translatesAutoresizingMaskIntoConstraints = NO;

    // Privacy disclosure box
    NSBox *privacyBox = [[NSBox alloc] initWithFrame:NSZeroRect];
    privacyBox.boxType = NSBoxCustom;
    privacyBox.cornerRadius = 5.0;
    privacyBox.borderWidth = 1.0;
    if (@available(macOS 10.14, *)) {
        privacyBox.borderColor = [NSColor separatorColor];
    } else {
        privacyBox.borderColor = [NSColor gridColor];
    }
    privacyBox.fillColor = [NSColor controlBackgroundColor];
    privacyBox.translatesAutoresizingMaskIntoConstraints = NO;

    self.privacySummaryLabel = [self makeLabel:@""
                                          font:[NSFont systemFontOfSize:11 weight:NSFontWeightRegular]
                                         color:NSColor.secondaryLabelColor];
    self.privacySummaryLabel.lineBreakMode = NSLineBreakByWordWrapping;
    self.privacySummaryLabel.usesSingleLineMode = NO;
    self.privacySummaryLabel.preferredMaxLayoutWidth = 516;
    [privacyBox addSubview:self.privacySummaryLabel];

    // Target selector
    self.targetSegment = [NSSegmentedControl segmentedControlWithLabels:@[@"GitHub Issue / PR", @"Maintainer Upload Code"]
                                                           trackingMode:NSSegmentSwitchTrackingSelectOne
                                                                 target:self
                                                                 action:@selector(onTargetSegmentChanged:)];
    self.targetSegment.selectedSegment = 0;
    self.targetSegment.translatesAutoresizingMaskIntoConstraints = NO;

    // GitHub target container
    self.githubContainer = [[NSView alloc] initWithFrame:NSZeroRect];
    self.githubContainer.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField *repoTitle = [self makeLabel:@"Repository:"
                                        font:[NSFont systemFontOfSize:12 weight:NSFontWeightMedium]
                                       color:NSColor.labelColor];
    self.repoPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.repoPopup.translatesAutoresizingMaskIntoConstraints = NO;
    [self.repoPopup addItemWithTitle:@"Paste GitHub URL or owner/repo#number"];
    [self.repoPopup setTarget:self];
    [self.repoPopup setAction:@selector(onRepoChanged:)];

    NSTextField *issueTitle = [self makeLabel:@"Issue / PR:"
                                         font:[NSFont systemFontOfSize:12 weight:NSFontWeightMedium]
                                        color:NSColor.labelColor];
    self.issueInputField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.issueInputField.placeholderString = @"https://github.com/owner/repo/issues/123 or #123";
    self.issueInputField.delegate = self;
    self.issueInputField.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField *authTitle = [self makeLabel:@"GitHub Auth:"
                                        font:[NSFont systemFontOfSize:12 weight:NSFontWeightMedium]
                                       color:NSColor.labelColor];
    self.authStatusLabel = [self makeLabel:@"Not signed in (token kept in memory only)"
                                      font:[NSFont systemFontOfSize:11.5 weight:NSFontWeightRegular]
                                     color:NSColor.secondaryLabelColor];
    self.authStatusLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    self.signInButton = [NSButton buttonWithTitle:@"Sign in with GitHub" target:self action:@selector(onSignInOrOut:)];
    self.signInButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.deviceCodeField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.deviceCodeField.editable = NO;
    self.deviceCodeField.selectable = YES;
    self.deviceCodeField.bezeled = YES;
    self.deviceCodeField.alignment = NSTextAlignmentCenter;
    self.deviceCodeField.font = [NSFont userFixedPitchFontOfSize:14.0];
    self.deviceCodeField.hidden = YES;
    self.deviceCodeField.translatesAutoresizingMaskIntoConstraints = NO;

    self.openDeviceAuthButton = [NSButton buttonWithTitle:@"Copy Code & Open GitHub" target:self action:@selector(onCopyAndOpenGitHub:)];
    self.openDeviceAuthButton.hidden = YES;
    self.openDeviceAuthButton.translatesAutoresizingMaskIntoConstraints = NO;

    for (NSView *v in @[repoTitle, self.repoPopup, issueTitle, self.issueInputField, authTitle, self.authStatusLabel, self.signInButton, self.deviceCodeField, self.openDeviceAuthButton]) {
        [self.githubContainer addSubview:v];
    }

    // Upload code container
    self.codeContainer = [[NSView alloc] initWithFrame:NSZeroRect];
    self.codeContainer.hidden = YES;
    self.codeContainer.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField *codeTitle = [self makeLabel:@"Upload Code:"
                                        font:[NSFont systemFontOfSize:12 weight:NSFontWeightMedium]
                                       color:NSColor.labelColor];
    self.uploadCodeField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.uploadCodeField.placeholderString = @"PCUP-XXXX-XXXX-XXXX";
    self.uploadCodeField.font = [NSFont userFixedPitchFontOfSize:12.5];
    self.uploadCodeField.delegate = self;
    self.uploadCodeField.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField *codeHint = [self makeLabel:@"Enter a maintainer-issued one-time code for private or Discord troubleshooting without a public GitHub issue."
                                       font:[NSFont systemFontOfSize:11 weight:NSFontWeightRegular]
                                      color:NSColor.secondaryLabelColor];
    codeHint.lineBreakMode = NSLineBreakByWordWrapping;
    codeHint.usesSingleLineMode = NO;
    codeHint.preferredMaxLayoutWidth = 440;

    for (NSView *v in @[codeTitle, self.uploadCodeField, codeHint]) {
        [self.codeContainer addSubview:v];
    }

    // Progress & result area
    self.statusLabel = [self makeLabel:@"Ready to send"
                                  font:[NSFont systemFontOfSize:12 weight:NSFontWeightMedium]
                                 color:NSColor.labelColor];
    self.statusLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    self.progressBar = [[NSProgressIndicator alloc] initWithFrame:NSZeroRect];
    self.progressBar.style = NSProgressIndicatorStyleBar;
    self.progressBar.indeterminate = NO;
    self.progressBar.minValue = 0.0;
    self.progressBar.maxValue = 100.0;
    self.progressBar.doubleValue = 0.0;
    self.progressBar.translatesAutoresizingMaskIntoConstraints = NO;

    self.resultRow = [[NSView alloc] initWithFrame:NSZeroRect];
    self.resultRow.hidden = YES;
    self.resultRow.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField *refTitle = [self makeLabel:@"Upload ID:"
                                       font:[NSFont systemFontOfSize:12 weight:NSFontWeightMedium]
                                      color:NSColor.labelColor];
    self.referenceIDField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.referenceIDField.editable = NO;
    self.referenceIDField.selectable = YES;
    self.referenceIDField.bezeled = YES;
    self.referenceIDField.font = [NSFont userFixedPitchFontOfSize:12.0];
    self.referenceIDField.translatesAutoresizingMaskIntoConstraints = NO;

    self.referenceCopyButton = [NSButton buttonWithTitle:@"Copy ID" target:self action:@selector(onCopyReferenceID:)];
    self.referenceCopyButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.openCommentButton = [NSButton buttonWithTitle:@"Open Comment" target:self action:@selector(onOpenComment:)];
    self.openCommentButton.hidden = YES;
    self.openCommentButton.translatesAutoresizingMaskIntoConstraints = NO;

    for (NSView *v in @[refTitle, self.referenceIDField, self.referenceCopyButton, self.openCommentButton]) {
        [self.resultRow addSubview:v];
    }

    // Bottom actions
    self.cancelButton = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(onCancelOrClose:)];
    self.cancelButton.keyEquivalent = @"\033";
    self.cancelButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.sendButton = [NSButton buttonWithTitle:@"Encrypt & Send" target:self action:@selector(onSend:)];
    self.sendButton.keyEquivalent = @"\r";
    self.sendButton.translatesAutoresizingMaskIntoConstraints = NO;

    for (NSView *v in @[
        titleLabel, self.subtitleLabel,
        sourceTitle, self.sourceLabel, self.chooseZipButton, self.collectFreshCheckbox,
        privacyBox,
        self.targetSegment, self.githubContainer, self.codeContainer,
        self.statusLabel, self.progressBar, self.resultRow,
        self.cancelButton, self.sendButton,
    ]) {
        [content addSubview:v];
    }

    CGFloat pad = 18.0;
    CGFloat labelW = 90.0;

    [NSLayoutConstraint activateConstraints:@[
        [titleLabel.topAnchor constraintEqualToAnchor:content.topAnchor constant:pad],
        [titleLabel.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],

        [self.subtitleLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:3],
        [self.subtitleLabel.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.subtitleLabel.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        [sourceTitle.topAnchor constraintEqualToAnchor:self.subtitleLabel.bottomAnchor constant:16],
        [sourceTitle.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [sourceTitle.widthAnchor constraintEqualToConstant:labelW],
        [self.sourceLabel.centerYAnchor constraintEqualToAnchor:sourceTitle.centerYAnchor],
        [self.sourceLabel.leadingAnchor constraintEqualToAnchor:sourceTitle.trailingAnchor constant:8],
        [self.chooseZipButton.centerYAnchor constraintEqualToAnchor:sourceTitle.centerYAnchor],
        [self.chooseZipButton.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.sourceLabel.trailingAnchor constant:8],
        [self.chooseZipButton.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        [self.collectFreshCheckbox.topAnchor constraintEqualToAnchor:sourceTitle.bottomAnchor constant:10],
        [self.collectFreshCheckbox.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],

        [privacyBox.topAnchor constraintEqualToAnchor:self.collectFreshCheckbox.bottomAnchor constant:12],
        [privacyBox.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [privacyBox.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        [self.privacySummaryLabel.topAnchor constraintEqualToAnchor:privacyBox.topAnchor constant:8],
        [self.privacySummaryLabel.bottomAnchor constraintEqualToAnchor:privacyBox.bottomAnchor constant:-8],
        [self.privacySummaryLabel.leadingAnchor constraintEqualToAnchor:privacyBox.leadingAnchor constant:10],
        [self.privacySummaryLabel.trailingAnchor constraintEqualToAnchor:privacyBox.trailingAnchor constant:-10],

        [self.targetSegment.topAnchor constraintEqualToAnchor:privacyBox.bottomAnchor constant:14],
        [self.targetSegment.centerXAnchor constraintEqualToAnchor:content.centerXAnchor],

        [self.githubContainer.topAnchor constraintEqualToAnchor:self.targetSegment.bottomAnchor constant:14],
        [self.githubContainer.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.githubContainer.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],
        [self.githubContainer.heightAnchor constraintEqualToConstant:134],

        [repoTitle.topAnchor constraintEqualToAnchor:self.githubContainer.topAnchor constant:2],
        [repoTitle.leadingAnchor constraintEqualToAnchor:self.githubContainer.leadingAnchor],
        [repoTitle.widthAnchor constraintEqualToConstant:labelW],
        [self.repoPopup.centerYAnchor constraintEqualToAnchor:repoTitle.centerYAnchor],
        [self.repoPopup.leadingAnchor constraintEqualToAnchor:repoTitle.trailingAnchor constant:8],
        [self.repoPopup.trailingAnchor constraintEqualToAnchor:self.githubContainer.trailingAnchor],

        [issueTitle.topAnchor constraintEqualToAnchor:repoTitle.bottomAnchor constant:14],
        [issueTitle.leadingAnchor constraintEqualToAnchor:self.githubContainer.leadingAnchor],
        [issueTitle.widthAnchor constraintEqualToConstant:labelW],
        [self.issueInputField.centerYAnchor constraintEqualToAnchor:issueTitle.centerYAnchor],
        [self.issueInputField.leadingAnchor constraintEqualToAnchor:issueTitle.trailingAnchor constant:8],
        [self.issueInputField.trailingAnchor constraintEqualToAnchor:self.githubContainer.trailingAnchor],

        [authTitle.topAnchor constraintEqualToAnchor:issueTitle.bottomAnchor constant:16],
        [authTitle.leadingAnchor constraintEqualToAnchor:self.githubContainer.leadingAnchor],
        [authTitle.widthAnchor constraintEqualToConstant:labelW],
        [self.authStatusLabel.centerYAnchor constraintEqualToAnchor:authTitle.centerYAnchor],
        [self.authStatusLabel.leadingAnchor constraintEqualToAnchor:authTitle.trailingAnchor constant:8],
        [self.signInButton.centerYAnchor constraintEqualToAnchor:authTitle.centerYAnchor],
        [self.signInButton.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.authStatusLabel.trailingAnchor constant:8],
        [self.signInButton.trailingAnchor constraintEqualToAnchor:self.githubContainer.trailingAnchor],

        [self.deviceCodeField.topAnchor constraintEqualToAnchor:authTitle.bottomAnchor constant:12],
        [self.deviceCodeField.leadingAnchor constraintEqualToAnchor:authTitle.trailingAnchor constant:8],
        [self.deviceCodeField.widthAnchor constraintEqualToConstant:130],
        [self.openDeviceAuthButton.centerYAnchor constraintEqualToAnchor:self.deviceCodeField.centerYAnchor],
        [self.openDeviceAuthButton.leadingAnchor constraintEqualToAnchor:self.deviceCodeField.trailingAnchor constant:10],

        // Code container overlays the exact same slot as githubContainer
        [self.codeContainer.topAnchor constraintEqualToAnchor:self.githubContainer.topAnchor],
        [self.codeContainer.leadingAnchor constraintEqualToAnchor:self.githubContainer.leadingAnchor],
        [self.codeContainer.trailingAnchor constraintEqualToAnchor:self.githubContainer.trailingAnchor],
        [self.codeContainer.heightAnchor constraintEqualToAnchor:self.githubContainer.heightAnchor],

        [codeTitle.topAnchor constraintEqualToAnchor:self.codeContainer.topAnchor constant:8],
        [codeTitle.leadingAnchor constraintEqualToAnchor:self.codeContainer.leadingAnchor],
        [codeTitle.widthAnchor constraintEqualToConstant:labelW],
        [self.uploadCodeField.centerYAnchor constraintEqualToAnchor:codeTitle.centerYAnchor],
        [self.uploadCodeField.leadingAnchor constraintEqualToAnchor:codeTitle.trailingAnchor constant:8],
        [self.uploadCodeField.trailingAnchor constraintEqualToAnchor:self.codeContainer.trailingAnchor],

        [codeHint.topAnchor constraintEqualToAnchor:self.uploadCodeField.bottomAnchor constant:10],
        [codeHint.leadingAnchor constraintEqualToAnchor:codeTitle.trailingAnchor constant:8],
        [codeHint.trailingAnchor constraintEqualToAnchor:self.codeContainer.trailingAnchor],

        [self.statusLabel.topAnchor constraintEqualToAnchor:self.githubContainer.bottomAnchor constant:12],
        [self.statusLabel.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.statusLabel.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        [self.progressBar.topAnchor constraintEqualToAnchor:self.statusLabel.bottomAnchor constant:6],
        [self.progressBar.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.progressBar.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        [self.resultRow.topAnchor constraintEqualToAnchor:self.progressBar.bottomAnchor constant:10],
        [self.resultRow.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.resultRow.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],
        [self.resultRow.heightAnchor constraintEqualToConstant:26],

        [refTitle.centerYAnchor constraintEqualToAnchor:self.resultRow.centerYAnchor],
        [refTitle.leadingAnchor constraintEqualToAnchor:self.resultRow.leadingAnchor],
        [refTitle.widthAnchor constraintEqualToConstant:labelW],
        [self.referenceIDField.centerYAnchor constraintEqualToAnchor:self.resultRow.centerYAnchor],
        [self.referenceIDField.leadingAnchor constraintEqualToAnchor:refTitle.trailingAnchor constant:8],
        [self.referenceIDField.widthAnchor constraintEqualToConstant:175],
        [self.referenceCopyButton.centerYAnchor constraintEqualToAnchor:self.resultRow.centerYAnchor],
        [self.referenceCopyButton.leadingAnchor constraintEqualToAnchor:self.referenceIDField.trailingAnchor constant:8],
        [self.openCommentButton.centerYAnchor constraintEqualToAnchor:self.resultRow.centerYAnchor],
        [self.openCommentButton.leadingAnchor constraintEqualToAnchor:self.referenceCopyButton.trailingAnchor constant:8],

        [self.cancelButton.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-pad],
        [self.cancelButton.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.sendButton.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-pad],
        [self.sendButton.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],
    ]];
}

- (void)applyInitialState {
    BOOL hasExisting = self.bundlePaths.count > 0;
    self.collectFreshCheckbox.state = hasExisting ? NSControlStateValueOff : NSControlStateValueOn;

    if (self.prefilledTarget) {
        if (self.prefilledTarget.type == PCDUploadTargetTypeUploadCode) {
            self.targetSegment.selectedSegment = 1;
            self.uploadCodeField.stringValue = self.prefilledTarget.uploadCode ?: @"";
        } else {
            self.targetSegment.selectedSegment = 0;
            self.issueInputField.stringValue = [NSString stringWithFormat:@"%@#%ld", self.prefilledTarget.repo, (long)self.prefilledTarget.issueNumber];
        }
    }

    [self updateTargetVisibility];
    [self updateSourceAndPrivacyUI];
    [self updateAuthUI];
    [self updateButtons];

    if (self.configErrorMessage.length > 0) {
        self.statusLabel.stringValue = self.configErrorMessage;
    }
}

- (void)beginSheetModalForWindow:(NSWindow *)parentWindow completion:(nullable void (^)(void))completion {
    self.hostWindow = parentWindow;
    self.sheetCompletion = completion;
    if (!self.collectSingleArchiveHandler && self.bundlePaths.count == 0) {
        self.collectFreshCheckbox.state = NSControlStateValueOff;
    }
    [self updateSourceAndPrivacyUI];
    [self updateButtons];
    [self fetchServerInfo];

    [parentWindow beginSheet:self.window completionHandler:^(NSModalResponse returnCode) {
        (void)returnCode;
        self.pollGeneration++;
        self->_cancelRequested = YES;
        [self.uploadClient invalidate];
        if (self.sheetCompletion) {
            self.sheetCompletion();
        }
    }];
}

- (void)fetchServerInfo {
    if (!self.uploadClient) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    [self.uploadClient fetchServerInfoWithCompletion:^(PCDUploadServerInfo *info, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            if (info) {
                strongSelf.serverInfo = info;
                [strongSelf populateReposFromServerInfo:info];
                [strongSelf updateSourceAndPrivacyUI];
                if (info.acceptedKeyIDs.count > 0 && ![info.acceptedKeyIDs containsObject:strongSelf.resolvedKeyID]) {
                    strongSelf.configErrorMessage = [NSString stringWithFormat:@"Pinned encryption key '%@' is no longer accepted by the server. Please update PatchCraft Diagnostics.", strongSelf.resolvedKeyID];
                    strongSelf.statusLabel.stringValue = strongSelf.configErrorMessage;
                    [strongSelf updateButtons];
                }
            } else if (err && strongSelf.configErrorMessage.length == 0) {
                strongSelf.subtitleLabel.stringValue = [NSString stringWithFormat:@"Endpoint: %@ (offline or unreachable: %@)",
                                                        strongSelf.uploadClient.endpointURL.host ?: @"",
                                                        err.localizedDescription ?: @"error"];
            }
        });
    }];
}

- (void)populateReposFromServerInfo:(PCDUploadServerInfo *)info {
    [self.repoPopup removeAllItems];
    [self.repoPopup addItemWithTitle:@"Paste GitHub URL or owner/repo#number"];
    for (PCDUploadRepoInfo *ri in info.repos) {
        NSString *title = ri.requiresNeedsLogsLabel
            ? [NSString stringWithFormat:@"%@ (requires needs-logs label)", ri.repo]
            : ri.repo;
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
        item.representedObject = ri.repo;
        [self.repoPopup.menu addItem:item];
    }
    if (self.prefilledTarget && self.prefilledTarget.type == PCDUploadTargetTypeGitHubIssue) {
        for (NSInteger i = 1; i < self.repoPopup.numberOfItems; i++) {
            NSString *slug = [self.repoPopup itemAtIndex:i].representedObject;
            if ([slug isEqualToString:self.prefilledTarget.repo]) {
                [self.repoPopup selectItemAtIndex:i];
                self.issueInputField.stringValue = [NSString stringWithFormat:@"%ld", (long)self.prefilledTarget.issueNumber];
                break;
            }
        }
    }
}

- (NSString *)formattedSizeForPaths:(NSArray<NSString *> *)paths {
    unsigned long long total = 0;
    for (NSString *p in paths) {
        struct stat st;
        if (stat(p.fileSystemRepresentation, &st) == 0 && S_ISREG(st.st_mode)) {
            total += (unsigned long long)st.st_size;
        }
    }
    if (total == 0) {
        return @"";
    }
    double mb = (double)total / (1024.0 * 1024.0);
    if (mb >= 1.0) {
        return [NSString stringWithFormat:@"%.1f MiB", mb];
    }
    return [NSString stringWithFormat:@"%.0f KiB", (double)total / 1024.0];
}

- (BOOL)effectiveRedactedIdentifiers {
    if (self.collectFreshCheckbox.state == NSControlStateValueOn) {
        return self.optionsSnapshot.redactIdentifiers;
    }
    if (self.bundlePaths.count > 0) {
        NSNumber *inspected = [PCDUploadClient inspectIdentifiersRedactedInZipAtPath:self.bundlePaths.firstObject];
        if (inspected != nil) {
            return inspected.boolValue;
        }
    }
    return self.optionsSnapshot.redactIdentifiers;
}

- (void)updateSourceAndPrivacyUI {
    BOOL fresh = (self.collectFreshCheckbox.state == NSControlStateValueOn);
    if (fresh) {
        self.sourceLabel.stringValue = @"Will collect a fresh single-archive .zip before encrypting";
    } else if (self.bundlePaths.count == 1) {
        NSString *sz = [self formattedSizeForPaths:self.bundlePaths];
        self.sourceLabel.stringValue = sz.length > 0
            ? [NSString stringWithFormat:@"%@ (%@)", self.bundlePaths.firstObject.lastPathComponent, sz]
            : self.bundlePaths.firstObject.lastPathComponent;
    } else if (self.bundlePaths.count > 1) {
        NSString *sz = [self formattedSizeForPaths:self.bundlePaths];
        self.sourceLabel.stringValue = [NSString stringWithFormat:@"%lu split archive parts (%@ — will consolidate into 1 .zip)",
                                        (unsigned long)self.bundlePaths.count, sz];
    } else {
        self.sourceLabel.stringValue = @"No bundle selected";
    }

    NSString *endpointStr = self.uploadClient.endpointURL.absoluteString ?: kPCDDefaultUploadEndpoint;
    NSInteger retention = self.serverInfo ? self.serverInfo.retentionDays : kPCDDefaultRetentionDays;
    unsigned long long maxBytes = self.serverInfo ? self.serverInfo.maxUploadBytes : kPCDDefaultMaxUploadBytes;
    double maxMiB = (double)maxBytes / (1024.0 * 1024.0);
    self.subtitleLabel.stringValue = [NSString stringWithFormat:@"Endpoint: %@ • Pinned key: %@ • Retention: %ld days",
                                      endpointStr, self.resolvedKeyID, (long)retention];

    BOOL redacted = [self effectiveRedactedIdentifiers];
    NSString *idNote = redacted
        ? @"Hardware identifiers: Redacted (serial, MLB, ROM, UUID, ApECID removed)."
        : @"Hardware identifiers: Included for private T2/patcher debugging (encrypted end-to-end before leaving this Mac).";
    self.privacySummaryLabel.stringValue = [NSString stringWithFormat:
        @"%@\nPersonal data (MAC, Wi-Fi, emails, usernames) is scrubbed locally. Encrypted to pinned key '%@' (.pcenc v1). Max upload %.0f MiB; auto-deleted after %ld days.",
        idNote, self.resolvedKeyID, maxMiB, (long)retention];

    self.sendButton.title = fresh ? @"Collect, Encrypt & Send" : @"Encrypt & Send";
}

- (void)updateTargetVisibility {
    BOOL codeMode = (self.targetSegment.selectedSegment == 1);
    self.githubContainer.hidden = codeMode;
    self.codeContainer.hidden = !codeMode;
}

- (void)updateAuthUI {
    BOOL signedIn = (self.authSession != nil && !self.authSession.isExpired);
    if (signedIn) {
        self.authStatusLabel.stringValue = [NSString stringWithFormat:@"Signed in as @%@ (in-memory only)",
                                            self.authSession.githubLogin.length > 0 ? self.authSession.githubLogin : @"github-user"];
        self.signInButton.title = @"Sign Out";
        self.deviceCodeField.hidden = YES;
        self.openDeviceAuthButton.hidden = YES;
    } else if (self.isPollingAuth && self.activeChallenge) {
        self.authStatusLabel.stringValue = @"Enter code on GitHub and click Authorize...";
        self.signInButton.title = @"Cancel Sign-In";
        self.deviceCodeField.stringValue = self.activeChallenge.userCode ?: @"";
        self.deviceCodeField.hidden = NO;
        self.openDeviceAuthButton.hidden = NO;
    } else {
        self.authStatusLabel.stringValue = @"Not signed in (token kept in memory only)";
        self.signInButton.title = @"Sign in with GitHub";
        self.deviceCodeField.hidden = YES;
        self.openDeviceAuthButton.hidden = YES;
    }
}

- (void)updateButtons {
    BOOL busy = self.isWorking;
    BOOL hasSource = (self.collectFreshCheckbox.state == NSControlStateValueOn) || (self.bundlePaths.count > 0);
    BOOL configured = (self.uploadClient != nil && self.resolvedPublicKeyPEM.length > 0 && self.configErrorMessage.length == 0);
    BOOL codeMode = (self.targetSegment.selectedSegment == 1);
    BOOL signedIn = (self.authSession != nil && !self.authSession.isExpired);

    self.chooseZipButton.enabled = !busy;
    self.collectFreshCheckbox.enabled = !busy && (self.collectSingleArchiveHandler != nil);
    self.targetSegment.enabled = !busy;
    self.repoPopup.enabled = !busy;
    self.issueInputField.enabled = !busy;
    self.uploadCodeField.enabled = !busy;
    self.signInButton.enabled = !busy && (self.uploadClient != nil);

    BOOL authReady = codeMode ? (self.uploadCodeField.stringValue.length >= 6) : signedIn;
    BOOL targetReady = codeMode ? (self.uploadCodeField.stringValue.length >= 6) : (self.issueInputField.stringValue.length > 0);
    self.sendButton.enabled = !busy && configured && hasSource && authReady && targetReady;
    self.cancelButton.title = busy ? @"Cancel" : @"Close";
}

- (void)controlTextDidChange:(NSNotification *)obj {
    (void)obj;
    [self updateButtons];
}

- (void)onChooseZip:(id)sender {
    (void)sender;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = YES;
    panel.canChooseDirectories = NO;
    panel.allowsMultipleSelection = YES;
    panel.allowedFileTypes = @[@"zip"];
    panel.prompt = @"Select";
    if ([panel runModal] == NSModalResponseOK && panel.URLs.count > 0) {
        NSMutableArray<NSString *> *paths = [NSMutableArray array];
        for (NSURL *u in panel.URLs) {
            if (u.path.length > 0) {
                [paths addObject:u.path];
            }
        }
        if (paths.count > 0) {
            self.bundlePaths = paths;
            self.collectFreshCheckbox.state = NSControlStateValueOff;
            [self updateSourceAndPrivacyUI];
            [self updateButtons];
        }
    }
}

- (void)onToggleCollectFresh:(id)sender {
    (void)sender;
    [self updateSourceAndPrivacyUI];
    [self updateButtons];
}

- (void)onTargetSegmentChanged:(id)sender {
    (void)sender;
    [self updateTargetVisibility];
    [self updateButtons];
}

- (void)onRepoChanged:(id)sender {
    (void)sender;
    if (self.repoPopup.indexOfSelectedItem > 0) {
        self.issueInputField.placeholderString = @"Issue or PR number (e.g. 123) or full GitHub URL";
    } else {
        self.issueInputField.placeholderString = @"https://github.com/owner/repo/issues/123 or owner/repo#123";
    }
    [self updateButtons];
}

- (void)onSignInOrOut:(id)sender {
    (void)sender;
    if (self.authSession && !self.authSession.isExpired) {
        self.authSession = nil;
        if (self.onAuthSessionChanged) {
            self.onAuthSessionChanged(nil);
        }
        [self updateAuthUI];
        [self updateButtons];
        return;
    }
    if (self.isPollingAuth) {
        self.isPollingAuth = NO;
        self.activeChallenge = nil;
        self.pollGeneration++;
        [self updateAuthUI];
        [self updateButtons];
        return;
    }
    if (!self.uploadClient) {
        return;
    }

    self.signInButton.enabled = NO;
    self.authStatusLabel.stringValue = @"Requesting GitHub Device Flow code...";
    __weak typeof(self) weakSelf = self;
    [self.uploadClient startDeviceAuthWithCompletion:^(PCDDeviceAuthChallenge *challenge, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            if (err || !challenge) {
                strongSelf.authStatusLabel.stringValue = err.localizedDescription ?: @"Could not start GitHub sign-in.";
                [strongSelf updateButtons];
                return;
            }
            strongSelf.activeChallenge = challenge;
            strongSelf.isPollingAuth = YES;
            strongSelf.pollGeneration++;
            [strongSelf updateAuthUI];
            [strongSelf updateButtons];
            [strongSelf schedulePollWithGeneration:strongSelf.pollGeneration delaySeconds:challenge.interval];
        });
    }];
}

- (void)schedulePollWithGeneration:(NSInteger)generation delaySeconds:(NSInteger)delaySeconds {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySeconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.isPollingAuth || strongSelf.pollGeneration != generation || !strongSelf.activeChallenge) {
            return;
        }
        NSString *sessionID = strongSelf.activeChallenge.deviceSessionID;
        NSInteger baseInterval = strongSelf.activeChallenge.interval > 0 ? strongSelf.activeChallenge.interval : 5;
        [strongSelf.uploadClient pollDeviceAuthSessionID:sessionID
                                              completion:^(NSString *status, PCDDeviceAuthSession *session, NSError *err) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) inner = weakSelf;
                if (!inner || !inner.isPollingAuth || inner.pollGeneration != generation) {
                    return;
                }
                if (err) {
                    inner.isPollingAuth = NO;
                    inner.activeChallenge = nil;
                    inner.authStatusLabel.stringValue = err.localizedDescription ?: @"GitHub sign-in failed.";
                    [inner updateAuthUI];
                    [inner updateButtons];
                    return;
                }
                if ([status isEqualToString:@"authorized"] && session) {
                    inner.isPollingAuth = NO;
                    inner.activeChallenge = nil;
                    inner.authSession = session;
                    if (inner.onAuthSessionChanged) {
                        inner.onAuthSessionChanged(session);
                    }
                    [inner updateAuthUI];
                    [inner updateButtons];
                } else if ([status isEqualToString:@"expired_token"] || [status isEqualToString:@"access_denied"]) {
                    inner.isPollingAuth = NO;
                    inner.activeChallenge = nil;
                    inner.authStatusLabel.stringValue = [status isEqualToString:@"access_denied"]
                        ? @"GitHub authorization was denied."
                        : @"Device code expired. Click Sign in with GitHub to try again.";
                    [inner updateAuthUI];
                    [inner updateButtons];
                } else if ([status isEqualToString:@"slow_down"]) {
                    inner.activeChallenge.interval = baseInterval + 5;
                    [inner schedulePollWithGeneration:generation delaySeconds:inner.activeChallenge.interval];
                } else {
                    [inner schedulePollWithGeneration:generation delaySeconds:baseInterval];
                }
            });
        }];
    });
}

- (void)onCopyAndOpenGitHub:(id)sender {
    (void)sender;
    if (!self.activeChallenge) {
        return;
    }
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb setString:self.activeChallenge.userCode forType:NSPasteboardTypeString];
    NSURL *url = [NSURL URLWithString:self.activeChallenge.verificationURI];
    NSString *host = url.host.lowercaseString;
    if (url && [url.scheme.lowercaseString isEqualToString:@"https"] &&
        ([host isEqualToString:@"github.com"] || [host isEqualToString:@"www.github.com"])) {
        [[NSWorkspace sharedWorkspace] openURL:url];
    }
    self.authStatusLabel.stringValue = [NSString stringWithFormat:@"Copied %@ — paste it on GitHub and authorize.", self.activeChallenge.userCode];
}

- (nullable PCDUploadTarget *)buildTargetWithError:(NSError **)error {
    if (self.targetSegment.selectedSegment == 1) {
        return [PCDUploadTarget uploadCodeTargetWithCode:self.uploadCodeField.stringValue error:error];
    }

    NSString *rawInput = [self.issueInputField.stringValue stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (self.repoPopup.indexOfSelectedItem > 0) {
        NSString *selectedRepo = self.repoPopup.selectedItem.representedObject;
        NSString *stripped = [rawInput hasPrefix:@"#"] ? [rawInput substringFromIndex:1] : rawInput;
        NSCharacterSet *digits = [NSCharacterSet decimalDigitCharacterSet];
        if (stripped.length > 0 && [stripped rangeOfCharacterFromSet:digits.invertedSet].location == NSNotFound) {
            return [PCDUploadTarget gitHubTargetWithRepo:selectedRepo issueNumber:[stripped integerValue] error:error];
        }
    }
    return [PCDUploadTarget parseGitHubIssueInput:rawInput error:error];
}

- (void)onSend:(id)sender {
    (void)sender;
    if (self.isWorking) {
        return;
    }
    NSError *targetErr = nil;
    PCDUploadTarget *target = [self buildTargetWithError:&targetErr];
    if (!target) {
        self.statusLabel.stringValue = targetErr.localizedDescription ?: @"Invalid destination.";
        return;
    }
    if (!self.uploadClient || self.resolvedPublicKeyPEM.length == 0) {
        self.statusLabel.stringValue = self.configErrorMessage ?: @"Private log upload is not configured.";
        return;
    }
    if (target.type == PCDUploadTargetTypeGitHubIssue && (!self.authSession || self.authSession.isExpired)) {
        self.authSession = nil;
        [self updateAuthUI];
        [self updateButtons];
        self.statusLabel.stringValue = @"GitHub sign-in session expired. Please sign in again.";
        return;
    }

    self.isWorking = YES;
    self->_cancelRequested = NO;
    self.resultRow.hidden = YES;
    self.lastCompletion = nil;
    self.progressBar.indeterminate = NO;
    self.progressBar.doubleValue = 0.0;
    [self updateButtons];

    BOOL collectFresh = (self.collectFreshCheckbox.state == NSControlStateValueOn);
    if (collectFresh && self.collectSingleArchiveHandler) {
        self.statusLabel.stringValue = @"Collecting fresh single-archive diagnostic bundle...";
        self.progressBar.indeterminate = YES;
        [self.progressBar startAnimation:nil];

        __weak typeof(self) weakSelf = self;
        self.collectSingleArchiveHandler(^(PCDDiagnosticsResult *collectResult) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                [strongSelf.progressBar stopAnimation:nil];
                strongSelf.progressBar.indeterminate = NO;
                if (strongSelf->_cancelRequested) {
                    [strongSelf finishWithErrorMessage:@"Cancelled."];
                    return;
                }
                if (!collectResult.succeeded || collectResult.bundlePaths.count == 0) {
                    [strongSelf finishWithErrorMessage:collectResult.errorMessage.length > 0 ? collectResult.errorMessage : @"Diagnostics collection failed."];
                    return;
                }
                strongSelf.bundlePaths = collectResult.bundlePaths;
                strongSelf.collectFreshCheckbox.state = NSControlStateValueOff;
                [strongSelf updateSourceAndPrivacyUI];
                [strongSelf encryptAndUploadBundlePaths:collectResult.bundlePaths target:target];
            });
        });
    } else {
        [self encryptAndUploadBundlePaths:self.bundlePaths target:target];
    }
}

- (void)encryptAndUploadBundlePaths:(NSArray<NSString *> *)paths target:(PCDUploadTarget *)target {
    NSString *pubKeyPEM = self.resolvedPublicKeyPEM;
    NSString *keyID = self.resolvedKeyID;
    BOOL redacted = [self effectiveRedactedIdentifiers];
    NSString *stage = self.optionsSnapshot.stage ?: @"";
    PCDDeviceAuthSession *session = self.authSession;
    unsigned long long maxBytes = self.serverInfo ? self.serverInfo.maxUploadBytes : kPCDDefaultMaxUploadBytes;

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *tempDir = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"pcd-upload-%@", NSUUID.UUID.UUIDString]];
        NSFileManager *fm = [NSFileManager defaultManager];
        NSError *err = nil;
        if (![fm createDirectoryAtPath:tempDir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:&err]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf finishWithErrorMessage:err.localizedDescription ?: @"Could not create temp upload directory."];
            });
            return;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            weakSelf.statusLabel.stringValue = paths.count > 1 ? @"Consolidating split archive parts..." : @"Encrypting bundle locally (.pcenc v1)...";
        });

        NSString *zipPath = [PCDUploadClient consolidateBundlePaths:paths intoTempDirectory:tempDir error:&err];
        if (!zipPath) {
            [fm removeItemAtPath:tempDir error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf finishWithErrorMessage:err.localizedDescription ?: @"Could not prepare bundle zip."];
            });
            return;
        }

        NSString *baseFilename = zipPath.lastPathComponent;
        NSString *pcencFilename = [baseFilename stringByAppendingString:@".pcenc"];
        NSString *pcencPath = [tempDir stringByAppendingPathComponent:pcencFilename];

        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            [fm removeItemAtPath:tempDir error:nil];
            return;
        }

        PCDEnvelopeEncryptionResult *enc = [PCDEnvelopeEncryptor encryptFileAtPath:zipPath
                                                                        outputPath:pcencPath
                                                                      publicKeyPEM:pubKeyPEM
                                                                             keyID:keyID
                                                                       contentType:@"application/zip"
                                                                        cancelFlag:&(strongSelf->_cancelRequested)
                                                                          progress:^(double frac) {
            dispatch_async(dispatch_get_main_queue(), ^{
                weakSelf.progressBar.doubleValue = frac * 25.0;
                weakSelf.statusLabel.stringValue = [NSString stringWithFormat:@"Encrypting bundle locally (%.0f%%)...", frac * 100.0];
            });
        }
                                                                             error:&err];
        if (!enc) {
            [fm removeItemAtPath:tempDir error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf finishWithErrorMessage:err.localizedDescription ?: @"Local encryption failed."];
            });
            return;
        }

        if (enc.envelopeBytes > maxBytes) {
            [fm removeItemAtPath:tempDir error:nil];
            NSString *msg = [NSString stringWithFormat:@"Encrypted bundle (%.1f MiB) exceeds server limit (%.0f MiB). Try skipping the 3-hour Unified Log.",
                             (double)enc.envelopeBytes / (1024.0 * 1024.0), (double)maxBytes / (1024.0 * 1024.0)];
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf finishWithErrorMessage:msg];
            });
            return;
        }

        PCDUploadMetadata *meta = [[PCDUploadMetadata alloc] init];
        meta.stage = stage;
        meta.redactedIdentifiers = redacted;
        meta.contentType = @"application/zip";
        meta.keyID = keyID;

        [strongSelf.uploadClient uploadEncryptedFileAtPath:enc.outputPath
                                          originalFilename:pcencFilename
                                                totalBytes:enc.envelopeBytes
                                                 sha256Hex:enc.envelopeSHA256Hex
                                                    target:target
                                               authSession:session
                                                  metadata:meta
                                                cancelFlag:&(strongSelf->_cancelRequested)
                                                  progress:^(NSUInteger chunkIndex, NSUInteger totalChunks, double fraction, NSString *statusText) {
            (void)chunkIndex;
            (void)totalChunks;
            dispatch_async(dispatch_get_main_queue(), ^{
                weakSelf.progressBar.doubleValue = 25.0 + (fraction * 75.0);
                weakSelf.statusLabel.stringValue = statusText;
            });
        }
                                                completion:^(PCDUploadCompletion *comp, NSError *uploadErr) {
            [fm removeItemAtPath:tempDir error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) doneSelf = weakSelf;
                if (!doneSelf) {
                    return;
                }
                if (uploadErr || !comp) {
                    [doneSelf finishWithErrorMessage:uploadErr.localizedDescription ?: @"Upload failed."];
                    return;
                }
                doneSelf.isWorking = NO;
                doneSelf.lastCompletion = comp;
                doneSelf.progressBar.doubleValue = 100.0;
                doneSelf.referenceIDField.stringValue = comp.referenceID;
                doneSelf.resultRow.hidden = NO;
                doneSelf.openCommentButton.hidden = !(comp.githubCommentPosted && comp.githubCommentURL.length > 0);
                if (comp.githubCommentPosted) {
                    doneSelf.statusLabel.stringValue = [NSString stringWithFormat:@"Uploaded and posted reference comment (%@).", comp.referenceID];
                } else {
                    doneSelf.statusLabel.stringValue = [NSString stringWithFormat:@"Uploaded privately (%@). Copy the Upload ID to share in your thread.", comp.referenceID];
                }
                if (doneSelf.onOutputLogLine) {
                    doneSelf.onOutputLogLine([NSString stringWithFormat:@"UPLOAD_REFERENCE_ID: %@", comp.referenceID]);
                    if (comp.githubCommentPosted && comp.githubCommentURL.length > 0) {
                        doneSelf.onOutputLogLine([NSString stringWithFormat:@"GitHub comment: %@", comp.githubCommentURL]);
                    }
                }
                [doneSelf updateButtons];
            });
        }];
    });
}

- (void)finishWithErrorMessage:(NSString *)message {
    self.isWorking = NO;
    [self.progressBar stopAnimation:nil];
    self.progressBar.indeterminate = NO;
    self.progressBar.doubleValue = 0.0;
    self.statusLabel.stringValue = message ?: @"Upload failed.";
    [self updateButtons];
}

- (void)onCopyReferenceID:(id)sender {
    (void)sender;
    if (self.lastCompletion.referenceID.length == 0) {
        return;
    }
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb setString:self.lastCompletion.referenceID forType:NSPasteboardTypeString];
    self.statusLabel.stringValue = [NSString stringWithFormat:@"Copied %@ to clipboard.", self.lastCompletion.referenceID];
}

- (void)onOpenComment:(id)sender {
    (void)sender;
    if (self.lastCompletion.githubCommentURL.length == 0) {
        return;
    }
    NSURL *url = [NSURL URLWithString:self.lastCompletion.githubCommentURL];
    NSString *host = url.host.lowercaseString;
    if (url && [url.scheme.lowercaseString isEqualToString:@"https"] &&
        ([host isEqualToString:@"github.com"] || [host isEqualToString:@"www.github.com"])) {
        [[NSWorkspace sharedWorkspace] openURL:url];
    }
}

- (void)onCancelOrClose:(id)sender {
    (void)sender;
    if (self.isWorking) {
        self->_cancelRequested = YES;
        self.statusLabel.stringValue = @"Cancelling...";
        return;
    }
    self.pollGeneration++;
    self.isPollingAuth = NO;
    if (self.hostWindow) {
        [self.hostWindow endSheet:self.window returnCode:NSModalResponseCancel];
    } else {
        [self.window close];
    }
}

@end
