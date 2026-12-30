#import "dictation_bridge.h"

#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// ---- Audio ring buffer (16 kHz mono float32, 20 s capacity) ----
#define DB_AUDIO_CAP 320000u
#define DB_AUDIO_BUFFERS 3
#define DB_AUDIO_BUF_FRAMES 1024u

static pthread_mutex_t g_audio_mu = PTHREAD_MUTEX_INITIALIZER;
static float g_audio_ring[DB_AUDIO_CAP];
static size_t g_audio_head = 0;
static size_t g_audio_tail = 0;
static size_t g_audio_count = 0;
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
        pthread_mutex_lock(&g_audio_mu);
        for (size_t i = 0; i < frames; i++) {
            g_audio_ring[g_audio_head] = samples[i];
            g_audio_head = (g_audio_head + 1u) % DB_AUDIO_CAP;
            if (g_audio_count == DB_AUDIO_CAP) {
                g_audio_tail = (g_audio_tail + 1u) % DB_AUDIO_CAP;
            } else {
                g_audio_count++;
            }
        }
        pthread_mutex_unlock(&g_audio_mu);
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
}

void db_sleep_ms(uint32_t ms) {
    if (ms == 0) {
        return;
    }
    usleep((useconds_t)ms * 1000u);
}

// ---- Accessibility & Clipboard / Paste ----
int32_t db_check_accessibility(int32_t prompt) {
    NSDictionary *opts = @{ (__bridge id)kAXTrustedCheckOptionPrompt: @(prompt != 0) };
    return AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)opts) ? 1 : 0;
}

int32_t db_inject_text(const uint8_t *text, size_t text_len, int32_t do_paste) {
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
        NSPasteboard *pb = [NSPasteboard generalPasteboard];
        NSString *prev = [pb stringForType:NSPasteboardTypeString];
        NSString *prev_copy = prev != nil ? [prev copy] : nil;

        [pb clearContents];
        if (![pb setString:str forType:NSPasteboardTypeString]) {
            return -1;
        }

        if (do_paste == 0 || !AXIsProcessTrusted()) {
            return 1;
        }

        NSInteger posted_change = pb.changeCount;
        CGEventSourceRef src = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
        CGEventRef down = CGEventCreateKeyboardEvent(src, (CGKeyCode)9, true);   // V
        CGEventRef up = CGEventCreateKeyboardEvent(src, (CGKeyCode)9, false);    // V
        if (down != NULL && up != NULL) {
            CGEventSetFlags(down, kCGEventFlagMaskCommand);
            CGEventSetFlags(up, kCGEventFlagMaskCommand);
            CGEventPost(kCGHIDEventTap, down);
            CGEventPost(kCGHIDEventTap, up);
        }
        if (down != NULL) CFRelease(down);
        if (up != NULL) CFRelease(up);
        if (src != NULL) CFRelease(src);

        if (prev_copy != nil) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(180 * NSEC_PER_MSEC)),
                           dispatch_get_main_queue(), ^{
                NSPasteboard *cur_pb = [NSPasteboard generalPasteboard];
                if (cur_pb.changeCount == posted_change) {
                    [cur_pb clearContents];
                    [cur_pb setString:prev_copy forType:NSPasteboardTypeString];
                }
            });
        }
        return 0;
    }
}

// ---- Menu bar UI + global Push-to-Talk (Right Option, keyCode 61) ----
enum {
    DB_EV_NONE = 0,
    DB_EV_PTT_DOWN = 1,
    DB_EV_PTT_UP = 2,
    DB_EV_LANG = 3,
    DB_EV_QUIT = 4,
    DB_EV_OPEN_AX = 5,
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
static BOOL g_right_opt_down = NO;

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
            BOOL pressed = (flags & kCGEventFlagMaskAlternate) != 0;
            if (pressed && !g_right_opt_down) {
                g_right_opt_down = YES;
                push_ui_event(DB_EV_PTT_DOWN, NULL);
            } else if (!pressed && g_right_opt_down) {
                g_right_opt_down = NO;
                push_ui_event(DB_EV_PTT_UP, NULL);
            }
        }
    }
    return event;
}

