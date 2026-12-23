// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

#import "PCDMainWindowController.h"
#import "PCDDiagnosticsRunner.h"
#import "PCDHealthAuditSheetController.h"
#import "PCDSendLogsSheetController.h"
#import "PCDUploadClient.h"

@interface PCDMainWindowController () <NSWindowDelegate>
@property (nonatomic, strong) PCDDiagnosticsRunner *runner;
@property (nonatomic, strong) NSMutableArray<NSString *> *attachedFiles;
@property (nonatomic, copy) NSArray<PCDTargetVolume *> *targetVolumes;
@property (nonatomic, copy) NSString *outputDirectory;
@property (nonatomic, copy, nullable) NSString *lastOutputPath;
@property (nonatomic, copy) NSArray<NSString *> *lastBundlePaths;
@property (nonatomic, strong, nullable) PCDDeviceAuthSession *inMemoryUploadSession;
@property (nonatomic, strong, nullable) PCDSendLogsSheetController *activeSendSheet;
@property (nonatomic, strong, nullable) PCDHealthAuditSheetController *activeHealthSheet;
@property (nonatomic, assign, readwrite) BOOL isBusy;

@property (nonatomic, strong) NSPopUpButton *stagePopup;
@property (nonatomic, strong) NSPopUpButton *targetVolumePopup;
@property (nonatomic, strong) NSButton *refreshVolumesButton;
@property (nonatomic, strong) NSTextField *noteField;
@property (nonatomic, strong) NSTextField *outputField;
@property (nonatomic, strong) NSButton *chooseOutputButton;
@property (nonatomic, strong) NSTextField *attachLabel;
@property (nonatomic, strong) NSButton *attachButton;
@property (nonatomic, strong) NSButton *clearAttachButton;

@property (nonatomic, strong) NSButton *adminCheckbox;
@property (nonatomic, strong) NSButton *skipUnifiedCheckbox;
@property (nonatomic, strong) NSButton *singleArchiveCheckbox;
@property (nonatomic, strong) NSButton *redactIdsCheckbox;

@property (nonatomic, strong) NSTextField *statusLabel;
@property (nonatomic, strong) NSProgressIndicator *progressBar;
@property (nonatomic, strong) NSTextView *outputTextView;

@property (nonatomic, strong) NSButton *pullOCButton;
@property (nonatomic, strong) NSPopUpButton *logsMenuButton;
@property (nonatomic, strong) NSButton *revealButton;
@property (nonatomic, strong) NSButton *sendLogsButton;
@property (nonatomic, strong) NSButton *collectButton;
@end

@implementation PCDMainWindowController

