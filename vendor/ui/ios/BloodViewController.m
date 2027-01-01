#import "BloodViewController.h"
#import "BloodApp.h"
#import "../mac/ui_abi.h"
#import <QuartzCore/CAMetalLayer.h>
#import <math.h>
#import <pthread.h>

// HostEvent on the wire: points in sixteenths, time in monotonic ns.
enum { Tick = 1, Resize, Move, Down, Up, Scroll, Key };
// ui.ios.EV_SELECT: UTF-16 selection ends in a and b.
enum { Select = 256 };
// Bit 3 (8) is reserved for host key-handled replies.
enum { WantsFrame = 1, WantsKeyboard = 2, Snapshot = 4, Dragging = 16 };

// iOS main thread stack is fixed at 1 MB; Blood UI frames run synchronously on a dedicated
// 8 MB-stack worker thread (matching macOS) while UIKit mutations apply on the main thread.
static const NSUInteger kBloodUiStackBytes = 8u * 1024u * 1024u;

// Apple UIScrollViewDecelerationRateNormal (0.998 per millisecond).
static const double kScrollDecelPerMs = 0.998;
static const double kScrollLnDecel = -0.0020020026706730793; // log(0.998)
static const double kScrollMinLaunchSpeed = 45.0;  // pt/s
static const double kScrollStopSpeed = 12.0;       // pt/s
static const double kScrollMaxSpeed = 4800.0;      // pt/s
static const double kScrollCatchSwallowSpeed = 90.0; // pt/s
static const double kScrollVelocityWindowSec = 0.100;
static const double kScrollPauseThresholdSec = 0.075;

enum { kTouchVelCap = 12 };
typedef struct {
    CGPoint pt;
    CFTimeInterval t;
} BloodTouchSample;

@interface BloodA11ySnapshot : NSObject
@property(nonatomic) uint64_t nodeId;
@property(nonatomic, copy, nullable) NSString *label;
@property(nonatomic, copy, nullable) NSString *value;
@property(nonatomic) UIAccessibilityTraits traits;
@property(nonatomic) CGRect frame;
@end
@implementation BloodA11ySnapshot
@end

@interface BloodSurface : UIView <UITextViewDelegate>
@property(nonatomic, weak) BloodViewController *ownerController;
@property(nonatomic) uint64_t handle;
@property(nonatomic) uint64_t field, mirrored;
@property(nonatomic) BOOL fieldMultiline;
@property(nonatomic, copy) NSString *fieldText;
@property(nonatomic) NSRange fieldSelection;
@property(nonatomic) UiMetal *renderer;
@property(nonatomic) NSURL *snapshotURL;
@property(nonatomic) CADisplayLink *link;
@property(nonatomic, strong) UITextView *input;
@property(nonatomic) NSUInteger editorBytes;
@property(nonatomic) NSDictionary<NSNumber *, UIAccessibilityElement *> *elements;
@property(nonatomic, weak) UITouch *finger;
@property(nonatomic) CGPoint origin, previous;
@property(nonatomic) BOOL dragging, controlDrag, wantsKeyboard, keyboardVisible, mirroring, suspended, retry, inFlight;
@property(nonatomic) uint64_t keyboardAttemptGen;
@property(nonatomic) CGSize size;
@property(nonatomic) CGFloat scale;

// iOS-native inertial scroll velocity tracker and CADisplayLink momentum state.
@property(nonatomic) BOOL scrollPhaseBegan;
@property(nonatomic) BOOL momentumActive;
@property(nonatomic) BOOL momentumBeganSent;
@property(nonatomic) BOOL swallowTapFromMomentum;
@property(nonatomic) double momentumVx;
@property(nonatomic) double momentumVy;
@property(nonatomic) double momentumRemX;
@property(nonatomic) double momentumRemY;
@property(nonatomic) CFTimeInterval momentumLastTime;
@property(nonatomic) CGPoint momentumPoint;
@property(nonatomic) NSUInteger velHead;
@property(nonatomic) NSUInteger velCount;

// Dedicated 8 MB-stack Blood UI thread + synchronous main-thread bridge.
@property(nonatomic, strong) NSThread *bloodThread;
@property(nonatomic) BOOL bloodThreadStopping;
@property(nonatomic, copy, nullable) dispatch_block_t pendingBlock;
@property(nonatomic) dispatch_semaphore_t workReadySem;
@property(nonatomic) dispatch_semaphore_t workDoneSem;
@property(nonatomic) dispatch_semaphore_t threadExitSem;

// Deferred UIKit updates written on _bloodThread during inFlight and flushed on main thread.
@property(nonatomic) BOOL hasPendingBg;
@property(nonatomic) CGFloat pendingBgR, pendingBgG, pendingBgB;
@property(nonatomic) BOOL hasPendingA11y;
@property(nonatomic, copy, nullable) NSArray<BloodA11ySnapshot *> *pendingA11y;
@property(nonatomic, copy, nullable) NSString *pendingAnnouncement;
@property(nonatomic) BOOL pendingAnnouncementPolite;
@property(nonatomic, copy, nullable) NSString *pendingClipboardWrite;
@property(nonatomic, copy, nullable) NSString *cachedClipboardRead;

@property(nonatomic, strong, nullable) UIView *accessoryBar;
@property(nonatomic, strong, nullable) UIView *accessoryDivider;
@property(nonatomic, strong, nullable) UIButton *accessoryPasteBtn;
@property(nonatomic, strong, nullable) UIButton *accessoryDoneBtn;

- (BOOL)send:(uint32_t)kind mods:(uint32_t)mods a:(int32_t)a b:(int32_t)b text:(NSData *)text;
- (void)runOnBloodThread:(dispatch_block_t)block;
- (void)applyChromeDark:(BOOL)isDark;
- (void)wake;
@end

@interface BloodElement : UIAccessibilityElement
@property(nonatomic) uint64_t node;
@end

static UIAccessibilityTraits a11yTraitsForNode(const UiA11yNode *node) {
    UIAccessibilityTraits traits = UIAccessibilityTraitStaticText;
    if (node->role == UI_A11Y_ROLE_BUTTON || node->role == UI_A11Y_ROLE_SWITCH) {
        traits = UIAccessibilityTraitButton;
        if (node->role == UI_A11Y_ROLE_SWITCH) {
            if (@available(iOS 17.0, *)) {
                traits |= UIAccessibilityTraitToggleButton;
            }
        }
    }
    if (node->flags & UI_A11Y_FLAG_DISABLED) traits |= UIAccessibilityTraitNotEnabled;
    if (node->flags & (UI_A11Y_FLAG_SELECTED | UI_A11Y_FLAG_CHECKED)) traits |= UIAccessibilityTraitSelected;
    return traits;
}

@implementation BloodElement
- (BOOL)accessibilityActivate {
    if (!(self.accessibilityTraits & UIAccessibilityTraitButton) ||
        (self.accessibilityTraits & UIAccessibilityTraitNotEnabled)) return NO;
    BloodSurface *surface = self.accessibilityContainer;
    if (surface.elements[@(_node)] != self) return NO;
    return [surface send:UI_EV_A11Y_ACTION mods:UI_A11Y_ACT_PRESS a:(int32_t)_node b:(int32_t)(_node >> 32) text:nil];
}
@end

// Active synchronous borrows keyed by Blood handle (serialized through BloodSurface's bloodThread).
static NSMapTable<NSNumber *, BloodSurface *> *activeSurfaces(void) {
    static NSMapTable<NSNumber *, BloodSurface *> *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        table = [NSMapTable strongToWeakObjectsMapTable];
    });
    return table;
}

