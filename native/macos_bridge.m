#import "dictation_bridge.h"

#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// ---- Official Blood-lang droplet geometry (blood-lang.org/favicon.svg) ----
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

static NSImage *make_menubar_droplet_image(BOOL is_active) {
    NSSize size = NSMakeSize(18.0, 18.0);
    NSImage *img = [NSImage imageWithSize:size flipped:NO drawingHandler:^BOOL(NSRect dstRect) {
        (void)dstRect;
        CGContextRef ctx = [NSGraphicsContext currentContext].CGContext;
        if (ctx == NULL) {
            return NO;
        }
        CGPathRef path = create_blood_droplet_path(9.0, 9.0, 13.8);
        if (is_active) {
            CGContextSetRGBFillColor(ctx, 220.0/255.0, 31.0/255.0, 58.0/255.0, 1.0);
        } else {
            CGContextSetRGBFillColor(ctx, 0.0, 0.0, 0.0, 1.0);
        }
        CGContextAddPath(ctx, path);
        CGContextFillPath(ctx);
        CGPathRelease(path);
        return YES;
    }];
    img.template = !is_active;
    return img;
}

// ---- Audio ring buffer (16 kHz mono float32, 20 s capacity) + RMS level ----
#define DB_AUDIO_CAP 320000u
#define DB_AUDIO_BUFFERS 3
#define DB_AUDIO_BUF_FRAMES 1024u

static pthread_mutex_t g_audio_mu = PTHREAD_MUTEX_INITIALIZER;
static float g_audio_ring[DB_AUDIO_CAP];
static size_t g_audio_head = 0;
static size_t g_audio_tail = 0;
static size_t g_audio_count = 0;
static _Atomic float g_audio_level = 0.0f;
static AudioQueueRef g_audio_queue = NULL;
static AudioQueueBufferRef g_audio_bufs[DB_AUDIO_BUFFERS];

static void audio_input_cb(void *in_user,
                           AudioQueueRef in_aq,
                           AudioQueueBufferRef in_buf,
                           const AudioTimeStamp *in_start_time,
                           UInt32 in_num_packets,
                           const AudioStreamPacketDescription *in_packet_descs) {
    (void)in_user;
    (void)in_start_time;
    (void)in_num_packets;
    (void)in_packet_descs;

    if (in_buf != NULL && in_buf->mAudioDataByteSize >= sizeof(float)) {
        size_t frames = in_buf->mAudioDataByteSize / sizeof(float);
        const float *samples = (const float *)in_buf->mAudioData;
        double sum_sq = 0.0;
        pthread_mutex_lock(&g_audio_mu);
        for (size_t i = 0; i < frames; i++) {
            float s = samples[i];
            sum_sq += (double)s * (double)s;
            g_audio_ring[g_audio_head] = s;
            g_audio_head = (g_audio_head + 1u) % DB_AUDIO_CAP;
            if (g_audio_count == DB_AUDIO_CAP) {
                g_audio_tail = (g_audio_tail + 1u) % DB_AUDIO_CAP;
            } else {
                g_audio_count++;
            }
        }
        pthread_mutex_unlock(&g_audio_mu);

        float rms = (float)sqrt(sum_sq / (double)frames);
        float level = fminf(1.0f, sqrtf(rms) * 2.8f);
        float prev = atomic_load_explicit(&g_audio_level, memory_order_relaxed);
        float smoothed = 0.55f * prev + 0.45f * level;
        atomic_store_explicit(&g_audio_level, smoothed, memory_order_relaxed);
    }

    if (g_audio_queue != NULL && in_aq == g_audio_queue) {
        AudioQueueEnqueueBuffer(in_aq, in_buf, 0, NULL);
    }
}

int32_t db_audio_start(void) {
    if (g_audio_queue != NULL) {
        db_audio_stop();
    }

    pthread_mutex_lock(&g_audio_mu);
    g_audio_head = 0;
    g_audio_tail = 0;
    g_audio_count = 0;
    pthread_mutex_unlock(&g_audio_mu);
    atomic_store_explicit(&g_audio_level, 0.0f, memory_order_relaxed);

    AudioStreamBasicDescription fmt;
    memset(&fmt, 0, sizeof(fmt));
    fmt.mSampleRate = 16000.0;
    fmt.mFormatID = kAudioFormatLinearPCM;
    fmt.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    fmt.mBitsPerChannel = 32;
    fmt.mChannelsPerFrame = 1;
    fmt.mFramesPerPacket = 1;
    fmt.mBytesPerFrame = sizeof(float);
    fmt.mBytesPerPacket = sizeof(float);

    AudioQueueRef aq = NULL;
    OSStatus st = AudioQueueNewInput(&fmt, audio_input_cb, NULL, NULL,
                                     NULL, 0, &aq);
    if (st != noErr || aq == NULL) {
        return st < 0 ? (int32_t)st : -1;
    }

    UInt32 byte_size = DB_AUDIO_BUF_FRAMES * (UInt32)sizeof(float);
    for (int i = 0; i < DB_AUDIO_BUFFERS; i++) {
        st = AudioQueueAllocateBuffer(aq, byte_size, &g_audio_bufs[i]);
        if (st != noErr) {
            AudioQueueDispose(aq, true);
            return st < 0 ? (int32_t)st : -2;
        }
        st = AudioQueueEnqueueBuffer(aq, g_audio_bufs[i], 0, NULL);
        if (st != noErr) {
            AudioQueueDispose(aq, true);
            return st < 0 ? (int32_t)st : -3;
        }
    }

    g_audio_queue = aq;
    st = AudioQueueStart(aq, NULL);
    if (st != noErr) {
        g_audio_queue = NULL;
        AudioQueueDispose(aq, true);
        return st < 0 ? (int32_t)st : -4;
    }
    return 0;
}

