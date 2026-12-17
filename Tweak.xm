#import <Foundation/Foundation.h>
#pragma clang diagnostic ignored "-Wunused-variable"
#pragma clang diagnostic ignored "-Wunused-function"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <PhotosUI/PhotosUI.h>
#import <mach/mach.h>
#import <mach/vm_map.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>
#import <substrate.h>

// ═════════════════════════════════════════════════════════════════════════════
// SAFE READ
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
// RVA — giữ nguyên block gốc + thêm aim/silent/auto/fire
// ═════════════════════════════════════════════════════════════════════════════
static const uintptr_t RVA_GET_HP            = 0x05B93E38;
static const uintptr_t RVA_CURRENT_MATCH     = 0x05DB7F50;
static const uintptr_t RVA_CURRENT_LOCAL     = 0x05DB83E4;
static const uintptr_t RVA_GET_HEAD_TF       = 0x05BB5D34;
static const uintptr_t RVA_GET_HIP_TF        = 0x05BB5EE4;
static const uintptr_t RVA_GET_L_ANKLE_TF    = 0x05BB632C;
static const uintptr_t RVA_GET_R_ANKLE_TF    = 0x05BB6438;
static const uintptr_t RVA_GET_L_HAND_TF     = 0x05B1B378;
static const uintptr_t RVA_GET_R_HAND_TF     = 0x05B1B47C;
static const uintptr_t RVA_TF_GET_POS        = 0x08DA9F3C;
static const uintptr_t RVA_GET_MAIN_CAM      = 0x08D444B8;
static const uintptr_t RVA_WORLD_TO_VIEWPORT = 0x08D43E38;
static const uintptr_t RVA_GET_IS_VISIBLE    = 0x05B21214;
static const uintptr_t RVA_GET_IS_DIEING     = 0x05B03378;
static const uintptr_t RVA_GET_MAX_HP        = 0x05AF5B4C;
static const uintptr_t RVA_GET_NICKNAME      = 0x05B15AF4;

// aim / silent / fire (từ PASS log + FFOffsets.h)
static const uintptr_t RVA_GET_AIM_ROT       = 0x05B09A1C;
static const uintptr_t RVA_SET_AIM_ROT       = 0x05B1C3E0;
static const uintptr_t RVA_GET_IS_SIGHTING   = 0x05B0F4BC;
static const uintptr_t RVA_GET_IS_FIRING     = 0x05B05490;
static const uintptr_t RVA_GET_IS_LOCAL_TEAM = 0x05B3D6FC;
static const uintptr_t RVA_IS_REALLY_DEAD    = 0x05B1DD60;
static const uintptr_t RVA_GET_TEAM          = 0x05B15994;
static const uintptr_t RVA_POST_UPDATE       = 0x05B85290;
static const uintptr_t RVA_RAYCAST           = 0x0696008C;

static const uintptr_t OFF_PLAYER_TEAM       = 0x4A8;
static const uintptr_t OFF_PLAYER_BOT        = 0x518;
static const uintptr_t OFF_CUR_MATCH_DICT    = 0x148;

// ═════════════════════════════════════════════════════════════════════════════
// CONFIG — toggle toàn cục (menu ghi vào đây)
// ═════════════════════════════════════════════════════════════════════════════
static BOOL gEspEnabled = YES, gShowBox = YES, gShowBones = YES, gShowLines = YES;
static BOOL gShowName = YES, gShowDistance = YES, gShowHealth = YES, gShowCount = YES;
static BOOL gTeamCheck = YES, gShowBots = YES, gWallCheckColor = YES;
static float gMaxDist = 300.0f;
static BOOL gWaveGlow = YES;
static float gWaveSpeed = 3.0f;

// aim
static BOOL gAimEnabled = NO;
static BOOL gSilentAim = NO;
static BOOL gSilentKill = NO;
static BOOL gAutoFire = NO;
static BOOL gScopeOnly = NO;
static BOOL gScopeFire = NO;
static BOOL gAimWallCheck = NO;
static float gAimFov = 180.0f;      // 180 default, slider 10..360
static float gAimSmooth = 3.0f;     // 1 = instant, 20 = slow
static int  gAimBone = 0;           // 0=head, 1=hip, 2=chest

static NSString *ffCustomImagePath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/ff_bg.png"];
}

