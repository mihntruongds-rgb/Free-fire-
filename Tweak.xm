#import <Foundation/Foundation.h>
#pragma clang diagnostic ignored "-Wunused-variable"
#pragma clang diagnostic ignored "-Wunused-function"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <mach/mach.h>
#import <mach/vm_map.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>

// ═════════════════════════════════════════════════════════════════════════════
// SAFE READ — chỉ đọc, không ghi, không hook
// ═════════════════════════════════════════════════════════════════════════════
static bool SafeRead(uintptr_t addr, void *buf, size_t size) {
    if (!addr || !buf || !size) return false;
    vm_size_t out = 0;
    kern_return_t kr = vm_read_overwrite(mach_task_self(), (vm_address_t)addr,
                                         (vm_size_t)size, (vm_address_t)buf, &out);
    return (kr == KERN_SUCCESS && out == size);
}
static bool SafeReadPtr(uintptr_t addr, void **out) { return SafeRead(addr, out, sizeof(void*)); }
static bool SafeReadInt(uintptr_t addr, int *out)  { return SafeRead(addr, out, sizeof(int)); }

// ═════════════════════════════════════════════════════════════════════════════
// RVA — CHỈ ĐỌC, không đụng hàm có side effect
// ═════════════════════════════════════════════════════════════════════════════
static const uintptr_t RVA_CURRENT_MATCH     = 0x05DB7F50;  // GameFacade.CurrentMatch (static, read)
static const uintptr_t RVA_CURRENT_LOCAL     = 0x05DB83E4;  // GameFacade.CurrentLocalPlayer (static, read)
static const uintptr_t RVA_GET_HEAD_TF       = 0x05BB5D34;  // Player.GetHeadTF (read)
static const uintptr_t RVA_GET_HIP_TF        = 0x05BB5EE4;  // Player.GetHipTF (read)
static const uintptr_t RVA_GET_L_ANKLE_TF    = 0x05BB632C;  // read
static const uintptr_t RVA_GET_R_ANKLE_TF    = 0x05BB6438;  // read
static const uintptr_t RVA_GET_L_HAND_TF     = 0x05B1B378;  // read
static const uintptr_t RVA_GET_R_HAND_TF     = 0x05B1B47C;  // read
static const uintptr_t RVA_TF_GET_POS        = 0x08DA9F3C;  // Transform.get_position (read)
static const uintptr_t RVA_GET_MAIN_CAM      = 0x08D444B8;  // Camera.main (static, read)
static const uintptr_t RVA_WORLD_TO_VIEWPORT = 0x08D43E38;  // Camera.WorldToViewportPoint (read)
static const uintptr_t RVA_GET_IS_VISIBLE    = 0x05B21214;  // Player.IsVisible (read)
static const uintptr_t RVA_GET_IS_DIEING     = 0x05B03378;  // Player.get_IsDieing (read)
static const uintptr_t RVA_GET_MAX_HP        = 0x05AF5B4C;  // Player.get_MaxHP (read)
static const uintptr_t RVA_GET_HP            = 0x05B93E38;  // Player.get_CurHP (read)
static const uintptr_t RVA_GET_NICKNAME      = 0x05B15AF4;  // Player.get_NickName (read)

static const uintptr_t OFF_PLAYER_TEAM       = 0x4A8;
static const uintptr_t OFF_PLAYER_BOT        = 0x518;
static const uintptr_t OFF_CUR_MATCH_DICT    = 0x148;

// ═════════════════════════════════════════════════════════════════════════════
// TYPES + PTRS
// ═════════════════════════════════════════════════════════════════════════════
typedef struct { float x, y, z; } Vector3_t;
typedef struct { float x, y; } Vector2_t;
typedef struct { char klass[0x10]; int32_t length; uint16_t chars[1]; } Il2CppString_t;

static uintptr_t gUnityBase = 0;