static BloodSurface *surface(uint64_t h) {
    if (!h) return nil;
    BloodSurface *s = [activeSurfaces() objectForKey:@(h)];
    if (!s || !s.inFlight || s.handle != h) return nil;
    if (s.bloodThread && NSThread.currentThread != s.bloodThread) return nil;
    return s;
}

float blood_ui_measure_text(uint64_t h, const uint8_t *p, uint64_t n, float pt, uint64_t weight,
                            const uint8_t *family, uint64_t len) {
    return ui_metal_measure_text(surface(h).renderer, p, n, pt, (uint32_t)weight, family, len);
}

uint64_t blood_ui_font_metrics(uint64_t h, float size_pt, uint64_t face, float *out, uint64_t out_cap) {
    BloodSurface *s = surface(h);
    if (!s || !s.renderer || !out || out_cap < 4u || face > UINT32_MAX) return 0;
    float m[4] = { 0 };
    if (!ui_metal_font_metrics(s.renderer, size_pt, (uint32_t)face, m)) return 0;
    memcpy(out, m, sizeof m);
    return 4;
}

uint64_t blood_ui_toggle_fullscreen(uint64_t h) { (void)h; return 0; }
uint64_t blood_ui_capabilities(void) { return 0; }
uint64_t blood_ui_now_ns(void) { return (uint64_t)(CACurrentMediaTime() * 1e9); }
uint64_t blood_ui_set_theme(uint64_t h, uint64_t light) { (void)h; (void)light; return 1; }
float blood_ui_ui_scale(uint64_t h) {
    BloodSurface *s = surface(h);
    return (s && s.scale > 0) ? (float)s.scale : 1.0f;
}

uint64_t blood_ui_image(uint64_t h, uint64_t image_id, const uint8_t *rgba, uint64_t rgba_len, uint64_t w, uint64_t h_px) {
    BloodSurface *s = surface(h);
    if (!s || !s.renderer || !rgba || w == 0 || h_px == 0 || w > UINT32_MAX || h_px > UINT32_MAX || image_id > UINT32_MAX) {
        return 0;
    }
    return (uint64_t)ui_metal_upload_image(s.renderer, (uint32_t)image_id, rgba, rgba_len, (uint32_t)w, (uint32_t)h_px);
}

uint64_t blood_ui_image_release(uint64_t h, uint64_t image_id) {
    BloodSurface *s = surface(h);
    if (!s || !s.renderer || image_id == 0 || image_id > UINT32_MAX) return 0;
    ui_metal_release_image(s.renderer, (uint32_t)image_id);
    return 1;
}

uint64_t blood_ui_font(uint64_t h, uint64_t face, const uint8_t *spec, uint64_t spec_len, uint64_t weight) {
    BloodSurface *s = surface(h);
    if (!s || !s.renderer || face > UINT32_MAX || weight > UINT32_MAX) return 0;
    return ui_metal_register_face(s.renderer, (uint32_t)face, spec, spec_len, (uint32_t)weight) ? 1uLL : 0uLL;
}

uint64_t blood_ui_font_features(uint64_t h, uint64_t face, const uint8_t *features, uint64_t features_len) {
    BloodSurface *s = surface(h);
    if (!s || !s.renderer || face > UINT32_MAX) return 0;
    return ui_metal_set_face_features(s.renderer, (uint32_t)face, features, features_len) ? 1uLL : 0uLL;
}

uint64_t blood_ui_field_offsets(uint64_t h, const uint8_t *text, uint64_t text_len, float size_pt, uint64_t face,
    const uint64_t *bytes, uint64_t bytes_len, float *out, uint64_t out_len) {
    BloodSurface *s = surface(h);
    if (!s || !s.renderer) return 0;
    return ui_metal_field_offsets(s.renderer, text, text_len, size_pt, face, bytes, bytes_len, out, out_len);
}

uint64_t blood_ui_clipboard_read(uint64_t h, uint8_t *out, uint64_t out_len) {
    BloodSurface *s = surface(h);
    NSString *str = s ? s.cachedClipboardRead : nil;
    if (!str.length) return 0;
    NSData *utf8 = [str dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8.length) return 0;
    uint64_t n = (uint64_t)utf8.length;
    if (out && out_len >= n) {
        memcpy(out, utf8.bytes, (size_t)n);
    }
    return n;
}

uint64_t blood_ui_clipboard_write(uint64_t h, const uint8_t *text, uint64_t text_len) {
    BloodSurface *s = surface(h);
    if (!s || (!text && text_len > 0)) return 0;
    NSString *str = text_len
        ? [[NSString alloc] initWithBytes:text length:(NSUInteger)text_len encoding:NSUTF8StringEncoding]
        : @"";
    if (!str) return 0;
    s.pendingClipboardWrite = str;
    return 1;
}

uint64_t blood_ui_present_frame(uint64_t h, const QuadInst *q, uint64_t nq, const TriInst *tri, uint64_t nt,
    const IconRun *icons, uint64_t ni, const TextRun *runs, uint64_t nr, const uint8_t *bytes, uint64_t nb,
    const StrokeInst *lines, uint64_t nl, const ImageInst *images, uint64_t nm, const ClipRect *clips, uint64_t nc,
    uint64_t flags, uint64_t sidebar) {
    BloodSurface *s = surface(h);
    // Accept known PresentArgs.flags bits: active (0x1), frame kind (0x6), offscreen (0x8), sync tx (0x10).
    const uint64_t known_flags = 1uLL | 6uLL | (uint64_t)UI_PRESENT_OFFSCREEN | (uint64_t)UI_PRESENT_SYNC_TX;
    if (!s || (flags & ~known_flags) != 0uLL || sidebar || (nq | nt | ni | nr | nl | nc) > UINT32_MAX) return 0;
    bool offscreen = (flags & UI_PRESENT_OFFSCREEN) != 0uLL;
    bool sync_tx = ((flags & UI_PRESENT_SYNC_TX) != 0uLL) && [NSThread isMainThread];
    // Defer safe-area root background color update to main thread after frame completes.
    if (!offscreen && nq && q[0].fill[3] == 1 && q[0].rect[2] >= s.size.width && q[0].rect[3] >= s.size.height) {
        s.pendingBgR = q[0].fill[0];
        s.pendingBgG = q[0].fill[1];
        s.pendingBgB = q[0].fill[2];
        s.hasPendingBg = YES;
    }
    uint64_t dropped = ui_metal_dropped_frames(s.renderer);
    uint64_t us = ui_metal_render_frame(s.renderer, q, (uint32_t)nq, tri, (uint32_t)nt, icons, (uint32_t)ni,
        runs, (uint32_t)nr, bytes, nb, lines, (uint32_t)nl, images, (uint32_t)nm, clips, (uint32_t)nc,
        0, (sync_tx ? UI_METAL_FRAME_SYNC : 0u) | (offscreen ? UI_METAL_FRAME_OFFSCREEN : 0u));
    if (sync_tx) ui_metal_trace_sync_tx(s.renderer, 8u, false, 0uLL);
    s.retry = ui_metal_dropped_frames(s.renderer) != dropped;
    return us;
}

static NSString *span(const uint8_t *p, uint64_t n, uint32_t start, uint32_t size) {
    if (!size || start > n || size > n - start) return nil;
    return [[NSString alloc] initWithBytes:p + start length:size encoding:NSUTF8StringEncoding];
}

