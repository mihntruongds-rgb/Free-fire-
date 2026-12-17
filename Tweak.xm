#import <Foundation/Foundation.h>
#pragma clang diagnostic ignored "-Wunused-variable"
#pragma clang diagnostic ignored "-Wunused-function"
#pragma clang diagnostic ignored "-Wunused-const-variable"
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
#import <sys/socket.h>
#import <netinet/in.h>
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

#ifndef PT_DENY_ATTACH
#define PT_DENY_ATTACH 31
#endif
extern "C" int ptrace(int request, pid_t pid, caddr_t addr, int data);

// ============================================================================
// SAFE MEMORY READER
// ============================================================================
static bool SafeRead(uintptr_t addr, void *buf, size_t size) {
    if (!addr || !buf || !size) return false;
    vm_size_t out = 0;
    kern_return_t kr = vm_read_overwrite(mach_task_self(), (vm_address_t)addr,
                                         (vm_size_t)size, (vm_address_t)buf, &out);
    return (kr == KERN_SUCCESS && out == size);
}

static bool SafeReadPtr(uintptr_t addr, void **out) {
    return SafeRead(addr, out, sizeof(void *));
}

static bool SafeReadInt(uintptr_t addr, int *out) {
    return SafeRead(addr, out, sizeof(int));
}

// ============================================================================
// 1. ANTI-CHEAT 7 LAYERS (rút gọn an toàn)
// ============================================================================
static const char *kHidePaths[] = {
    "/Applications/Cydia.app", "/Applications/Sileo.app", "/Applications/Zebra.app",
    "/Library/MobileSubstrate", "/var/jb", "/var/lib/dpkg", "/var/lib/cydia",
    "/usr/sbin/sshd", "/usr/bin/ssh", "/bin/bash", "/bin/sh", "/etc/apt",
    "/usr/libexec/cydia", "/usr/lib/libsubstrate.dylib", "/usr/lib/libhooker.dylib",
    "/usr/lib/libellekit.dylib", "/usr/lib/libfrida-gadget.dylib", NULL
};
static const char *kHideSubstr[] = {
    "substrate", "Substrate", "ellekit", "libhooker", "cycript",
    "frida", "Frida", "SwiftSoftware", "TweakInject", "MobileSubstrate", NULL
};

static BOOL pathIsHidden(const char *path) {
    if (!path) return NO;
    for (int i = 0; kHidePaths[i]; i++) if (strcmp(path, kHidePaths[i]) == 0) return YES;
    for (int i = 0; kHideSubstr[i]; i++) if (strstr(path, kHideSubstr[i])) return YES;
    return NO;
}
static BOOL strIsHidden(const char *s) {
    if (!s) return NO;
    for (int i = 0; kHideSubstr[i]; i++) if (strstr(s, kHideSubstr[i])) return YES;
    return NO;
}

static int (*orig_stat)(const char *, struct stat *);
static int hook_stat(const char *p, struct stat *st) {
    if (pathIsHidden(p)) { errno = ENOENT; return -1; }
    return orig_stat ? orig_stat(p, st) : -1;
}
static int (*orig_lstat)(const char *, struct stat *);
static int hook_lstat(const char *p, struct stat *st) {
    if (pathIsHidden(p)) { errno = ENOENT; return -1; }
    return orig_lstat ? orig_lstat(p, st) : -1;
}
static int (*orig_access)(const char *, int);
static int hook_access(const char *p, int m) {
    if (pathIsHidden(p)) { errno = ENOENT; return -1; }
    return orig_access ? orig_access(p, m) : -1;
}
static FILE *(*orig_fopen)(const char *, const char *);
static FILE *hook_fopen(const char *p, const char *mode) {
    if (pathIsHidden(p)) { errno = ENOENT; return NULL; }
    return orig_fopen ? orig_fopen(p, mode) : NULL;
}