typedef Vector3_t  (*fn_get_pos)(void *tf, void *method);
typedef Vector3_t  (*fn_w2v)(void *cam, Vector3_t pos, void *method);
typedef void*      (*fn_cam_main)(void *method);
typedef void*      (*fn_local_player)(void *method);
typedef void*      (*fn_cur_match)(void *method);
typedef int        (*fn_get_hp)(void *p, void *method);
typedef int        (*fn_get_maxhp)(void *p, void *method);
typedef Il2CppString_t* (*fn_get_nick)(void *p, void *method);
typedef void*      (*fn_get_tf)(void *p, void *method);
typedef bool       (*fn_get_bool)(void *p, void *method);

static fn_get_pos      p_get_pos      = NULL;
static fn_w2v          p_w2v          = NULL;
static fn_cam_main     p_cam_main     = NULL;
static fn_local_player p_local_player = NULL;
static fn_cur_match    p_cur_match    = NULL;
static fn_get_hp       p_get_hp       = NULL;
static fn_get_maxhp    p_get_maxhp    = NULL;
static fn_get_nick     p_get_nick     = NULL;
static fn_get_tf       p_get_head_tf  = NULL, p_get_hip_tf = NULL,
                       p_get_lankle = NULL, p_get_rankle = NULL,
                       p_get_lhand  = NULL, p_get_rhand  = NULL;
static fn_get_bool     p_is_visible   = NULL, p_is_dieing = NULL;

static void *resolve_sym(uintptr_t rva) {
    if (!gUnityBase) return NULL;
    return (void *)(gUnityBase + rva);
}

// ═════════════════════════════════════════════════════════════════════════════
// SNAPSHOT
// ═════════════════════════════════════════════════════════════════════════════
typedef struct {
    BOOL valid, isBot, isDead;
    int team;
    float hp, maxHp, dist;
    char name[64];
    Vector2_t tl, tr, bl, br;   // 3D box corners (top-left, top-right, bottom-left, bottom-right)
    Vector2_t head, foot;       // điểm giữa
    BOOL hasBones;
    Vector2_t bHead, bHips, bArmL, bArmR, bLegL, bLegR;
    BOOL visible;
} ESPPlayer_t;

static int  safeTeam(void *p) { int  t = 0; if (p) SafeRead((uintptr_t)p + OFF_PLAYER_TEAM, &t, sizeof(t)); return t; }
static BOOL safeBot (void *p) { bool b = false; if (p) SafeRead((uintptr_t)p + OFF_PLAYER_BOT, &b, sizeof(b)); return b; }

static void getNick(void *p, char *out, size_t maxLen) {
    out[0] = 0;
    if (!p || !p_get_nick) return;
    Il2CppString_t *s = p_get_nick(p, NULL);
    if (!s) return;
    int len = 0;
    if (!SafeRead((uintptr_t)s + 0x10, &len, sizeof(int)) || len <= 0) return;
    if (len > (int)maxLen) len = (int)maxLen - 1;
    for (int i = 0; i < len; i++) {
        uint16_t ch = 0;
        if (!SafeRead((uintptr_t)s + 0x14 + i * 2, &ch, sizeof(ch))) break;
        out[i] = (char)(ch & 0xFF);
    }
    out[len] = 0;
}

// ═════════════════════════════════════════════════════════════════════════════
// OVERLAY — 3D corner box, line, name, hp
// ═════════════════════════════════════════════════════════════════════════════
@interface SwiftESPOverlay : UIView
@property (nonatomic, assign) NSInteger activeCount;
@property (nonatomic, strong) NSArray<NSValue *> *snapshots;
- (void)updateWithPlayers:(const ESPPlayer_t *)players count:(NSInteger)count;
@end