- (instancetype)init {
    NSRect frame = NSMakeRect(0, 0, 760, 690);
    NSWindowStyleMask mask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    NSWindow *window = [[NSWindow alloc] initWithContentRect:frame
                                                   styleMask:mask
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
    window.title = @"PatchCraft Diagnostics";
    window.minSize = NSMakeSize(700, 590);
    [window center];

    self = [super initWithWindow:window];
    if (self) {
        window.delegate = self;
        _runner = [[PCDDiagnosticsRunner alloc] init];
        _attachedFiles = [NSMutableArray array];
        _targetVolumes = @[];
        _lastBundlePaths = @[];
        _outputDirectory = [PCDDiagnosticsRunner defaultOutputDirectory];
        [self buildUI];
        [self refreshTargetVolumes];
        NSNotificationCenter *wsNC = [NSWorkspace sharedWorkspace].notificationCenter;
        [wsNC addObserver:self selector:@selector(onWorkspaceVolumeChanged:) name:NSWorkspaceDidMountNotification object:nil];
        [wsNC addObserver:self selector:@selector(onWorkspaceVolumeChanged:) name:NSWorkspaceDidUnmountNotification object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSWorkspace sharedWorkspace].notificationCenter removeObserver:self];
}

- (BOOL)windowShouldClose:(NSWindow *)sender {
    (void)sender;
    if (!self.isBusy && !self.activeSendSheet.isWorking && !self.activeHealthSheet.isWorking) {
        return YES;
    }
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    if (self.activeSendSheet.isWorking) {
        alert.messageText = @"Private Upload In Progress";
    } else if (self.activeHealthSheet.isWorking) {
        alert.messageText = @"Health Audit In Progress";
    } else {
        alert.messageText = @"Diagnostics Collection In Progress";
    }
    alert.informativeText = @"Please wait for the current task to finish (or cancel it) before closing the window.";
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
    return NO;
}

- (NSTextField *)makeLabel:(NSString *)text font:(NSFont *)font color:(NSColor *)color {
    NSTextField *label = [[NSTextField alloc] initWithFrame:NSZeroRect];
    label.stringValue = text;
    label.bezeled = NO;
    label.drawsBackground = NO;
    label.editable = NO;
    label.selectable = NO;
    label.font = font;
    label.textColor = color;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    return label;
}

- (NSButton *)makeCheckbox:(NSString *)title checked:(BOOL)checked {
    NSButton *btn = [NSButton checkboxWithTitle:title target:nil action:nil];
    btn.state = checked ? NSControlStateValueOn : NSControlStateValueOff;
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    return btn;
}

- (void)buildUI {
    NSView *content = self.window.contentView;
    content.translatesAutoresizingMaskIntoConstraints = YES;

    NSTextField *titleLabel = [self makeLabel:@"PatchCraft Diagnostics"
                                         font:[NSFont systemFontOfSize:18 weight:NSFontWeightSemibold]
                                        color:NSColor.labelColor];
    NSTextField *hostLabel = [self makeLabel:[PCDDiagnosticsRunner hostSummaryLine]
                                        font:[NSFont systemFontOfSize:12 weight:NSFontWeightRegular]
                                       color:NSColor.secondaryLabelColor];

    // Form rows
    NSTextField *stageTitle = [self makeLabel:@"Issue Stage:" font:[NSFont systemFontOfSize:12 weight:NSFontWeightMedium] color:NSColor.labelColor];
    self.stagePopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.stagePopup.translatesAutoresizingMaskIntoConstraints = NO;
    [self.stagePopup addItemsWithTitles:[PCDDiagnosticsRunner diagnosticStages]];

    NSTextField *targetTitle = [self makeLabel:@"Target Volume:" font:[NSFont systemFontOfSize:12 weight:NSFontWeightMedium] color:NSColor.labelColor];
    self.targetVolumePopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.targetVolumePopup.autoenablesItems = NO;
    self.targetVolumePopup.translatesAutoresizingMaskIntoConstraints = NO;
    [self.targetVolumePopup setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    [self.targetVolumePopup addItemWithTitle:@"Current macOS (this boot) — scanning volumes..."];
    self.refreshVolumesButton = [NSButton buttonWithTitle:@"Refresh" target:self action:@selector(onRefreshVolumes:)];
    self.refreshVolumesButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.refreshVolumesButton setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    [self.refreshVolumesButton setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSTextField *noteTitle = [self makeLabel:@"Short Note:" font:[NSFont systemFontOfSize:12 weight:NSFontWeightMedium] color:NSColor.labelColor];
    self.noteField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.noteField.placeholderString = @"Optional brief description of what failed (added to SUMMARY.md)";
    self.noteField.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField *outTitle = [self makeLabel:@"Output Folder:" font:[NSFont systemFontOfSize:12 weight:NSFontWeightMedium] color:NSColor.labelColor];
    self.outputField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.outputField.stringValue = self.outputDirectory;
    self.outputField.editable = NO;
    self.outputField.selectable = YES;
    self.outputField.lineBreakMode = NSLineBreakByTruncatingMiddle;
    self.outputField.translatesAutoresizingMaskIntoConstraints = NO;
    self.chooseOutputButton = [NSButton buttonWithTitle:@"Choose..." target:self action:@selector(onChooseOutput:)];
    self.chooseOutputButton.translatesAutoresizingMaskIntoConstraints = NO;

    NSTextField *attachTitle = [self makeLabel:@"Attachments:" font:[NSFont systemFontOfSize:12 weight:NSFontWeightMedium] color:NSColor.labelColor];
    self.attachLabel = [self makeLabel:@"None attached" font:[NSFont systemFontOfSize:12 weight:NSFontWeightRegular] color:NSColor.secondaryLabelColor];
    self.attachButton = [NSButton buttonWithTitle:@"Attach Files..." target:self action:@selector(onAttachFiles:)];
    self.attachButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.clearAttachButton = [NSButton buttonWithTitle:@"Clear" target:self action:@selector(onClearAttachments:)];
    self.clearAttachButton.enabled = NO;
    self.clearAttachButton.translatesAutoresizingMaskIntoConstraints = NO;

    // Options
    self.adminCheckbox = [self makeCheckbox:@"Include admin data (EFI, Preboot, OpenCore logs, dmesg, /var/log)" checked:YES];
    self.skipUnifiedCheckbox = [self makeCheckbox:@"Skip full 3-hour Unified Log (smaller, faster archive)" checked:NO];
    self.singleArchiveCheckbox = [self makeCheckbox:@"Keep all logs in a single .zip archive (uncheck to split large logs into <=24 MB parts)" checked:NO];
    self.redactIdsCheckbox = [self makeCheckbox:@"Redact hardware identifiers (serial, MLB, UUID, ROM, ApECID) for public issues" checked:NO];

    NSTextField *privacyCaption = [self makeLabel:@"Personal data (MAC, Wi-Fi, emails, usernames) is always scrubbed. Hardware identifiers are kept by default for T2 research — share privately unless redaction is checked."
                                             font:[NSFont systemFontOfSize:11 weight:NSFontWeightRegular]
                                            color:NSColor.secondaryLabelColor];
    privacyCaption.lineBreakMode = NSLineBreakByWordWrapping;
    privacyCaption.usesSingleLineMode = NO;
    privacyCaption.preferredMaxLayoutWidth = 640;

    // Progress
    self.statusLabel = [self makeLabel:@"Ready"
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

    NSScrollView *scrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scrollView.hasVerticalScroller = YES;
    scrollView.hasHorizontalScroller = YES;
    scrollView.borderType = NSBezelBorder;
    scrollView.translatesAutoresizingMaskIntoConstraints = NO;

    self.outputTextView = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 620, 200)];
    self.outputTextView.editable = NO;
    self.outputTextView.selectable = YES;
    self.outputTextView.richText = NO;
    self.outputTextView.usesFindBar = YES;
    self.outputTextView.font = [NSFont userFixedPitchFontOfSize:11.0];
    self.outputTextView.textColor = NSColor.labelColor;
    self.outputTextView.backgroundColor = NSColor.textBackgroundColor;
    self.outputTextView.autoresizingMask = NSViewWidthSizable;
    self.outputTextView.textContainer.widthTracksTextView = NO;
    self.outputTextView.textContainer.containerSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    scrollView.documentView = self.outputTextView;

    // Action bar
    self.pullOCButton = [NSButton buttonWithTitle:@"Pull OpenCore Logs" target:self action:@selector(triggerPullOpenCoreLogs:)];
    self.pullOCButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.logsMenuButton = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];
    self.logsMenuButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self populateLogsPopupMenu];

    self.revealButton = [NSButton buttonWithTitle:@"Reveal Output" target:self action:@selector(onRevealOutput:)];
    self.revealButton.enabled = NO;
    self.revealButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.sendLogsButton = [NSButton buttonWithTitle:@"Send Logs..." target:self action:@selector(triggerSendPrivateLogs:)];
    self.sendLogsButton.translatesAutoresizingMaskIntoConstraints = NO;

    self.collectButton = [NSButton buttonWithTitle:@"Collect Diagnostics" target:self action:@selector(triggerCollectDiagnostics:)];
    self.collectButton.keyEquivalent = @"\r";
    self.collectButton.translatesAutoresizingMaskIntoConstraints = NO;

    NSArray<NSView *> *allViews = @[
        titleLabel, hostLabel,
        stageTitle, self.stagePopup,
        targetTitle, self.targetVolumePopup, self.refreshVolumesButton,
        noteTitle, self.noteField,
        outTitle, self.outputField, self.chooseOutputButton,
        attachTitle, self.attachLabel, self.attachButton, self.clearAttachButton,
        self.adminCheckbox, self.skipUnifiedCheckbox, self.singleArchiveCheckbox, self.redactIdsCheckbox, privacyCaption,
        self.statusLabel, self.progressBar, scrollView,
        self.pullOCButton, self.logsMenuButton, self.revealButton, self.sendLogsButton, self.collectButton,
    ];
    for (NSView *v in allViews) {
        [content addSubview:v];
    }

    CGFloat pad = 18.0;
    CGFloat labelW = 100.0;

    [NSLayoutConstraint activateConstraints:@[
        [titleLabel.topAnchor constraintEqualToAnchor:content.topAnchor constant:pad],
        [titleLabel.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:content.trailingAnchor constant:-pad],

        [hostLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:3],
        [hostLabel.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [hostLabel.trailingAnchor constraintLessThanOrEqualToAnchor:content.trailingAnchor constant:-pad],

        // Stage row
        [stageTitle.topAnchor constraintEqualToAnchor:hostLabel.bottomAnchor constant:16],
        [stageTitle.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [stageTitle.widthAnchor constraintEqualToConstant:labelW],
        [self.stagePopup.centerYAnchor constraintEqualToAnchor:stageTitle.centerYAnchor],
        [self.stagePopup.leadingAnchor constraintEqualToAnchor:stageTitle.trailingAnchor constant:8],
        [self.stagePopup.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        // Target volume row
        [targetTitle.topAnchor constraintEqualToAnchor:stageTitle.bottomAnchor constant:14],
        [targetTitle.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [targetTitle.widthAnchor constraintEqualToConstant:labelW],
        [self.targetVolumePopup.centerYAnchor constraintEqualToAnchor:targetTitle.centerYAnchor],
        [self.targetVolumePopup.leadingAnchor constraintEqualToAnchor:targetTitle.trailingAnchor constant:8],
        [self.refreshVolumesButton.centerYAnchor constraintEqualToAnchor:targetTitle.centerYAnchor],
        [self.refreshVolumesButton.leadingAnchor constraintEqualToAnchor:self.targetVolumePopup.trailingAnchor constant:8],
        [self.refreshVolumesButton.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        // Note row
        [noteTitle.topAnchor constraintEqualToAnchor:targetTitle.bottomAnchor constant:14],
        [noteTitle.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [noteTitle.widthAnchor constraintEqualToConstant:labelW],
        [self.noteField.centerYAnchor constraintEqualToAnchor:noteTitle.centerYAnchor],
        [self.noteField.leadingAnchor constraintEqualToAnchor:noteTitle.trailingAnchor constant:8],
        [self.noteField.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        // Output folder row
        [outTitle.topAnchor constraintEqualToAnchor:noteTitle.bottomAnchor constant:14],
        [outTitle.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [outTitle.widthAnchor constraintEqualToConstant:labelW],
        [self.outputField.centerYAnchor constraintEqualToAnchor:outTitle.centerYAnchor],
        [self.outputField.leadingAnchor constraintEqualToAnchor:outTitle.trailingAnchor constant:8],
        [self.chooseOutputButton.centerYAnchor constraintEqualToAnchor:outTitle.centerYAnchor],
        [self.chooseOutputButton.leadingAnchor constraintEqualToAnchor:self.outputField.trailingAnchor constant:8],
        [self.chooseOutputButton.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        // Attachments row
        [attachTitle.topAnchor constraintEqualToAnchor:outTitle.bottomAnchor constant:14],
        [attachTitle.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [attachTitle.widthAnchor constraintEqualToConstant:labelW],
        [self.attachLabel.centerYAnchor constraintEqualToAnchor:attachTitle.centerYAnchor],
        [self.attachLabel.leadingAnchor constraintEqualToAnchor:attachTitle.trailingAnchor constant:8],
        [self.attachButton.centerYAnchor constraintEqualToAnchor:attachTitle.centerYAnchor],
        [self.attachButton.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.attachLabel.trailingAnchor constant:8],
        [self.clearAttachButton.centerYAnchor constraintEqualToAnchor:attachTitle.centerYAnchor],
        [self.clearAttachButton.leadingAnchor constraintEqualToAnchor:self.attachButton.trailingAnchor constant:6],
        [self.clearAttachButton.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        // Checkboxes
        [self.adminCheckbox.topAnchor constraintEqualToAnchor:attachTitle.bottomAnchor constant:16],
        [self.adminCheckbox.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.skipUnifiedCheckbox.topAnchor constraintEqualToAnchor:self.adminCheckbox.bottomAnchor constant:8],
        [self.skipUnifiedCheckbox.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.singleArchiveCheckbox.topAnchor constraintEqualToAnchor:self.skipUnifiedCheckbox.bottomAnchor constant:8],
        [self.singleArchiveCheckbox.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.redactIdsCheckbox.topAnchor constraintEqualToAnchor:self.singleArchiveCheckbox.bottomAnchor constant:8],
        [self.redactIdsCheckbox.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],

        [privacyCaption.topAnchor constraintEqualToAnchor:self.redactIdsCheckbox.bottomAnchor constant:8],
        [privacyCaption.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [privacyCaption.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        // Status & Progress
        [self.statusLabel.topAnchor constraintEqualToAnchor:privacyCaption.bottomAnchor constant:14],
        [self.statusLabel.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.statusLabel.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        [self.progressBar.topAnchor constraintEqualToAnchor:self.statusLabel.bottomAnchor constant:6],
        [self.progressBar.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.progressBar.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        [scrollView.topAnchor constraintEqualToAnchor:self.progressBar.bottomAnchor constant:10],
        [scrollView.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [scrollView.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],
        [scrollView.heightAnchor constraintGreaterThanOrEqualToConstant:150],

        // Bottom actions
        [self.pullOCButton.topAnchor constraintEqualToAnchor:scrollView.bottomAnchor constant:14],
        [self.pullOCButton.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:pad],
        [self.pullOCButton.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-pad],

        [self.logsMenuButton.centerYAnchor constraintEqualToAnchor:self.pullOCButton.centerYAnchor],
        [self.logsMenuButton.leadingAnchor constraintEqualToAnchor:self.pullOCButton.trailingAnchor constant:8],

        [self.collectButton.centerYAnchor constraintEqualToAnchor:self.pullOCButton.centerYAnchor],
        [self.collectButton.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-pad],

        [self.sendLogsButton.centerYAnchor constraintEqualToAnchor:self.pullOCButton.centerYAnchor],
        [self.sendLogsButton.trailingAnchor constraintEqualToAnchor:self.collectButton.leadingAnchor constant:-8],

        [self.revealButton.centerYAnchor constraintEqualToAnchor:self.pullOCButton.centerYAnchor],
        [self.revealButton.trailingAnchor constraintEqualToAnchor:self.sendLogsButton.leadingAnchor constant:-8],
    ]];
}

- (void)populateLogsPopupMenu {
    [self.logsMenuButton removeAllItems];
    [self.logsMenuButton addItemWithTitle:@"Logs & Tools"];

    NSMenuItem *healthItem = [[NSMenuItem alloc] initWithTitle:@"Local Health Audit..."
                                                        action:@selector(triggerHealthAudit:)
                                                 keyEquivalent:@""];
    healthItem.target = self;
    [self.logsMenuButton.menu addItem:healthItem];
    [self.logsMenuButton.menu addItem:[NSMenuItem separatorItem]];

    for (PCDLogLocation *loc in [PCDDiagnosticsRunner discoverPatcherLogDirectories]) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:loc.label
                                                      action:@selector(onOpenLogLocation:)
                                               keyEquivalent:@""];
        item.target = self;
        item.representedObject = loc.path;
        [self.logsMenuButton.menu addItem:item];
    }

    [self.logsMenuButton.menu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *diskUtilItem = [[NSMenuItem alloc] initWithTitle:@"Open Disk Utility..."
                                                          action:@selector(onOpenDiskUtility:)
                                                   keyEquivalent:@""];
    diskUtilItem.target = self;
    [self.logsMenuButton.menu addItem:diskUtilItem];

    NSMenuItem *exportItem = [[NSMenuItem alloc] initWithTitle:@"Export Collector Script for Recovery..."
                                                        action:@selector(triggerExportRecoveryScript:)
                                                 keyEquivalent:@""];
    exportItem.target = self;
    [self.logsMenuButton.menu addItem:exportItem];
}

- (void)refreshTargetVolumes {
    NSString *prevMount = nil;
    NSInteger selIdx = self.targetVolumePopup.indexOfSelectedItem;
    if (selIdx >= 0 && (NSUInteger)selIdx < self.targetVolumes.count) {
        prevMount = self.targetVolumes[(NSUInteger)selIdx].mountPath;
    }

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<PCDTargetVolume *> *discovered = [PCDDiagnosticsRunner discoverTargetVolumes];
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            strongSelf.targetVolumes = discovered;
            [strongSelf.targetVolumePopup removeAllItems];
            NSInteger restoreIdx = 0;
            NSInteger idx = 0;
            for (PCDTargetVolume *vol in discovered) {
                NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:vol.displayTitle action:nil keyEquivalent:@""];
                item.enabled = vol.isSelectable;
                item.representedObject = vol;
                [strongSelf.targetVolumePopup.menu addItem:item];
                if (prevMount.length > 0 && vol.isSelectable && [vol.mountPath isEqualToString:prevMount]) {
                    restoreIdx = idx;
                }
                idx++;
            }
            if (strongSelf.targetVolumePopup.numberOfItems > 0) {
                [strongSelf.targetVolumePopup selectItemAtIndex:restoreIdx];
            }
        });
    });
}

- (void)onRefreshVolumes:(id)sender {
    (void)sender;
    [self refreshTargetVolumes];
}

- (void)onWorkspaceVolumeChanged:(NSNotification *)notification {
    (void)notification;
    if (!self.isBusy) {
        [self refreshTargetVolumes];
    }
}

- (void)onOpenDiskUtility:(id)sender {
    (void)sender;
    NSArray<NSString *> *paths = @[
        @"/System/Applications/Utilities/Disk Utility.app",
        @"/Applications/Utilities/Disk Utility.app",
    ];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in paths) {
        if ([fm fileExistsAtPath:path]) {
            [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:path]];
            return;
        }
    }
}

- (void)setBusy:(BOOL)busy status:(NSString *)status completedOK:(BOOL)completedOK {
    self.isBusy = busy;
    self.stagePopup.enabled = !busy;
    self.targetVolumePopup.enabled = !busy;
    self.refreshVolumesButton.enabled = !busy;
    self.noteField.enabled = !busy;
    self.chooseOutputButton.enabled = !busy;
    self.attachButton.enabled = !busy;
    self.clearAttachButton.enabled = (!busy && self.attachedFiles.count > 0);
    self.adminCheckbox.enabled = !busy;
    self.skipUnifiedCheckbox.enabled = !busy;
    self.singleArchiveCheckbox.enabled = !busy;
    self.redactIdsCheckbox.enabled = !busy;
    self.pullOCButton.enabled = !busy;
    self.logsMenuButton.enabled = !busy;
    self.sendLogsButton.enabled = !busy;
    self.collectButton.enabled = !busy;
    self.revealButton.enabled = (!busy && self.lastOutputPath.length > 0);

    if (status.length > 0) {
        self.statusLabel.stringValue = status;
    }

    if (busy) {
        self.progressBar.indeterminate = YES;
        [self.progressBar startAnimation:nil];
    } else {
        [self.progressBar stopAnimation:nil];
        self.progressBar.indeterminate = NO;
        self.progressBar.doubleValue = completedOK ? 100.0 : 0.0;
    }
}

- (void)appendOutputLine:(NSString *)line {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSAttributedString *attr = [[NSAttributedString alloc]
            initWithString:[line stringByAppendingString:@"\n"]
                attributes:@{
                    NSFontAttributeName: [NSFont userFixedPitchFontOfSize:11.0],
                    NSForegroundColorAttributeName: NSColor.labelColor,
                }];
        [self.outputTextView.textStorage appendAttributedString:attr];
        [self.outputTextView scrollRangeToVisible:NSMakeRange(self.outputTextView.string.length, 0)];

        if (self.isBusy && line.length > 0 && ![line hasPrefix:@"OUTPUT_ARCHIVE:"] && ![line hasPrefix:@"COPIED_OC_LOG:"] && ![line hasPrefix:@"  "]) {
            self.statusLabel.stringValue = line;
        }
    });
}

- (void)onChooseOutput:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.canCreateDirectories = YES;
    panel.prompt = @"Choose";
    panel.directoryURL = [NSURL fileURLWithPath:self.outputDirectory];
    if ([panel runModal] == NSModalResponseOK && panel.URL) {
        self.outputDirectory = panel.URL.path;
        self.outputField.stringValue = self.outputDirectory;
    }
}

- (void)onAttachFiles:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseFiles = YES;
    panel.canChooseDirectories = NO;
    panel.allowsMultipleSelection = YES;
    panel.prompt = @"Attach";
    if ([panel runModal] == NSModalResponseOK) {
        for (NSURL *url in panel.URLs) {
            if (url.path.length > 0 && ![self.attachedFiles containsObject:url.path]) {
                [self.attachedFiles addObject:url.path];
            }
        }
        [self updateAttachmentLabel];
    }
}

- (void)onClearAttachments:(id)sender {
    [self.attachedFiles removeAllObjects];
    [self updateAttachmentLabel];
}

- (void)updateAttachmentLabel {
    NSUInteger count = self.attachedFiles.count;
    self.attachLabel.stringValue = count > 0 ? [NSString stringWithFormat:@"%lu file(s) attached", (unsigned long)count] : @"None attached";
    self.clearAttachButton.enabled = (!self.isBusy && count > 0);
}

- (void)onOpenLogLocation:(NSMenuItem *)sender {
    NSString *path = sender.representedObject;
    if (![path isKindOfClass:[NSString class]] || path.length == 0) {
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([path isEqualToString:[PCDDiagnosticsRunner openCoreLogsDirectory]]) {
        [fm createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
    }
    if (![fm fileExistsAtPath:path]) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"Log Folder Not Found";
        alert.informativeText = [NSString stringWithFormat:@"The folder does not exist on this Mac:\n%@", path];
        [alert runModal];
        return;
    }
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:path]];
}

- (void)triggerExportRecoveryScript:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.canCreateDirectories = YES;
    panel.message = @"Select a USB drive or folder to save Collect-PatchCraft-Diagnostics.command for macOS Recovery Terminal:";
    panel.prompt = @"Export";
    if ([panel runModal] != NSModalResponseOK || !panel.URL) {
        return;
    }
    NSError *err = nil;
    NSString *exported = [PCDDiagnosticsRunner exportStandaloneScriptToDirectory:panel.URL.path error:&err];
    if (exported) {
        self.lastOutputPath = exported;
        self.revealButton.enabled = !self.isBusy;
        [self appendOutputLine:[NSString stringWithFormat:@"Exported standalone Recovery collector: %@", exported]];
        [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:exported]]];
    } else {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleWarning;
        alert.messageText = @"Export Failed";
        alert.informativeText = err.localizedDescription ?: @"Could not export collector script.";
        [alert runModal];
    }
}