static const char *(*orig_dyld_get_image_name)(uint32_t);
static const char *hook_dyld_get_image_name(uint32_t idx) {
    const char *n = orig_dyld_get_image_name ? orig_dyld_get_image_name(idx) : NULL;
    if (n && strIsHidden(n)) return "/usr/lib/libsystem_blocks.dylib";
    return n;
}
static int (*orig_dladdr)(const void *, Dl_info *);
static int hook_dladdr(const void *addr, Dl_info *info) {
    int r = orig_dladdr ? orig_dladdr(addr, info) : 0;
    if (r && info && info->dli_fname && strIsHidden(info->dli_fname)) {
        info->dli_fname = "/usr/lib/libsystem_blocks.dylib";
        info->dli_sname = NULL; info->dli_saddr = 0;
    }
    return r;
}
static int (*orig_sysctl)(int *, u_int, void *, size_t *, void *, size_t);
static int hook_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    int r = orig_sysctl ? orig_sysctl(name, namelen, oldp, oldlenp, newp, newlen) : -1;
    if (r != 0 || !name || namelen < 4) return r;
    if (name[0] == CTL_KERN && name[1] == KERN_PROC && name[2] == KERN_PROC_PID &&
        oldp && oldlenp && *oldlenp >= sizeof(struct kinfo_proc)) {
        struct kinfo_proc *kp = (struct kinfo_proc *)oldp;
        kp->kp_proc.p_flag &= ~P_TRACED;
        kp->kp_proc.p_oppid = 0;
    }
    return r;
}
static BOOL (*orig_canOpenURL)(id, SEL, NSURL *);
static BOOL hook_canOpenURL(id self, SEL _cmd, NSURL *url) {
    if (!url) return NO;
    NSString *s = url.absoluteString.lowercaseString;
    NSArray *bad = @[@"cydia://", @"sileo://", @"zbra://", @"filza://", @"undecimus://", @"frida://"];
    for (NSString *b in bad) if ([s hasPrefix:b]) return NO;
    return orig_canOpenURL ? orig_canOpenURL(self, _cmd, url) : NO;
}
static BOOL (*orig_fileExists)(id, SEL, NSString *);
static BOOL hook_fileExists(id self, SEL _cmd, NSString *path) {
    if (path && pathIsHidden(path.UTF8String)) return NO;
    return orig_fileExists ? orig_fileExists(self, _cmd, path) : NO;
}
static int (*orig_ptrace)(int, pid_t, caddr_t, int);
static int hook_ptrace(int req, pid_t pid, caddr_t addr, int data) {
    if (req == PT_DENY_ATTACH) return 0;
    return orig_ptrace ? orig_ptrace(req, pid, addr, data) : 0;
}
static int (*orig_connect)(int, const struct sockaddr *, socklen_t);
static int hook_connect(int fd, const struct sockaddr *addr, socklen_t len) {
    if (addr && addr->sa_family == AF_INET) {
        const struct sockaddr_in *in = (const struct sockaddr_in *)addr;
        int port = ntohs(in->sin_port);
        if (port == 27042 || port == 27043) { errno = ECONNREFUSED; return -1; }
    }
    return orig_connect ? orig_connect(fd, addr, len) : -1;
}

#define HOOK(name, hookfn, orig) do { void *p = dlsym(RTLD_DEFAULT, name); if (p) MSHookFunction(p, (void *)hookfn, (void **)&orig); } while (0)

// ============================================================================
// 2. REAL FF OFFSETS
// ============================================================================
static const uintptr_t RVA_GET_HP               = 0x05B93E38;
static const uintptr_t RVA_CURRENT_MATCH        = 0x05DB7F50;
static const uintptr_t RVA_GET_LOCAL_PLAYER     = 0x034CE240;
static const uintptr_t RVA_GET_HEAD_TF          = 0x05BB5D34;
static const uintptr_t RVA_GET_HIP_TF           = 0x05BB5EE4;
static const uintptr_t RVA_GET_L_ANKLE_TF       = 0x05BB632C;
static const uintptr_t RVA_GET_R_ANKLE_TF       = 0x05BB6438;
static const uintptr_t RVA_GET_L_HAND_TF        = 0x05B1B378;
static const uintptr_t RVA_GET_R_HAND_TF        = 0x05B1B47C;
static const uintptr_t RVA_TF_GET_POS           = 0x08DA9F3C;
static const uintptr_t RVA_GET_MAIN_CAM         = 0x08D444B8;
static const uintptr_t RVA_WORLD_TO_VIEWPORT    = 0x08D43E38;
static const uintptr_t RVA_GET_IS_VISIBLE       = 0x05B21214;
static const uintptr_t RVA_GET_IS_DIEING        = 0x05B03378;
static const uintptr_t RVA_GET_MAX_HP           = 0x05AF5B4C;
static const uintptr_t RVA_GET_NICKNAME         = 0x05B15AF4;