@implementation SwiftESPOverlay
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) { self.backgroundColor = [UIColor clearColor]; self.userInteractionEnabled = NO; self.opaque = NO; }
    return self;
}
- (void)updateWithPlayers:(const ESPPlayer_t *)players count:(NSInteger)count {
    self.activeCount = count;
    NSMutableArray *arr = [NSMutableArray array];
    for (NSInteger i = 0; i < count; i++) {
        ESPPlayer_t p = players[i];
        [arr addObject:[NSValue valueWithBytes:&p objCType:@encode(ESPPlayer_t)]];
    }
    self.snapshots = arr;
    [self setNeedsDisplay];
}
- (void)drawText:(NSString *)text at:(CGPoint)pt color:(UIColor *)color size:(CGFloat)size {
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    ps.alignment = NSTextAlignmentCenter;
    NSDictionary *attrs = @{
        NSFontAttributeName: [UIFont boldSystemFontOfSize:size],
        NSForegroundColorAttributeName: color,
        NSStrokeColorAttributeName: [UIColor blackColor],
        NSStrokeWidthAttributeName: @(-2.5),
        NSParagraphStyleAttributeName: ps
    };
    [text drawInRect:CGRectMake(pt.x - 120, pt.y, 240, size + 4) withAttributes:attrs];
}
// ── 3D corner box — vẽ từng đoạn ngắn ở 4 góc, không vẽ full rect ────────────
- (void)drawCornerBox:(CGContextRef)ctx rect:(CGRect)r color:(UIColor *)color cornerLen:(CGFloat)len {
    CGContextSetStrokeColorWithColor(ctx, color.CGColor);
    CGContextSetLineWidth(ctx, 1.8);
    CGFloat x = r.origin.x, y = r.origin.y, w = r.size.width, h = r.size.height;
    // top-left
    CGContextMoveToPoint(ctx, x, y + len); CGContextAddLineToPoint(ctx, x, y); CGContextAddLineToPoint(ctx, x + len, y);
    // top-right
    CGContextMoveToPoint(ctx, x + w - len, y); CGContextAddLineToPoint(ctx, x + w, y); CGContextAddLineToPoint(ctx, x + w, y + len);
    // bottom-left
    CGContextMoveToPoint(ctx, x, y + h - len); CGContextAddLineToPoint(ctx, x, y + h); CGContextAddLineToPoint(ctx, x + len, y + h);
    // bottom-right
    CGContextMoveToPoint(ctx, x + w - len, y + h); CGContextAddLineToPoint(ctx, x + w, y + h); CGContextAddLineToPoint(ctx, x + w, y + h - len);
    CGContextStrokePath(ctx);
}
- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;
    CGContextClearRect(ctx, rect);
    [self drawText:[NSString stringWithFormat:@"%ld", (long)self.activeCount]
                at:CGPointMake(rect.size.width * 0.5, 38)
             color:[UIColor redColor] size:13];

    for (NSValue *val in self.snapshots) {
        ESPPlayer_t p; [val getValue:&p];
        if (!p.valid) continue;

        // ── box từ 4 góc đã tính sẵn (3D projection) ─────────────────────────
        CGRect r = CGRectMake(p.tl.x, p.tl.y, p.tr.x - p.tl.x, p.bl.y - p.tl.y);
        if (r.size.width < 6 || r.size.height < 12) {
            r = CGRectMake(p.head.x - 8, p.head.y, 16, fmaxf(24, p.foot.y - p.head.y));
        }

        UIColor *boxColor = [UIColor redColor];
        if (p.visible) boxColor = [UIColor greenColor];
        if (p.isBot)   boxColor = [UIColor cyanColor];
        if (p.isDead)  boxColor = [UIColor yellowColor];

        // ── 3D corner box ────────────────────────────────────────────────────
        CGFloat cl = fminf(r.size.width, r.size.height) * 0.28f;
        [self drawCornerBox:ctx rect:r color:boxColor cornerLen:cl];

        // ── line từ đáy màn hình lên chân ────────────────────────────────────
        CGContextSetStrokeColorWithColor(ctx, [boxColor colorWithAlphaComponent:0.7f].CGColor);
        CGContextSetLineWidth(ctx, 1.2);
        CGContextMoveToPoint(ctx, rect.size.width * 0.5, rect.size.height);
        CGContextAddLineToPoint(ctx, p.head.x, r.origin.y + r.size.height);
        CGContextStrokePath(ctx);

        // ── skeleton (nếu có) ────────────────────────────────────────────────
        if (p.hasBones) {
            CGContextSetStrokeColorWithColor(ctx, [UIColor whiteColor].CGColor);
            CGContextSetLineWidth(ctx, 1.3);
            CGContextMoveToPoint(ctx, p.bHead.x, p.bHead.y); CGContextAddLineToPoint(ctx, p.bHips.x, p.bHips.y);
            CGContextMoveToPoint(ctx, p.bHips.x, p.bHips.y); CGContextAddLineToPoint(ctx, p.bArmL.x, p.bArmL.y);
            CGContextMoveToPoint(ctx, p.bHips.x, p.bHips.y); CGContextAddLineToPoint(ctx, p.bArmR.x, p.bArmR.y);
            CGContextMoveToPoint(ctx, p.bHips.x, p.bHips.y); CGContextAddLineToPoint(ctx, p.bLegL.x, p.bLegL.y);
            CGContextMoveToPoint(ctx, p.bHips.x, p.bHips.y); CGContextAddLineToPoint(ctx, p.bLegR.x, p.bLegR.y);
            CGContextStrokePath(ctx);
        }

        // ── name ─────────────────────────────────────────────────────────────
        [self drawText:[NSString stringWithUTF8String:p.name]
                    at:CGPointMake(r.origin.x + r.size.width * 0.5, r.origin.y - 16)
                 color:boxColor size:11];

        // ── hp text ──────────────────────────────────────────────────────────
        NSString *s = [NSString stringWithFormat:@"%dm | %d/%d",
                       (int)p.dist, (int)p.hp, (int)p.maxHp];
        if (p.isDead) s = [s stringByAppendingString:@" [KNOCK]"];
        [self drawText:s at:CGPointMake(r.origin.x + r.size.width * 0.5, r.origin.y + r.size.height + 3)
                 color:boxColor size:10.5];

        // ── health bar dọc ───────────────────────────────────────────────────
        if (p.maxHp > 0) {
            float hpRatio = fmaxf(0, fminf(1, p.hp / p.maxHp));
            UIColor *hc = hpRatio > 0.6 ? [UIColor greenColor] : (hpRatio > 0.3 ? [UIColor yellowColor] : [UIColor redColor]);
            CGContextSetFillColorWithColor(ctx, [[UIColor blackColor] colorWithAlphaComponent:0.7f].CGColor);
            CGContextFillRect(ctx, CGRectMake(r.origin.x - 6, r.origin.y, 3.5, r.size.height));
            CGContextSetFillColorWithColor(ctx, hc.CGColor);
            CGContextFillRect(ctx, CGRectMake(r.origin.x - 6, r.origin.y + r.size.height * (1 - hpRatio),
                                              3.5, r.size.height * hpRatio));
        }
    }
}
@end