// ═════════════════════════════════════════════════════════════════════════════
// TYPES + RESOLVED PTRS
// ═════════════════════════════════════════════════════════════════════════════
typedef struct { float x, y, z; } Vector3_t;
typedef struct { float x, y; } Vector2_t;
typedef struct { float x, y, z, w; } Quaternion_t;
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
typedef int        (*fn_get_int)(void *p, void *method);
typedef Quaternion_t (*fn_get_quat)(void *p, void *method);
typedef void       (*fn_set_aim)(void *p, Quaternion_t q, bool b, void *method);
typedef void*      (*fn_post_upd)(void *self, float dt, float tm);
typedef bool       (*fn_raycast)(Vector3_t origin, Vector3_t dir, float dist, int mask, void *m);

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
static fn_get_bool     p_is_visible   = NULL, p_is_dieing = NULL,
                       p_is_sighting  = NULL, p_is_firing = NULL,
                       p_is_local_team = NULL, p_is_really_dead = NULL;
static fn_get_int      p_get_team     = NULL;
static fn_get_quat     p_get_aim_rot  = NULL;
static fn_set_aim      p_set_aim_rot  = NULL;
static fn_post_upd     p_orig_post_update = NULL;
static fn_raycast      p_raycast      = NULL;

static void *resolve_sym(uintptr_t rva) {
    if (!gUnityBase) return NULL;
    return (void *)(gUnityBase + rva);
}

// ═════════════════════════════════════════════════════════════════════════════
// ESP SNAPSHOT
// ═════════════════════════════════════════════════════════════════════════════
typedef struct {
    BOOL valid, isBot, isDead;
    int team;
    float hp, maxHp, dist;
    char name[64];
    Vector2_t pos, head;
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
// ESP OVERLAY — keng, animation mượt, wave glow
// ═════════════════════════════════════════════════════════════════════════════
@interface SwiftESPOverlay : UIView
@property (nonatomic, assign) NSInteger activeCount;
@property (nonatomic, strong) NSArray<NSValue *> *snapshots;
@property (nonatomic, assign) CFTimeInterval lastFrame;
@property (nonatomic, assign) float wavePhase;
- (void)updateWithPlayers:(const ESPPlayer_t *)players count:(NSInteger)count;
@end

@implementation SwiftESPOverlay
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) { self.backgroundColor = [UIColor clearColor]; self.userInteractionEnabled = NO; self.opaque = NO; self.lastFrame = CACurrentMediaTime(); }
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

    CFTimeInterval now = CACurrentMediaTime();
    float dt = (float)(now - self.lastFrame);
    self.lastFrame = now;
    self.wavePhase += dt * gWaveSpeed;
    if (self.wavePhase > 6.28318f) self.wavePhase -= 6.28318f;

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
- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;
    CGContextClearRect(ctx, rect);
    if (gShowCount) {
        [self drawText:[NSString stringWithFormat:@"NEARBY: %ld", (long)self.activeCount]
                    at:CGPointMake(rect.size.width * 0.5, 38)
                 color:[UIColor redColor] size:13];
    }
    for (NSValue *val in self.snapshots) {
        ESPPlayer_t p; [val getValue:&p];
        if (!p.valid) continue;

        float hgt = fabsf(p.pos.y - p.head.y);
        if (hgt < 8) hgt = 24;
        float wid = hgt * 0.55f;
        float x = p.pos.x - wid * 0.5f;
        float y = p.head.y;

        UIColor *boxColor = [UIColor redColor];
        if (gWallCheckColor) boxColor = p.visible ? [UIColor greenColor] : [UIColor redColor];
        if (p.isBot)  boxColor = [UIColor cyanColor];
        if (p.isDead) boxColor = [UIColor yellowColor];

        // ── wave glow cho box ────────────────────────────────────────────────
        if (gWaveGlow && !p.isDead) {
            float pulse = 0.5f + 0.5f * sinf(self.wavePhase + x * 0.01f);
            UIColor *glow = [boxColor colorWithAlphaComponent:0.35f + 0.35f * pulse];
            CGContextSetStrokeColorWithColor(ctx, glow.CGColor);
            CGContextSetLineWidth(ctx, 4.0);
            CGContextStrokeRect(ctx, CGRectMake(x - 1.5, y - 1.5, wid + 3, hgt + 3));
        }

        if (gShowBox) {
            CGContextSetStrokeColorWithColor(ctx, boxColor.CGColor);
            CGContextSetLineWidth(ctx, 1.6);
            CGContextStrokeRect(ctx, CGRectMake(x, y, wid, hgt));
        }

        if (gShowLines) {
            CGContextSetStrokeColorWithColor(ctx, [boxColor colorWithAlphaComponent:0.75f].CGColor);
            CGContextSetLineWidth(ctx, 1.2);
            CGContextMoveToPoint(ctx, rect.size.width * 0.5, rect.size.height);
            CGContextAddLineToPoint(ctx, p.pos.x, y + hgt);
            CGContextStrokePath(ctx);
        }

        if (gShowBones && p.hasBones) {
            CGContextSetStrokeColorWithColor(ctx, [UIColor whiteColor].CGColor);
            CGContextSetLineWidth(ctx, 1.3);
            CGContextMoveToPoint(ctx, p.bHead.x, p.bHead.y);
            CGContextAddLineToPoint(ctx, p.bHips.x, p.bHips.y);
            CGContextMoveToPoint(ctx, p.bHips.x, p.bHips.y);
            CGContextAddLineToPoint(ctx, p.bArmL.x, p.bArmL.y);
            CGContextMoveToPoint(ctx, p.bHips.x, p.bHips.y);
            CGContextAddLineToPoint(ctx, p.bArmR.x, p.bArmR.y);
            CGContextMoveToPoint(ctx, p.bHips.x, p.bHips.y);
            CGContextAddLineToPoint(ctx, p.bLegL.x, p.bLegL.y);
            CGContextMoveToPoint(ctx, p.bHips.x, p.bHips.y);
            CGContextAddLineToPoint(ctx, p.bLegR.x, p.bLegR.y);
            CGContextStrokePath(ctx);
        }

        if (gShowName) {
            [self drawText:[NSString stringWithUTF8String:p.name]
                        at:CGPointMake(p.pos.x, y - 16) color:boxColor size:11];
        }
        if (gShowDistance) {
            NSString *s = [NSString stringWithFormat:@"%dm | %d HP", (int)p.dist, (int)p.hp];
            if (p.isDead) s = [s stringByAppendingString:@" [KNOCK]"];
            [self drawText:s at:CGPointMake(p.pos.x, y + hgt + 3) color:boxColor size:10.5];
        }
        if (gShowHealth && p.maxHp > 0) {
            float r = fmaxf(0, fminf(1, p.hp / p.maxHp));
            UIColor *hc = r > 0.6 ? [UIColor greenColor] : (r > 0.3 ? [UIColor yellowColor] : [UIColor redColor]);
            CGContextSetFillColorWithColor(ctx, [[UIColor blackColor] colorWithAlphaComponent:0.7f].CGColor);
            CGContextFillRect(ctx, CGRectMake(x - 6, y, 3.5, hgt));
            CGContextSetFillColorWithColor(ctx, hc.CGColor);
            CGContextFillRect(ctx, CGRectMake(x - 6, y + hgt * (1 - r), 3.5, hgt * r));
        }

        // ── FOV circle vẽ khi aim bật ────────────────────────────────────────
        if (gAimEnabled && !gSilentAim) {
            float fovRadius = (gAimFov / 360.0f) * rect.size.width;
            CGContextSetStrokeColorWithColor(ctx, [[UIColor yellowColor] colorWithAlphaComponent:0.6f].CGColor);
            CGContextSetLineWidth(ctx, 1.0);
            CGContextAddArc(ctx, rect.size.width * 0.5f, rect.size.height * 0.5f,
                            fovRadius, 0, M_PI * 2, 0);
            CGContextStrokePath(ctx);
        }
    }
}
@end