uint64_t db_audio_read(float *out_pcm, size_t out_cap) {
    if (out_pcm == NULL || out_cap == 0) {
        return 0;
    }
    size_t read_n = 0;
    pthread_mutex_lock(&g_audio_mu);
    size_t n = g_audio_count < out_cap ? g_audio_count : out_cap;
    for (size_t i = 0; i < n; i++) {
        out_pcm[i] = g_audio_ring[g_audio_tail];
        g_audio_tail = (g_audio_tail + 1u) % DB_AUDIO_CAP;
    }
    g_audio_count -= n;
    read_n = n;
    pthread_mutex_unlock(&g_audio_mu);
    return (uint64_t)read_n;
}

void db_audio_stop(void) {
    AudioQueueRef aq = g_audio_queue;
    g_audio_queue = NULL;
    if (aq != NULL) {
        AudioQueueStop(aq, true);
        AudioQueueDispose(aq, true);
    }
    atomic_store_explicit(&g_audio_level, 0.0f, memory_order_relaxed);
}

void db_sleep_ms(uint32_t ms) {
    if (ms == 0) {
        return;
    }
    usleep((useconds_t)ms * 1000u);
}

// ---- Accessibility & 3-tier Direct Caret Insertion -> Clipboard Fallback ----
int32_t db_check_accessibility(int32_t prompt) {
    NSDictionary *opts = @{ (__bridge id)kAXTrustedCheckOptionPrompt: @(prompt != 0) };
    return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts) ? 1 : 0;
}

static BOOL get_focused_ax_element(AXUIElementRef *out_elem) {
    AXUIElementRef system_wide = AXUIElementCreateSystemWide();
    if (system_wide == NULL) {
        return NO;
    }
    CFTypeRef focused_ref = NULL;
    AXError err = AXUIElementCopyAttributeValue(system_wide, kAXFocusedUIElementAttribute, &focused_ref);
    CFRelease(system_wide);
    if (err != kAXErrorSuccess || focused_ref == NULL) {
        return NO;
    }
    if (CFGetTypeID(focused_ref) != AXUIElementGetTypeID()) {
        CFRelease(focused_ref);
        return NO;
    }
    *out_elem = (AXUIElementRef)focused_ref;
    return YES;
}

static BOOL try_ax_direct_insert(NSString *str) {
    AXUIElementRef focused = NULL;
    if (!get_focused_ax_element(&focused)) {
        return NO;
    }

    CFTypeRef role_ref = NULL;
    AXError role_err = AXUIElementCopyAttributeValue(focused, kAXRoleAttribute, &role_ref);
    BOOL is_native_text = NO;
    if (role_err == kAXErrorSuccess && role_ref != NULL && CFGetTypeID(role_ref) == CFStringGetTypeID()) {
        NSString *role = (__bridge NSString *)role_ref;
        if ([role isEqualToString:@"AXTextField"] ||
            [role isEqualToString:@"AXTextArea"] ||
            [role isEqualToString:@"AXComboBox"] ||
            [role isEqualToString:@"AXSearchField"]) {
            is_native_text = YES;
        }
    }
    if (role_ref != NULL) {
        CFRelease(role_ref);
    }
    if (!is_native_text) {
        CFRelease(focused);
        return NO;
    }

    Boolean settable = false;
    if (AXUIElementIsAttributeSettable(focused, kAXSelectedTextAttribute, &settable) != kAXErrorSuccess || !settable) {
        CFRelease(focused);
        return NO;
    }

    BOOL have_pre_range = NO;
    CFRange pre_range = CFRangeMake(0, 0);
    CFTypeRef pre_range_ref = NULL;
    if (AXUIElementCopyAttributeValue(focused, kAXSelectedTextRangeAttribute, &pre_range_ref) == kAXErrorSuccess &&
        pre_range_ref != NULL &&
        CFGetTypeID(pre_range_ref) == AXValueGetTypeID() &&
        AXValueGetValue((AXValueRef)pre_range_ref, kAXValueCFRangeType, &pre_range)) {
        have_pre_range = YES;
    }
    if (pre_range_ref != NULL) {
        CFRelease(pre_range_ref);
    }

    NSString *pre_val = nil;
    CFTypeRef pre_val_ref = NULL;
    if (AXUIElementCopyAttributeValue(focused, kAXValueAttribute, &pre_val_ref) == kAXErrorSuccess &&
        pre_val_ref != NULL && CFGetTypeID(pre_val_ref) == CFStringGetTypeID()) {
        pre_val = [(__bridge NSString *)pre_val_ref copy];
    }
    if (pre_val_ref != NULL) {
        CFRelease(pre_val_ref);
    }

    AXError set_err = AXUIElementSetAttributeValue(focused, kAXSelectedTextAttribute, (__bridge CFTypeRef)str);
    if (set_err != kAXErrorSuccess) {
        CFRelease(focused);
        return NO;
    }

    // Verify insertion took effect (either caret moved or value changed).
    BOOL verified = NO;
    if (have_pre_range) {
        CFRange post_range = CFRangeMake(0, 0);
        CFTypeRef post_range_ref = NULL;
        if (AXUIElementCopyAttributeValue(focused, kAXSelectedTextRangeAttribute, &post_range_ref) == kAXErrorSuccess &&
            post_range_ref != NULL &&
            CFGetTypeID(post_range_ref) == AXValueGetTypeID() &&
            AXValueGetValue((AXValueRef)post_range_ref, kAXValueCFRangeType, &post_range)) {
            if (post_range.location != pre_range.location || post_range.length != pre_range.length) {
                verified = YES;
            }
        }
        if (post_range_ref != NULL) {
            CFRelease(post_range_ref);
        }
    }
    if (!verified && pre_val != nil) {
        CFTypeRef post_val_ref = NULL;
        if (AXUIElementCopyAttributeValue(focused, kAXValueAttribute, &post_val_ref) == kAXErrorSuccess &&
            post_val_ref != NULL && CFGetTypeID(post_val_ref) == CFStringGetTypeID()) {
            NSString *post_val = (__bridge NSString *)post_val_ref;
            if (![post_val isEqualToString:pre_val]) {
                verified = YES;
            }
        }
        if (post_val_ref != NULL) {
            CFRelease(post_val_ref);
        }
    }

    CFRelease(focused);
    return verified;
}

