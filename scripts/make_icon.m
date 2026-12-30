#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

#include <math.h>
#include <stdio.h>

// Exact official Blood-lang droplet geometry (from blood-lang.org/favicon.svg) in y-up coords.
static CGPathRef create_blood_droplet_path(CGFloat cx, CGFloat cy, CGFloat height) {
    CGFloat r1 = height * (20.0 / 449.62);
    CGFloat r2 = height * (158.0 / 449.62);
    CGFloat dy = height * (271.62 / 449.62);
    CGFloat alpha = asinf((float)((r2 - r1) / dy));
    CGFloat c1y = cy + height * (204.81 / 449.62);
    CGFloat c2y = cy - height * (66.81 / 449.62);

    CGMutablePathRef path = CGPathCreateMutable();
    CGPathAddArc(path, NULL, cx, c1y, r1, (CGFloat)M_PI - alpha, alpha, true);
    CGPathAddArc(path, NULL, cx, c2y, r2, alpha, (CGFloat)M_PI - alpha, true);
    CGPathCloseSubpath(path);
    return path;
}

static void add_rounded_rect(CGContextRef ctx, CGRect rect, CGFloat radius) {
    CGPathRef p = CGPathCreateWithRoundedRect(rect, radius, radius, NULL);
    CGContextAddPath(ctx, p);
    CGPathRelease(p);
}

