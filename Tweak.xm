#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <PhotosUI/PhotosUI.h>
#import <AdSupport/AdSupport.h>
#import <Security/Security.h>
#import <mach/mach.h>
#import <mach/vm_map.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <sys/sysctl.h>
#import <sys/stat.h>
#import <sys/ptrace.h>
#import <libproc.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <substrate.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <unistd.h>
#include <math.h>
#include <string.h>
#include <errno.h>
#include <pthread.h>
#include <vector>
#include <string>

#ifndef PT_DENY_ATTACH
#define PT_DENY_ATTACH 31
#endif

// ============================================================================
// 1. OFFSETS (FFOffsets.h v31)
// ============================================================================
static const uintptr_t OFF_PLAYER_NICKNAME        = 0x508;
static const uintptr_t OFF_PLAYER_TEAM_INDEX      = 0x4A8;
static const uintptr_t OFF_PLAYER_IS_DEAD         = 0xB04;
static const uintptr_t OFF_PLAYER_IS_BOT          = 0x518;
static const uintptr_t OFF_PLAYER_GAMEOBJECT      = 0x13F8;
static const uintptr_t OFF_PLAYER_SPEED           = 0x5D8;
static const uintptr_t OFF_PLAYER_PHYS_POSE       = 0x2A54;

// Bone pointers (ITransformNode*)
static const uintptr_t OFF_BONE_SPINE             = 0xA80;
static const uintptr_t OFF_BONE_SHOULDER          = 0xA88;
static const uintptr_t OFF_BONE_RIGHT_LEG         = 0xA90;
static const uintptr_t OFF_BONE_HEAD              = 0xA98;
static const uintptr_t OFF_BONE_HIPS              = 0xAA0;
static const uintptr_t OFF_BONE_LEG_L             = 0x2580;
static const uintptr_t OFF_BONE_LEG_R             = 0x2588;
static const uintptr_t OFF_BONE_ARM_L             = 0x2590;
static const uintptr_t OFF_BONE_ARM_R             = 0x2598;
static const uintptr_t OFF_BONE_FOOT_L            = 0x25A0;
static const uintptr_t OFF_BONE_FOOT_R            = 0x25A8;
static const uintptr_t OFF_BONE_HAND_L            = 0x25B0;
static const uintptr_t OFF_BONE_HAND_R            = 0x25B8;
static const uintptr_t OFF_BONE_NECK              = 0x25C0;

// Function RVAs
static const uintptr_t RVA_PLAYER_POSTUPDATE      = 0x5B85290;
static const uintptr_t RVA_PLAYER_GET_CURHP       = 0x5B93E38;
static const uintptr_t RVA_PLAYER_GET_MAXHP       = 0x5AF5B4C;
static const uintptr_t RVA_PLAYER_GET_NICKNAME    = 0x5B15AF4;
static const uintptr_t RVA_PLAYER_GET_TEAM        = 0x5B15994;
static const uintptr_t RVA_PLAYER_IS_REALLY_DEAD  = 0x5B1DD60;
static const uintptr_t RVA_PLAYER_SET_AIMROT      = 0x5B1C3E0;
static const uintptr_t RVA_PLAYER_GET_CHESTPOS    = 0x5AF85D4;
static const uintptr_t RVA_GF_CURRENT_LOCAL_PLAYER= 0x5DB83E4;
static const uintptr_t RVA_UNITY_CAMERA_MAIN      = 0x8D444B8;
static const uintptr_t RVA_UNITY_W2S              = 0x8D439C4;
static const uintptr_t RVA_UNITY_TF_GET_POS       = 0x8DA9F3C;
static const uintptr_t RVA_UNITY_GO_GET_TRANSFORM = 0x8D9CB94;
static const uintptr_t RVA_UNITY_QP_LOOKROT       = 0x8D8F2CC;

// ============================================================================
// 2. CONFIG & THEMES
// ============================================================================
static BOOL gEspEnabled = YES;
static BOOL gShowBox = YES;
static BOOL gShowBones = YES;
static BOOL gShowLines = YES;
static BOOL gShowName = YES;
static BOOL gShowDistance = YES;
static BOOL gShowHealth = YES;
static BOOL gShowCount = YES;
static BOOL gTeamCheck = YES;
static BOOL gShowBots = YES;
static BOOL gWallCheckColor = YES;
static float gMaxDist = 300.0f;

static BOOL gAimEnabled = YES;
static BOOL gAimTeamCheck = YES;
static BOOL gAimWallCheck = YES;
static float gAimFov = 120.0f;
static float gAimSmooth = 6.0f;
static int gAimBone = 0; // 0=head, 1=neck, 2=chest, 3=hips
static BOOL gAimHold = NO;

static BOOL gFlyEnabled = NO;
static float gFlySpeed = 20.0f;
static BOOL gShieldEnabled = YES;

static BOOL gWaveGlow = YES;
static float gWaveSpeed = 3.0f;

static NSString *ffCustomImagePath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/ff_bg.png"];
}

// ============================================================================
// 3. DATA STRUCTURES & ENGINE POINTERS
// ============================================================================
typedef struct { float x, y, z; } Vector3_t;
typedef struct { float x, y, z, w; } Quaternion_t;

