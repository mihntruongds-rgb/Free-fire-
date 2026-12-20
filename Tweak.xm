#import <Foundation/Foundation.h>
#pragma clang diagnostic ignored "-Wunused-variable"
#pragma clang diagnostic ignored "-Wunused-function"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <mach/mach.h>
#import <mach/vm_map.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>

// ═══════════════════════════════════════════════════════════════════════════
// FF iOS ESP — FAIL-SAFE
// - Check RVA bằng ARM64 prologue trước khi gọi
// - Sai RVA → tắt ESP, game chạy bình thường
// - Không hook, không ghi code, không packet
// ═══════════════════════════════════════════════════════════════════════════

static bool SafeRead(uintptr_t addr, void *buf, size_t size) {
    if (!addr || !buf || !size) return false;
    vm_size_t out = 0;
    return vm_read_overwrite(mach_task_self(), (vm_address_t)addr,
                             (vm_size_t)size, (vm_address_t)buf, &out) == KERN_SUCCESS
           && out == size;
}
static bool SafeReadPtr(uintptr_t addr, void **out) { return SafeRead(addr, out, sizeof(void*)); }
static bool SafeReadInt(uintptr_t addr, int *out)  { return SafeRead(addr, out, sizeof(int));  }

static const uintptr_t RVA_CURRENT_MATCH     = 0x05DB7F50;
static const uintptr_t RVA_CURRENT_LOCAL     = 0x05DB83E4;
static const uintptr_t RVA_GET_HEAD_TF       = 0x05BB5D34;
static const uintptr_t RVA_TF_GET_POS        = 0x08DA9F3C;
static const uintptr_t RVA_GET_MAIN_CAM      = 0x08D444B8;
static const uintptr_t RVA_WORLD_TO_VIEWPORT = 0x08D43E38;
static const uintptr_t RVA_GET_IS_VISIBLE    = 0x05B21214;
static const uintptr_t RVA_GET_IS_DIEING     = 0x05B03378;

static const uintptr_t OFF_PLAYER_TEAM       = 0x4A8;
static const uintptr_t OFF_CUR_MATCH_DICT    = 0x148;

typedef struct { float x, y, z; } Vector3_t;
typedef struct { float x, y; } Vector2_t;

static uintptr_t gUnityBase = 0;
static BOOL gEspAlive = NO;   // true = RVA hợp lệ, chạy ESP; false = tắt

typedef Vector3_t (*fn_get_pos)(void *tf, void *method);
typedef Vector3_t (*fn_w2v)(void *cam, Vector3_t pos, void *method);
typedef void*     (*fn_cam_main)(void *method);
typedef void*     (*fn_local_player)(void *method);
typedef void*     (*fn_cur_match)(void *method);
typedef void*     (*fn_get_tf)(void *p, void *method);
typedef bool      (*fn_get_bool)(void *p, void *method);

static fn_get_pos      p_get_pos      = NULL;
static fn_w2v          p_w2v          = NULL;
static fn_cam_main     p_cam_main     = NULL;
static fn_local_player p_local_player = NULL;
static fn_cur_match    p_cur_match    = NULL;
static fn_get_tf       p_get_head_tf  = NULL;
static fn_get_bool     p_is_dieing    = NULL;
static fn_get_bool     p_is_visible   = NULL;

static void *resolve_sym(uintptr_t rva) {
    if (!gUnityBase || !rva) return NULL;
    return (void *)(gUnityBase + rva);
}

// ═══════════════════════════════════════════════════════════════════════════
// CHECK FUNCTION PROLOGUE — ARM64
// Hàm thật thường bắt đầu bằng:
//   stp x29, x30, [sp, #-...]!  → 0xA9B... hoặc 0xD10...
//   sub sp, sp, #...
//   pacibsp
// Nếu đọc thấy các opcode này → khả năng cao là hàm thật.
// Nếu toàn 0x00 / 0xFFFF / rác → RVA chết.
// ═══════════════════════════════════════════════════════════════════════════
static bool looksLikeFunction(void *ptr) {
    if (!ptr) return false;
    Dl_info info;
    if (dladdr(ptr, &info) == 0 || !info.dli_fname) return false;
    if (!strstr(info.dli_fname, "UnityFramework")) return false;

    uint32_t opcode = 0;
    if (!SafeRead((uintptr_t)ptr, &opcode, sizeof(opcode))) return false;

    // Opcode rác → không phải hàm
    if (opcode == 0x00000000 || opcode == 0xFFFFFFFF) return false;

    // ARM64 function prologue phổ biến:
    // stp x29, x30, [sp, #-imm]!  → bits[31:22] = 0b1010100110 (0xA98...)
    // sub sp, sp, #imm            → 0xD10...
    // pacibsp                     → 0xD503237F
    // bti c                       → 0xD503245F
    uint32_t top10 = opcode >> 22;
    if (top10 == 0x2A6 || top10 == 0x2A7) return true; // stp
    if ((opcode & 0xFFC00000) == 0xD1000000) return true; // sub sp
    if (opcode == 0xD503237F) return true; // pacibsp
    if (opcode == 0xD503245F) return true; // bti c
    if (opcode == 0xD503233F) return true; // paciasp
    return false;
}