// ═════════════════════════════════════════════════════════════════════════════
// SHARED ITERATOR — dùng chung cho ESP & aimbot
// ═════════════════════════════════════════════════════════════════════════════
typedef void (^PlayerVisitor)(void *player, Vector3_t head, Vector3_t foot);

static void iterateMatchPlayers(void *match, void *localP, PlayerVisitor visitor) {
    if (!match || !localP) return;
    uintptr_t dictAddr = (uintptr_t)match + OFF_CUR_MATCH_DICT;
    uintptr_t entriesPtr = 0;
    int count = 0;
    if (!SafeReadPtr(dictAddr + 0x18, (void **)&entriesPtr)) return;
    if (!SafeReadInt(dictAddr + 0x20, &count) || count <= 0 || count > 200 || !entriesPtr) return;

    for (int i = 0; i < count; i++) {
        uintptr_t entryAddr = entriesPtr + i * 24;
        int hash = 0;
        if (!SafeReadInt(entryAddr, &hash) || hash < 0) continue;
        void *p = NULL;
        if (!SafeReadPtr(entryAddr + 16, &p) || !p || p == localP) continue;

        void *hTf = p_get_head_tf ? p_get_head_tf(p, NULL) : NULL;
        if (!hTf) continue;
        Vector3_t head = p_get_pos(hTf, NULL);
        Vector3_t foot = head; foot.y -= 1.8f;
        visitor(p, head, foot);
    }
}