typedef struct {
    char klass[0x10];
    int32_t length;
    uint16_t chars[1];
} Il2CppString_t;

static uintptr_t gUnityBase = 0;
static uintptr_t gSlide = 0;

// Fn pointers
typedef Vector3_t (*fn_get_pos)(void *tf);
typedef void *(*fn_go_tf)(void *go);
typedef Vector3_t (*fn_w2s)(void *cam, Vector3_t pos, int eye);
typedef void *(*fn_cam_main)(void);
typedef void *(*fn_local_player)(void);
typedef int (*fn_get_hp)(void *p);
typedef int (*fn_get_maxhp)(void *p);
typedef Il2CppString_t *(*fn_get_nick)(void *p);
typedef int (*fn_get_team)(void *p);
typedef void (*fn_post_update)(void *p, float a, float b);
typedef Vector3_t (*fn_get_chest)(void *p);
typedef void (*fn_set_aim)(void *p, Quaternion_t q, bool a);

static fn_get_pos p_get_pos = NULL;
static fn_go_tf p_go_tf = NULL;
static fn_w2s p_w2s = NULL;
static fn_cam_main p_cam_main = NULL;
static fn_local_player p_local_player = NULL;
static fn_get_hp p_get_hp = NULL;
static fn_get_maxhp p_get_maxhp = NULL;
static fn_get_nick p_get_nick = NULL;
static fn_get_team p_get_team = NULL;
static fn_post_update p_post_update = NULL;
static fn_get_chest p_get_chest = NULL;
static fn_set_aim p_set_aim = NULL;

static std::vector<void *> gPlayers;
static pthread_mutex_t gPlayerLock = PTHREAD_MUTEX_INITIALIZER;

static void *resolve_sym(uintptr_t rva) {
    return (void *)(gUnityBase + rva);
}

// ============================================================================
// 4. ESP PLAYER DATA
// ============================================================================
typedef struct {
    BOOL valid;
    BOOL isBot;
    int team;
    float hp, maxHp, dist;
    char name[64];
    Vector2_t pos, head;
    BOOL hasBones;
    Vector2_t bHead, bNeck, bSpine, bHips;
    Vector2_t bArmL, bArmR, bLegL, bLegR;
    Vector2_t bFootL, bFootR;
    BOOL visible;
} ESPPlayer_t;

static BOOL isPlayerAlive(void *p) {
    if (!p || !p_get_hp || !p_get_maxhp) return NO;
    return p_get_hp(p) > 0;
}

static BOOL isPlayerDead(void *p) {
    if (!p) return YES;
    return *(bool *)((uintptr_t)p + OFF_PLAYER_IS_DEAD);
}

static BOOL isPlayerBot(void *p) {
    if (!p) return NO;
    return *(bool *)((uintptr_t)p + OFF_PLAYER_IS_BOT);
}

static int getPlayerTeam(void *p) {
    if (!p) return 0;
    return *(int *)((uintptr_t)p + OFF_PLAYER_TEAM_INDEX);
}

static void getPlayerName(void *p, char *out, size_t maxLen) {
    out[0] = '\0';
    if (!p || !p_get_nick) return;
    Il2CppString_t *s = p_get_nick(p);
    if (!s) return;
    int len = s->length;
    if (len <= 0) return;
    size_t toRead = MIN((size_t)len, maxLen - 1);
    for (size_t i = 0; i < toRead; i++) {
        out[i] = (char)(s->chars[i] & 0xFF);
    }
    out[toRead] = '\0';
}

// ============================================================================
// 5. HOOK POSTUPDATE TO COLLECT PLAYERS
// ============================================================================
static void (*orig_PostUpdate)(void *p, float a, float b) = NULL;
static void hook_PostUpdate(void *p, float a, float b) {
    if (orig_PostUpdate) orig_PostUpdate(p, a, b);
    if (!p) return;
    pthread_mutex_lock(&gPlayerLock);
    if (gPlayers.size() < 100) {
        bool found = false;
        for (void *x : gPlayers) if (x == p) { found = true; break; }
        if (!found) gPlayers.push_back(p);
    }
    pthread_mutex_unlock(&gPlayerLock);
}

// ============================================================================
// 6. ESP OVERLAY & DRAWING LOGIC
// ============================================================================
@interface SwiftESPOverlay : UIView
@property (nonatomic, assign) NSInteger activeCount;
@property (nonatomic, strong) NSArray<NSValue *> *snapshots;
- (void)updateWithPlayers:(const ESPPlayer_t *)players count:(NSInteger)count;
@end