// ═══════════════════════════════════════════════════════════════════════════
// SNAPSHOT
// ═══════════════════════════════════════════════════════════════════════════
typedef struct {
    BOOL valid, visible, dead;
    Vector2_t head, foot;
} ESPPlayer_t;

static int safeTeam(void *p) {
    int t = 0;
    if (p) SafeRead((uintptr_t)p + OFF_PLAYER_TEAM, &t, sizeof(t));
    return t;
}

// ═══════════════════════════════════════════════════════════════════════════
// OVERLAY
// ═══════════════════════════════════════════════════════════════════════════
@interface SwiftESPOverlay : UIView
@property (nonatomic, strong) NSArray<NSValue *> *snapshots;
@end

@implementation SwiftESPOverlay
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
        self.opaque = NO;
    }
    return self;
}
- (void)updateWithPlayers:(const ESPPlayer_t *)players count:(NSInteger)count {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:count];
    for (NSInteger i = 0; i < count; i++) {
        ESPPlayer_t p = players[i];
        [arr addObject:[NSValue valueWithBytes:&p objCType:@encode(ESPPlayer_t)]];
    }
    self.snapshots = arr;
    [self setNeedsDisplay];
}
- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;
    CGContextClearRect(ctx, rect);

    for (NSValue *val in self.snapshots) {
        ESPPlayer_t p;
        [val getValue:&p];
        if (!p.valid) continue;

        float hgt = fabsf(p.foot.y - p.head.y);
        if (hgt < 10) hgt = 28;
        float wid = hgt * 0.55f;
        float x = p.head.x - wid * 0.5f;
        float y = p.head.y;

        UIColor *col = p.visible ? [UIColor greenColor] : [UIColor redColor];
        if (p.dead) col = [UIColor yellowColor];

        CGContextSetStrokeColorWithColor(ctx, col.CGColor);
        CGContextSetLineWidth(ctx, 1.6);
        CGContextStrokeRect(ctx, CGRectMake(x, y, wid, hgt));

        CGContextSetStrokeColorWithColor(ctx, [col colorWithAlphaComponent:0.7f].CGColor);
        CGContextSetLineWidth(ctx, 1.0);
        CGContextMoveToPoint(ctx, rect.size.width * 0.5f, rect.size.height);
        CGContextAddLineToPoint(ctx, p.foot.x, p.foot.y);
        CGContextStrokePath(ctx);
    }
}
@end

// ═══════════════════════════════════════════════════════════════════════════
// CONTROLLER
// ═══════════════════════════════════════════════════════════════════════════
@interface SwiftESPController : NSObject
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic, strong) SwiftESPOverlay *overlay;
+ (instancetype)shared;
- (void)start;
- (void)tick;
@end