- (void)onRevealOutput:(id)sender {
    if (self.lastOutputPath.length == 0) {
        return;
    }
    NSURL *url = [NSURL fileURLWithPath:self.lastOutputPath];
    BOOL isDir = NO;
    if ([[NSFileManager defaultManager] fileExistsAtPath:self.lastOutputPath isDirectory:&isDir] && isDir) {
        [[NSWorkspace sharedWorkspace] openURL:url];
    } else {
        [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[url]];
    }
}

- (PCDDiagnosticsOptions *)buildCurrentOptionsForSingleArchive:(BOOL)forceSingleArchive {
    PCDDiagnosticsOptions *opts = [[PCDDiagnosticsOptions alloc] init];
    opts.stage = self.stagePopup.titleOfSelectedItem ?: @"";
    opts.note = self.noteField.stringValue ?: @"";
    opts.outputDirectory = self.outputDirectory;
    NSInteger volIdx = self.targetVolumePopup.indexOfSelectedItem;
    if (volIdx >= 0 && (NSUInteger)volIdx < self.targetVolumes.count) {
        PCDTargetVolume *selectedVol = self.targetVolumes[(NSUInteger)volIdx];
        if (!selectedVol.isCurrentBoot && selectedVol.isSelectable && selectedVol.mountPath.length > 0) {
            opts.targetVolume = selectedVol.mountPath;
        }
    }
    opts.attachments = [self.attachedFiles copy];
    opts.elevate = (self.adminCheckbox.state == NSControlStateValueOn);
    opts.skipUnifiedLog = (self.skipUnifiedCheckbox.state == NSControlStateValueOn);
    opts.singleArchive = forceSingleArchive ? YES : (self.singleArchiveCheckbox.state == NSControlStateValueOn);
    opts.redactIdentifiers = (self.redactIdsCheckbox.state == NSControlStateValueOn);
    return opts;
}