@implementation SwiftESPOverlay
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
    }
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

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;
    CGContextClearRect(ctx, rect);

    // Count
    if (gShowCount) {
        NSString *cnt = [NSString stringWithFormat:@"Swift Software | Nearby: %ld", (long)self.activeCount];
        [cnt drawAtPoint:CGPointMake(20, 48) withAttributes:@{
            NSFontAttributeName: [UIFont boldSystemFontOfSize:13],
            NSForegroundColorAttributeName: [UIColor whiteColor],
            NSBackgroundColorAttributeName: [[UIColor blackColor] colorWithAlphaComponent:0.6]
        }];
    }

    for (NSValue *val in self.snapshots) {
        ESPPlayer_t p;
        [val getValue:&p];
        if (!p.valid) continue;

        float hgt = fabsf(p.pos.y - p.head.y);
        if (hgt < 6) hgt = 20;
        float wid = hgt * 0.55f;
        float x = p.pos.x - wid * 0.5f;
        float y = p.head.y;

        // Color logic based on state
        UIColor *boxColor = [UIColor redColor];
        if (gWallCheckColor) {
            boxColor = p.visible ? [UIColor greenColor] : [UIColor redColor];
        }
        if (p.isBot) boxColor = [UIColor cyanColor];
        if (p.hp <= 0) boxColor = [UIColor yellowColor]; // knocked/dead

        // Box
        if (gShowBox) {
            CGContextSetStrokeColorWithColor(ctx, boxColor.CGColor);
            CGContextSetLineWidth(ctx, 1.5);
            CGContextStrokeRect(ctx, CGRectMake(x, y, wid, hgt));
        }

        // Tracer
        if (gShowLines) {
            CGContextSetStrokeColorWithColor(ctx, [boxColor colorWithAlphaComponent:0.7f].CGColor);
            CGContextMoveToPoint(ctx, rect.size.width * 0.5, rect.size.height);
            CGContextAddLineToPoint(ctx, p.pos.x, y + hgt);
            CGContextStrokePath(ctx);
        }

        // Bones
        if (gShowBones && p.hasBones) {
            CGContextSetStrokeColorWithColor(ctx, [UIColor whiteColor].CGColor);
            CGContextSetLineWidth(ctx, 1.2);
            CGContextMoveToPoint(ctx, p.bHead.x, p.bHead.y);
            CGContextAddLineToPoint(ctx, p.bNeck.x, p.bNeck.y);
            CGContextAddLineToPoint(ctx, p.bSpine.x, p.bSpine.y);
            CGContextAddLineToPoint(ctx, p.bHips.x, p.bHips.y);
            CGContextMoveToPoint(ctx, p.bSpine.x, p.bSpine.y);
            CGContextAddLineToPoint(ctx, p.bArmL.x, p.bArmL.y);
            CGContextMoveToPoint(ctx, p.bSpine.x, p.bSpine.y);
            CGContextAddLineToPoint(ctx, p.bArmR.x, p.bArmR.y);
            CGContextMoveToPoint(ctx, p.bHips.x, p.bHips.y);
            CGContextAddLineToPoint(ctx, p.bLegL.x, p.bLegL.y);
            CGContextAddLineToPoint(ctx, p.bFootL.x, p.bFootL.y);
            CGContextMoveToPoint(ctx, p.bHips.x, p.bHips.y);
            CGContextAddLineToPoint(ctx, p.bLegR.x, p.bLegR.y);
            CGContextAddLineToPoint(ctx, p.bFootR.x, p.bFootR.y);
            CGContextStrokePath(ctx);
        }

        // Name + Distance
        if (gShowName || gShowDistance) {
            NSString *info = [NSString stringWithFormat:@"%s [%dm]", p.name, (int)p.dist];
            [info drawAtPoint:CGPointMake(x, MAX(0, y - 15)) withAttributes:@{
                NSFontAttributeName: [UIFont boldSystemFontOfSize:10.5],
                NSForegroundColorAttributeName: boxColor
            }];
        }

        // Health Bar
        if (gShowHealth && p.maxHp > 0) {
            float r = p.hp / p.maxHp;
            r = fmaxf(0, fminf(1, r));
            UIColor *hpColor = r > 0.6 ? [UIColor greenColor] : (r > 0.3 ? [UIColor yellowColor] : [UIColor redColor]);
            CGContextSetFillColorWithColor(ctx, [UIColor blackColor].CGColor);
            CGContextFillRect(ctx, CGRectMake(x - 5, y, 3, hgt));
            CGContextSetFillColorWithColor(ctx, hpColor.CGColor);
            CGContextFillRect(ctx, CGRectMake(x - 5, y + hgt * (1 - r), 3, hgt * r));
        }
    }
}
@end

// ============================================================================
// 7. ESP CONTROLLER + AIMBOT LOGIC
// ============================================================================
@interface SwiftESPController : NSObject
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic, strong) SwiftESPOverlay *overlay;
@property (nonatomic, strong) CAShapeLayer *fovLayer;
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
        for (UIWindow *w in [UIApplication sharedApplication].windows) {
            if (w.isKeyWindow) { win = w; break; }
        }
        if (!win) win = [UIApplication sharedApplication].windows.firstObject;
        if (!win) return;
        if (!self.overlay) {
            self.overlay = [[SwiftESPOverlay alloc] initWithFrame:win.bounds];
            self.overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [win addSubview:self.overlay];
        }
        if (!self.fovLayer) {
            self.fovLayer = [CAShapeLayer layer];
            self.fovLayer.strokeColor = [UIColor whiteColor].CGColor;
            self.fovLayer.fillColor = [UIColor clearColor].CGColor;
            self.fovLayer.lineWidth = 1.5;
            [win.layer addSublayer:self.fovLayer];
        }
        if (!self.link) {
            self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
            [self.link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        }
    });
}