static void post_unicode_chunk(CGEventSourceRef src, const UniChar *buf, UniCharCount len) {
    if (len == 0) {
        return;
    }
    CGEventRef down = CGEventCreateKeyboardEvent(src, (CGKeyCode)0, true);
    CGEventRef up = CGEventCreateKeyboardEvent(src, (CGKeyCode)0, false);
    if (down != NULL && up != NULL) {
        CGEventSetFlags(down, 0);
        CGEventSetFlags(up, 0);
        CGEventKeyboardSetUnicodeString(down, len, buf);
        CGEventKeyboardSetUnicodeString(up, len, buf);
        CGEventPost(kCGHIDEventTap, down);
        CGEventPost(kCGHIDEventTap, up);
    }
    if (down != NULL) CFRelease(down);
    if (up != NULL) CFRelease(up);
}

static void post_return_key(CGEventSourceRef src) {
    CGEventRef down = CGEventCreateKeyboardEvent(src, (CGKeyCode)36, true);
    CGEventRef up = CGEventCreateKeyboardEvent(src, (CGKeyCode)36, false);
    if (down != NULL && up != NULL) {
        CGEventSetFlags(down, 0);
        CGEventSetFlags(up, 0);
        CGEventPost(kCGHIDEventTap, down);
        CGEventPost(kCGHIDEventTap, up);
    }
    if (down != NULL) CFRelease(down);
    if (up != NULL) CFRelease(up);
}

static BOOL try_cgevent_unicode_type(NSString *str) {
    NSRunningApplication *front = [NSWorkspace sharedWorkspace].frontmostApplication;
    if (front == nil || [front isEqual:[NSRunningApplication currentApplication]]) {
        return NO;
    }
    CGEventSourceRef src = CGEventSourceCreate(kCGEventSourceStatePrivate);
    if (src == NULL) {
        return NO;
    }

    NSUInteger total = str.length;
    NSUInteger i = 0;
    UniChar chunk[12];

    while (i < total) {
        unichar ch = [str characterAtIndex:i];
        if (ch == '\r') {
            i++;
            continue;
        }
        if (ch == '\n') {
            post_return_key(src);
            usleep(2000);
            i++;
            continue;
        }

        UniCharCount n = 0;
        while (i < total && n < 12) {
            unichar c = [str characterAtIndex:i];
            if (c == '\r' || c == '\n') {
                break;
            }
            if (CFStringIsSurrogateHighCharacter(c) && (i + 1 < total)) {
                if (n + 2 > 12) {
                    break;
                }
                chunk[n++] = c;
                chunk[n++] = [str characterAtIndex:i + 1];
                i += 2;
            } else {
                chunk[n++] = c;
                i++;
            }
        }
        if (n > 0) {
            post_unicode_chunk(src, chunk, n);
            usleep(2000);
        }
    }

    CFRelease(src);
    return YES;
}

// Returns: 0 = inserted directly at cursor (clipboard untouched), 1 = copied fallback, -1 = error.
int32_t db_inject_text(const uint8_t *text, size_t text_len, int32_t allow_direct) {
    if (text == NULL && text_len > 0) {
        return -1;
    }
    @autoreleasepool {
        NSString *str = [[NSString alloc] initWithBytes:text
                                                 length:text_len
                                               encoding:NSUTF8StringEncoding];
        if (str == nil) {
            return -1;
        }

        if (allow_direct != 0 && AXIsProcessTrusted()) {
            // Allow Right Option release to settle before typing.
            usleep(12000);
            if (try_ax_direct_insert(str)) {
                return 0;
            }
            if (try_cgevent_unicode_type(str)) {
                return 0;
            }
        }

        // Tier 3 fallback: clipboard only.
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        [pb clearContents];
        if (![pb setString:str forType:NSPasteboardTypeString]) {
            return -1;
        }
        return 1;
    }
}

// ---- Pure animated Blood-lang droplet cursor overlay ----
enum {
    DB_OV_HIDDEN = 0,
    DB_OV_LISTENING = 1,
    DB_OV_TRANSCRIBING = 2,
    DB_OV_FLASH_OK = 3,
    DB_OV_FLASH_FALLBACK = 4,
    DB_OV_FLASH_FADE = 5,
};

static const CGFloat DB_OV_SIZE = 64.0;

@interface BloodDropletOverlayView : NSView
@property (nonatomic, assign) int32_t mode;
@property (nonatomic, assign) double phase;
@property (nonatomic, assign) double flashElapsed;
@property (nonatomic, assign) float audioLevel;
@end

@implementation BloodDropletOverlayView