uint64_t blood_ui_a11y_update(uint64_t h, const UiA11yNode *nodes, uint64_t count,
    const uint64_t *removed, uint64_t removedCount, const uint8_t *p, uint64_t n, uint64_t focus, uint64_t focusChanged) {
    (void)removed; (void)focus; (void)focusChanged;
    BloodSurface *s = surface(h);
    if (!s || count > UINT32_MAX || (count && !nodes) || (removedCount && !removed) || (n && !p)) return 0;
    // Focused editor sync: a lone zero-area TextField pushed after visible(), never exposed to VoiceOver.
    // `flags & 4` signals a multiline Blood field (such as the chat composer) that preserves `\n`.
    BOOL editor = count == 1 && nodes[0].role == UI_A11Y_ROLE_TEXT_FIELD && nodes[0].w == 0.0f && nodes[0].h == 0.0f;
    if (editor) {
        s.field = nodes[0].id;
        s.fieldMultiline = (nodes[0].flags & 4u) != 0;
        s.fieldText = nodes[0].value_len ? (span(p, n, nodes[0].value_at, nodes[0].value_len) ?: @"") : @"";
        uint32_t lo = nodes[0].pos_in_set;
        uint32_t hi = nodes[0].set_size >= lo ? nodes[0].set_size : lo;
        s.fieldSelection = NSMakeRange(lo, hi - lo);
        return 1;
    }
    s.field = 0;
    s.fieldMultiline = NO;
    s.fieldText = nil;
    s.fieldSelection = NSMakeRange(0, 0);
    NSMutableArray<BloodA11ySnapshot *> *snap = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
    for (uint64_t i = 0; i < count; i++) {
        const UiA11yNode *node = &nodes[i];
        BloodA11ySnapshot *item = [[BloodA11ySnapshot alloc] init];
        item.nodeId = node->id;
        item.label = span(p, n, node->label_at, node->label_len);
        item.value = span(p, n, node->value_at, node->value_len);
        item.traits = a11yTraitsForNode(node);
        item.frame = CGRectMake(node->x, node->y, node->w, node->h);
        [snap addObject:item];
    }
    s.pendingA11y = snap;
    s.hasPendingA11y = YES;
    return 1;
}

uint64_t blood_ui_a11y_announce(uint64_t h, const uint8_t *p, uint64_t n, uint64_t polite) {
    BloodSurface *s = surface(h);
    if (!s || !p || !n || n > UINT32_MAX) return 0;
    NSString *msg = span(p, n, 0, (uint32_t)n);
    if (!msg.length) return 0;
    s.pendingAnnouncement = msg;
    s.pendingAnnouncementPolite = (polite != 0);
    return 1;
}

uint64_t blood_ui_set_ime_cursor(uint64_t h, const UiImeCursor *cursor, uint64_t count) {
    BloodSurface *s = surface(h);
    if (!s || count != 1 || !cursor) return 0;
    if (cursor->active) {
        uint32_t lo = cursor->sel_start;
        uint32_t hi = cursor->sel_end >= lo ? cursor->sel_end : lo;
        s.fieldSelection = NSMakeRange(lo, hi - lo);
    }
    return 1;
}

static int32_t fixed(CGFloat x) { return (int32_t)lrint(x * 16); }