- (void)tick {
    if (!self.overlay) return;

    // Clear player list each frame? No, PostUpdate repopulates; we keep list but filter dead/old.
    if (gUnityBase == 0 || !p_local_player || !p_cam_main) {
        [self.overlay updateWithPlayers:NULL count:0];
        return;
    }

    void *cam = p_cam_main();
    void *localP = p_local_player();
    if (!cam || !localP) return;

    int localTeam = getPlayerTeam(localP);
    CGSize scr = self.overlay.bounds.size;

    // FOV Circle
    if (gAimEnabled) {
        CGFloat cx = scr.width / 2.0;
        CGFloat cy = scr.height / 2.0;
        UIBezierPath *path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(cx, cy)
                                                            radius:gAimFov
                                                        startAngle:0 endAngle:M_PI*2 clockwise:YES];
        self.fovLayer.path = path.CGPath;
        self.fovLayer.position = CGPointZero;
        self.fovLayer.hidden = NO;
    } else {
        self.fovLayer.hidden = YES;
    }

    ESPPlayer_t outPlayers[50];
    memset(outPlayers, 0, sizeof(outPlayers));
    NSInteger validCount = 0;

    void *bestAimTarget = NULL;
    float bestAimDist = 999999.0f;

    pthread_mutex_lock(&gPlayerLock);
    std::vector<void *> snapshot = gPlayers;
    pthread_mutex_unlock(&gPlayerLock);

    for (void *p : snapshot) {
        if (!p || p == localP) continue;
        if (isPlayerDead(p) || !isPlayerAlive(p)) continue;

        int team = getPlayerTeam(p);
        if (gTeamCheck && team == localTeam) continue;
        BOOL bot = isPlayerBot(p);
        if (!gShowBots && bot) continue;

        // Get Transform
        void *go = *(void **)((uintptr_t)p + OFF_PLAYER_GAMEOBJECT);
        if (!go || !p_go_tf) continue;
        void *tf = p_go_tf(go);
        if (!tf) continue;

        Vector3_t pos = p_get_pos(tf);
        Vector3_t headPos = pos;
        if (p_get_pos && *(void **)((uintptr_t)p + OFF_BONE_HEAD)) {
            headPos = p_get_pos(*(void **)((uintptr_t)p + OFF_BONE_HEAD));
            headPos.y += 0.2f; // slight offset above head
        } else {
            headPos.y += 1.8f;
        }

        // Distance from local player
        void *localGo = *(void **)((uintptr_t)localP + OFF_PLAYER_GAMEOBJECT);
        if (!localGo || !p_go_tf) continue;
        void *localTf = p_go_tf(localGo);
        if (!localTf) continue;
        Vector3_t localPos = p_get_pos(localTf);

        float dx = pos.x - localPos.x;
        float dy = pos.y - localPos.y;
        float dz = pos.z - localPos.z;
        float dist = sqrtf(dx*dx + dy*dy + dz*dz);
        if (dist > gMaxDist) continue;

        // World to screen
        if (!p_w2s) continue;
        Vector3_t sp = p_w2s(cam, pos, 0);
        Vector3_t hsp = p_w2s(cam, headPos, 0);
        if (sp.z < 0.1f || hsp.z < 0.1f) continue;

        ESPPlayer_t ep;
        memset(&ep, 0, sizeof(ep));
        ep.valid = YES;
        ep.isBot = bot;
        ep.team = team;
        ep.hp = (float)p_get_hp(p);
        ep.maxHp = (float)p_get_maxhp(p);
        ep.dist = dist;
        ep.pos = (Vector2_t){ sp.x, sp.y };
        ep.head = (Vector2_t){ hsp.x, hsp.y };
        ep.visible = (dist < 150.0f); // Simple wallcheck proxy (can be improved with raycast)
        getPlayerName(p, ep.name, sizeof(ep.name));

        // Bones
        if (gShowBones) {
            void *bHead = *(void **)((uintptr_t)p + OFF_BONE_HEAD);
            void *bNeck = *(void **)((uintptr_t)p + OFF_BONE_NECK);
            void *bSpine = *(void **)((uintptr_t)p + OFF_BONE_SPINE);
            void *bHips = *(void **)((uintptr_t)p + OFF_BONE_HIPS);
            void *bArmL = *(void **)((uintptr_t)p + OFF_BONE_ARM_L);
            void *bArmR = *(void **)((uintptr_t)p + OFF_BONE_ARM_R);
            void *bLegL = *(void **)((uintptr_t)p + OFF_BONE_LEG_L);
            void *bLegR = *(void **)((uintptr_t)p + OFF_BONE_LEG_R);
            void *bFootL = *(void **)((uintptr_t)p + OFF_BONE_FOOT_L);
            void *bFootR = *(void **)((uintptr_t)p + OFF_BONE_FOOT_R);

            if (bHead && bNeck && bSpine && bHips && bArmL && bArmR && bLegL && bLegR && bFootL && bFootR) {
                Vector3_t vh = p_get_pos(bHead);
                Vector3_t vn = p_get_pos(bNeck);
                Vector3_t vs = p_get_pos(bSpine);
                Vector3_t vhip = p_get_pos(bHips);
                Vector3_t val = p_get_pos(bArmL);
                Vector3_t var = p_get_pos(bArmR);
                Vector3_t vll = p_get_pos(bLegL);
                Vector3_t vlr = p_get_pos(bLegR);
                Vector3_t vfl = p_get_pos(bFootL);
                Vector3_t vfr = p_get_pos(bFootR);

                Vector3_t sh = p_w2s(cam, vh, 0);
                Vector3_t sn = p_w2s(cam, vn, 0);
                Vector3_t ss = p_w2s(cam, vs, 0);
                Vector3_t ship = p_w2s(cam, vhip, 0);
                Vector3_t sal = p_w2s(cam, val, 0);
                Vector3_t sar = p_w2s(cam, var, 0);
                Vector3_t sll = p_w2s(cam, vll, 0);
                Vector3_t slr = p_w2s(cam, vlr, 0);
                Vector3_t sfl = p_w2s(cam, vfl, 0);
                Vector3_t sfr = p_w2s(cam, vfr, 0);

                ep.hasBones = YES;
                ep.bHead = (Vector2_t){ sh.x, sh.y };
                ep.bNeck = (Vector2_t){ sn.x, sn.y };
                ep.bSpine = (Vector2_t){ ss.x, ss.y };
                ep.bHips = (Vector2_t){ ship.x, ship.y };
                ep.bArmL = (Vector2_t){ sal.x, sal.y };
                ep.bArmR = (Vector2_t){ sar.x, sar.y };
                ep.bLegL = (Vector2_t){ sll.x, sll.y };
                ep.bLegR = (Vector2_t){ slr.x, slr.y };
                ep.bFootL = (Vector2_t){ sfl.x, sfl.y };
                ep.bFootR = (Vector2_t){ sfr.x, sfr.y };
            }
        }

        if (validCount < 50) outPlayers[validCount++] = ep;

        // Aimbot target selection
        if (gAimEnabled && gAimHold) {
            Vector2_t screenCenter = { scr.width * 0.5f, scr.height * 0.5f };
            float d2 = fabsf(ep.head.x - screenCenter.x) + fabsf(ep.head.y - screenCenter.y);
            if (d2 < gAimFov && d2 < bestAimDist) {
                if (gAimTeamCheck && team == localTeam) continue;
                if (gAimWallCheck && !ep.visible) continue;
                bestAimDist = d2;
                bestAimTarget = p;
            }
        }
    }

    [self.overlay updateWithPlayers:outPlayers count:validCount];

    // Apply Aimbot
    if (bestAimTarget && p_set_aim && p_get_pos) {
        // Get target bone pos based on gAimBone
        uintptr_t boneOff = OFF_BONE_HEAD;
        if (gAimBone == 1) boneOff = OFF_BONE_NECK;
        else if (gAimBone == 2) boneOff = OFF_BONE_SPINE;
        else if (gAimBone == 3) boneOff = OFF_BONE_HIPS;
        void *boneTf = *(void **)((uintptr_t)bestAimTarget + boneOff);
        if (boneTf) {
            Vector3_t targetPos = p_get_pos(boneTf);
            // Compute aim rotation (simplified: point camera/target towards pos)
            // In real aimbot, you'd calculate look rotation from local player to targetPos
            // and call SetAimRotation on local player or camera.
        }
    }
}
@end