- (BOOL)isOpaque {
    return NO;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    CGContextRef ctx = [NSGraphicsContext currentContext].CGContext;
    if (ctx == NULL) {
        return;
    }
    CGContextClearRect(ctx, self.bounds);
    if (self.mode == DB_OV_HIDDEN) {
        return;
    }

    CGFloat cx = self.bounds.size.width * 0.5;
    CGFloat cy = self.bounds.size.height * 0.5;
    double t = self.phase;
    float lvl = self.audioLevel;

    CGFloat scale = 1.0;
    CGFloat y_off = 0.0;
    CGFloat alpha = 1.0;
    CGFloat r = 220.0 / 255.0;
    CGFloat g = 31.0 / 255.0;
    CGFloat b = 58.0 / 255.0;

    if (self.mode == DB_OV_LISTENING) {
        y_off = (CGFloat)(1.5 * sin(t * 2.0 * M_PI));
        scale = (CGFloat)(1.0 + 0.06 * sin(t * 2.0 * M_PI) + 0.18 * (double)lvl);

        // Two staggered translucent crimson pulse rings expanding softly around the droplet.
        for (int i = 0; i < 2; i++) {
            double p = fmod(t * 0.85 + 0.5 * (double)i, 1.0);
            CGFloat radius = (CGFloat)(10.0 + p * (14.0 + 6.0 * (double)lvl));
            CGFloat ring_alpha = (CGFloat)((1.0 - p) * (1.0 - p) * (0.45 + 0.25 * (double)lvl));
            CGContextSetRGBStrokeColor(ctx, r, g, b, ring_alpha);
            CGContextSetLineWidth(ctx, (CGFloat)(1.6 - 0.6 * p));
            CGContextAddArc(ctx, cx, cy, radius, 0.0, (CGFloat)(2.0 * M_PI), false);
            CGContextStrokePath(ctx);
        }
    } else if (self.mode == DB_OV_TRANSCRIBING) {
        double pulse = 0.5 + 0.5 * sin(t * 6.0 * M_PI);
        scale = (CGFloat)(0.96 + 0.10 * pulse);
        CGFloat radius = (CGFloat)(13.0 + 4.5 * pulse);
        CGContextSetRGBStrokeColor(ctx, r, g, b, (CGFloat)(0.35 + 0.30 * pulse));
        CGContextSetLineWidth(ctx, 1.6);
        CGContextAddArc(ctx, cx, cy, radius, 0.0, (CGFloat)(2.0 * M_PI), false);
        CGContextStrokePath(ctx);
    } else if (self.mode == DB_OV_FLASH_OK) {
        double p = fmin(1.0, self.flashElapsed / 0.28);
        scale = (CGFloat)(1.0 + 0.22 * p);
        alpha = (CGFloat)(1.0 - p * p);
    } else if (self.mode == DB_OV_FLASH_FALLBACK) {
        double p = fmin(1.0, self.flashElapsed / 0.45);
        scale = (CGFloat)(1.0 + 0.12 * sin(p * M_PI));
        alpha = (CGFloat)(1.0 - p * p);
        // Warm amber outer glow to signal clipboard fallback.
        r = 245.0 / 255.0;
        g = 158.0 / 255.0;
        b = 11.0 / 255.0;
    } else if (self.mode == DB_OV_FLASH_FADE) {
        double p = fmin(1.0, self.flashElapsed / 0.16);
        scale = (CGFloat)(1.0 - 0.12 * p);
        alpha = (CGFloat)(1.0 - p);
    }

    // Soft glow behind the pure Blood-lang droplet (no circle, no badge, no text).
    CGContextSaveGState(ctx);
    CGContextSetAlpha(ctx, alpha);
    CGColorRef glow_color = CGColorCreateGenericRGB(r, g, b, 0.52);
    CGContextSetShadowWithColor(ctx, CGSizeZero, (CGFloat)(6.0 + 4.0 * (double)lvl), glow_color);
    CGColorRelease(glow_color);

    CGFloat drop_h = 22.0 * scale;
    CGPathRef drop = create_blood_droplet_path(cx, cy + y_off, drop_h);
    CGContextSetRGBFillColor(ctx, 220.0/255.0, 31.0/255.0, 58.0/255.0, 1.0);
    CGContextAddPath(ctx, drop);
    CGContextFillPath(ctx);
    CGContextRestoreGState(ctx);

    // Subtle specular highlight so the droplet stays crisp on both dark and light surfaces.
    CGContextSaveGState(ctx);
    CGContextSetAlpha(ctx, alpha);
    CGContextSetRGBStrokeColor(ctx, 1.0, 1.0, 1.0, 0.28);
    CGContextSetLineWidth(ctx, 0.8);
    CGContextAddPath(ctx, drop);
    CGContextStrokePath(ctx);
    CGContextAddEllipseInRect(ctx, CGRectMake(cx - drop_h * 0.17,
                                              cy + y_off - drop_h * 0.10,
                                              drop_h * 0.09,
                                              drop_h * 0.16));
    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 0.34);
    CGContextFillPath(ctx);
    CGPathRelease(drop);
    CGContextRestoreGState(ctx);
}
@end

static NSPanel *g_overlay_panel = nil;
static BloodDropletOverlayView *g_overlay_view = nil;
static NSTimer *g_overlay_timer = nil;
static CFAbsoluteTime g_overlay_last_ts = 0.0;
static NSPoint g_overlay_origin = { 0.0, 0.0 };
static BOOL g_overlay_origin_init = NO;

static NSPoint clamp_to_screen(NSPoint origin) {
    NSPoint center = NSMakePoint(origin.x + DB_OV_SIZE * 0.5, origin.y + DB_OV_SIZE * 0.5);
    NSScreen *target = [NSScreen mainScreen];
    for (NSScreen *scr in [NSScreen screens]) {
        if (NSPointInRect(center, scr.frame)) {
            target = scr;
            break;
        }
    }
    if (target == nil) {
        return origin;
    }
    NSRect vf = target.visibleFrame;
    CGFloat x = origin.x;
    CGFloat y = origin.y;
    if (x < vf.origin.x) x = vf.origin.x;
    if (y < vf.origin.y) y = vf.origin.y;
    if (x + DB_OV_SIZE > vf.origin.x + vf.size.width) x = vf.origin.x + vf.size.width - DB_OV_SIZE;
    if (y + DB_OV_SIZE > vf.origin.y + vf.size.height) y = vf.origin.y + vf.size.height - DB_OV_SIZE;
    return NSMakePoint(x, y);
}

static NSPoint compute_overlay_origin(void) {
    // Track the mouse pointer directly so the Blood droplet reliably follows the cursor everywhere.
    NSPoint mouse = [NSEvent mouseLocation];
    CGFloat anchor_cx = mouse.x + 14.0;
    CGFloat anchor_cy = mouse.y - 16.0;
    return clamp_to_screen(NSMakePoint(anchor_cx - DB_OV_SIZE * 0.5,
                                       anchor_cy - DB_OV_SIZE * 0.5));
}

static void stop_overlay_timer(void) {
    if (g_overlay_timer != nil) {
        [g_overlay_timer invalidate];
        g_overlay_timer = nil;
    }
}