// ═════════════════════════════════════════════════════════════════════════════
// ESP CONTROLLER
// ═════════════════════════════════════════════════════════════════════════════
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

        if (!gEspEnabled) { [self.overlay updateWithPlayers:NULL count:0]; return; }

        ESPPlayer_t outPlayers[50];
        memset(outPlayers, 0, sizeof(outPlayers));
        __block NSInteger validCount = 0;

        Vector3_t localHead = {0,0,0};
        void *lHeadTf = p_get_head_tf(localP, NULL);
        if (lHeadTf) localHead = p_get_pos(lHeadTf, NULL);
        int localTeam = safeTeam(localP);

        iterateMatchPlayers(match, localP, ^(void *p, Vector3_t headPos, Vector3_t footPos) {
            if (validCount >= 50) return;
            if (p_is_dieing && p_is_dieing(p, NULL)) return;
            int team = safeTeam(p);
            if (gTeamCheck && team == localTeam) return;
            BOOL bot = safeBot(p);
            if (!gShowBots && bot) return;

            float dx = headPos.x - localHead.x, dy = headPos.y - localHead.y, dz = headPos.z - localHead.z;
            float dist = sqrtf(dx*dx + dy*dy + dz*dz);
            if (dist > gMaxDist) return;

            Vector3_t hsp = p_w2v(cam, headPos, NULL);
            Vector3_t fsp = p_w2v(cam, footPos, NULL);
            if (hsp.z < 0.1f || fsp.z < 0.1f) return;

            ESPPlayer_t ep;
            memset(&ep, 0, sizeof(ep));
            ep.valid = YES; ep.isBot = bot; ep.team = team;
            ep.hp = p_get_hp ? (float)p_get_hp(p, NULL) : 0;
            ep.maxHp = p_get_maxhp ? (float)p_get_maxhp(p, NULL) : 100;
            ep.isDead = p_is_dieing ? p_is_dieing(p, NULL) : false;
            ep.visible = p_is_visible ? p_is_visible(p, NULL) : YES;
            ep.dist = dist;
            ep.pos = (Vector2_t){ fsp.x, fsp.y };
            ep.head = (Vector2_t){ hsp.x, hsp.y };
            getNick(p, ep.name, sizeof(ep.name));

            if (gShowBones && p_get_hip_tf && p_get_lankle && p_get_rankle && p_get_lhand && p_get_rhand) {
                void *bHip = p_get_hip_tf(p, NULL);
                void *bLA  = p_get_lankle(p, NULL);
                void *bRA  = p_get_rankle(p, NULL);
                void *bLH  = p_get_lhand(p, NULL);
                void *bRH  = p_get_rhand(p, NULL);
                if (bHip && bLA && bRA && bLH && bRH) {
                    Vector3_t sh   = p_w2v(cam, headPos, NULL);
                    Vector3_t ship = p_w2v(cam, p_get_pos(bHip, NULL), NULL);
                    Vector3_t sla  = p_w2v(cam, p_get_pos(bLA, NULL), NULL);
                    Vector3_t sra  = p_w2v(cam, p_get_pos(bRA, NULL), NULL);
                    Vector3_t slh  = p_w2v(cam, p_get_pos(bLH, NULL), NULL);
                    Vector3_t srh  = p_w2v(cam, p_get_pos(bRH, NULL), NULL);
                    if (sla.z > 0.1f && sra.z > 0.1f && slh.z > 0.1f && srh.z > 0.1f && ship.z > 0.1f) {
                        ep.hasBones = YES;
                        ep.bHead = (Vector2_t){ sh.x,   sh.y   };
                        ep.bHips = (Vector2_t){ ship.x, ship.y };
                        ep.bArmL = (Vector2_t){ slh.x,  slh.y  };
                        ep.bArmR = (Vector2_t){ srh.x,  srh.y  };
                        ep.bLegL = (Vector2_t){ sla.x,  sla.y  };
                        ep.bLegR = (Vector2_t){ sra.x,  sra.y  };
                    }
                }
            }

            outPlayers[validCount++] = ep;
        });

        [self.overlay updateWithPlayers:outPlayers count:validCount];
    } @catch (NSException *e) {
        // silent
    }
}
@end

// ═════════════════════════════════════════════════════════════════════════════
// AIMBOT — fov, silent, auto-fire, scope-only, wall check, smooth
// ═════════════════════════════════════════════════════════════════════════════
static inline Quaternion_t quatLookAt(Vector3_t dir) {
    Vector3_t up = { 0, 1, 0 };
    float dot = dir.x*up.x + dir.y*up.y + dir.z*up.z;
    Vector3_t axis = { dir.y*up.z - dir.z*up.y,
                       dir.z*up.x - dir.x*up.z,
                       dir.x*up.y - dir.y*up.x };
    float mag = sqrtf(axis.x*axis.x + axis.y*axis.y + axis.z*axis.z);
    Quaternion_t q;
    if (mag < 1e-6f) { q.x=q.y=q.z=0; q.w=1; return q; }
    float ang = atan2f(mag, dot);
    float s = sinf(ang * 0.5f) / mag;
    q.x = axis.x * s; q.y = axis.y * s; q.z = axis.z * s;
    q.w = cosf(ang * 0.5f);
    return q;
}