// ═════════════════════════════════════════════════════════════════════════════
// CONTROLLER
// ═════════════════════════════════════════════════════════════════════════════
@interface SwiftESPController : NSObject
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic, strong) SwiftESPOverlay *overlay;
+ (instancetype)shared;
- (void)start;
@end

@implementation SwiftESPController
+ (instancetype)shared {
    static SwiftESPController *inst = nil; static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[SwiftESPController alloc] init]; });
    return inst;
}
- (void)start {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *win = nil;
        for (UIWindow *w in [UIApplication sharedApplication].windows) if (w.isKeyWindow) { win = w; break; }
        if (!win) win = [UIApplication sharedApplication].windows.firstObject;
        if (!win) return;
        if (!self.overlay) {
            self.overlay = [[SwiftESPOverlay alloc] initWithFrame:win.bounds];
            self.overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [win addSubview:self.overlay];
        }
        if (!self.link) {
            self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
            [self.link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        }
    });
}
- (void)tick {
    @try {
        if (!self.overlay || gUnityBase == 0) return;
        if (!p_cam_main || !p_get_pos || !p_get_head_tf || !p_w2v) return;

        void *cam = p_cam_main(NULL);
        void *localP = p_local_player ? p_local_player(NULL) : NULL;
        void *match = p_cur_match ? p_cur_match(NULL) : NULL;
        if (!cam || !localP || !match) return;

        uintptr_t dictAddr = (uintptr_t)match + OFF_CUR_MATCH_DICT;
        uintptr_t entriesPtr = 0; int count = 0;
        if (!SafeReadPtr(dictAddr + 0x18, (void **)&entriesPtr)) return;
        if (!SafeReadInt(dictAddr + 0x20, &count) || count <= 0 || count > 200 || !entriesPtr) return;

        ESPPlayer_t outPlayers[50];
        memset(outPlayers, 0, sizeof(outPlayers));
        ESPPlayer_t *outPtr = outPlayers;
        __block NSInteger validCount = 0;

        Vector3_t localHead = {0,0,0};
        void *lHeadTf = p_get_head_tf(localP, NULL);
        if (lHeadTf) localHead = p_get_pos(lHeadTf, NULL);
        int localTeam = safeTeam(localP);

        for (int i = 0; i < count && validCount < 50; i++) {
            uintptr_t entryAddr = entriesPtr + i * 24;
            int hash = 0;
            if (!SafeReadInt(entryAddr, &hash) || hash < 0) continue;
            void *p = NULL;
            if (!SafeReadPtr(entryAddr + 16, &p) || !p || p == localP) continue;

            if (p_is_dieing && p_is_dieing(p, NULL)) continue;
            int team = safeTeam(p);
            if (team == localTeam) continue;

            void *hTf = p_get_head_tf(p, NULL);
            if (!hTf) continue;
            Vector3_t headPos = p_get_pos(hTf, NULL);
            Vector3_t footPos = headPos; footPos.y -= 1.8f;

            float dx = headPos.x - localHead.x, dy = headPos.y - localHead.y, dz = headPos.z - localHead.z;
            float dist = sqrtf(dx*dx + dy*dy + dz*dz);
            if (dist > 300.0f) continue;

            // ── project 2 điểm → 3D corner box ────────────────────────────────
            Vector3_t hsp = p_w2v(cam, headPos, NULL);
            Vector3_t fsp = p_w2v(cam, footPos, NULL);
            if (hsp.z < 0.1f || fsp.z < 0.1f) continue;

            float hgt = fabsf(fsp.y - hsp.y);
            float wid = hgt * 0.55f;
            float cx  = hsp.x;
            float cy  = hsp.y;

            ESPPlayer_t ep;
            memset(&ep, 0, sizeof(ep));
            ep.valid  = YES;
            ep.isBot  = safeBot(p);
            ep.team   = team;
            ep.hp     = p_get_hp ? (float)p_get_hp(p, NULL) : 0;
            ep.maxHp  = p_get_maxhp ? (float)p_get_maxhp(p, NULL) : 100;
            ep.isDead = p_is_dieing ? p_is_dieing(p, NULL) : false;
            ep.visible = p_is_visible ? p_is_visible(p, NULL) : YES;
            ep.dist   = dist;
            ep.head   = (Vector2_t){ cx, cy };
            ep.foot   = (Vector2_t){ fsp.x, fsp.y };
            ep.tl = (Vector2_t){ cx - wid * 0.5f, cy };
            ep.tr = (Vector2_t){ cx + wid * 0.5f, cy };
            ep.bl = (Vector2_t){ fsp.x - wid * 0.5f, fsp.y };
            ep.br = (Vector2_t){ fsp.x + wid * 0.5f, fsp.y };
            getNick(p, ep.name, sizeof(ep.name));

            // optional bones — tắt mặc định, chỉ bật nếu cần
            if (p_get_hip_tf && p_get_lankle && p_get_rankle && p_get_lhand && p_get_rhand) {
                void *bHip = p_get_hip_tf(p, NULL);
                void *bLA  = p_get_lankle(p, NULL);
                void *bRA  = p_get_rankle(p, NULL);
                void *bLH  = p_get_lhand(p, NULL);
                void *bRH  = p_get_rhand(p, NULL);
                if (bHip && bLA && bRA && bLH && bRH) {
                    Vector3_t ship = p_w2v(cam, p_get_pos(bHip, NULL), NULL);
                    Vector3_t sla  = p_w2v(cam, p_get_pos(bLA, NULL), NULL);
                    Vector3_t sra  = p_w2v(cam, p_get_pos(bRA, NULL), NULL);
                    Vector3_t slh  = p_w2v(cam, p_get_pos(bLH, NULL), NULL);
                    Vector3_t srh  = p_w2v(cam, p_get_pos(bRH, NULL), NULL);
                    if (sla.z > 0.1f && sra.z > 0.1f && slh.z > 0.1f && srh.z > 0.1f && ship.z > 0.1f) {
                        ep.hasBones = YES;
                        ep.bHead = (Vector2_t){ cx, cy };
                        ep.bHips = (Vector2_t){ ship.x, ship.y };
                        ep.bArmL = (Vector2_t){ slh.x,  slh.y  };
                        ep.bArmR = (Vector2_t){ srh.x,  srh.y  };
                        ep.bLegL = (Vector2_t){ sla.x,  sla.y  };
                        ep.bLegR = (Vector2_t){ sra.x,  sra.y  };
                    }
                }
            }
            outPtr[validCount++] = ep;
        }

        [self.overlay updateWithPlayers:outPtr count:validCount];
    } @catch (NSException *e) {
        // silent
    }
}
@end