- (void)presentSendPrivateLogsSheetWithPrefilledTarget:(nullable PCDUploadTarget *)prefilledTarget {
    if (self.isBusy || self.activeSendSheet != nil || self.activeHealthSheet != nil) {
        return;
    }
    PCDDiagnosticsOptions *snapshot = [self buildCurrentOptionsForSingleArchive:NO];
    PCDSendLogsSheetController *sheet = [[PCDSendLogsSheetController alloc] initWithBundlePaths:self.lastBundlePaths
                                                                         currentOptionsSnapshot:snapshot
                                                                                existingSession:self.inMemoryUploadSession
                                                                                prefilledTarget:prefilledTarget];
    __weak typeof(self) weakSelf = self;
    sheet.onAuthSessionChanged = ^(PCDDeviceAuthSession *session) {
        weakSelf.inMemoryUploadSession = session;
    };
    sheet.onOutputLogLine = ^(NSString *line) {
        [weakSelf appendOutputLine:line];
    };
    sheet.collectSingleArchiveHandler = ^(void (^done)(PCDDiagnosticsResult *result)) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        strongSelf.outputTextView.string = @"";
        [strongSelf setBusy:YES status:@"Collecting single-archive bundle for private upload..." completedOK:NO];
        PCDDiagnosticsOptions *opts = [strongSelf buildCurrentOptionsForSingleArchive:YES];
        [strongSelf.runner runDiagnosticsWithOptions:opts
                                              onLine:^(NSString *line) {
            [weakSelf appendOutputLine:line];
        }
                                          completion:^(PCDDiagnosticsResult *result) {
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) inner = weakSelf;
                if (inner) {
                    if (result.succeeded && result.bundlePaths.count > 0) {
                        inner.lastBundlePaths = result.bundlePaths;
                        inner.lastOutputPath = result.bundlePaths.firstObject;
                        [inner setBusy:NO status:@"Collected single-archive bundle" completedOK:YES];
                    } else {
                        [inner setBusy:NO status:@"Diagnostics collection failed" completedOK:NO];
                    }
                }
                done(result);
            });
        }];
    };

    self.activeSendSheet = sheet;
    [sheet beginSheetModalForWindow:self.window completion:^{
        weakSelf.activeSendSheet = nil;
    }];
}