static NSString *sanitizeNewlines(NSString *raw) {
    if (!raw.length) return @"";
    NSString *s = [raw stringByReplacingOccurrencesOfString:@"\r\n" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    return s;
}

static NSString *normalizeNewlines(NSString *raw, BOOL multiline) {
    if (!raw.length) return @"";
    if (!multiline) return sanitizeNewlines(raw);
    NSString *s = [raw stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    s = [s stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    return s;
}

@implementation BloodSurface {
    BloodTouchSample _velSamples[kTouchVelCap];
}
+ (Class)layerClass { return CAMetalLayer.class; }
- (BOOL)canBecomeFirstResponder { return YES; }

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;

    self.layer.contentsGravity = kCAGravityTopLeft;
    self.contentMode = UIViewContentModeTopLeft;
    self.clipsToBounds = YES;

    _workReadySem = dispatch_semaphore_create(0);
    _workDoneSem = dispatch_semaphore_create(0);
    _threadExitSem = dispatch_semaphore_create(0);
    _bloodThread = [[NSThread alloc] initWithTarget:self selector:@selector(bloodThreadMain) object:nil];
    _bloodThread.name = @"chat.plasma.blood-ui";
    _bloodThread.stackSize = kBloodUiStackBytes;
    _bloodThread.qualityOfService = NSQualityOfServiceUserInteractive;
    [_bloodThread start];

    // Only the system input session lives here. Blood paints the entire field.
    // Use a tiny invisible UITextView so multiline composers natively preserve `\n` on Return/Paste
    // while keeping a valid in-bounds 1x1 rect for UIKit/TextInputUI without intercepting touches.
    _input = [[UITextView alloc] initWithFrame:CGRectMake(0.0, 0.0, 1.0, 1.0)];
    _input.alpha = 0.01;
    _input.backgroundColor = UIColor.clearColor;
    _input.textColor = UIColor.clearColor;
    _input.tintColor = UIColor.clearColor;
    _input.scrollEnabled = NO;
    _input.autocorrectionType = UITextAutocorrectionTypeDefault;
    _input.isAccessibilityElement = NO;
    _input.autocapitalizationType = UITextAutocapitalizationTypeSentences;
    _input.returnKeyType = UIReturnKeyDefault;
    _input.delegate = self;

    // Compact 32pt Paste + Done keyboard accessory bar (avoids oversized Liquid Glass UIToolbar pills).
    UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 32)];
    bar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    UIView *div = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 0.5)];
    div.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [bar addSubview:div];

    UIButton *pasteBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    pasteBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [pasteBtn setTitle:@"Paste" forState:UIControlStateNormal];
    pasteBtn.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightMedium];
    pasteBtn.layer.cornerRadius = 6.0;
    pasteBtn.clipsToBounds = YES;
    [pasteBtn addTarget:self action:@selector(pasteFromClipboard:) forControlEvents:UIControlEventTouchUpInside];

    UIButton *doneBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    doneBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [doneBtn setTitle:@"Done" forState:UIControlStateNormal];
    doneBtn.titleLabel.font = [UIFont systemFontOfSize:12.5 weight:UIFontWeightSemibold];
    doneBtn.layer.cornerRadius = 6.0;
    doneBtn.clipsToBounds = YES;
    [doneBtn addTarget:self action:@selector(dismissKeyboard:) forControlEvents:UIControlEventTouchUpInside];

    [bar addSubview:pasteBtn];
    [bar addSubview:doneBtn];
    [NSLayoutConstraint activateConstraints:@[
        [pasteBtn.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:10.0],
        [pasteBtn.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
        [pasteBtn.heightAnchor constraintEqualToConstant:24.0],
        [pasteBtn.widthAnchor constraintGreaterThanOrEqualToConstant:52.0],
        [doneBtn.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor constant:-10.0],
        [doneBtn.centerYAnchor constraintEqualToAnchor:bar.centerYAnchor],
        [doneBtn.heightAnchor constraintEqualToConstant:24.0],
        [doneBtn.widthAnchor constraintGreaterThanOrEqualToConstant:52.0],
    ]];
    _accessoryBar = bar;
    _accessoryDivider = div;
    _accessoryPasteBtn = pasteBtn;
    _accessoryDoneBtn = doneBtn;
    _input.inputAccessoryView = bar;
    [self applyChromeDark:YES];

    [self addSubview:_input];
    [self addGestureRecognizer:[[UIHoverGestureRecognizer alloc] initWithTarget:self action:@selector(hover:)]];
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(longPress:)];
    lp.minimumPressDuration = 0.45;
    lp.cancelsTouchesInView = YES;
    [self addGestureRecognizer:lp];
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserver:self selector:@selector(suspend:) name:UIApplicationWillResignActiveNotification object:nil];
    [nc addObserver:self selector:@selector(resume:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [nc addObserver:self selector:@selector(keyboardDidShow:) name:UIKeyboardWillShowNotification object:nil];
    [nc addObserver:self selector:@selector(keyboardDidShow:) name:UIKeyboardDidShowNotification object:nil];
    [nc addObserver:self selector:@selector(keyboardDidHide:) name:UIKeyboardDidHideNotification object:nil];
    return self;
}

- (void)keyboardDidShow:(NSNotification *)notification {
    (void)notification;
    _keyboardVisible = YES;
}

- (void)keyboardDidHide:(NSNotification *)notification {
    (void)notification;
    _keyboardVisible = NO;
}

- (void)bloodThreadMain {
    @autoreleasepool {
        blood_thread_enter();
        while (YES) {
            dispatch_semaphore_wait(_workReadySem, DISPATCH_TIME_FOREVER);
            if (_bloodThreadStopping) break;
            dispatch_block_t blk = _pendingBlock;
            _pendingBlock = nil;
            if (blk) {
                @autoreleasepool {
                    blk();
                }
            }
            dispatch_semaphore_signal(_workDoneSem);
        }
        blood_thread_leave();
        dispatch_semaphore_signal(_threadExitSem);
    }
}

- (void)runOnBloodThread:(dispatch_block_t)block {
    if (!block) return;
    if (NSThread.currentThread == _bloodThread) {
        block();
        return;
    }
    if (_bloodThreadStopping || !_bloodThread) return;
    _pendingBlock = [block copy];
    dispatch_semaphore_signal(_workReadySem);
    dispatch_semaphore_wait(_workDoneSem, DISPATCH_TIME_FOREVER);
}

- (void)pasteFromClipboard:(id)sender {
    (void)sender;
    if (!_wantsKeyboard) return;
    UIPasteboard *pb = UIPasteboard.generalPasteboard;
    if (pb.hasImages) {
        UIImage *img = pb.image;
        if (img && [_ownerController bloodHandlePasteImage:img]) {
            return;
        }
    }
    NSString *clip = pb.string;
    if (!clip.length) return;
    NSString *clean = normalizeNewlines(clip, _fieldMultiline);
    NSString *current = _input.text ?: @"";
    NSRange sel = [self selection];
    NSUInteger start = MIN(sel.location, current.length);
    NSUInteger len = MIN(sel.length, current.length - start);
    NSString *updated = [current stringByReplacingCharactersInRange:NSMakeRange(start, len) withString:clean];
    if (_editorBytes > 0 && [updated lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > _editorBytes) {
        return;
    }
    _mirroring = YES;
    _input.text = updated;
    NSUInteger caret = MIN(start + clean.length, updated.length);
    UITextPosition *pos = [_input positionFromPosition:_input.beginningOfDocument offset:(NSInteger)caret];
    if (pos) _input.selectedTextRange = [_input textRangeFromPosition:pos toPosition:pos];
    _mirroring = NO;
    [self textViewDidChange:_input];
}

- (void)applyChromeDark:(BOOL)isDark {
    _input.keyboardAppearance = isDark ? UIKeyboardAppearanceDark : UIKeyboardAppearanceLight;
    if (_accessoryBar) {
        _accessoryBar.backgroundColor = isDark
            ? [UIColor colorWithRed:0.110 green:0.122 blue:0.165 alpha:1.0]
            : [UIColor colorWithRed:0.935 green:0.942 blue:0.960 alpha:1.0];
        _accessoryDivider.backgroundColor = isDark
            ? [UIColor colorWithWhite:1.0 alpha:0.10]
            : [UIColor colorWithWhite:0.0 alpha:0.10];
        UIColor *pillBg = isDark
            ? [UIColor colorWithWhite:1.0 alpha:0.08]
            : [UIColor colorWithWhite:0.0 alpha:0.06];
        UIColor *fg = isDark
            ? [UIColor colorWithRed:0.91 green:0.93 blue:0.97 alpha:1.0]
            : [UIColor colorWithRed:0.12 green:0.14 blue:0.20 alpha:1.0];
        UIColor *accent = [UIColor colorWithRed:0.53 green:0.44 blue:1.0 alpha:1.0];
        _accessoryPasteBtn.backgroundColor = pillBg;
        [_accessoryPasteBtn setTitleColor:fg forState:UIControlStateNormal];
        _accessoryDoneBtn.backgroundColor = [accent colorWithAlphaComponent:isDark ? 0.22 : 0.14];
        [_accessoryDoneBtn setTitleColor:isDark ? [UIColor colorWithRed:0.78 green:0.74 blue:1.0 alpha:1.0] : accent
                                  forState:UIControlStateNormal];
    }
}

- (void)dismissKeyboard:(id)sender {
    (void)sender;
    // Explicitly clear Blood scene focus (Input.Focus { id: none }) so REQ_WANTS_KEYBOARD
    // drops to 0 and syncKeyboard does not immediately reopen the keyboard on the next frame.
    [self send:UI_EV_A11Y_ACTION mods:UI_A11Y_ACT_FOCUS a:0 b:0 text:nil];
    if (_input.isFirstResponder) [_input resignFirstResponder];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [_link invalidate];
    _link = nil;
    if (!self.window) { [self suspend:nil]; return; }
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    if (@available(iOS 15.0, *)) {
        _link.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 120);
    }
    _link.paused = YES;
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    [self resume:nil];
}

- (void)closeSession {
    [_link invalidate];
    _link = nil;
    _suspended = YES;
    if (_handle) {
        [_ownerController bloodSessionWillClose:_handle];
        uint64_t h = _handle;
        [self runOnBloodThread:^{
            blood_ios_close(h);
        }];
        _handle = 0;
    }
    if (_bloodThread) {
        _bloodThreadStopping = YES;
        dispatch_semaphore_signal(_workReadySem);
        dispatch_semaphore_wait(_threadExitSem, DISPATCH_TIME_FOREVER);
        _bloodThread = nil;
    }
    if (_renderer) {
        ui_metal_destroy(_renderer);
        _renderer = NULL;
    }
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [self closeSession];
}

- (void)suspend:(NSNotification *)notification {
    (void)notification;
    _finger = nil;
    _controlDrag = NO;
    _dragging = NO;
    _scrollPhaseBegan = NO;
    _momentumActive = NO;
    _momentumBeganSent = NO;
    _swallowTapFromMomentum = NO;
    _velCount = 0;
    _suspended = YES;
    _link.paused = YES;
    [_ownerController bloodSceneForegroundChanged:NO];
}

- (void)resume:(NSNotification *)notification {
    (void)notification;
    _suspended = NO;
    _size = CGSizeZero;
    [_ownerController bloodSceneForegroundChanged:YES];
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = CGSizeMake(floor(self.bounds.size.width), floor(self.bounds.size.height));
    CGFloat scale = self.window.screen.scale;
    if (_suspended || !self.window || size.width < 1 || size.height < 1 || scale <= 0) return;
    if (_handle && _renderer && CGSizeEqualToSize(_size, size) && _scale == scale) return;
    if (_momentumActive) {
        [self stopMomentumCancelled:YES];
    }
    _finger = nil;
    _controlDrag = NO;
    _dragging = NO;
    _scrollPhaseBegan = NO;
    _swallowTapFromMomentum = NO;
    if (!_handle) {
        NSData *data = [NSData dataWithContentsOfURL:_snapshotURL];
        __block uint64_t opened = 0;
        __block const char *trapMsg = NULL;
        [self runOnBloodThread:^{
            opened = blood_ios_open(data.bytes, data.length);
            if (!opened) trapMsg = blood_last_trap_msg();
        }];
        _handle = opened;
        if (!_handle) { NSLog(@"Cannot open Blood snapshot: %s", trapMsg ?: "unknown"); return; }
        [_ownerController bloodSessionDidOpen:_handle];
    }
    if (!_renderer) {
        _renderer = ui_metal_create((__bridge void *)self.layer, size.width, size.height, scale, false);
        if (!_renderer) { NSLog(@"Cannot initialize Metal"); return; }
    } else {
        ui_metal_resize(_renderer, size.width, size.height, scale);
    }
    _size = size;
    _scale = scale;
    [self send:Resize mods:0 a:fixed(size.width) b:fixed(size.height) text:nil];
}

- (void)recordTouchSample:(CGPoint)pt atTime:(CFTimeInterval)t {
    _velSamples[_velHead].pt = pt;
    _velSamples[_velHead].t = t;
    _velHead = (_velHead + 1u) % kTouchVelCap;
    if (_velCount < kTouchVelCap) _velCount++;
}

- (CGPoint)computeTouchVelocityAtTime:(CFTimeInterval)now {
    if (_velCount < 2u) return CGPointZero;
    NSUInteger newestIdx = (_velHead + kTouchVelCap - 1u) % kTouchVelCap;
    BloodTouchSample newest = _velSamples[newestIdx];
    if (now - newest.t > kScrollPauseThresholdSec) {
        return CGPointZero;
    }
    // Find the oldest sample inside the velocity lookback window.
    BloodTouchSample oldest = newest;
    for (NSUInteger i = 1u; i < _velCount; i++) {
        NSUInteger idx = (_velHead + kTouchVelCap - 1u - i) % kTouchVelCap;
        BloodTouchSample s = _velSamples[idx];
        if (newest.t - s.t > kScrollVelocityWindowSec) break;
        oldest = s;
    }
    double dt = newest.t - oldest.t;
    if (dt < 0.004) return CGPointZero;
    double vx = (newest.pt.x - oldest.pt.x) / dt;
    double vy = (newest.pt.y - oldest.pt.y) / dt;
    double speed = hypot(vx, vy);
    if (speed > kScrollMaxSpeed) {
        double scale = kScrollMaxSpeed / speed;
        vx *= scale;
        vy *= scale;
    }
    // Soft axis-locking matches UIKit directional scroll feel.
    if (fabs(vy) > fabs(vx) * 2.5) vx = 0.0;
    else if (fabs(vx) > fabs(vy) * 2.5) vy = 0.0;
    return CGPointMake(vx, vy);
}

- (void)stopMomentumCancelled:(BOOL)cancelled {
    if (!_momentumActive) return;
    _momentumActive = NO;
    BOOL wasBegan = _momentumBeganSent;
    _momentumBeganSent = NO;
    _momentumVx = 0.0;
    _momentumVy = 0.0;
    _momentumRemX = 0.0;
    _momentumRemY = 0.0;
    if (wasBegan) {
        uint32_t phase = cancelled ? UI_WHEEL_PHASE_CANCELLED : UI_WHEEL_PHASE_ENDED;
        uint32_t mods = UI_WHEEL_PRECISE | (phase << UI_WHEEL_MOMENTUM_SHIFT);
        [self send:Scroll mods:mods a:0 b:0 text:nil];
    }
    if (!cancelled) {
        [self point:Move at:CGPointMake(-1, -1)];
    }
}

- (void)stepMomentumAtTime:(CFTimeInterval)now {
    if (!_momentumActive) return;
    double dt = now - _momentumLastTime;
    if (dt < 0.001) dt = 0.001;
    if (dt > 0.050) dt = 0.050;
    _momentumLastTime = now;

    double dtMs = dt * 1000.0;
    double decay = pow(kScrollDecelPerMs, dtMs);
    // Exact analytical integral of v(t) = v0 * 0.998^t over [0, dtMs].
    double factor = (decay - 1.0) / (1000.0 * kScrollLnDecel);
    double dx = _momentumVx * factor + _momentumRemX;
    double dy = _momentumVy * factor + _momentumRemY;

    int32_t a = fixed(dx);
    int32_t b = fixed(dy);
    _momentumRemX = dx - ((double)a / 16.0);
    _momentumRemY = dy - ((double)b / 16.0);

    _momentumVx *= decay;
    _momentumVy *= decay;

    if (a != 0 || b != 0 || !_momentumBeganSent) {
        uint32_t phase = _momentumBeganSent ? UI_WHEEL_PHASE_CHANGED : UI_WHEEL_PHASE_BEGAN;
        uint32_t mods = UI_WHEEL_PRECISE | (phase << UI_WHEEL_MOMENTUM_SHIFT);
        _momentumBeganSent = YES;
        [self send:Scroll mods:mods a:a b:b text:nil];
    }

    if (hypot(_momentumVx, _momentumVy) < kScrollStopSpeed) {
        [self stopMomentumCancelled:NO];
    }
}

- (void)tick:(CADisplayLink *)link {
    CFTimeInterval now = link ? link.timestamp : CACurrentMediaTime();
    if (_retry) {
        [self send:Resize mods:0 a:fixed(_size.width) b:fixed(_size.height) text:nil];
        return;
    }
    if (_momentumActive) {
        [self stepMomentumAtTime:now];
        return;
    }
    [self send:Tick mods:0 a:fixed(_size.width) b:fixed(_size.height) text:nil];
}

- (NSRange)selection {
    NSString *current = _input.text ?: @"";
    UITextRange *r = _input.selectedTextRange;
    if (!r) return NSMakeRange(current.length, 0);
    NSInteger start = [_input offsetFromPosition:_input.beginningOfDocument toPosition:r.start];
    NSInteger len = [_input offsetFromPosition:r.start toPosition:r.end];
    if (start < 0) start = 0;
    if (len < 0) len = 0;
    NSUInteger uStart = MIN((NSUInteger)start, current.length);
    NSUInteger uLen = MIN((NSUInteger)len, current.length - uStart);
    return NSMakeRange(uStart, uLen);
}

// Mirrors Blood's focused field text and selection into the hidden UITextField.
- (void)mirror:(BOOL)edited {
    if (!_fieldText) return;
    BOOL switched = _mirrored != _field;
    if (!switched && _input.markedTextRange) return;
    NSString *current = _input.text ?: @"";
    NSRange at = _fieldSelection;
    if (edited && !switched) {
        at = [self selection];
        if (![current isEqualToString:_fieldText]) {
            NSUInteger tail = current.length >= NSMaxRange(at) ? current.length - NSMaxRange(at) : 0;
            at = NSMakeRange(_fieldText.length > tail ? _fieldText.length - tail : 0, 0);
        }
    }
    BOOL replaced = switched || ![current isEqualToString:_fieldText];
    if (replaced) _input.text = _fieldText;
    _mirrored = _field;
    NSUInteger n = _fieldText.length;
    NSUInteger start = MIN(at.location, n);
    NSUInteger end = MIN(NSMaxRange(at), n);
    NSRange clamped = NSMakeRange(start, end >= start ? end - start : 0);
    if (!replaced && NSEqualRanges(clamped, [self selection])) return;
    UITextPosition *a = [_input positionFromPosition:_input.beginningOfDocument offset:(NSInteger)clamped.location];
    UITextPosition *b = [_input positionFromPosition:_input.beginningOfDocument offset:(NSInteger)NSMaxRange(clamped)];
    if (a && b) _input.selectedTextRange = [_input textRangeFromPosition:a toPosition:b];
}

- (void)scheduleKeyboardRecoveryCheck:(uint64_t)gen {
    __weak BloodSurface *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1800 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        BloodSurface *s = weakSelf;
        if (!s || s.suspended || s.keyboardAttemptGen != gen || !s.wantsKeyboard || s.keyboardVisible || s.finger) return;
        // Cold KeyboardArbiter XPC invalidation on fresh launch can leave _input.isFirstResponder == YES
        // with no visible keyboard on screen; cycling first responder reconnects cleanly.
        s.mirroring = YES;
        if (s.input.isFirstResponder) [s.input resignFirstResponder];
        [s mirror:NO];
        if ([s.input becomeFirstResponder]) [s mirror:NO];
        s.mirroring = NO;
    });
}