static void hide_overlay(void) {
    stop_overlay_timer();
    g_overlay_origin_init = NO;
    if (g_overlay_view != nil) {
        g_overlay_view.mode = DB_OV_HIDDEN;
    }
    if (g_overlay_panel != nil) {
        [g_overlay_panel orderOut:nil];
    }
}

static void ensure_overlay_panel(void) {
    if (g_overlay_panel != nil) {
        return;
    }
    NSRect frame = NSMakeRect(0.0, 0.0, DB_OV_SIZE, DB_OV_SIZE);
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:frame
                                              styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    panel.opaque = NO;
    panel.backgroundColor = [NSColor clearColor];
    panel.hasShadow = NO;
    panel.ignoresMouseEvents = YES;
    panel.level = NSScreenSaverWindowLevel;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                               NSWindowCollectionBehaviorFullScreenAuxiliary |
                               NSWindowCollectionBehaviorStationary;
    panel.hidesOnDeactivate = NO;

    BloodDropletOverlayView *view = [[BloodDropletOverlayView alloc] initWithFrame:frame];
    panel.contentView = view;

    g_overlay_panel = panel;
    g_overlay_view = view;
}

static void tick_overlay_animation(void) {
    if (g_overlay_panel == nil || g_overlay_view == nil) {
        stop_overlay_timer();
        return;
    }
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    double dt = now - g_overlay_last_ts;
    g_overlay_last_ts = now;
    if (dt < 0.0 || dt > 0.1) {
        dt = 1.0 / 60.0;
    }

    g_overlay_view.phase += dt * 1.15;
    g_overlay_view.audioLevel = atomic_load_explicit(&g_audio_level, memory_order_relaxed);

    if (g_overlay_view.mode == DB_OV_LISTENING) {
        NSPoint target = compute_overlay_origin();
        if (!g_overlay_origin_init) {
            g_overlay_origin = target;
            g_overlay_origin_init = YES;
        } else {
            g_overlay_origin.x += (target.x - g_overlay_origin.x) * 0.55;
            g_overlay_origin.y += (target.y - g_overlay_origin.y) * 0.55;
        }
        [g_overlay_panel setFrameOrigin:g_overlay_origin];
    } else if (g_overlay_view.mode == DB_OV_FLASH_OK) {
        g_overlay_view.flashElapsed += dt;
        if (g_overlay_view.flashElapsed >= 0.28) {
            hide_overlay();
            return;
        }
    } else if (g_overlay_view.mode == DB_OV_FLASH_FALLBACK) {
        g_overlay_view.flashElapsed += dt;
        if (g_overlay_view.flashElapsed >= 0.45) {
            hide_overlay();
            return;
        }
    } else if (g_overlay_view.mode == DB_OV_FLASH_FADE) {
        g_overlay_view.flashElapsed += dt;
        if (g_overlay_view.flashElapsed >= 0.16) {
            hide_overlay();
            return;
        }
    }

    g_overlay_view.needsDisplay = YES;
}

static void start_overlay_timer(void) {
    if (g_overlay_timer != nil) {
        return;
    }
    g_overlay_last_ts = CFAbsoluteTimeGetCurrent();
    g_overlay_timer = [NSTimer timerWithTimeInterval:(1.0 / 60.0)
                                             repeats:YES
                                               block:^(NSTimer *timer) {
        (void)timer;
        tick_overlay_animation();
    }];
    [[NSRunLoop mainRunLoop] addTimer:g_overlay_timer forMode:NSRunLoopCommonModes];
}

static void show_overlay_mode(int32_t mode) {
    ensure_overlay_panel();
    if (mode == DB_OV_LISTENING && !g_overlay_origin_init) {
        g_overlay_origin = compute_overlay_origin();
        g_overlay_origin_init = YES;
        [g_overlay_panel setFrameOrigin:g_overlay_origin];
    }
    if (mode == DB_OV_FLASH_OK || mode == DB_OV_FLASH_FALLBACK || mode == DB_OV_FLASH_FADE) {
        g_overlay_view.flashElapsed = 0.0;
    }
    g_overlay_view.mode = mode;
    g_overlay_view.needsDisplay = YES;
    [g_overlay_panel orderFrontRegardless];
    start_overlay_timer();
}

// ---- Menu bar UI + global Push-to-Talk (Right Option, keyCode 61) ----
enum {
    DB_EV_NONE = 0,
    DB_EV_PTT_DOWN = 1,
    DB_EV_PTT_UP = 2,
    DB_EV_LANG = 3,
    DB_EV_QUIT = 4,
    DB_EV_OPEN_AX = 5,
    DB_EV_ENGINE = 6,
};

typedef struct {
    int32_t code;
    char arg[64];
} DbUiEvent;

#define DB_EV_CAP 64u
static DbUiEvent g_ev_queue[DB_EV_CAP];
static size_t g_ev_head = 0;
static size_t g_ev_tail = 0;
static size_t g_ev_count = 0;

static void push_ui_event(int32_t code, const char *arg) {
    if (g_ev_count == DB_EV_CAP) {
        g_ev_tail = (g_ev_tail + 1u) % DB_EV_CAP;
        g_ev_count--;
    }
    g_ev_queue[g_ev_head].code = code;
    g_ev_queue[g_ev_head].arg[0] = '\0';
    if (arg != NULL) {
        strncpy(g_ev_queue[g_ev_head].arg, arg, sizeof(g_ev_queue[g_ev_head].arg) - 1u);
        g_ev_queue[g_ev_head].arg[sizeof(g_ev_queue[g_ev_head].arg) - 1u] = '\0';
    }
    g_ev_head = (g_ev_head + 1u) % DB_EV_CAP;
    g_ev_count++;
}

static BOOL pop_ui_event(DbUiEvent *out) {
    if (g_ev_count == 0) {
        return NO;
    }
    *out = g_ev_queue[g_ev_tail];
    g_ev_tail = (g_ev_tail + 1u) % DB_EV_CAP;
    g_ev_count--;
    return YES;
}