static void render_icon_png(NSString *out_path, int px) {
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)px, (size_t)px, 8,
                                             (size_t)px * 4u, cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (ctx == NULL) {
        fprintf(stderr, "failed to create bitmap context for %d\n", px);
        exit(1);
    }

    // Draw in 1024x1024 y-down SVG coordinates mapped to y-up CoreGraphics.
    CGFloat s = (CGFloat)px / 1024.0;
    CGContextScaleCTM(ctx, s, s);

    // Rounded squircle background (#0e0e0e) + subtle border (#26262a).
    CGContextSetRGBFillColor(ctx, 14.0/255.0, 14.0/255.0, 14.0/255.0, 1.0);
    add_rounded_rect(ctx, CGRectMake(0, 0, 1024, 1024), 224.0);
    CGContextFillPath(ctx);

    CGContextSetRGBStrokeColor(ctx, 38.0/255.0, 38.0/255.0, 42.0/255.0, 1.0);
    CGContextSetLineWidth(ctx, 8.0);
    add_rounded_rect(ctx, CGRectMake(12, 12, 1000, 1000), 212.0);
    CGContextStrokePath(ctx);

    // Subtle symmetric crimson sound-wave arcs (y-up centered around y=429).
    CGFloat wave_cy = 1024.0 - 595.0;
    CGContextSetLineCap(ctx, kCGLineCapRound);

    CGContextSetRGBStrokeColor(ctx, 220.0/255.0, 31.0/255.0, 58.0/255.0, 0.34);
    CGContextSetLineWidth(ctx, 26.0);
    CGContextAddArc(ctx, 512.0, wave_cy, 308.0, (CGFloat)(M_PI - 0.42), (CGFloat)(M_PI + 0.42), false);
    CGContextStrokePath(ctx);
    CGContextAddArc(ctx, 512.0, wave_cy, 308.0, -0.42, 0.42, false);
    CGContextStrokePath(ctx);

    CGContextSetRGBStrokeColor(ctx, 220.0/255.0, 31.0/255.0, 58.0/255.0, 0.18);
    CGContextSetLineWidth(ctx, 24.0);
    CGContextAddArc(ctx, 512.0, wave_cy, 398.0, (CGFloat)(M_PI - 0.48), (CGFloat)(M_PI + 0.48), false);
    CGContextStrokePath(ctx);
    CGContextAddArc(ctx, 512.0, wave_cy, 398.0, -0.48, 0.48, false);
    CGContextStrokePath(ctx);

    // Official Blood-lang droplet (#dc1f3a): centered matching transform in icon.svg.
    // SVG midpoint of transformed droplet is y=488 + 1.5*(522.30-513) = 501.95 -> y-up = 522.05.
    CGPathRef drop = create_blood_droplet_path(512.0, 1024.0 - 501.95, 449.62 * 1.5);
    CGContextSetRGBFillColor(ctx, 220.0/255.0, 31.0/255.0, 58.0/255.0, 1.0);
    CGContextAddPath(ctx, drop);
    CGContextFillPath(ctx);
    CGPathRelease(drop);

    // Minimalist white studio microphone inside droplet bulb (converted from SVG y-down).
    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
    add_rounded_rect(ctx, CGRectMake(458.0, 1024.0 - 638.0, 108.0, 184.0), 54.0);
    CGContextFillPath(ctx);

    if (px >= 64) {
        CGContextSetRGBStrokeColor(ctx, 220.0/255.0, 31.0/255.0, 58.0/255.0, 0.28);
        CGContextSetLineWidth(ctx, 10.0);
        CGContextSetLineCap(ctx, kCGLineCapRound);
        CGContextMoveToPoint(ctx, 484.0, 1024.0 - 504.0);
        CGContextAddLineToPoint(ctx, 540.0, 1024.0 - 504.0);
        CGContextMoveToPoint(ctx, 480.0, 1024.0 - 534.0);
        CGContextAddLineToPoint(ctx, 544.0, 1024.0 - 534.0);
        CGContextMoveToPoint(ctx, 484.0, 1024.0 - 564.0);
        CGContextAddLineToPoint(ctx, 540.0, 1024.0 - 564.0);
        CGContextStrokePath(ctx);
    }

    // U-cradle, stem, and base.
    CGContextSetRGBStrokeColor(ctx, 1.0, 1.0, 1.0, 1.0);
    CGContextSetLineWidth(ctx, 26.0);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextAddArc(ctx, 512.0, 1024.0 - 574.0, 94.0, (CGFloat)M_PI, 0.0, false);
    CGContextStrokePath(ctx);

    CGContextMoveToPoint(ctx, 512.0, 1024.0 - 668.0);
    CGContextAddLineToPoint(ctx, 512.0, 1024.0 - 736.0);
    CGContextMoveToPoint(ctx, 452.0, 1024.0 - 736.0);
    CGContextAddLineToPoint(ctx, 572.0, 1024.0 - 736.0);
    CGContextStrokePath(ctx);

    CGImageRef img = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:img];
    CGImageRelease(img);
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    NSError *err = nil;
    if (![png writeToFile:out_path options:NSDataWritingAtomic error:&err]) {
        fprintf(stderr, "failed writing %s: %s\n", out_path.UTF8String, err.localizedDescription.UTF8String);
        exit(1);
    }
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "usage: make_icon <iconset-dir>\n");
            return 1;
        }
        NSString *dir = [NSString stringWithUTF8String:argv[1]];
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm removeItemAtPath:dir error:nil];
        NSError *err = nil;
        if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:&err]) {
            fprintf(stderr, "mkdir failed: %s\n", err.localizedDescription.UTF8String);
            return 1;
        }

        struct { const char *name; int px; } specs[] = {
            { "icon_16x16.png", 16 },
            { "icon_16x16@2x.png", 32 },
            { "icon_32x32.png", 32 },
            { "icon_32x32@2x.png", 64 },
            { "icon_128x128.png", 128 },
            { "icon_128x128@2x.png", 256 },
            { "icon_256x256.png", 256 },
            { "icon_256x256@2x.png", 512 },
            { "icon_512x512.png", 512 },
            { "icon_512x512@2x.png", 1024 },
        };
        for (size_t i = 0; i < sizeof(specs) / sizeof(specs[0]); i++) {
            NSString *path = [dir stringByAppendingPathComponent:[NSString stringWithUTF8String:specs[i].name]];
            render_icon_png(path, specs[i].px);
        }
    }
    return 0;
}