- (void)triggerSendPrivateLogs:(id)sender {
    (void)sender;
    [self presentSendPrivateLogsSheetWithPrefilledTarget:nil];
}

- (void)presentHealthAuditSheetWithPrefilledRepo:(nullable NSString *)prefilledRepo {
    if (self.isBusy || self.activeSendSheet != nil || self.activeHealthSheet != nil) {
        return;
    }
    PCDHealthAuditSheetController *sheet = [[PCDHealthAuditSheetController alloc] initWithRunner:self.runner
                                                                                 existingSession:self.inMemoryUploadSession
                                                                                   prefilledRepo:prefilledRepo];
    __weak typeof(self) weakSelf = self;
    sheet.onAuthSessionChanged = ^(PCDDeviceAuthSession * _Nullable session) {
        weakSelf.inMemoryUploadSession = session;
    };
    sheet.onOutputLogLine = ^(NSString *line) {
        [weakSelf appendOutputLine:line];
    };
    self.activeHealthSheet = sheet;
    [sheet beginSheetModalForWindow:self.window completion:^{
        weakSelf.activeHealthSheet = nil;
    }];
}

- (void)triggerHealthAudit:(id)sender {
    (void)sender;
    [self presentHealthAuditSheetWithPrefilledRepo:nil];
}