static CFMachPortRef g_event_tap = NULL;
static CFRunLoopSourceRef g_tap_source = NULL;
static id g_global_monitor = nil;
static BOOL g_right_opt_down = NO;
static BOOL g_ui_listening = NO;
static CFAbsoluteTime g_last_tap_retry_ts = 0.0;

static NSStatusItem *g_status_item = nil;
static NSMenuItem *g_status_line = nil;
static NSMenuItem *g_hotkey_item = nil;
static NSMenuItem *g_toggle_item = nil;
static NSMenuItem *g_last_item = nil;
static NSMenuItem *g_ax_item = nil;

static void update_permission_menu_items(void) {
    BOOL trusted = AXIsProcessTrusted();
    if (g_hotkey_item != nil) {
        g_hotkey_item.title = (g_event_tap != NULL)
            ? @"Atalho ⌥ Direito: ativo"
            : @"Atalho ⌥ Direito: inativo (autorize Acessibilidade)";
    }
    if (g_ax_item != nil) {
        g_ax_item.hidden = trusted;
    }
}

static void handle_right_option_flag(BOOL pressed) {
    if (pressed && !g_right_opt_down) {
        g_right_opt_down = YES;
        push_ui_event(DB_EV_PTT_DOWN, NULL);
    } else if (!pressed && g_right_opt_down) {
        g_right_opt_down = NO;
        push_ui_event(DB_EV_PTT_UP, NULL);
    }
}

static CGEventRef ptt_event_callback(CGEventTapProxy proxy,
                                     CGEventType type,
                                     CGEventRef event,
                                     void *refcon) {
    (void)proxy;
    (void)refcon;

    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (g_event_tap != NULL) {
            CGEventTapEnable(g_event_tap, true);
        }
        return event;
    }

    if (type == kCGEventFlagsChanged) {
        int64_t keycode = CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
        if (keycode == 61) { // Right Option
            CGEventFlags flags = CGEventGetFlags(event);
            BOOL opt_set = (flags & kCGEventFlagMaskAlternate) != 0;
            BOOL right_dev = (flags & 0x00000040ULL) != 0;
            BOOL left_dev = (flags & 0x00000020ULL) != 0;
            BOOL pressed = opt_set && (right_dev || !left_dev);
            handle_right_option_flag(pressed);
        }
    }
    return event;
}

// kCGEventTapOptionDefault requires only Accessibility (not Input Monitoring / ListenEvent).
static BOOL try_install_event_tap(void) {
    if (g_event_tap != NULL) {
        update_permission_menu_items();
        return YES;
    }
    CGEventMask mask = CGEventMaskBit(kCGEventFlagsChanged);
    g_event_tap = CGEventTapCreate(kCGSessionEventTap,
                                   kCGHeadInsertEventTap,
                                   kCGEventTapOptionDefault,
                                   mask,
                                   ptt_event_callback,
                                   NULL);
    if (g_event_tap != NULL) {
        if (g_global_monitor != nil) {
            [NSEvent removeMonitor:g_global_monitor];
            g_global_monitor = nil;
        }
        g_tap_source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, g_event_tap, 0);
        CFRunLoopAddSource(CFRunLoopGetMain(), g_tap_source, kCFRunLoopCommonModes);
        CGEventTapEnable(g_event_tap, true);
        update_permission_menu_items();
        return YES;
    }
    update_permission_menu_items();
    return NO;
}

@interface DictationMenuTarget : NSObject
@property (nonatomic, copy) NSString *lastTranscript;
@property (nonatomic, strong) NSMutableArray<NSMenuItem *> *langItems;
@property (nonatomic, strong) NSMutableArray<NSMenuItem *> *engineItems;
- (void)toggleDictation:(id)sender;
- (void)selectLang:(NSMenuItem *)sender;
- (void)selectEngine:(NSMenuItem *)sender;
- (void)copyLast:(id)sender;
- (void)openAccessibility:(id)sender;
- (void)quitApp:(id)sender;
@end

@implementation DictationMenuTarget
- (instancetype)init {
    self = [super init];
    if (self) {
        _lastTranscript = @"";
        _langItems = [NSMutableArray array];
        _engineItems = [NSMutableArray array];
    }
    return self;
}

- (void)toggleDictation:(id)sender {
    (void)sender;
    if (g_ui_listening) {
        push_ui_event(DB_EV_PTT_UP, NULL);
    } else {
        push_ui_event(DB_EV_PTT_DOWN, NULL);
    }
}

- (void)selectLang:(NSMenuItem *)sender {
    NSString *code = sender.representedObject;
    if (code == nil || code.length == 0) {
        return;
    }
    for (NSMenuItem *item in self.langItems) {
        item.state = [item.representedObject isEqualToString:code]
            ? NSControlStateValueOn
            : NSControlStateValueOff;
    }
    push_ui_event(DB_EV_LANG, code.UTF8String);
}

- (void)selectEngine:(NSMenuItem *)sender {
    NSString *code = sender.representedObject;
    if (code == nil || code.length == 0) {
        return;
    }
    for (NSMenuItem *item in self.engineItems) {
        item.state = [item.representedObject isEqualToString:code]
            ? NSControlStateValueOn
            : NSControlStateValueOff;
    }
    push_ui_event(DB_EV_ENGINE, code.UTF8String);
}

- (void)copyLast:(id)sender {
    (void)sender;
    if (self.lastTranscript.length == 0) {
        return;
    }
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb setString:self.lastTranscript forType:NSPasteboardTypeString];
}

- (void)openAccessibility:(id)sender {
    (void)sender;
    push_ui_event(DB_EV_OPEN_AX, NULL);
    NSURL *url = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"];
    if (url != nil) {
        [[NSWorkspace sharedWorkspace] openURL:url];
    }
}

- (void)quitApp:(id)sender {
    (void)sender;
    push_ui_event(DB_EV_QUIT, NULL);
}
@end

static DictationMenuTarget *g_target = nil;
static NSImage *g_icon_idle = nil;
static NSImage *g_icon_active = nil;