// Defers opening/closing the software keyboard while a touch is active so
// keyboardLayoutGuide resizes never cancel an in-flight button press or drag.
- (void)syncKeyboard:(BOOL)edited {
    if (_wantsKeyboard) {
        _mirroring = YES;
        if (_input.isFirstResponder) {
            [self mirror:edited];
        } else if (!_finger) {
            [self mirror:NO];
            uint64_t gen = ++_keyboardAttemptGen;
            if ([_input becomeFirstResponder]) {
                [self mirror:NO];
                if (!_keyboardVisible) [self scheduleKeyboardRecoveryCheck:gen];
            } else {
                // Retry once on the next run-loop turn if UIKit was mid-transition.
                __weak BloodSurface *weakSelf = self;
                dispatch_async(dispatch_get_main_queue(), ^{
                    BloodSurface *s = weakSelf;
                    if (!s || s.keyboardAttemptGen != gen || !s.wantsKeyboard || s.finger || s.input.isFirstResponder) return;
                    s.mirroring = YES;
                    [s mirror:NO];
                    if ([s.input becomeFirstResponder]) {
                        [s mirror:NO];
                        if (!s.keyboardVisible) [s scheduleKeyboardRecoveryCheck:gen];
                    }
                    s.mirroring = NO;
                });
            }
        }
        _mirroring = NO;
    } else if (!_finger && (_input.isFirstResponder || _input.hasText || _mirrored)) {
        _keyboardAttemptGen++;
        _mirroring = YES;
        if (_input.isFirstResponder) [_input resignFirstResponder];
        _input.text = @"";
        _mirrored = 0;
        _mirroring = NO;
    }
}