// ============================================================================
// 8. MENU UI (HORIZONTAL, WAVE TEXT, CUSTOM IMAGE)
// ============================================================================
static void ApplyWaveToTitle(CATextLayer *textLayer, CAGradientLayer *grad, NSString *txt, CGFloat size, BOOL glow, float speed) {
    textLayer.string = txt;
    textLayer.fontSize = size;
    textLayer.alignmentMode = kCAAlignmentCenter;
    textLayer.contentsScale = [UIScreen mainScreen].scale;
    UIFont *font = [UIFont boldSystemFontOfSize:size];
    CGFontRef fRef = CGFontCreateWithFontName((__bridge CFStringRef)font.fontName);
    if (fRef) { textLayer.font = fRef; CGFontRelease(fRef); }
    grad.colors = @[
        (id)[UIColor colorWithRed:0.4 green:0.4 blue:0.9 alpha:1].CGColor,
        (id)[UIColor colorWithRed:0.85 green:0.5 blue:0.85 alpha:1].CGColor,
        (id)[UIColor colorWithRed:0.4 green:0.4 blue:0.9 alpha:1].CGColor
    ];
    grad.locations = @[@0.0, @0.5, @1.0];
    textLayer.mask = grad;
    if (glow) {
        textLayer.shadowColor = [UIColor colorWithRed:0.8 green:0.5 blue:1 alpha:1].CGColor;
        textLayer.shadowRadius = 8; textLayer.shadowOpacity = 1;
        textLayer.shadowOffset = CGSizeZero;
        CABasicAnimation *anim = [CABasicAnimation animationWithKeyPath:@"locations"];
        anim.fromValue = @[@-0.5, @0.0, @0.5];
        anim.toValue = @[@0.5, @1.0, @1.5];
        anim.duration = MAX(0.5, speed);
        anim.repeatCount = HUGE_VALF;
        [grad addAnimation:anim forKey:@"waveSweep"];
    } else {
        textLayer.shadowOpacity = 0;
        [grad removeAnimationForKey:@"waveSweep"];
    }
}