static const uintptr_t OFF_PLAYER_TEAM          = 0x4A8;
static const uintptr_t OFF_PLAYER_BOT           = 0x518;
static const uintptr_t OFF_CUR_MATCH_DICT       = 0x148; // Dictionary<byte, Player>

// ============================================================================
// 3. CONFIG
// ============================================================================
static BOOL gEspEnabled = YES, gShowBox = YES, gShowBones = YES, gShowLines = YES;
static BOOL gShowName = YES, gShowDistance = YES, gShowHealth = YES, gShowCount = YES;
static BOOL gTeamCheck = YES, gShowBots = YES, gWallCheckColor = YES;
static float gMaxDist = 300.0f;
static BOOL gAimEnabled = NO, gWaveGlow = YES;
static float gAimFov = 120.0f, gWaveSpeed = 3.0f;

static NSString *ffCustomImagePath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/ff_bg.png"];
}

// ============================================================================
// 4. TYPES & PTRS
// ============================================================================
typedef struct { float x, y, z; } Vector3_t;
typedef struct { float x, y; } Vector2_t;
typedef struct { char klass[0x10]; int32_t length; uint16_t chars[1]; } Il2CppString_t;

static uintptr_t gUnityBase = 0;

typedef Vector3_t (*fn_get_pos)(void *tf);
typedef Vector3_t (*fn_w2v)(void *cam, Vector3_t pos);
typedef void *(*fn_cam_main)(void);
typedef void *(*fn_local_player)(void);
typedef void *(*fn_cur_match)(void);
typedef int (*fn_get_hp)(void *p);
typedef int (*fn_get_maxhp)(void *p);
typedef Il2CppString_t *(*fn_get_nick)(void *p);
typedef void *(*fn_get_tf)(void *p);
typedef bool (*fn_get_bool)(void *p);

static fn_get_pos p_get_pos = NULL;
static fn_w2v p_w2v = NULL;
static fn_cam_main p_cam_main = NULL;
static fn_local_player p_local_player = NULL;
static fn_cur_match p_cur_match = NULL;
static fn_get_hp p_get_hp = NULL;
static fn_get_maxhp p_get_maxhp = NULL;
static fn_get_nick p_get_nick = NULL;
static fn_get_tf p_get_head_tf = NULL, p_get_hip_tf = NULL, p_get_lankle = NULL, p_get_rankle = NULL;
static fn_get_tf p_get_lhand = NULL, p_get_rhand = NULL;
static fn_get_bool p_is_visible = NULL, p_is_dieing = NULL;

static void *resolve_sym(uintptr_t rva) {
    if (!gUnityBase) return NULL;
    return (void *)(gUnityBase + rva);
}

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

static int safeReadTeam(void *p) {
    int t = 0;
    if (p) SafeRead((uintptr_t)p + OFF_PLAYER_TEAM, &t, sizeof(t));
    return t;
}
static BOOL safeReadBot(void *p) {
    bool b = false;
    if (p) SafeRead((uintptr_t)p + OFF_PLAYER_BOT, &b, sizeof(b));
    return b;
}
static void getNick(void *p, char *out, size_t maxLen) {
    out[0] = 0;
    if (!p || !p_get_nick) return;
    Il2CppString_t *s = p_get_nick(p);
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

// ============================================================================
// 5. ESP OVERLAY
// ============================================================================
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
        if (p.isBot) boxColor = [UIColor cyanColor];
        if (p.isDead) boxColor = [UIColor yellowColor];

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
            [self drawText:[NSString stringWithUTF8String:p.name] at:CGPointMake(p.pos.x, y - 16) color:boxColor size:11];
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
    }
}
@end