- (void)handleDeepLinkURL:(NSURL *)url {
    NSError *err = nil;
    PCDUploadTarget *target = [PCDUploadTarget parseDeepLinkURL:url error:&err];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    if (!target) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleWarning;
        alert.messageText = @"Invalid PatchCraft Diagnostics Link";
        alert.informativeText = err.localizedDescription ?: @"The opened patchcraft-diag:// URL could not be validated.";
        [alert addButtonWithTitle:@"OK"];
        [alert runModal];
        return;
    }
    if (target.type == PCDUploadTargetTypeHealthAudit) {
        [self presentHealthAuditSheetWithPrefilledRepo:target.repo];
        return;
    }
    [self presentSendPrivateLogsSheetWithPrefilledTarget:target];
}

- (void)triggerCollectDiagnostics:(id)sender {
    if (self.isBusy) {
        return;
    }
    self.outputTextView.string = @"";
    [self setBusy:YES status:@"Starting diagnostics collection..." completedOK:NO];

    PCDDiagnosticsOptions *opts = [self buildCurrentOptionsForSingleArchive:NO];

    __weak typeof(self) weakSelf = self;
    [self.runner runDiagnosticsWithOptions:opts
                                    onLine:^(NSString *line) {
        [weakSelf appendOutputLine:line];
    }
                                completion:^(PCDDiagnosticsResult *result) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            if (result.succeeded && result.bundlePaths.count > 0) {
                strongSelf.lastBundlePaths = result.bundlePaths;
                strongSelf.lastOutputPath = result.bundlePaths.firstObject;
                [strongSelf setBusy:NO
                             status:[NSString stringWithFormat:@"Saved %lu archive(s)", (unsigned long)result.bundlePaths.count]
                        completedOK:YES];
                NSMutableArray<NSURL *> *urls = [NSMutableArray array];
                for (NSString *p in result.bundlePaths) {
                    [urls addObject:[NSURL fileURLWithPath:p]];
                }
                [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:urls];
            } else if (result.succeeded) {
                [strongSelf setBusy:NO status:@"Diagnostics collection finished" completedOK:YES];
            } else {
                [strongSelf setBusy:NO status:@"Diagnostics collection failed" completedOK:NO];
                if (result.errorMessage.length > 0) {
                    [strongSelf appendOutputLine:[NSString stringWithFormat:@"Error: %@", result.errorMessage]];
                }
            }
        });
    }];
}