static NSString *truncate_preview(NSString *s) {
    if (s.length <= 48) {
        return s;
    }
    return [[s substringToIndex:45] stringByAppendingString:@"..."];
}

int32_t db_ui_init(const uint8_t *langs_nl, size_t langs_len,
                   const uint8_t *active_lang, size_t active_len,
                   const uint8_t *active_engine, size_t engine_len) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];

        g_ev_head = 0;
        g_ev_tail = 0;
        g_ev_count = 0;
        g_right_opt_down = NO;
        g_ui_listening = NO;
        g_last_tap_retry_ts = CFAbsoluteTimeGetCurrent();

        g_icon_idle = make_menubar_droplet_image(NO);
        g_icon_active = make_menubar_droplet_image(YES);

        g_target = [[DictationMenuTarget alloc] init];
        g_status_item = [[NSStatusBar systemStatusBar] statusItemWithLength:NSSquareStatusItemLength];
        g_status_item.button.image = g_icon_idle;
        g_status_item.button.title = @"";
        g_status_item.button.toolTip = @"dictation-b";

        NSMenu *menu = [[NSMenu alloc] initWithTitle:@"DictationB"];
        menu.autoenablesItems = NO;

        g_status_line = [[NSMenuItem alloc] initWithTitle:@"Pronto" action:nil keyEquivalent:@""];
        g_status_line.enabled = NO;
        [menu addItem:g_status_line];

        g_hotkey_item = [[NSMenuItem alloc] initWithTitle:@"Atalho ⌥ Direito: verificando..." action:nil keyEquivalent:@""];
        g_hotkey_item.enabled = NO;
        [menu addItem:g_hotkey_item];

        g_toggle_item = [[NSMenuItem alloc] initWithTitle:@"Iniciar / Parar ditado (teste)"
                                                   action:@selector(toggleDictation:)
                                            keyEquivalent:@""];
        g_toggle_item.target = g_target;
        [menu addItem:g_toggle_item];

        [menu addItem:[NSMenuItem separatorItem]];

        NSString *active = active_len > 0
            ? [[NSString alloc] initWithBytes:active_lang length:active_len encoding:NSUTF8StringEncoding]
            : @"pt";
        NSString *langs_str = langs_len > 0
            ? [[NSString alloc] initWithBytes:langs_nl length:langs_len encoding:NSUTF8StringEncoding]
            : @"pt";

        NSMenuItem *lang_root = [[NSMenuItem alloc] initWithTitle:@"Idioma" action:nil keyEquivalent:@""];
        NSMenu *lang_menu = [[NSMenu alloc] initWithTitle:@"Idioma"];
        for (NSString *raw in [langs_str componentsSeparatedByString:@"\n"]) {
            NSString *code = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (code.length == 0) {
                continue;
            }
            NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:code
                                                          action:@selector(selectLang:)
                                                   keyEquivalent:@""];
            item.target = g_target;
            item.representedObject = code;
            item.state = [code isEqualToString:active]
                ? NSControlStateValueOn
                : NSControlStateValueOff;
            [lang_menu addItem:item];
            [g_target.langItems addObject:item];
        }
        lang_root.submenu = lang_menu;
        [menu addItem:lang_root];

        NSString *engine_code = (active_engine != NULL && engine_len > 0)
            ? [[NSString alloc] initWithBytes:active_engine length:engine_len encoding:NSUTF8StringEncoding]
            : @"tinyasr";
        if (engine_code == nil || engine_code.length == 0) {
            engine_code = @"tinyasr";
        }
        NSMenuItem *eng_root = [[NSMenuItem alloc] initWithTitle:@"Motor" action:nil keyEquivalent:@""];
        NSMenu *eng_menu = [[NSMenu alloc] initWithTitle:@"Motor"];
        struct { NSString *code; NSString *title; } eng_specs[] = {
            { @"tinyasr", @"TinyASR (35 MB · ~60 ms · CPU)" },
            { @"whisper", @"Whisper Turbo (547 MB · Metal · EN+PT)" },
        };
        for (size_t i = 0; i < sizeof(eng_specs) / sizeof(eng_specs[0]); i++) {
            NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:eng_specs[i].title
                                                          action:@selector(selectEngine:)
                                                   keyEquivalent:@""];
            item.target = g_target;
            item.representedObject = eng_specs[i].code;
            item.state = [eng_specs[i].code isEqualToString:engine_code]
                ? NSControlStateValueOn
                : NSControlStateValueOff;
            [eng_menu addItem:item];
            [g_target.engineItems addObject:item];
        }
        eng_root.submenu = eng_menu;
        [menu addItem:eng_root];

        g_last_item = [[NSMenuItem alloc] initWithTitle:@"Último ditado: (nenhum)"
                                                 action:@selector(copyLast:)
                                          keyEquivalent:@""];
        g_last_item.target = g_target;
        g_last_item.enabled = NO;
        [menu addItem:g_last_item];

        g_ax_item = [[NSMenuItem alloc] initWithTitle:@"Autorizar Acessibilidade (inserção / atalho)"
                                               action:@selector(openAccessibility:)
                                        keyEquivalent:@""];
        g_ax_item.target = g_target;
        g_ax_item.hidden = AXIsProcessTrusted();
        [menu addItem:g_ax_item];

        [menu addItem:[NSMenuItem separatorItem]];

        NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:@"Sair"
                                                      action:@selector(quitApp:)
                                               keyEquivalent:@"q"];
        quit.target = g_target;
        [menu addItem:quit];

        g_status_item.menu = menu;

        if (try_install_event_tap()) {
            return 0;
        }

        // Fallback monitor when CGEventTap isn't permitted yet.
        g_global_monitor = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskFlagsChanged
                                                                  handler:^(NSEvent *ev) {
            if (ev.keyCode == 61) {
                handle_right_option_flag((ev.modifierFlags & NSEventModifierFlagOption) != 0);
            }
        }];
        return 1;
    }
}

