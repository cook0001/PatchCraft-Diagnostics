// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2026 Daniel Cook (cook0001). All Rights Reserved.

#import <Cocoa/Cocoa.h>

static void renderIconPNG(NSInteger px, NSString *outPath) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
        initWithBitmapDataPlanes:NULL
                      pixelsWide:px
                      pixelsHigh:px
                   bitsPerSample:8
                 samplesPerPixel:4
                        hasAlpha:YES
                        isPlanar:NO
                  colorSpaceName:NSCalibratedRGBColorSpace
                     bytesPerRow:0
                    bitsPerPixel:0];
    NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:ctx];

    CGFloat s = (CGFloat)px;
    CGFloat margin = s * 0.08;
    NSRect bgRect = NSMakeRect(margin, margin, s - margin * 2.0, s - margin * 2.0);
    CGFloat radius = bgRect.size.width * 0.22;

    // Flat slate surface
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:bgRect xRadius:radius yRadius:radius];
    [[NSColor colorWithCalibratedRed:0.13 green:0.16 blue:0.21 alpha:1.0] setFill];
    [bg fill];

    // Subtle crisp border
    [[NSColor colorWithCalibratedRed:0.25 green:0.31 blue:0.39 alpha:1.0] setStroke];
    bg.lineWidth = MAX(1.0, s * 0.014);
    [bg stroke];

    // Inner terminal card
    CGFloat inset = s * 0.19;
    NSRect cardRect = NSMakeRect(inset, inset * 1.05, s - inset * 2.0, s - inset * 2.1);
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:cardRect xRadius:s * 0.07 yRadius:s * 0.07];
    [[NSColor colorWithCalibratedRed:0.09 green:0.11 blue:0.15 alpha:1.0] setFill];
    [card fill];

    // Single cohesive blue accent pulse waveform
    NSBezierPath *wave = [NSBezierPath bezierPath];
    CGFloat cy = NSMidY(cardRect);
    CGFloat x0 = NSMinX(cardRect) + cardRect.size.width * 0.10;
    CGFloat w  = cardRect.size.width * 0.80;
    CGFloat amp = cardRect.size.height * 0.30;

    [wave moveToPoint:NSMakePoint(x0, cy)];
    [wave lineToPoint:NSMakePoint(x0 + w * 0.24, cy)];
    [wave lineToPoint:NSMakePoint(x0 + w * 0.36, cy - amp * 0.45)];
    [wave lineToPoint:NSMakePoint(x0 + w * 0.48, cy + amp)];
    [wave lineToPoint:NSMakePoint(x0 + w * 0.60, cy - amp * 0.85)];
    [wave lineToPoint:NSMakePoint(x0 + w * 0.72, cy + amp * 0.25)];
    [wave lineToPoint:NSMakePoint(x0 + w * 0.80, cy)];
    [wave lineToPoint:NSMakePoint(x0 + w, cy)];

    wave.lineCapStyle = NSLineCapStyleRound;
    wave.lineJoinStyle = NSLineJoinStyleRound;
    wave.lineWidth = MAX(1.5, s * 0.055);
    [[NSColor colorWithCalibratedRed:0.24 green:0.57 blue:0.96 alpha:1.0] setStroke];
    [wave stroke];

    [NSGraphicsContext restoreGraphicsState];

    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    [png writeToFile:outPath atomically:YES];
}

int main(int argc, const char *argv[]) {
    if (argc < 2) {
        fprintf(stderr, "Usage: gen_icon <output.iconset>\n");
        return 1;
    }
    @autoreleasepool {
        NSString *iconsetDir = [NSString stringWithUTF8String:argv[1]];
        [[NSFileManager defaultManager] createDirectoryAtPath:iconsetDir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        NSArray<NSArray *> *specs = @[
            @[@16,  @"icon_16x16.png"],
            @[@32,  @"icon_16x16@2x.png"],
            @[@32,  @"icon_32x32.png"],
            @[@64,  @"icon_32x32@2x.png"],
            @[@128, @"icon_128x128.png"],
            @[@256, @"icon_128x128@2x.png"],
            @[@256, @"icon_256x256.png"],
            @[@512, @"icon_256x256@2x.png"],
            @[@512, @"icon_512x512.png"],
            @[@1024,@"icon_512x512@2x.png"],
        ];
        for (NSArray *spec in specs) {
            NSInteger px = [spec[0] integerValue];
            NSString *name = spec[1];
            renderIconPNG(px, [iconsetDir stringByAppendingPathComponent:name]);
        }
    }
    return 0;
}