// ============================================================================
// 6. ESP CONTROLLER (SAFE READ, NO CRASH)
// ============================================================================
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
        if (!self.overlay || gUnityBase == 0 || !p_local_player || !p_cam_main) return;
        void *cam = p_cam_main();
        void *localP = p_local_player();
        if (!cam || !localP) return;

        void *match = p_cur_match ? p_cur_match() : NULL;
        if (!match) {
            [self.overlay updateWithPlayers:NULL count:0];
            return;
        }

        // Đọc an toàn Dictionary<byte, Player> tại match + 0x148
        uintptr_t dictAddr = (uintptr_t)match + OFF_CUR_MATCH_DICT;
        uintptr_t entriesPtr = 0;
        int count = 0;
        // Cấu trúc Dictionary trong IL2CPP: entries ở +0x18, count ở +0x20
        if (!SafeReadPtr(dictAddr + 0x18, (void **)&entriesPtr)) {
            [self.overlay updateWithPlayers:NULL count:0];
            return;
        }
        if (!SafeReadInt(dictAddr + 0x20, &count) || count <= 0 || count > 200 || !entriesPtr) {
            [self.overlay updateWithPlayers:NULL count:0];
            return;
        }

        ESPPlayer_t outPlayers[50];
        memset(outPlayers, 0, sizeof(outPlayers));
        NSInteger validCount = 0;

        Vector3_t localHead = {0,0,0};
        void *lHeadTf = p_get_head_tf ? p_get_head_tf(localP) : NULL;
        if (lHeadTf && p_get_pos) localHead = p_get_pos(lHeadTf);

        int localTeam = safeReadTeam(localP);

        for (int i = 0; i < count && validCount < 50; i++) {
            // DictionaryEntry: m_HashCode (4 byte) + padding (4) + key (4/8) + value (8)
            // Trong Unity IL2CPP arm64: entry = 24 byte (hash 4 + pad 4 + key 4 + pad 4 + value 8)
            uintptr_t entryAddr = entriesPtr + i * 24;
            int hash = 0;
            if (!SafeReadInt(entryAddr, &hash) || hash < 0) continue;
            void *p = NULL;
            if (!SafeReadPtr(entryAddr + 16, &p) || !p || p == localP) continue;

            if (p_is_dieing && p_is_dieing(p)) continue;
            int team = safeReadTeam(p);
            if (gTeamCheck && team == localTeam) continue;
            BOOL bot = safeReadBot(p);
            if (!gShowBots && bot) continue;

            void *hTf = p_get_head_tf ? p_get_head_tf(p) : NULL;
            if (!hTf || !p_get_pos) continue;
            Vector3_t headPos = p_get_pos(hTf);
            Vector3_t footPos = headPos; footPos.y -= 1.8f;

            float dx = headPos.x - localHead.x, dy = headPos.y - localHead.y, dz = headPos.z - localHead.z;
            float dist = sqrtf(dx*dx + dy*dy + dz*dz);
            if (dist > gMaxDist) continue;

            if (!p_w2v) continue;
            Vector3_t hsp = p_w2v(cam, headPos);
            Vector3_t fsp = p_w2v(cam, footPos);
            if (hsp.z < 0.1f || fsp.z < 0.1f) continue;

            ESPPlayer_t ep;
            memset(&ep, 0, sizeof(ep));
            ep.valid = YES; ep.isBot = bot; ep.team = team;
            ep.hp = p_get_hp ? (float)p_get_hp(p) : 0;
            ep.maxHp = p_get_maxhp ? (float)p_get_maxhp(p) : 100;
            ep.isDead = p_is_dieing ? p_is_dieing(p) : false;
            ep.visible = p_is_visible ? p_is_visible(p) : YES;
            ep.dist = dist;
            ep.pos = (Vector2_t){ fsp.x, fsp.y };
            ep.head = (Vector2_t){ hsp.x, hsp.y };
            getNick(p, ep.name, sizeof(ep.name));

            if (gShowBones) {
                void *bHip = p_get_hip_tf ? p_get_hip_tf(p) : NULL;
                void *bLA = p_get_lankle ? p_get_lankle(p) : NULL;
                void *bRA = p_get_rankle ? p_get_rankle(p) : NULL;
                void *bLH = p_get_lhand ? p_get_lhand(p) : NULL;
                void *bRH = p_get_rhand ? p_get_rhand(p) : NULL;
                if (bHip && bLA && bRA && bLH && bRH) {
                    Vector3_t vh = p_get_pos(hTf);
                    Vector3_t vhip = p_get_pos(bHip);
                    Vector3_t vla = p_get_pos(bLA);
                    Vector3_t vra = p_get_pos(bRA);
                    Vector3_t vlh = p_get_pos(bLH);
                    Vector3_t vrh = p_get_pos(bRH);
                    Vector3_t sh = p_w2v(cam, vh);
                    Vector3_t ship = p_w2v(cam, vhip);
                    Vector3_t sla = p_w2v(cam, vla);
                    Vector3_t sra = p_w2v(cam, vra);
                    Vector3_t slh = p_w2v(cam, vlh);
                    Vector3_t srh = p_w2v(cam, vrh);
                    ep.hasBones = YES;
                    ep.bHead = (Vector2_t){ sh.x, sh.y };
                    ep.bHips = (Vector2_t){ ship.x, ship.y };
                    ep.bArmL = (Vector2_t){ slh.x, slh.y };
                    ep.bArmR = (Vector2_t){ srh.x, srh.y };
                    ep.bLegL = (Vector2_t){ sla.x, sla.y };
                    ep.bLegR = (Vector2_t){ sra.x, sra.y };
                }
            }
            outPlayers[validCount++] = ep;
        }

        [self.overlay updateWithPlayers:outPlayers count:validCount];
    } @catch (NSException *e) {
        // Silent fail
    }
}
@end