- (void)flushDeferredUiKitUpdates {
    if (_hasPendingBg) {
        _hasPendingBg = NO;
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceLinearSRGB);
        CGFloat rgba[] = {_pendingBgR, _pendingBgG, _pendingBgB, 1};
        CGColorRef color = CGColorCreate(space, rgba);
        self.superview.backgroundColor = [UIColor colorWithCGColor:color];
        CGColorRelease(color);
        CGColorSpaceRelease(space);
    }
    if (_pendingClipboardWrite) {
        UIPasteboard.generalPasteboard.string = _pendingClipboardWrite;
        _pendingClipboardWrite = nil;
    }
    if (_hasPendingA11y) {
        _hasPendingA11y = NO;
        NSArray<BloodA11ySnapshot *> *items = _pendingA11y;
        _pendingA11y = nil;
        NSArray *prevOrdered = self.accessibilityElements;
        BOOL layoutChanged = (prevOrdered == nil && items.count > 0) || (prevOrdered.count != items.count);
        NSMutableArray *ordered = [NSMutableArray arrayWithCapacity:items.count];
        NSMutableDictionary *next = [NSMutableDictionary dictionaryWithCapacity:items.count];
        NSUInteger idx = 0;
        for (BloodA11ySnapshot *item in items) {
            NSNumber *key = @(item.nodeId);
            BloodElement *existing = (BloodElement *)self.elements[key];
            BloodElement *e = existing ?: [[BloodElement alloc] initWithAccessibilityContainer:self];
            if (!layoutChanged && (!existing || prevOrdered[idx] != e ||
                !CGRectEqualToRect(e.accessibilityFrameInContainerSpace, item.frame))) {
                layoutChanged = YES;
            }
            e.node = item.nodeId;
            e.accessibilityLabel = item.label;
            e.accessibilityValue = item.value;
            e.accessibilityTraits = item.traits;
            e.accessibilityFrameInContainerSpace = item.frame;
            next[key] = e;
            [ordered addObject:e];
            idx++;
        }
        self.elements = next;
        self.accessibilityElements = ordered;
        if (layoutChanged) {
            UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
        }
    }
    if (_pendingAnnouncement) {
        NSString *msg = _pendingAnnouncement;
        BOOL polite = _pendingAnnouncementPolite;
        _pendingAnnouncement = nil;
        NSAttributedString *attr = [[NSAttributedString alloc]
            initWithString:msg
                attributes:@{UIAccessibilitySpeechAttributeQueueAnnouncement: @(polite)}];
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, attr);
    }
}

- (BOOL)send:(uint32_t)kind mods:(uint32_t)mods a:(int32_t)a b:(int32_t)b text:(NSData *)text {
    if (_suspended || !_renderer || !_handle || _inFlight || !NSThread.isMainThread) return NO;
    uint64_t handle = _handle;
    NSNumber *key = @(handle);
    NSMapTable<NSNumber *, BloodSurface *> *active = activeSurfaces();
    if ([active objectForKey:key]) return NO;
    _inFlight = YES;
    // Only read system pasteboard on explicit Cmd/Ctrl key combinations (never plain Enter/Esc/Tab).
    BOOL mayReadClipboard = (kind == Key) && ((mods & (4u | 8u)) != 0u);
    _cachedClipboardRead = mayReadClipboard ? UIPasteboard.generalPasteboard.string : nil;
    [active setObject:self forKey:key];

    BOOL reduceMotion = UIAccessibilityIsReduceMotionEnabled();
    uint64_t nowNs = (uint64_t)(CACurrentMediaTime() * 1e9);
    __block uint32_t requests = 0;
    __block int32_t trapCode = 0;
    __block const char *trapMsg = NULL;
    [self runOnBloodThread:^{
        requests = blood_ios_event(handle, kind, mods, a, b, nowNs, reduceMotion, text.bytes, text.length);
        trapCode = blood_last_trap_code();
        if (trapCode) trapMsg = blood_last_trap_msg();
    }];

    if ([active objectForKey:key] == self) [active removeObjectForKey:key];
    _inFlight = NO;
    _cachedClipboardRead = nil;

    [self flushDeferredUiKitUpdates];

    if (trapCode) { NSLog(@"Blood frame failed: %s", trapMsg ?: "unknown"); _link.paused = YES; return NO; }
    _link.paused = !_retry && !_momentumActive && !(requests & WantsFrame);
    if (kind == Down && _finger) _controlDrag = (requests & Dragging) != 0;
    else if (!_finger) _controlDrag = NO;
    if (requests & Snapshot) {
        NSMutableData *data = [NSMutableData dataWithLength:8192];
        __block uint64_t n = 0;
        [self runOnBloodThread:^{
            n = blood_ios_snapshot(handle, data.mutableBytes, data.length);
        }];
        if (n > data.length) {
            data.length = (NSUInteger)n;
            [self runOnBloodThread:^{
                n = blood_ios_snapshot(handle, data.mutableBytes, data.length);
            }];
        }
        NSError *error = nil;
        if (n && n <= data.length) data.length = (NSUInteger)n;
        if (!n || n > data.length || ![data writeToURL:_snapshotURL options:NSDataWritingAtomic error:&error])
            NSLog(@"Cannot save Blood snapshot: %@", error);
    }
    _editorBytes = requests >> 8;
    _wantsKeyboard = (requests & WantsKeyboard) != 0;
    [self syncKeyboard:kind == UI_EV_COMMIT || kind == UI_EV_PREEDIT];
    [_ownerController bloodFrameDidPresent:handle];
    return YES;
}