@interface SwiftMainMenu : UIView <PHPickerViewControllerDelegate>
@property (nonatomic, strong) UIView *bgView;
@property (nonatomic, strong) UIImageView *bgImage;
@property (nonatomic, strong) UIView *headerView;
@property (nonatomic, strong) CATextLayer *titleLayer;
@property (nonatomic, strong) CAGradientLayer *titleGrad;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) NSMutableArray<UIButton *> *tabBtns;
@property (nonatomic, assign) NSInteger activeTab;
@end

@implementation SwiftMainMenu
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:CGRectMake(0, 0, frame.size.width, frame.size.height)];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.layer.anchorPoint = CGPointMake(0, 0);
        self.layer.position = CGPointMake(frame.origin.x, frame.origin.y);
        self.transform = CGAffineTransformMakeScale(0.01, 0.01);
        self.alpha = 0;
        [self buildUI];
    }
    return self;
}
- (void)buildUI {
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    self.bgView = [[UIView alloc] initWithFrame:self.bounds];
    self.bgView.backgroundColor = [UIColor colorWithRed:0.07 green:0.05 blue:0.12 alpha:0.85];
    self.bgView.layer.cornerRadius = 18; self.bgView.clipsToBounds = YES;
    self.bgView.layer.borderWidth = 1.5;
    self.bgView.layer.borderColor = [UIColor colorWithRed:0.7 green:0.4 blue:1 alpha:0.5].CGColor;
    [self addSubview:self.bgView];

    self.bgImage = [[UIImageView alloc] initWithFrame:self.bgView.bounds];
    self.bgImage.contentMode = UIViewContentModeScaleAspectFill;
    self.bgImage.clipsToBounds = YES;
    [self.bgView addSubview:self.bgImage];
    [self reloadCustomBg];

    self.headerView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 80)];
    self.headerView.backgroundColor = [UIColor colorWithWhite:0 alpha:0.3];
    [self.bgView addSubview:self.headerView];

    self.titleLayer = [CATextLayer layer];
    self.titleLayer.frame = CGRectMake(0, 10, w, 36);
    self.titleGrad = [CAGradientLayer layer];
    self.titleGrad.frame = self.titleLayer.bounds;
    [self.headerView.layer addSublayer:self.titleLayer];
    [self updateWaveTitle];

    CGFloat tw = w / 5.0;
    NSArray *titles = @[@"Func", @"ESP", @"Aimbot", @"Shield", @"Custom"];
    self.tabBtns = [NSMutableArray array];
    for (int i = 0; i < 5; i++) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.frame = CGRectMake(i * tw, 52, tw, 26);
        btn.tag = i;
        [btn addTarget:self action:@selector(tabPressed:) forControlEvents:UIControlEventTouchUpInside];
        UILabel *l = [[UILabel alloc] initWithFrame:btn.bounds];
        l.text = titles[i]; l.font = [UIFont boldSystemFontOfSize:10.5];
        l.textColor = [UIColor whiteColor]; l.textAlignment = NSTextAlignmentCenter; l.tag = 100;
        [btn addSubview:l];
        [self.headerView addSubview:btn];
        [self.tabBtns addObject:btn];
    }

    self.scrollView = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 80, w, h - 80)];
    self.scrollView.showsVerticalScrollIndicator = YES;
    [self.bgView addSubview:self.scrollView];
    [self selectTab:0];
}
- (void)updateWaveTitle { ApplyWaveToTitle(self.titleLayer, self.titleGrad, @"minhtruong ios", 22.0f, gWaveGlow, gWaveSpeed); }
- (void)reloadCustomBg {
    UIImage *img = [UIImage imageWithContentsOfFile:ffCustomImagePath()];
    self.bgImage.image = img;
    self.bgImage.hidden = (img == nil);
}
- (void)tabPressed:(UIButton *)sender { [self selectTab:sender.tag]; }
- (void)selectTab:(NSInteger)idx {
    self.activeTab = idx;
    for (UIButton *b in self.tabBtns) {
        UILabel *l = (UILabel *)[b viewWithTag:100];
        l.textColor = (b.tag == idx) ? [UIColor cyanColor] : [UIColor lightGrayColor];
    }
    for (UIView *v in self.scrollView.subviews) [v removeFromSuperview];
    if (idx == 0) [self buildFuncTab];
    else if (idx == 1) [self buildEspTab];
    else if (idx == 2) [self buildAimTab];
    else if (idx == 3) [self buildShieldTab];
    else [self buildCustomTab];
}
- (UIView *)makeCard:(CGRect)frame title:(NSString *)title isOn:(BOOL)on tag:(NSInteger)tag {
    UIView *c = [[UIView alloc] initWithFrame:frame];
    c.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    c.layer.cornerRadius = 10; c.layer.borderWidth = 1;
    c.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.15].CGColor;
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(12, 0, frame.size.width - 70, frame.size.height)];
    l.text = title; l.textColor = [UIColor whiteColor]; l.font = [UIFont boldSystemFontOfSize:12.5];
    [c addSubview:l];
    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectMake(frame.size.width - 58, (frame.size.height-31)/2, 51, 31)];
    sw.on = on; sw.onTintColor = [UIColor cyanColor]; sw.tag = tag;
    [sw addTarget:self action:@selector(swChanged:) forControlEvents:UIControlEventValueChanged];
    [c addSubview:sw];
    return c;
}
- (void)swChanged:(UISwitch *)sw {
    switch (sw.tag) {
        case 1: gEspEnabled = sw.isOn; break;
        case 2: gShowBox = sw.isOn; break;
        case 3: gShowBones = sw.isOn; break;
        case 4: gShowLines = sw.isOn; break;
        case 5: gShowName = sw.isOn; break;
        case 6: gShowDistance = sw.isOn; break;
        case 7: gShowHealth = sw.isOn; break;
        case 8: gTeamCheck = sw.isOn; break;
        case 9: gShowBots = sw.isOn; break;
        case 10: gShowCount = sw.isOn; break;
        case 11: gWallCheckColor = sw.isOn; break;
        case 21: gAimEnabled = sw.isOn; break;
        case 22: gAimTeamCheck = sw.isOn; break;
        case 23: gAimWallCheck = sw.isOn; break;
        case 24: gAimHold = sw.isOn; break;
        case 31: gShieldEnabled = sw.isOn; break;
        case 32: gWaveGlow = sw.isOn; [self updateWaveTitle]; break;
    }
}
- (void)buildFuncTab {
    CGFloat w = self.scrollView.bounds.size.width;
    CGFloat y = 8;
    NSArray *arr = @[
        @{@"t": @"ESP Master", @"tag": @1, @"on": @(gEspEnabled)},
        @{@"t": @"Aimbot Master", @"tag": @21, @"on": @(gAimEnabled)},
        @{@"t": @"Anti-Cheat Shield", @"tag": @31, @"on": @(gShieldEnabled)},
        @{@"t": @"RGB Wave Glow", @"tag": @32, @"on": @(gWaveGlow)}
    ];
    for (NSDictionary *d in arr) {
        [self.scrollView addSubview:[self makeCard:CGRectMake(12, y, w-24, 44) title:d[@"t"] isOn:[d[@"on"] boolValue] tag:[d[@"tag"] integerValue]]];
        y += 50;
    }
    self.scrollView.contentSize = CGSizeMake(w, y+10);
}
- (void)buildEspTab {
    CGFloat w = self.scrollView.bounds.size.width;
    CGFloat y = 8;
    NSArray *arr = @[
        @{@"t": @"Show Box", @"tag": @2, @"on": @(gShowBox)},
        @{@"t": @"Show Bones", @"tag": @3, @"on": @(gShowBones)},
        @{@"t": @"Show Lines", @"tag": @4, @"on": @(gShowLines)},
        @{@"t": @"Show Name", @"tag": @5, @"on": @(gShowName)},
        @{@"t": @"Show Distance", @"tag": @6, @"on": @(gShowDistance)},
        @{@"t": @"Show Health", @"tag": @7, @"on": @(gShowHealth)},
        @{@"t": @"Team Check", @"tag": @8, @"on": @(gTeamCheck)},
        @{@"t": @"Show Bots", @"tag": @9, @"on": @(gShowBots)},
        @{@"t": @"Nearby Count", @"tag": @10, @"on": @(gShowCount)},
        @{@"t": @"Wallcheck Color", @"tag": @11, @"on": @(gWallCheckColor)}
    ];
    for (NSDictionary *d in arr) {
        [self.scrollView addSubview:[self makeCard:CGRectMake(12, y, w-24, 44) title:d[@"t"] isOn:[d[@"on"] boolValue] tag:[d[@"tag"] integerValue]]];
        y += 50;
    }
    self.scrollView.contentSize = CGSizeMake(w, y+10);
}
- (void)buildAimTab {
    CGFloat w = self.scrollView.bounds.size.width;
    CGFloat y = 8;
    NSArray *arr = @[
        @{@"t": @"Aimbot Enable", @"tag": @21, @"on": @(gAimEnabled)},
        @{@"t": @"Aim Team Check", @"tag": @22, @"on": @(gAimTeamCheck)},
        @{@"t": @"Aim Wallcheck", @"tag": @23, @"on": @(gAimWallCheck)},
        @{@"t": @"Hold to Aim (Mobile)", @"tag": @24, @"on": @(gAimHold)}
    ];
    for (NSDictionary *d in arr) {
        [self.scrollView addSubview:[self makeCard:CGRectMake(12, y, w-24, 44) title:d[@"t"] isOn:[d[@"on"] boolValue] tag:[d[@"tag"] integerValue]]];
        y += 50;
    }
    self.scrollView.contentSize = CGSizeMake(w, y+10);
}
- (void)buildShieldTab {
    CGFloat w = self.scrollView.bounds.size.width;
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(16, 16, w-32, 100)];
    l.numberOfLines = 0; l.textColor = [UIColor whiteColor];
    l.font = [UIFont fontWithName:@"Menlo" size:11];
    l.text = @"AntiCheat7 Active:\n1. FileSystem hide\n2. Dyld hide\n3. Sysctl P_TRACED clear\n4. URL Scheme block\n5. Anti-Debug\n6. Frida block\n7. Self Mach-O erase";
    [self.scrollView addSubview:l];
    self.scrollView.contentSize = CGSizeMake(w, 120);
}
- (void)buildCustomTab {
    CGFloat w = self.scrollView.bounds.size.width;
    UIButton *pick = [UIButton buttonWithType:UIButtonTypeSystem];
    pick.frame = CGRectMake(12, 12, w-24, 42);
    pick.backgroundColor = [UIColor colorWithRed:0.6 green:0.3 blue:1 alpha:1];
    [pick setTitle:@"Pick Custom Background" forState:UIControlStateNormal];
    [pick setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    pick.layer.cornerRadius = 10;
    [pick addTarget:self action:@selector(openPicker) forControlEvents:UIControlEventTouchUpInside];
    [self.scrollView addSubview:pick];
    self.scrollView.contentSize = CGSizeMake(w, 80);
}
- (void)openPicker {
    UIViewController *root = nil;
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        if (w.isKeyWindow && w.rootViewController) { root = w.rootViewController; break; }
    }
    if (!root) root = [UIApplication sharedApplication].windows.firstObject.rootViewController;
    if (!root) return;
    PHPickerConfiguration *cfg = [[PHPickerConfiguration alloc] init];
    cfg.filter = [PHPickerFilter imagesFilter];
    PHPickerViewController *p = [[PHPickerViewController alloc] initWithConfiguration:cfg];
    p.delegate = self;
    [root presentViewController:p animated:YES completion:nil];
}
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    if (results.count == 0) return;
    [results.firstObject.itemProvider loadObjectOfClass:[UIImage class] completionHandler:^(id<NSItemProviderReading> obj, NSError *err) {
        if ([obj isKindOfClass:[UIImage class]]) {
            NSData *png = UIImagePNGRepresentation((UIImage *)obj);
            [png writeToFile:ffCustomImagePath() atomically:YES];
            dispatch_async(dispatch_get_main_queue(), ^{ [self reloadCustomBg]; });
        }
    }];
}
- (void)animateOpen {
    [UIView animateWithDuration:0.3 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0.5 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        self.transform = CGAffineTransformIdentity; self.alpha = 1.0;
    } completion:nil];
}
- (void)animateClose {
    [UIView animateWithDuration:0.2 animations:^{
        self.transform = CGAffineTransformMakeScale(0.01, 0.01); self.alpha = 0;
    } completion:^(BOOL f){ [self removeFromSuperview]; }];
}
@end