// ═════════════════════════════════════════════════════════════════════════════
// RESOLVE + BOOT — KHÔNG HOOK, KHÔNG GHI, KHÔNG MENU
// ═════════════════════════════════════════════════════════════════════════════
static void ffResolveBase(void) {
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

    p_get_pos      = (fn_get_pos)      resolve_sym(RVA_TF_GET_POS);
    p_w2v          = (fn_w2v)          resolve_sym(RVA_WORLD_TO_VIEWPORT);
    p_cam_main     = (fn_cam_main)     resolve_sym(RVA_GET_MAIN_CAM);
    p_local_player = (fn_local_player) resolve_sym(RVA_CURRENT_LOCAL);
    p_cur_match    = (fn_cur_match)    resolve_sym(RVA_CURRENT_MATCH);
    p_get_hp       = (fn_get_hp)       resolve_sym(RVA_GET_HP);
    p_get_maxhp    = (fn_get_maxhp)    resolve_sym(RVA_GET_MAX_HP);
    p_get_nick     = (fn_get_nick)     resolve_sym(RVA_GET_NICKNAME);
    p_get_head_tf  = (fn_get_tf)       resolve_sym(RVA_GET_HEAD_TF);
    p_get_hip_tf   = (fn_get_tf)       resolve_sym(RVA_GET_HIP_TF);
    p_get_lankle   = (fn_get_tf)       resolve_sym(RVA_GET_L_ANKLE_TF);
    p_get_rankle   = (fn_get_tf)       resolve_sym(RVA_GET_R_ANKLE_TF);
    p_get_lhand    = (fn_get_tf)       resolve_sym(RVA_GET_L_HAND_TF);
    p_get_rhand    = (fn_get_tf)       resolve_sym(RVA_GET_R_HAND_TF);
    p_is_visible   = (fn_get_bool)     resolve_sym(RVA_GET_IS_VISIBLE);
    p_is_dieing    = (fn_get_bool)     resolve_sym(RVA_GET_IS_DIEING);
}

__attribute__((constructor))
static void ffBoot(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ffResolveBase();
        [[SwiftESPController shared] start];
    });
}