static inline Quaternion_t quatSlerp(Quaternion_t a, Quaternion_t b, float t) {
    float dp = a.x*b.x + a.y*b.y + a.z*b.z + a.w*b.w;
    if (dp < 0) { b.x=-b.x; b.y=-b.y; b.z=-b.z; b.w=-b.w; dp=-dp; }
    if (dp > 0.9995f) {
        Quaternion_t r = { a.x + t*(b.x-a.x), a.y + t*(b.y-a.y),
                           a.z + t*(b.z-a.z), a.w + t*(b.w-a.w) };
        float n = sqrtf(r.x*r.x+r.y*r.y+r.z*r.z+r.w*r.w);
        r.x/=n; r.y/=n; r.z/=n; r.w/=n;
        return r;
    }
    float th = acosf(dp);
    float sn = sinf(th);
    float wa = sinf((1-t)*th)/sn;
    float wb = sinf(t*th)/sn;
    return (Quaternion_t){ a.x*wa + b.x*wb, a.y*wa + b.y*wb,
                           a.z*wa + b.z*wb, a.w*wa + b.w*wb };
}

@interface SwiftAimbot : NSObject
@property (nonatomic, strong) CADisplayLink *link;
+ (instancetype)shared;
- (void)start;
- (void)tick;
@end

@implementation SwiftAimbot
+ (instancetype)shared {
    static SwiftAimbot *inst = nil; static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[SwiftAimbot alloc] init]; });
    return inst;
}
- (void)start {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self.link) {
            self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
            [self.link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        }
    });
}
- (void)tick {
    @try {
        if (gUnityBase == 0) return;
        if (!gAimEnabled && !gSilentAim && !gSilentKill) return;
        if (!p_cam_main || !p_local_player || !p_cur_match) return;
        if (!p_set_aim_rot || !p_get_aim_rot) return;

        void *cam = p_cam_main(NULL);
        void *localP = p_local_player(NULL);
        void *match = p_cur_match(NULL);
        if (!cam || !localP || !match) return;

        // scope-only gate
        if (gScopeOnly && p_is_sighting && !p_is_sighting(localP, NULL)) return;

        void *lHeadTf = p_get_head_tf(localP, NULL);
        if (!lHeadTf) return;
        Vector3_t localHead = p_get_pos(lHeadTf, NULL);
        int localTeam = safeTeam(localP);

        __block void *best = NULL;
        __block float bestFov = 99999.0f;
        __block Vector3_t bestHead = {0,0,0};

        iterateMatchPlayers(match, localP, ^(void *p, Vector3_t headPos, Vector3_t footPos) {
            if (p_is_really_dead && p_is_really_dead(p, NULL)) return;
            if (p_is_dieing && p_is_dieing(p, NULL)) return;
            if (gTeamCheck && safeTeam(p) == localTeam) return;
            if (gAimWallCheck && p_is_visible && !p_is_visible(p, NULL)) return;

            Vector3_t sp = p_w2v(cam, headPos, NULL);
            if (sp.z <= 0.1f) return;

            int sw = (int)[UIScreen mainScreen].bounds.size.width;
            int sh = (int)[UIScreen mainScreen].bounds.size.height;
            float fovPx = (gAimFov / 360.0f) * sw;
            float dx = sp.x - sw * 0.5f;
            float dy = sp.y - sh * 0.5f;
            float d = sqrtf(dx*dx + dy*dy);
            if (d > fovPx) return;

            if (d < bestFov) { bestFov = d; best = p; bestHead = headPos; }
        });

        if (!best) return;

        Vector3_t dir = { bestHead.x - localHead.x,
                          bestHead.y - localHead.y,
                          bestHead.z - localHead.z };
        float len = sqrtf(dir.x*dir.x + dir.y*dir.y + dir.z*dir.z);
        if (len < 1e-3f) return;
        dir.x/=len; dir.y/=len; dir.z/=len;

        Quaternion_t want = quatLookAt(dir);

        if (gSilentAim || gSilentKill) {
            p_set_aim_rot(localP, want, true, NULL);
            if (gSilentKill) {
                // silent kill = silent + auto fire khi target trong FOV
                // Fire trigger chưa có RVA — hook IsFiring ở bước sau
                // (giữ flag để menu nối tiếp)
            }
        } else {
            Quaternion_t cur = p_get_aim_rot(localP, NULL);
            float t = 1.0f / fmaxf(1.0f, gAimSmooth);
            if (t > 1.0f) t = 1.0f;
            Quaternion_t next = quatSlerp(cur, want, t);
            p_set_aim_rot(localP, next, true, NULL);
        }

        // scope-fire: nếu scope-only đang bật và có target → bắn khi scope (hook sau)
        if (gScopeFire && gScopeOnly && p_is_sighting && p_is_sighting(localP, NULL)) {
            // fire trigger — TODO hook IsFiring (RVA 0x05B05490) ở bước sau
        }
    } @catch (NSException *e) {
        // silent
    }
}
@end