// ============================================================================
// 7. MENU UI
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
    NSArray *titles = @[@"Func", @"ESP", @"Aim", @"Shield", @"Custom"];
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
        case 32: gWaveGlow = sw.isOn; [self updateWaveTitle]; break;
    }
}
- (void)buildFuncTab {
    CGFloat w = self.scrollView.bounds.size.width;
    CGFloat y = 8;
    NSArray *arr = @[
        @{@"t": @"ESP Master", @"tag": @1, @"on": @(gEspEnabled)},
        @{@"t": @"Aimbot Master", @"tag": @21, @"on": @(gAimEnabled)},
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
        @{@"t": @"Aimbot Enable", @"tag": @21, @"on": @(gAimEnabled)}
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
    l.text = @"AntiCheat7 Active:\n1-7 layers running.";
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
// 8. RESOLVE & HOOKS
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

    p_get_pos = (fn_get_pos)resolve_sym(RVA_TF_GET_POS);
    p_w2v = (fn_w2v)resolve_sym(RVA_WORLD_TO_VIEWPORT);
    p_cam_main = (fn_cam_main)resolve_sym(RVA_GET_MAIN_CAM);
    p_local_player = (fn_local_player)resolve_sym(RVA_GET_LOCAL_PLAYER);
    p_cur_match = (fn_cur_match)resolve_sym(RVA_CURRENT_MATCH);
    p_get_hp = (fn_get_hp)resolve_sym(RVA_GET_HP);
    p_get_maxhp = (fn_get_maxhp)resolve_sym(RVA_GET_MAX_HP);
    p_get_nick = (fn_get_nick)resolve_sym(RVA_GET_NICKNAME);
    p_get_head_tf = (fn_get_tf)resolve_sym(RVA_GET_HEAD_TF);
    p_get_hip_tf = (fn_get_tf)resolve_sym(RVA_GET_HIP_TF);
    p_get_lankle = (fn_get_tf)resolve_sym(RVA_GET_L_ANKLE_TF);
    p_get_rankle = (fn_get_tf)resolve_sym(RVA_GET_R_ANKLE_TF);
    p_get_lhand = (fn_get_tf)resolve_sym(RVA_GET_L_HAND_TF);
    p_get_rhand = (fn_get_tf)resolve_sym(RVA_GET_R_HAND_TF);
    p_is_visible = (fn_get_bool)resolve_sym(RVA_GET_IS_VISIBLE);
    p_is_dieing = (fn_get_bool)resolve_sym(RVA_GET_IS_DIEING);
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
    @autoreleasepool {
        HOOK("stat", hook_stat, orig_stat);
        HOOK("lstat", hook_lstat, orig_lstat);
        HOOK("access", hook_access, orig_access);
        HOOK("fopen", hook_fopen, orig_fopen);
        HOOK("_dyld_get_image_name", hook_dyld_get_image_name, orig_dyld_get_image_name);
        HOOK("dladdr", hook_dladdr, orig_dladdr);
        HOOK("sysctl", hook_sysctl, orig_sysctl);
        HOOK("ptrace", hook_ptrace, orig_ptrace);
        HOOK("connect", hook_connect, orig_connect);

        Class app = objc_getClass("UIApplication");
        if (app) MSHookMessageEx(app, @selector(canOpenURL:), (IMP)hook_canOpenURL, (IMP *)&orig_canOpenURL);
        Class fm = objc_getClass("NSFileManager");
        if (fm) MSHookMessageEx(fm, @selector(fileExistsAtPath:), (IMP)hook_fileExists, (IMP *)&orig_fileExists);

        ResolveUnitySymbols();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            ResolveUnitySymbols();
        });
    }
}