int32_t db_ui_poll_event(uint32_t timeout_ms,
                         uint8_t *out_arg, size_t arg_cap, uint64_t *out_arg_len) {
    if (out_arg_len != NULL) {
        *out_arg_len = 0;
    }
    @autoreleasepool {
        if (g_event_tap == NULL) {
            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            if (now - g_last_tap_retry_ts >= 0.5) {
                g_last_tap_retry_ts = now;
                if (AXIsProcessTrusted()) {
                    try_install_event_tap();
                } else {
                    update_permission_menu_items();
                }
            }
        }

        DbUiEvent ev;
        if (pop_ui_event(&ev)) {
            if (ev.arg[0] != '\0' && out_arg != NULL && arg_cap > 0) {
                size_t len = strlen(ev.arg);
                size_t n = len < arg_cap ? len : arg_cap;
                memcpy(out_arg, ev.arg, n);
                if (out_arg_len != NULL) {
                    *out_arg_len = (uint64_t)n;
                }
            }
            return ev.code;
        }

        NSDate *until = timeout_ms > 0
            ? [NSDate dateWithTimeIntervalSinceNow:((double)timeout_ms) / 1000.0]
            : [NSDate distantPast];
        NSEvent *ns_ev = [NSApp nextEventMatchingMask:NSEventMaskAny
                                            untilDate:until
                                               inMode:NSDefaultRunLoopMode
                                              dequeue:YES];
        if (ns_ev != nil) {
            [NSApp sendEvent:ns_ev];
            while ((ns_ev = [NSApp nextEventMatchingMask:NSEventMaskAny
                                               untilDate:[NSDate distantPast]
                                                  inMode:NSDefaultRunLoopMode
                                                 dequeue:YES]) != nil) {
                [NSApp sendEvent:ns_ev];
            }
        }

        if (pop_ui_event(&ev)) {
            if (ev.arg[0] != '\0' && out_arg != NULL && arg_cap > 0) {
                size_t len = strlen(ev.arg);
                size_t n = len < arg_cap ? len : arg_cap;
                memcpy(out_arg, ev.arg, n);
                if (out_arg_len != NULL) {
                    *out_arg_len = (uint64_t)n;
                }
            }
            return ev.code;
        }
        return DB_EV_NONE;
    }
}

void db_ui_set_state(int32_t state,
                     const uint8_t *subtitle, size_t subtitle_len,
                     const uint8_t *last_text, size_t last_len) {
    @autoreleasepool {
        g_ui_listening = (state == 1);
        if (g_status_item != nil && g_status_item.button != nil) {
            g_status_item.button.image = (state == 1 || state == 2) ? g_icon_active : g_icon_idle;
        }
        if (g_toggle_item != nil) {
            g_toggle_item.title = (state == 1)
                ? @"Parar ditado (teste)"
                : @"Iniciar / Parar ditado (teste)";
        }
        if (state == 1) {
            show_overlay_mode(DB_OV_LISTENING);
        } else if (state == 2) {
            show_overlay_mode(DB_OV_TRANSCRIBING);
        }
        if (g_status_line != nil) {
            NSString *sub = (subtitle != NULL && subtitle_len > 0)
                ? [[NSString alloc] initWithBytes:subtitle length:subtitle_len encoding:NSUTF8StringEncoding]
                : @"Pronto";
            if (sub != nil) {
                g_status_line.title = sub;
            }
        }
        if (g_last_item != nil && last_text != NULL && last_len > 0) {
            NSString *txt = [[NSString alloc] initWithBytes:last_text length:last_len encoding:NSUTF8StringEncoding];
            if (txt != nil && txt.length > 0) {
                g_target.lastTranscript = txt;
                g_last_item.title = [NSString stringWithFormat:@"Copiar: %@", truncate_preview(txt)];
                g_last_item.enabled = YES;
            }
        }
        update_permission_menu_items();
    }
}

void db_ui_set_engine(const uint8_t *engine, size_t engine_len) {
    @autoreleasepool {
        if (g_target == nil || engine == NULL || engine_len == 0) {
            return;
        }
        NSString *code = [[NSString alloc] initWithBytes:engine length:engine_len encoding:NSUTF8StringEncoding];
        if (code == nil || code.length == 0) {
            return;
        }
        for (NSMenuItem *item in g_target.engineItems) {
            item.state = [item.representedObject isEqualToString:code]
                ? NSControlStateValueOn
                : NSControlStateValueOff;
        }
    }
}

void db_ui_notify_result(int32_t kind, const uint8_t *label, size_t label_len) {
    (void)label;
    (void)label_len;
    @autoreleasepool {
        if (kind == 0) {
            show_overlay_mode(DB_OV_FLASH_OK);
        } else if (kind == 1) {
            show_overlay_mode(DB_OV_FLASH_FALLBACK);
        } else {
            show_overlay_mode(DB_OV_FLASH_FADE);
        }
    }
}

void db_ui_shutdown(void) {
    @autoreleasepool {
        hide_overlay();
        db_audio_stop();
        if (g_global_monitor != nil) {
            [NSEvent removeMonitor:g_global_monitor];
            g_global_monitor = nil;
        }
        if (g_tap_source != NULL) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), g_tap_source, kCFRunLoopCommonModes);
            CFRelease(g_tap_source);
            g_tap_source = NULL;
        }
        if (g_event_tap != NULL) {
            CGEventTapEnable(g_event_tap, false);
            CFRelease(g_event_tap);
            g_event_tap = NULL;
        }
        if (g_status_item != nil) {
            [[NSStatusBar systemStatusBar] removeStatusItem:g_status_item];
            g_status_item = nil;
        }
        g_overlay_panel = nil;
        g_overlay_view = nil;
        g_status_line = nil;
        g_hotkey_item = nil;
        g_toggle_item = nil;
        g_last_item = nil;
        g_ax_item = nil;
        g_target = nil;
        g_icon_idle = nil;
        g_icon_active = nil;
    }
}