- (void)point:(uint32_t)kind at:(CGPoint)p {
    [self send:kind mods:0 a:fixed(p.x) b:fixed(p.y) text:nil];
}
- (void)hover:(UIHoverGestureRecognizer *)recognizer {
    if (!_finger) [self point:Move at:recognizer.state == UIGestureRecognizerStateEnded ? CGPointMake(-1, -1) : [recognizer locationInView:self]];
}
- (void)longPress:(UILongPressGestureRecognizer *)recognizer {
    if (recognizer.state != UIGestureRecognizerStateBegan) return;
    CGPoint p = [recognizer locationInView:self];
    _finger = nil;
    _controlDrag = NO;
    _dragging = NO;
    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [haptic impactOccurred];
    uint32_t rightButtonMods = ((uint32_t)UI_BUTTON_RIGHT << UI_BUTTON_SHIFT);
    [self send:Down mods:rightButtonMods a:fixed(p.x) b:fixed(p.y) text:nil];
    [self send:Up mods:rightButtonMods a:fixed(p.x) b:fixed(p.y) text:nil];
    [self point:Move at:CGPointMake(-1, -1)];
}
- (void)wake {
    if (_suspended || !_handle || !_renderer) return;
    _link.paused = NO;
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    // Dismiss any active native overlay text field (such as Login fields) without resigning
    // Blood's own hidden `_input` mid-touch (which would trigger a keyboard resize bounce).
    for (UIView *sub in self.subviews) {
        if (sub != _input && sub.isFirstResponder) {
            [sub resignFirstResponder];
        }
    }
    _swallowTapFromMomentum = NO;
    if (_momentumActive) {
        if (hypot(_momentumVx, _momentumVy) >= kScrollCatchSwallowSpeed) {
            _swallowTapFromMomentum = YES;
        }
        [self stopMomentumCancelled:YES];
    }
    _finger = touches.anyObject;
    _origin = _previous = [_finger locationInView:self];
    _dragging = _controlDrag = _scrollPhaseBegan = NO;
    _velHead = 0;
    _velCount = 0;
    [self recordTouchSample:_origin atTime:CACurrentMediaTime()];
    if (!_swallowTapFromMomentum) {
        [self point:Down at:_origin];
    } else {
        [self point:Move at:_origin];
    }
}
- (void)track:(UITouch *)touch {
    CGPoint p = [touch locationInView:self];
    CFTimeInterval now = CACurrentMediaTime();
    if (_controlDrag) {
        if (!CGPointEqualToPoint(p, _previous)) {
            _previous = p;
            [self point:Move at:p];
        }
        return;
    }
    [self recordTouchSample:p atTime:now];
    if (!_dragging && hypot(p.x - _origin.x, p.y - _origin.y) > 10) {
        _dragging = YES;
        _swallowTapFromMomentum = NO;
        [self point:UI_EV_BLUR at:_origin];
        [self point:Move at:_origin];
    }
    if (_dragging) {
        CGFloat dx = p.x - _previous.x;
        CGFloat dy = p.y - _previous.y;
        // Soft axis-locking so vertical chat scrolls never jitter horizontally.
        if (fabs(dy) > fabs(dx) * 2.5) dx = 0;
        else if (fabs(dx) > fabs(dy) * 2.5) dy = 0;
        uint32_t phase = _scrollPhaseBegan ? UI_WHEEL_PHASE_CHANGED : UI_WHEEL_PHASE_BEGAN;
        uint32_t mods = UI_WHEEL_PRECISE | (phase << UI_WHEEL_PHASE_SHIFT);
        _scrollPhaseBegan = YES;
        [self send:Scroll mods:mods a:fixed(dx) b:fixed(dy) text:nil];
        _previous = p;
    }
}
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    if (_finger && [touches containsObject:_finger]) [self track:_finger];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    if (!_finger || ![touches containsObject:_finger]) return;
    UITouch *touch = _finger;
    [self track:touch];
    BOOL wasDragging = _dragging;
    BOOL swallowTap = _swallowTapFromMomentum;
    CGPoint endPt = [touch locationInView:self];
    _finger = nil;
    _controlDrag = NO;
    _dragging = NO;
    _swallowTapFromMomentum = NO;
    if (!wasDragging) {
        if (!swallowTap) {
            BOOL wasAlreadyFirstResponder = _input.isFirstResponder;
            [self point:Up at:endPt];
            // Clear touch hover so buttons never remain stuck highlighted after finger lift.
            [self point:Move at:CGPointMake(-1, -1)];
            // Only cycle first responder on a subsequent tap when _input was ALREADY first responder
            // before this tap yet no keyboard became visible (never cycle a newly-focused responder!).
            if (wasAlreadyFirstResponder && _wantsKeyboard && _input.isFirstResponder && !_keyboardVisible && !_suspended) {
                _mirroring = YES;
                [_input resignFirstResponder];
                [self mirror:NO];
                if ([_input becomeFirstResponder]) [self mirror:NO];
                _mirroring = NO;
            }
        } else {
            [self point:Move at:CGPointMake(-1, -1)];
        }
        return;
    }
    if (_scrollPhaseBegan) {
        _scrollPhaseBegan = NO;
        uint32_t endMods = UI_WHEEL_PRECISE | (UI_WHEEL_PHASE_ENDED << UI_WHEEL_PHASE_SHIFT);
        [self send:Scroll mods:endMods a:0 b:0 text:nil];
    }
    CFTimeInterval now = CACurrentMediaTime();
    CGPoint vel = [self computeTouchVelocityAtTime:now];
    if (hypot(vel.x, vel.y) >= kScrollMinLaunchSpeed) {
        _momentumActive = YES;
        _momentumBeganSent = NO;
        _momentumVx = vel.x;
        _momentumVy = vel.y;
        _momentumRemX = 0.0;
        _momentumRemY = 0.0;
        _momentumLastTime = now;
        _momentumPoint = endPt;
        _link.paused = NO;
    } else {
        [self point:Move at:CGPointMake(-1, -1)];
        [self syncKeyboard:NO];
    }
}
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)event;
    if (!_finger || (touches && ![touches containsObject:_finger])) return;
    BOOL hadPhase = _scrollPhaseBegan;
    _finger = nil;
    _controlDrag = NO;
    _dragging = NO;
    _scrollPhaseBegan = NO;
    _swallowTapFromMomentum = NO;
    if (hadPhase) {
        uint32_t cancelMods = UI_WHEEL_PRECISE | (UI_WHEEL_PHASE_CANCELLED << UI_WHEEL_PHASE_SHIFT);
        [self send:Scroll mods:cancelMods a:0 b:0 text:nil];
    }
    [self point:UI_EV_BLUR at:_origin];
}
- (BOOL)accessibilityScroll:(UIAccessibilityScrollDirection)direction {
    if (direction != UIAccessibilityScrollDirectionDown && direction != UIAccessibilityScrollDirectionUp) return NO;
    [self point:Move at:CGPointMake(_size.width / 2, _size.height / 2)];
    CGFloat delta = _size.height / 3 * (direction == UIAccessibilityScrollDirectionDown ? -1 : 1);
    [self send:Scroll mods:0 a:0 b:fixed(delta) text:nil];
    UIAccessibilityPostNotification(UIAccessibilityPageScrolledNotification, nil);
    return YES;
}
- (void)textViewDidChangeSelection:(UITextView *)textView {
    if (_mirroring || _inFlight || !_wantsKeyboard || _mirrored != _field || !_fieldText || textView.markedTextRange) return;
    NSString *current = textView.text ?: @"";
    if (![current isEqualToString:_fieldText]) return;
    NSRange r = [self selection];
    if (!NSEqualRanges(r, _fieldSelection)) {
        _fieldSelection = r;
        [self send:Select mods:0 a:(int32_t)r.location b:(int32_t)NSMaxRange(r) text:nil];
    }
}
- (void)textViewDidChange:(UITextView *)textView {
    if (_mirroring || !_wantsKeyboard) return;
    NSString *clean = normalizeNewlines(textView.text ?: @"", _fieldMultiline);
    NSData *text = [clean dataUsingEncoding:NSUTF8StringEncoding];
    [self send:textView.markedTextRange ? UI_EV_PREEDIT : UI_EV_COMMIT mods:0 a:0 b:0 text:text];
    [self textViewDidChangeSelection:textView];
}
- (BOOL)textView:(UITextView *)textView shouldChangeTextInRange:(NSRange)range replacementText:(NSString *)replacement {
    NSString *current = textView.text ?: @"";
    if (NSMaxRange(range) > current.length) return NO;
    if (!_fieldMultiline && [replacement isEqualToString:@"\n"]) {
        if (!textView.markedTextRange) [self send:Key mods:0 a:UI_KEY_ENTER b:0 text:nil];
        return NO;
    }
    if (!_fieldMultiline && [replacement rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location != NSNotFound) {
        NSString *clean = sanitizeNewlines(replacement);
        NSString *updated = [current stringByReplacingCharactersInRange:range withString:clean];
        NSUInteger oldBytes = [current lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        NSUInteger newBytes = [updated lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if (newBytes <= _editorBytes || newBytes < oldBytes) {
            _mirroring = YES;
            textView.text = updated;
            NSUInteger caret = MIN(range.location + clean.length, updated.length);
            UITextPosition *pos = [textView positionFromPosition:textView.beginningOfDocument offset:(NSInteger)caret];
            if (pos) textView.selectedTextRange = [textView textRangeFromPosition:pos toPosition:pos];
            _mirroring = NO;
            [self textViewDidChange:textView];
        }
        return NO;
    }
    NSString *value = [current stringByReplacingCharactersInRange:range withString:replacement];
    NSUInteger oldBytes = [current lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    NSUInteger newBytes = [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    return (newBytes <= _editorBytes || newBytes < oldBytes);
}
- (void)pressesBegan:(NSSet<UIPress *> *)presses withEvent:(UIPressesEvent *)event {
    UIKey *key = presses.anyObject.key;
    if (key && (key.keyCode == UIKeyboardHIDUsageKeyboardEscape || key.keyCode == UIKeyboardHIDUsageKeyboardTab ||
                key.keyCode == UIKeyboardHIDUsageKeyboardReturnOrEnter)) {
        BOOL hasCmdOrCtrl = (key.modifierFlags & (UIKeyModifierCommand | UIKeyModifierControl)) != 0;
        if (key.keyCode == UIKeyboardHIDUsageKeyboardReturnOrEnter && _fieldMultiline && !hasCmdOrCtrl) {
            // Let hardware Return insert a newline into multiline composers (Cmd/Ctrl+Return still sends).
            [super pressesBegan:presses withEvent:event];
            return;
        }
        uint32_t mods = 0u;
        if (key.modifierFlags & UIKeyModifierCommand) mods |= UI_MOD_CMD;
        if (key.modifierFlags & UIKeyModifierShift) mods |= UI_MOD_SHIFT;
        if (key.modifierFlags & UIKeyModifierAlternate) mods |= UI_MOD_OPT;
        if (key.modifierFlags & UIKeyModifierControl) mods |= UI_MOD_CTRL;
        int code = key.keyCode == UIKeyboardHIDUsageKeyboardEscape ? UI_KEY_ESCAPE :
            key.keyCode == UIKeyboardHIDUsageKeyboardTab ? UI_KEY_TAB : UI_KEY_ENTER;
        [self send:Key mods:mods a:code b:0 text:nil];
    } else [super pressesBegan:presses withEvent:event];
}
@end

@implementation BloodViewController {
    NSURL *_url;
    BloodSurface *_surface;
}
- (instancetype)initWithSnapshotURL:(NSURL *)url {
    if ((self = [super initWithNibName:nil bundle:nil])) _url = url;
    return self;
}
- (uint64_t)bloodSessionHandle {
    return _surface ? _surface.handle : 0uLL;
}
- (UIView *)bloodSurfaceView {
    return _surface;
}
- (void)runOnBloodThread:(dispatch_block_t)block {
    [_surface runOnBloodThread:block];
}
- (void)sendSyntheticTick {
    if (NSThread.isMainThread) {
        [_surface send:Tick mods:0 a:0 b:0 text:nil];
    } else {
        __weak BloodViewController *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf sendSyntheticTick];
        });
    }
}
- (void)wakeDisplayLink {
    if (NSThread.isMainThread) {
        [_surface wake];
    } else {
        __weak BloodViewController *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf wakeDisplayLink];
        });
    }
}
- (void)bloodSessionDidOpen:(uint64_t)handle { (void)handle; }
- (void)bloodFrameDidPresent:(uint64_t)handle { (void)handle; }
- (void)bloodSessionWillClose:(uint64_t)handle { (void)handle; }
- (void)bloodSceneForegroundChanged:(BOOL)foreground { (void)foreground; }
- (BOOL)bloodHandlePasteImage:(UIImage *)image { (void)image; return NO; }
- (void)closeSession {
    [_surface closeSession];
}
- (void)applyChromeDark:(BOOL)isDark {
    self.view.backgroundColor = isDark
        ? [UIColor colorWithRed:0.055 green:0.059 blue:0.082 alpha:1.0]
        : [UIColor colorWithRed:0.965 green:0.969 blue:0.984 alpha:1.0];
    [_surface applyChromeDark:isDark];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor colorWithRed:0.055 green:0.059 blue:0.082 alpha:1.0];
    BloodSurface *surface = [[BloodSurface alloc] initWithFrame:CGRectZero];
    surface.ownerController = self;
    surface.snapshotURL = _url;
    surface.translatesAutoresizingMaskIntoConstraints = NO;
    _surface = surface;
    [self.view addSubview:surface];
    if (@available(iOS 15.0, *)) {
        self.view.keyboardLayoutGuide.usesBottomSafeArea = NO;
    }
    [NSLayoutConstraint activateConstraints:@[
        [surface.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [surface.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [surface.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [surface.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor]
    ]];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    static dispatch_once_t warmOnce;
    dispatch_once(&warmOnce, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            (void)UITextInputMode.activeInputModes;
        });
    });
}
@end