@implementation SwiftESPController
+ (instancetype)shared {
    static SwiftESPController *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[SwiftESPController alloc] init]; });
    return inst;
}
- (void)start {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gEspAlive) return;

        UIWindow *win = nil;
        for (UIWindow *w in [UIApplication sharedApplication].windows) {
            if (w.isKeyWindow) { win = w; break; }
        }
        if (!win) win = [UIApplication sharedApplication].windows.firstObject;
        if (!win) return;

        self.overlay = [[SwiftESPOverlay alloc] initWithFrame:win.bounds];
        self.overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [win addSubview:self.overlay];

        self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
        [self.link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    });
}
- (void)tick {
    @try {
        if (!self.overlay || !gEspAlive) return;

        void *cam = p_cam_main(NULL);
        if (!cam) return;
        void *localP = p_local_player ? p_local_player(NULL) : NULL;
        if (!localP) return;
        void *match = p_cur_match ? p_cur_match(NULL) : NULL;
        if (!match) return;

        uintptr_t dictAddr = (uintptr_t)match + OFF_CUR_MATCH_DICT;
        uintptr_t entriesPtr = 0;
        int count = 0;
        if (!SafeReadPtr(dictAddr + 0x18, (void **)&entriesPtr)) return;
        if (!SafeReadInt(dictAddr + 0x20, &count) || count <= 0 || count > 200) return;
        if (!entriesPtr) return;

        ESPPlayer_t outPlayers[50];
        memset(outPlayers, 0, sizeof(outPlayers));
        ESPPlayer_t *outPtr = outPlayers;
        __block NSInteger valid = 0;

        int localTeam = safeTeam(localP);

        for (int i = 0; i < count && valid < 50; i++) {
            uintptr_t e = entriesPtr + i * 24;
            int hash = 0;
            if (!SafeReadInt(e, &hash) || hash < 0) continue;
            void *p = NULL;
            if (!SafeReadPtr(e + 16, &p) || !p || p == localP) continue;
            if (safeTeam(p) == localTeam) continue;

            void *hTf = p_get_head_tf(p, NULL);
            if (!hTf) continue;

            Vector3_t head = p_get_pos(hTf, NULL);
            Vector3_t foot = head;
            foot.y -= 1.8f;

            Vector3_t hsp = p_w2v(cam, head, NULL);
            Vector3_t fsp = p_w2v(cam, foot, NULL);
            if (hsp.z <= 0.1f || fsp.z <= 0.1f) continue;

            ESPPlayer_t ep;
            memset(&ep, 0, sizeof(ep));
            ep.valid = YES;
            ep.head = (Vector2_t){ hsp.x, hsp.y };
            ep.foot = (Vector2_t){ fsp.x, fsp.y };
            ep.dead = p_is_dieing ? p_is_dieing(p, NULL) : false;
            ep.visible = p_is_visible ? p_is_visible(p, NULL) : YES;
            outPtr[valid++] = ep;
        }

        [self.overlay updateWithPlayers:outPtr count:valid];
    } @catch (NSException *e) {
        // silent
    }
}
@end

// ═══════════════════════════════════════════════════════════════════════════
// RESOLVE + CHECK — CHỈ CHẤP NHẬN RVA NÀO QUA ĐƯỢC PROLOGUE CHECK
// ═══════════════════════════════════════════════════════════════════════════
static void *resolve_safe(uintptr_t rva) {
    void *p = resolve_sym(rva);
    if (!looksLikeFunction(p)) return NULL;
    return p;
}

static void ffResolveBase(void) {
    gEspAlive = NO;
    gUnityBase = 0;

    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *nm = _dyld_get_image_name(i);
        if (!nm) continue;
        if (strstr(nm, "UnityFramework")) {
            gUnityBase = (uintptr_t)_dyld_get_image_header(i);
            break;
        }
    }
    if (!gUnityBase) return;

    p_get_pos      = (fn_get_pos)      resolve_safe(RVA_TF_GET_POS);
    p_w2v          = (fn_w2v)          resolve_safe(RVA_WORLD_TO_VIEWPORT);
    p_cam_main     = (fn_cam_main)     resolve_safe(RVA_GET_MAIN_CAM);
    p_local_player = (fn_local_player) resolve_safe(RVA_CURRENT_LOCAL);
    p_cur_match    = (fn_cur_match)    resolve_safe(RVA_CURRENT_MATCH);
    p_get_head_tf  = (fn_get_tf)       resolve_safe(RVA_GET_HEAD_TF);
    p_is_dieing    = (fn_get_bool)     resolve_safe(RVA_GET_IS_DIEING);
    p_is_visible   = (fn_get_bool)     resolve_safe(RVA_GET_IS_VISIBLE);

    // Bắt buộc 6 hàm chính phải hợp lệ → mới bật ESP
    if (p_get_pos && p_w2v && p_cam_main && p_local_player && p_cur_match && p_get_head_tf) {
        gEspAlive = YES;
    } else {
        gEspAlive = NO;   // thiếu RVA → tắt ESP, game chạy bình thường
    }
}

__attribute__((constructor))
static void ffBoot(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ffResolveBase();
        if (gEspAlive) {
            [[SwiftESPController shared] start];
        }
        // Nếu !gEspAlive → không làm gì cả, game chạy bình thường
    });
}