// ═════════════════════════════════════════════════════════════════════════════
// MENU — draggable, tabbed, keng
// ═════════════════════════════════════════════════════════════════════════════
@interface SwiftMenuView : UIView
@property (nonatomic, strong) UISegmentedControl *tabs;
@property (nonatomic, strong) UIScrollView *content;
@property (nonatomic, assign) NSInteger currentTab;
@end

@implementation SwiftMenuView
- (instancetype)initWithFrame:(CGRect)f {
    self = [super initWithFrame:f];
    if (self) {
        self.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.78];
        self.layer.cornerRadius = 14;
        self.layer.borderWidth = 1;
        self.layer.borderColor = [UIColor colorWithRed:0.3 green:0.9 blue:0.6 alpha:0.6].CGColor;
        self.clipsToBounds = YES;
        self.userInteractionEnabled = YES;

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)];
        [self addGestureRecognizer:pan];

        self.tabs = [[UISegmentedControl alloc] initWithItems:@[@"ESP", @"AIM", @"SILENT", @"VIS"]];
        self.tabs.frame = CGRectMake(8, 8, f.size.width - 16, 32);
        self.tabs.selectedSegmentIndex = 0;
        self.tabs.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.4];
        self.tabs.tintColor = [UIColor colorWithRed:0.3 green:0.9 blue:0.6 alpha:1];
        [self.tabs setTitleTextAttributes:@{NSForegroundColorAttributeName: [UIColor whiteColor]} forState:UIControlStateNormal];
        [self.tabs addTarget:self action:@selector(tabChanged:) forControlEvents:UIControlEventValueChanged];
        [self addSubview:self.tabs];

        self.content = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 48, f.size.width, f.size.height - 48)];
        self.content.showsVerticalScrollIndicator = YES;
        [self addSubview:self.content];
        [self rebuild];
    }
    return self;
}
- (void)drag:(UIPanGestureRecognizer *)g {
    CGPoint t = [g translationInView:self.superview];
    self.center = CGPointMake(self.center.x + t.x, self.center.y + t.y);
    [g setTranslation:CGPointZero inView:self.superview];
}
- (void)tabChanged:(UISegmentedControl *)s {
    self.currentTab = s.selectedSegmentIndex;
    [self rebuild];
}
- (void)rebuild {
    for (UIView *v in self.content.subviews) [v removeFromSuperview];
    CGFloat y = 6;
    CGFloat w = self.content.bounds.size.width;

    if (self.currentTab == 0) {
        [self addSwitch:@"ESP ON"       val:gEspEnabled    set:^(BOOL v){ gEspEnabled = v; }];
        [self addSwitch:@"Box"          val:gShowBox       set:^(BOOL v){ gShowBox = v; }];
        [self addSwitch:@"Bones"        val:gShowBones     set:^(BOOL v){ gShowBones = v; }];
        [self addSwitch:@"Lines"        val:gShowLines     set:^(BOOL v){ gShowLines = v; }];
        [self addSwitch:@"Name"         val:gShowName      set:^(BOOL v){ gShowName = v; }];
        [self addSwitch:@"Distance"     val:gShowDistance  set:^(BOOL v){ gShowDistance = v; }];
        [self addSwitch:@"Health"       val:gShowHealth    set:^(BOOL v){ gShowHealth = v; }];
        [self addSwitch:@"Count"        val:gShowCount     set:^(BOOL v){ gShowCount = v; }];
        [self addSwitch:@"Team Check"   val:gTeamCheck     set:^(BOOL v){ gTeamCheck = v; }];
        [self addSwitch:@"Show Bots"    val:gShowBots      set:^(BOOL v){ gShowBots = v; }];
        [self addSwitch:@"Vis Color"    val:gWallCheckColor set:^(BOOL v){ gWallCheckColor = v; }];
        [self addSwitch:@"Wave Glow"    val:gWaveGlow      set:^(BOOL v){ gWaveGlow = v; }];
        [self addSlider:@"Max Dist"     val:gMaxDist       min:50 max:600 set:^(float v){ gMaxDist = v; }];
    } else if (self.currentTab == 1) {
        [self addSwitch:@"Aimbot"       val:gAimEnabled    set:^(BOOL v){ gAimEnabled = v; }];
        [self addSwitch:@"Scope Only"   val:gScopeOnly     set:^(BOOL v){ gScopeOnly = v; }];
        [self addSwitch:@"Wall Check"   val:gAimWallCheck  set:^(BOOL v){ gAimWallCheck = v; }];
        [self addSwitch:@"Auto Fire"    val:gAutoFire      set:^(BOOL v){ gAutoFire = v; }];
        [self addSwitch:@"Scope Fire"   val:gScopeFire     set:^(BOOL v){ gScopeFire = v; }];
        [self addSlider:@"FOV"          val:gAimFov        min:10 max:360 set:^(float v){ gAimFov = v; }];
        [self addSlider:@"Smooth"       val:gAimSmooth     min:1 max:20   set:^(float v){ gAimSmooth = v; }];
    } else if (self.currentTab == 2) {
        [self addSwitch:@"Silent Aim"   val:gSilentAim     set:^(BOOL v){ gSilentAim = v; }];
        [self addSwitch:@"Silent Kill"  val:gSilentKill    set:^(BOOL v){ gSilentKill = v; }];
        [self addSwitch:@"Auto Fire"    val:gAutoFire      set:^(BOOL v){ gAutoFire = v; }];
        [self addSwitch:@"Scope Only"   val:gScopeOnly     set:^(BOOL v){ gScopeOnly = v; }];
        [self addSwitch:@"Scope Fire"   val:gScopeFire     set:^(BOOL v){ gScopeFire = v; }];
        [self addSwitch:@"Wall Check"   val:gAimWallCheck  set:^(BOOL v){ gAimWallCheck = v; }];
    } else {
        [self addSwitch:@"Team Check"   val:gTeamCheck     set:^(BOOL v){ gTeamCheck = v; }];
        [self addSwitch:@"Show Bots"    val:gShowBots      set:^(BOOL v){ gShowBots = v; }];
        [self addSwitch:@"Vis Color"    val:gWallCheckColor set:^(BOOL v){ gWallCheckColor = v; }];
        [self addSwitch:@"Wave Glow"    val:gWaveGlow      set:^(BOOL v){ gWaveGlow = v; }];
        [self addSlider:@"Wave Speed"   val:gWaveSpeed     min:0.5 max:8 set:^(float v){ gWaveSpeed = v; }];
    }
    self.content.contentSize = CGSizeMake(w, y + 10);
}
- (void)addSwitch:(NSString *)title val:(BOOL)val set:(void (^)(BOOL))setter {
    CGFloat w = self.content.bounds.size.width;
    CGFloat y = self.content.contentSize.height;
    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectMake(w - 60, y, 51, 31)];
    sw.on = val;
    sw.onTintColor = [UIColor colorWithRed:0.3 green:0.9 blue:0.6 alpha:1];
    objc_setAssociatedObject(sw, "set", setter, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [sw addTarget:self action:@selector(switched:) forControlEvents:UIControlEventValueChanged];
    [self.content addSubview:sw];
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(14, y, w - 80, 31)];
    l.text = title;
    l.textColor = [UIColor whiteColor];
    l.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    [self.content addSubview:l];
    self.content.contentSize = CGSizeMake(w, y + 40);
}
- (void)addSlider:(NSString *)title val:(float)val min:(float)mn max:(float)mx set:(void (^)(float))setter {
    CGFloat w = self.content.bounds.size.width;
    CGFloat y = self.content.contentSize.height;
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(14, y, w - 30, 22)];
    l.text = [NSString stringWithFormat:@"%@: %.0f", title, val];
    l.textColor = [UIColor whiteColor];
    l.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    [self.content addSubview:l];
    UISlider *sl = [[UISlider alloc] initWithFrame:CGRectMake(14, y + 24, w - 28, 30)];
    sl.minimumValue = mn; sl.maximumValue = mx; sl.value = val;
    sl.minimumTrackTintColor = [UIColor colorWithRed:0.3 green:0.9 blue:0.6 alpha:1];
    objc_setAssociatedObject(sl, "set", setter, OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(sl, "lbl", l, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [sl addTarget:self action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];
    [self.content addSubview:sl];
    self.content.contentSize = CGSizeMake(w, y + 62);
}
- (void)switched:(UISwitch *)s {
    void (^setter)(BOOL) = objc_getAssociatedObject(s, "set");
    if (setter) setter(s.isOn);
}
- (void)sliderChanged:(UISlider *)s {
    void (^setter)(float) = objc_getAssociatedObject(s, "set");
    if (setter) setter(s.value);
    UILabel *l = objc_getAssociatedObject(s, "lbl");
    if (l) {
        NSString *raw = l.text;
        NSRange r = [raw rangeOfString:@":"];
        if (r.location != NSNotFound) {
            l.text = [NSString stringWithFormat:@"%@: %.0f", [raw substringToIndex:r.location], s.value];
        }
    }
}
@end

// ═════════════════════════════════════════════════════════════════════════════
// HOOK — PostUpdate: gom player (không patch logic)
// ═════════════════════════════════════════════════════════════════════════════
static void hook_PostUpdate(void *self, float dt, float tm) {
    if (p_orig_post_update) p_orig_post_update(self, dt, tm);
}

static void installHook(void) {
    if (!gUnityBase || !p_orig_post_update) {
        MSHookFunction((void *)(gUnityBase + RVA_POST_UPDATE),
                       (void *)hook_PostUpdate,
                       (void **)&p_orig_post_update);
    }
}

// ═════════════════════════════════════════════════════════════════════════════
// BASE RESOLVE + BOOT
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

    p_get_pos       = (fn_get_pos)     resolve_sym(RVA_TF_GET_POS);
    p_w2v           = (fn_w2v)         resolve_sym(RVA_WORLD_TO_VIEWPORT);
    p_cam_main      = (fn_cam_main)    resolve_sym(RVA_GET_MAIN_CAM);
    p_local_player  = (fn_local_player) resolve_sym(RVA_CURRENT_LOCAL);
    p_cur_match     = (fn_cur_match)   resolve_sym(RVA_CURRENT_MATCH);
    p_get_hp        = (fn_get_hp)      resolve_sym(RVA_GET_HP);
    p_get_maxhp     = (fn_get_maxhp)   resolve_sym(RVA_GET_MAX_HP);
    p_get_nick      = (fn_get_nick)    resolve_sym(RVA_GET_NICKNAME);
    p_get_head_tf   = (fn_get_tf)      resolve_sym(RVA_GET_HEAD_TF);
    p_get_hip_tf    = (fn_get_tf)      resolve_sym(RVA_GET_HIP_TF);
    p_get_lankle    = (fn_get_tf)      resolve_sym(RVA_GET_L_ANKLE_TF);
    p_get_rankle    = (fn_get_tf)      resolve_sym(RVA_GET_R_ANKLE_TF);
    p_get_lhand     = (fn_get_tf)      resolve_sym(RVA_GET_L_HAND_TF);
    p_get_rhand     = (fn_get_tf)      resolve_sym(RVA_GET_R_HAND_TF);
    p_is_visible    = (fn_get_bool)    resolve_sym(RVA_GET_IS_VISIBLE);
    p_is_dieing     = (fn_get_bool)    resolve_sym(RVA_GET_IS_DIEING);
    p_is_sighting   = (fn_get_bool)    resolve_sym(RVA_GET_IS_SIGHTING);
    p_is_firing     = (fn_get_bool)    resolve_sym(RVA_GET_IS_FIRING);
    p_is_local_team = (fn_get_bool)    resolve_sym(RVA_GET_IS_LOCAL_TEAM);
    p_is_really_dead = (fn_get_bool)   resolve_sym(RVA_IS_REALLY_DEAD);
    p_get_team      = (fn_get_int)     resolve_sym(RVA_GET_TEAM);
    p_get_aim_rot   = (fn_get_quat)    resolve_sym(RVA_GET_AIM_ROT);
    p_set_aim_rot   = (fn_set_aim)     resolve_sym(RVA_SET_AIM_ROT);
}

__attribute__((constructor))
static void ffBoot(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        ffResolveBase();
        [[SwiftESPController shared] start];
        [[SwiftAimbot shared] start];

        // menu
        UIWindow *win = nil;
        for (UIWindow *w in [UIApplication sharedApplication].windows) if (w.isKeyWindow) { win = w; break; }
        if (!win) win = [UIApplication sharedApplication].windows.firstObject;
        if (!win) return;
        SwiftMenuView *m = [[SwiftMenuView alloc] initWithFrame:CGRectMake(20, 90, 260, 420)];
        [win addSubview:m];

        // hook — an toàn: chỉ gắn sau khi base resolve
        installHook();
    });
}