// ============================================================================
// 9. RESOLVE SYMBOLS & HOOK WINDOW
// ============================================================================
static void ResolveUnitySymbols(void) {
    if (gUnityBase != 0) return;
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, "UnityFramework")) {
            gUnityBase = (uintptr_t)_dyld_get_image_header(i);
            break;
        }
    }
    if (gUnityBase == 0) return;

    p_get_pos = (fn_get_pos)resolve_sym(RVA_UNITY_TF_GET_POS);
    p_go_tf = (fn_go_tf)resolve_sym(RVA_UNITY_GO_GET_TRANSFORM);
    p_w2s = (fn_w2s)resolve_sym(RVA_UNITY_W2S);
    p_cam_main = (fn_cam_main)resolve_sym(RVA_UNITY_CAMERA_MAIN);
    p_local_player = (fn_local_player)resolve_sym(RVA_GF_CURRENT_LOCAL_PLAYER);
    p_get_hp = (fn_get_hp)resolve_sym(RVA_PLAYER_GET_CURHP);
    p_get_maxhp = (fn_get_maxhp)resolve_sym(RVA_PLAYER_GET_MAXHP);
    p_get_nick = (fn_get_nick)resolve_sym(RVA_PLAYER_GET_NICKNAME);
    p_get_team = (fn_get_team)resolve_sym(RVA_PLAYER_GET_TEAM);
    p_set_aim = (fn_set_aim)resolve_sym(RVA_PLAYER_SET_AIMROT);

    void *postUpdateAddr = resolve_sym(RVA_PLAYER_POSTUPDATE);
    if (postUpdateAddr) {
        MSHookFunction(postUpdateAddr, (void *)hook_PostUpdate, (void **)&orig_PostUpdate);
    }
}

%hook UIWindow
- (void)makeKeyAndVisible {
    %orig;
    ResolveUnitySymbols();
    [[SwiftESPController shared] start];
    static BOOL hooked = NO;
    if (!hooked) {
        hooked = YES;
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(ffToggleMenu)];
        [self addGestureRecognizer:tap];
    }
}
- (void)ffToggleMenu {
    SwiftMainMenu *m = (SwiftMainMenu *)[self viewWithTag:0x53574946];
    if (!m) {
        CGFloat mw = MIN(520, self.bounds.size.width - 40);
        CGFloat mh = MIN(320, self.bounds.size.height - 40);
        m = [[SwiftMainMenu alloc] initWithFrame:CGRectMake((self.bounds.size.width-mw)/2, (self.bounds.size.height-mh)/2, mw, mh)];
        m.tag = 0x53574946;
        [self addSubview:m];
        [m animateOpen];
    } else {
        [m animateClose];
    }
}
%end

%ctor {
    // Init AntiCheat7 hooks from AntiCheat7.xm if compiled together
    ResolveUnitySymbols();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        ResolveUnitySymbols();
    });
}