- (void)triggerPullOpenCoreLogs:(id)sender {
    if (self.isBusy) {
        return;
    }
    self.outputTextView.string = @"";
    [self setBusy:YES status:@"Scanning EFI partitions for OpenCore/Lilu boot logs..." completedOK:NO];

    BOOL elevate = (self.adminCheckbox.state == NSControlStateValueOn);
    __weak typeof(self) weakSelf = self;
    [self.runner pullOpenCoreBootLogsWithElevation:elevate
                                            onLine:^(NSString *line) {
        [weakSelf appendOutputLine:line];
    }
                                        completion:^(PCDDiagnosticsResult *result) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            NSString *destDir = [PCDDiagnosticsRunner openCoreLogsDirectory];
            if (result.succeeded) {
                if (result.bundlePaths.count > 0) {
                    strongSelf.lastOutputPath = result.bundlePaths.firstObject;
                    [strongSelf setBusy:NO
                                 status:[NSString stringWithFormat:@"Archived %lu OpenCore/Lilu log(s)", (unsigned long)result.bundlePaths.count]
                            completedOK:YES];
                    [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:strongSelf.lastOutputPath]]];
                } else {
                    strongSelf.lastOutputPath = destDir;
                    [strongSelf setBusy:NO status:@"No OpenCore/Lilu boot logs found" completedOK:YES];
                }
            } else {
                [strongSelf setBusy:NO status:@"Failed to pull OpenCore boot logs" completedOK:NO];
                if (result.errorMessage.length > 0) {
                    [strongSelf appendOutputLine:[NSString stringWithFormat:@"Error: %@", result.errorMessage]];
                }
            }
        });
    }];
}

@end
