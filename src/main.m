// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

#import <Cocoa/Cocoa.h>
#import "PCDMainWindowController.h"

@interface PCDAppDelegate : NSObject <NSApplicationDelegate>
@property (nonatomic, strong) PCDMainWindowController *mainWindowController;
@property (nonatomic, strong, nullable) NSURL *pendingDeepLinkURL;
@end

@implementation PCDAppDelegate

- (void)buildMainMenu {
    NSMenu *mainMenu = [[NSMenu alloc] init];

    // App menu
    NSMenuItem *appItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:appItem];
    NSMenu *appMenu = [[NSMenu alloc] init];
    [appMenu addItemWithTitle:@"About PatchCraft Diagnostics" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Hide PatchCraft Diagnostics" action:@selector(hide:) keyEquivalent:@"h"];
    NSMenuItem *hideOthers = [appMenu addItemWithTitle:@"Hide Others" action:@selector(hideOtherApplications:) keyEquivalent:@"h"];
    hideOthers.keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
    [appMenu addItemWithTitle:@"Show All" action:@selector(unhideAllApplications:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Quit PatchCraft Diagnostics" action:@selector(terminate:) keyEquivalent:@"q"];
    appItem.submenu = appMenu;

    // File menu
    NSMenuItem *fileItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:fileItem];
    NSMenu *fileMenu = [[NSMenu alloc] initWithTitle:@"File"];
    NSMenuItem *collectItem = [[NSMenuItem alloc] initWithTitle:@"Collect Diagnostics" action:@selector(triggerCollectDiagnostics:) keyEquivalent:@"r"];
    collectItem.target = self.mainWindowController;
    [fileMenu addItem:collectItem];
    NSMenuItem *sendItem = [[NSMenuItem alloc] initWithTitle:@"Send Private Logs..." action:@selector(triggerSendPrivateLogs:) keyEquivalent:@"U"];
    sendItem.target = self.mainWindowController;
    [fileMenu addItem:sendItem];
    NSMenuItem *healthItem = [[NSMenuItem alloc] initWithTitle:@"Local Health Audit..." action:@selector(triggerHealthAudit:) keyEquivalent:@"H"];
    healthItem.target = self.mainWindowController;
    [fileMenu addItem:healthItem];
    NSMenuItem *pullItem = [[NSMenuItem alloc] initWithTitle:@"Pull OpenCore Logs" action:@selector(triggerPullOpenCoreLogs:) keyEquivalent:@"l"];
    pullItem.target = self.mainWindowController;
    [fileMenu addItem:pullItem];
    NSMenuItem *refreshItem = [[NSMenuItem alloc] initWithTitle:@"Refresh Target Volumes" action:@selector(onRefreshVolumes:) keyEquivalent:@"R"];
    refreshItem.target = self.mainWindowController;
    [fileMenu addItem:refreshItem];
    NSMenuItem *exportItem = [[NSMenuItem alloc] initWithTitle:@"Export Collector Script for Recovery..." action:@selector(triggerExportRecoveryScript:) keyEquivalent:@"e"];
    exportItem.target = self.mainWindowController;
    [fileMenu addItem:exportItem];
    [fileMenu addItem:[NSMenuItem separatorItem]];
    [fileMenu addItemWithTitle:@"Close Window" action:@selector(performClose:) keyEquivalent:@"w"];
    fileItem.submenu = fileMenu;

    // Edit menu (enables Cmd+C/V/X/A in text inputs and log view)
    NSMenuItem *editItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:editItem];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    editItem.submenu = editMenu;

    // Window menu
    NSMenuItem *winItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:winItem];
    NSMenu *winMenu = [[NSMenu alloc] initWithTitle:@"Window"];
    [winMenu addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [winMenu addItemWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
    winItem.submenu = winMenu;
    NSApp.windowsMenu = winMenu;

    NSApp.mainMenu = mainMenu;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    self.mainWindowController = [[PCDMainWindowController alloc] init];
    [self buildMainMenu];
    [self.mainWindowController showWindow:nil];
    [NSApp activateIgnoringOtherApps:YES];
    if (self.pendingDeepLinkURL) {
        NSURL *url = self.pendingDeepLinkURL;
        self.pendingDeepLinkURL = nil;
        [self.mainWindowController handleDeepLinkURL:url];
    }
}

- (void)application:(NSApplication *)application openURLs:(NSArray<NSURL *> *)urls {
    (void)application;
    NSURL *firstURL = urls.firstObject;
    if (!firstURL) {
        return;
    }
    if (self.mainWindowController) {
        [self.mainWindowController handleDeepLinkURL:firstURL];
    } else {
        self.pendingDeepLinkURL = firstURL;
    }
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    (void)sender;
    if (!self.mainWindowController.isBusy && !self.mainWindowController.window.attachedSheet) {
        return NSTerminateNow;
    }
    if (!self.mainWindowController.isBusy && self.mainWindowController.window.attachedSheet) {
        // Allow quitting cleanly when the Send Logs sheet is idle; block only if active work is running
        if (![self.mainWindowController.window.delegate windowShouldClose:self.mainWindowController.window]) {
            return NSTerminateCancel;
        }
        return NSTerminateNow;
    }
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = @"Diagnostics Task In Progress";
    alert.informativeText = @"Please wait for the current diagnostics task to finish before quitting PatchCraft Diagnostics.";
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
    return NSTerminateCancel;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    return YES;
}

@end

int main(int argc, const char *argv[]) {
    (void)argc;
    (void)argv;
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        PCDAppDelegate *delegate = [[PCDAppDelegate alloc] init];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