@interface DictationMenuTarget : NSObject
@property (nonatomic, copy) NSString *lastTranscript;
@property (nonatomic, strong) NSMutableArray<NSMenuItem *> *langItems;
- (void)selectLang:(NSMenuItem *)sender;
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
    }
    return self;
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

static NSStatusItem *g_status_item = nil;
static NSMenuItem *g_status_line = nil;
static NSMenuItem *g_last_item = nil;
static NSMenuItem *g_ax_item = nil;
static DictationMenuTarget *g_target = nil;

static NSString *truncate_preview(NSString *s) {
    if (s.length <= 48) {
        return s;
    }
    return [[s substringToIndex:45] stringByAppendingString:@"..."];
}

int32_t db_ui_init(const uint8_t *langs_nl, size_t langs_len,
                   const uint8_t *active_lang, size_t active_len) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];

        g_ev_head = 0;
        g_ev_tail = 0;
        g_ev_count = 0;
        g_right_opt_down = NO;

        g_target = [[DictationMenuTarget alloc] init];
        g_status_item = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
        g_status_item.button.title = @"🎙";

        NSMenu *menu = [[NSMenu alloc] initWithTitle:@"DictationB"];
        menu.autoenablesItems = NO;

        g_status_line = [[NSMenuItem alloc] initWithTitle:@"Pronto" action:nil keyEquivalent:@""];
        g_status_line.enabled = NO;
        [menu addItem:g_status_line];

        NSMenuItem *hint = [[NSMenuItem alloc] initWithTitle:@"Segure ⌥ Direito para ditar" action:nil keyEquivalent:@""];
        hint.enabled = NO;
        [menu addItem:hint];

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

        g_last_item = [[NSMenuItem alloc] initWithTitle:@"Último ditado: (nenhum)"
                                                 action:@selector(copyLast:)
                                          keyEquivalent:@""];
        g_last_item.target = g_target;
        g_last_item.enabled = NO;
        [menu addItem:g_last_item];

        if (!AXIsProcessTrusted()) {
            g_ax_item = [[NSMenuItem alloc] initWithTitle:@"Autorizar Acessibilidade (colar / atalho)"
                                                   action:@selector(openAccessibility:)
                                            keyEquivalent:@""];
            g_ax_item.target = g_target;
            [menu addItem:g_ax_item];
        }

        [menu addItem:[NSMenuItem separatorItem]];

        NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:@"Sair"
                                                      action:@selector(quitApp:)
                                               keyEquivalent:@"q"];
        quit.target = g_target;
        [menu addItem:quit];

        g_status_item.menu = menu;

        CGEventMask mask = CGEventMaskBit(kCGEventFlagsChanged);
        g_event_tap = CGEventTapCreate(kCGSessionEventTap,
                                       kCGHeadInsertEventTap,
                                       kCGEventTapOptionListenOnly,
                                       mask,
                                       ptt_event_callback,
                                       NULL);
        if (g_event_tap != NULL) {
            g_tap_source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, g_event_tap, 0);
            CFRunLoopAddSource(CFRunLoopGetMain(), g_tap_source, kCFRunLoopCommonModes);
            CGEventTapEnable(g_event_tap, true);
            return 0;
        }
        return 1; // Menu bar up, but global hotkey tap unavailable until permissions granted
    }
}

int32_t db_ui_poll_event(uint32_t timeout_ms,
                         uint8_t *out_arg, size_t arg_cap, uint64_t *out_arg_len) {
    if (out_arg_len != NULL) {
        *out_arg_len = 0;
    }
    @autoreleasepool {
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
        if (g_status_item != nil && g_status_item.button != nil) {
            if (state == 1) {
                g_status_item.button.title = @"🔴";
            } else if (state == 2) {
                g_status_item.button.title = @"⚡";
            } else {
                g_status_item.button.title = @"🎙";
            }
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
        if (g_ax_item != nil && AXIsProcessTrusted()) {
            g_ax_item.hidden = YES;
        }
    }
}

void db_ui_shutdown(void) {
    @autoreleasepool {
        db_audio_stop();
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
        g_status_line = nil;
        g_last_item = nil;
        g_ax_item = nil;
        g_target = nil;
    }
}
