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
extern "C" int ptrace(int request, pid_t pid, caddr_t addr, int data);

// ============================================================================
// 1. ANTI-CHEAT 7 LAYERS (MERGED FROM AntiCheat7.xm)
// ============================================================================
static const char *kSelfImage = "SwiftSoftware.dylib";
static const char *kHidePaths[] = {
    "/Applications/Cydia.app", "/Applications/Sileo.app", "/Applications/Zebra.app",
    "/Applications/TrollStore.app", "/Library/MobileSubstrate",
    "/Library/MobileSubstrate/MobileSubstrate.dylib", "/var/jb", "/var/lib/dpkg",
    "/var/cache/apt", "/var/lib/cydia", "/var/log/syslog", "/private/var/lib/apt",
    "/private/var/stash", "/usr/sbin/sshd", "/usr/bin/ssh", "/bin/bash", "/bin/sh",
    "/etc/apt", "/etc/ssh", "/usr/libexec/cydia", "/usr/lib/libsubstrate.dylib",
    "/usr/lib/libhooker.dylib", "/usr/lib/libellekit.dylib",
    "/usr/lib/libfrida-gadget.dylib", "/usr/lib/libcycript.dylib",
    "/System/Library/LaunchDaemons/com.ikey.bbot.plist",
    "/System/Library/LaunchDaemons/com.saurik.Cydia.Startup.plist", NULL
};
static const char *kHideSubstr[] = {
    "substrate", "Substrate", "ellekit", "libhooker", "cycript",
    "frida", "Frida", "SwiftSoftware", "FFTweak", "TweakInject",
    "MobileSubstrate", "jbroot", NULL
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

// Layer 1: FS
static int (*orig_stat)(const char *, struct stat *);
static int hook_stat(const char *p, struct stat *st) {
    if (pathIsHidden(p)) { errno = ENOENT; return -1; }
    return orig_stat(p, st);
}
static int (*orig_lstat)(const char *, struct stat *);
static int hook_lstat(const char *p, struct stat *st) {
    if (pathIsHidden(p)) { errno = ENOENT; return -1; }
    return orig_lstat(p, st);
}
static int (*orig_access)(const char *, int);
static int hook_access(const char *p, int m) {
    if (pathIsHidden(p)) { errno = ENOENT; return -1; }
    return orig_access(p, m);
}
static FILE *(*orig_fopen)(const char *, const char *);
static FILE *hook_fopen(const char *p, const char *mode) {
    if (pathIsHidden(p)) { errno = ENOENT; return NULL; }
    return orig_fopen(p, mode);
}

// Layer 2: dyld
static const char *(*orig_dyld_get_image_name)(uint32_t);
static const char *hook_dyld_get_image_name(uint32_t idx) {
    const char *n = orig_dyld_get_image_name(idx);
    if (n && strIsHidden(n)) return "/usr/lib/libsystem_blocks.dylib";
    return n;
}
static int (*orig_dladdr)(const void *, Dl_info *);
static int hook_dladdr(const void *addr, Dl_info *info) {
    int r = orig_dladdr(addr, info);
    if (r && info && info->dli_fname && strIsHidden(info->dli_fname)) {
        info->dli_fname = "/usr/lib/libsystem_blocks.dylib";
        info->dli_sname = NULL; info->dli_saddr = 0;
    }
    return r;
}
static void *(*orig_dlsym)(void *, const char *);
static void *hook_dlsym(void *h, const char *sym) {
    if (strIsHidden(sym)) return NULL;
    return orig_dlsym(h, sym);
}
static void *(*orig_dlopen)(const char *, int);
static void *hook_dlopen(const char *path, int mode) {
    if (pathIsHidden(path)) return NULL;
    return orig_dlopen(path, mode);
}

// Layer 3: sysctl/proc
static int (*orig_sysctl)(int *, u_int, void *, size_t *, void *, size_t);
static int hook_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    int r = orig_sysctl(name, namelen, oldp, oldlenp, newp, newlen);
    if (r != 0 || namelen < 4) return r;
    if (name[0] == CTL_KERN && name[1] == KERN_PROC && name[2] == KERN_PROC_PID &&
        oldp && oldlenp && *oldlenp >= sizeof(struct kinfo_proc)) {
        struct kinfo_proc *kp = (struct kinfo_proc *)oldp;
        kp->kp_proc.p_flag &= ~P_TRACED;
        kp->kp_proc.p_oppid = 0;
    }
    return r;
}
static int (*orig_proc_pidinfo)(int, int, uint64_t, void *, int);
static int hook_proc_pidinfo(int pid, int flavor, uint64_t arg, void *buf, int sz) {
    int r = orig_proc_pidinfo(pid, flavor, arg, buf, sz);
    if (r > 0 && buf && flavor == PROC_PIDTBSDINFO) {
        struct proc_bsdinfo *bi = (struct proc_bsdinfo *)buf;
        bi->pbi_flags &= ~(PROC_FLAG_TRACED);
    }
    return r;
}

// Layer 4: URL/FileManager
static BOOL (*orig_canOpenURL)(id, SEL, NSURL *);
static BOOL hook_canOpenURL(id self, SEL _cmd, NSURL *url) {
    NSString *s = url.absoluteString.lowercaseString;
    NSArray *bad = @[@"cydia://", @"sileo://", @"zbra://", @"filza://", @"undecimus://", @"activator://", @"frida://"];
    for (NSString *b in bad) if ([s hasPrefix:b]) return NO;
    return orig_canOpenURL(self, _cmd, url);
}
static BOOL (*orig_fileExists)(id, SEL, NSString *);
static BOOL hook_fileExists(id self, SEL _cmd, NSString *path) {
    if (pathIsHidden(path.UTF8String)) return NO;
    return orig_fileExists(self, _cmd, path);
}
static NSArray *(*orig_contentsOfDir)(id, SEL, NSString *, NSError **);
static NSArray *hook_contentsOfDir(id self, SEL _cmd, NSString *path, NSError **e) {
    NSArray *a = orig_contentsOfDir(self, _cmd, path, e);
    if (!a) return a;
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *s in a) {
        if (strIsHidden(s.lastPathComponent.UTF8String)) continue;
        [out addObject:s];
    }
    return out;
}

// Layer 5: AntiDebug
static int (*orig_ptrace)(int, pid_t, caddr_t, int);
static int hook_ptrace(int req, pid_t pid, caddr_t addr, int data) {
    if (req == PT_DENY_ATTACH) return 0;
    return orig_ptrace(req, pid, addr, data);
}
static pid_t (*orig_getppid)(void);
static pid_t hook_getppid(void) { return 1; }

// Layer 6: Frida/Instr
static int (*orig_connect)(int, const struct sockaddr *, socklen_t);
static int hook_connect(int fd, const struct sockaddr *addr, socklen_t len) {
    if (addr && addr->sa_family == AF_INET) {
        const struct sockaddr_in *in = (const struct sockaddr_in *)addr;
        int port = ntohs(in->sin_port);
        if (port == 27042 || port == 27043) { errno = ECONNREFUSED; return -1; }
    }
    return orig_connect(fd, addr, len);
}
static int (*orig_pthread_getname_np)(pthread_t, char *, size_t);
static int hook_pthread_getname_np(pthread_t t, char *name, size_t len) {
    int r = orig_pthread_getname_np(t, name, len);
    if (r == 0 && name) {
        if (strstr(name, "gum-js-loop") || strstr(name, "gmain") ||
            strstr(name, "frida") || strstr(name, "pool-spawner")) {
            strncpy(name, "com.apple.main-thread", len - 1);
            name[len - 1] = 0;
        }
    }
    return r;
}

// Layer 7: Self Mach-O erase & prologue backup
static void ffEraseSelfHeader(void) {
    Dl_info info;
    if (!dladdr((void *)&ffEraseSelfHeader, &info)) return;
    if (!info.dli_fbase) return;
    struct mach_header_64 *hdr = (struct mach_header_64 *)info.dli_fbase;
    vm_size_t page = 0x4000;
    uintptr_t start = (uintptr_t)hdr & ~(page - 1);
    kern_return_t kr = vm_protect(mach_task_self(), start, page, false, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr == KERN_SUCCESS) {
        memset(hdr, 0, sizeof(struct mach_header_64));
        vm_protect(mach_task_self(), start, page, false, VM_PROT_READ);
    }
}

#define FF_MAX_BACKUP 32
static struct { void *addr; uint8_t bytes[16]; } gBackup[FF_MAX_BACKUP];
static int gBackupCount = 0;
static pthread_mutex_t gBackupLock = PTHREAD_MUTEX_INITIALIZER;
static void ffBackupPrologue(void *addr) {
    if (!addr) return;
    pthread_mutex_lock(&gBackupLock);
    for (int i = 0; i < gBackupCount; i++) {
        if (gBackup[i].addr == addr) { pthread_mutex_unlock(&gBackupLock); return; }
    }
    if (gBackupCount < FF_MAX_BACKUP) {
        gBackup[gBackupCount].addr = addr;
        memcpy(gBackup[gBackupCount].bytes, addr, 16);
        gBackupCount++;
    }
    pthread_mutex_unlock(&gBackupLock);
}
static ssize_t (*orig_read)(int, void *, size_t);
static ssize_t hook_read(int fd, void *buf, size_t n) {
    ssize_t r = orig_read(fd, buf, n);
    if (r >= 16 && buf) {
        pthread_mutex_lock(&gBackupLock);
        for (int i = 0; i < gBackupCount; i++) {
            if (memcmp(buf, gBackup[i].addr, 16) == 0) {
                memcpy(buf, gBackup[i].bytes, 16);
                break;
            }
        }
        pthread_mutex_unlock(&gBackupLock);
    }
    return r;
}

#define HOOK(name, hookfn, orig) do { void *p = dlsym(RTLD_DEFAULT, name); if (p) MSHookFunction(p, (void *)hookfn, (void **)&orig); } while (0)

// ============================================================================
// 2. REAL FF OFFSETS (v31)
// ============================================================================
static const uintptr_t OFF_PLAYER_NICKNAME        = 0x508;
static const uintptr_t OFF_PLAYER_TEAM_INDEX      = 0x4A8;
static const uintptr_t OFF_PLAYER_IS_DEAD         = 0xB04;
static const uintptr_t OFF_PLAYER_IS_BOT          = 0x518;
static const uintptr_t OFF_PLAYER_GAMEOBJECT      = 0x13F8;
static const uintptr_t OFF_BONE_SPINE             = 0xA80;
static const uintptr_t OFF_BONE_HEAD              = 0xA98;
static const uintptr_t OFF_BONE_HIPS              = 0xAA0;
static const uintptr_t OFF_BONE_LEG_L             = 0x2580;
static const uintptr_t OFF_BONE_LEG_R             = 0x2588;
static const uintptr_t OFF_BONE_ARM_L             = 0x2590;
static const uintptr_t OFF_BONE_ARM_R             = 0x2598;
static const uintptr_t OFF_BONE_FOOT_L            = 0x25A0;
static const uintptr_t OFF_BONE_FOOT_R            = 0x25A8;
static const uintptr_t OFF_BONE_NECK              = 0x25C0;

static const uintptr_t RVA_PLAYER_POSTUPDATE      = 0x5B85290;
static const uintptr_t RVA_PLAYER_GET_CURHP       = 0x5B93E38;
static const uintptr_t RVA_PLAYER_GET_MAXHP       = 0x5AF5B4C;
static const uintptr_t RVA_PLAYER_GET_NICKNAME    = 0x5B15AF4;
static const uintptr_t RVA_PLAYER_GET_TEAM        = 0x5B15994;
static const uintptr_t RVA_PLAYER_SET_AIMROT      = 0x5B1C3E0;
static const uintptr_t RVA_GF_CURRENT_LOCAL_PLAYER= 0x5DB83E4;
static const uintptr_t RVA_UNITY_CAMERA_MAIN      = 0x8D444B8;
static const uintptr_t RVA_UNITY_W2S              = 0x8D439C4;
static const uintptr_t RVA_UNITY_TF_GET_POS       = 0x8DA9F3C;
static const uintptr_t RVA_UNITY_GO_GET_TRANSFORM = 0x8D9CB94;

// ============================================================================
// 3. CONFIG & STATE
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
static int gAimBone = 0;
static BOOL gAimHold = NO;

static BOOL gWaveGlow = YES;
static float gWaveSpeed = 3.0f;

static NSString *ffCustomImagePath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/ff_bg.png"];
}

// ============================================================================
// 4. TYPES & FUNC PTRS
// ============================================================================
typedef struct { float x, y, z; } Vector3_t;
typedef struct { float x, y; } Vector2_t;
typedef struct { float x, y, z, w; } Quaternion_t;
typedef struct { char klass[0x10]; int32_t length; uint16_t chars[1]; } Il2CppString_t;

static uintptr_t gUnityBase = 0;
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
static fn_set_aim p_set_aim = NULL;

static std::vector<void *> gPlayers;
static pthread_mutex_t gPlayerLock = PTHREAD_MUTEX_INITIALIZER;

static void *resolve_sym(uintptr_t rva) { return (void *)(gUnityBase + rva); }

typedef struct {
    BOOL valid, isBot;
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

static BOOL isPlayerDead(void *p) { return !p || *(bool *)((uintptr_t)p + OFF_PLAYER_IS_DEAD); }
static BOOL isPlayerBot(void *p) { return p && *(bool *)((uintptr_t)p + OFF_PLAYER_IS_BOT); }
static int getPlayerTeam(void *p) { return p ? *(int *)((uintptr_t)p + OFF_PLAYER_TEAM_INDEX) : 0; }
static void getPlayerName(void *p, char *out, size_t maxLen) {
    out[0] = '\0';
    if (!p || !p_get_nick) return;
    Il2CppString_t *s = p_get_nick(p);
    if (!s || s->length <= 0) return;
    size_t toRead = MIN((size_t)s->length, maxLen - 1);
    for (size_t i = 0; i < toRead; i++) out[i] = (char)(s->chars[i] & 0xFF);
    out[toRead] = '\0';
}

// ============================================================================
// 5. HOOK POSTUPDATE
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
// 6. ESP OVERLAY
// ============================================================================
@interface SwiftESPOverlay : UIView
@property (nonatomic, assign) NSInteger activeCount;
@property (nonatomic, strong) NSArray<NSValue *> *snapshots;
- (void)updateWithPlayers:(const ESPPlayer_t *)players count:(NSInteger)count;
@end

@implementation SwiftESPOverlay
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) { self.backgroundColor = [UIColor clearColor]; self.userInteractionEnabled = NO; }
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
    if (gShowCount) {
        NSString *cnt = [NSString stringWithFormat:@"Swift Software | Players: %ld", (long)self.activeCount];
        [cnt drawAtPoint:CGPointMake(20, 48) withAttributes:@{
            NSFontAttributeName: [UIFont boldSystemFontOfSize:13],
            NSForegroundColorAttributeName: [UIColor whiteColor],
            NSBackgroundColorAttributeName: [[UIColor blackColor] colorWithAlphaComponent:0.6]
        }];
    }
    for (NSValue *val in self.snapshots) {
        ESPPlayer_t p; [val getValue:&p];
        if (!p.valid) continue;
        float hgt = fabsf(p.pos.y - p.head.y);
        if (hgt < 6) hgt = 20;
        float wid = hgt * 0.55f;
        float x = p.pos.x - wid * 0.5f;
        float y = p.head.y;
        UIColor *boxColor = [UIColor redColor];
        if (gWallCheckColor) boxColor = p.visible ? [UIColor greenColor] : [UIColor redColor];
        if (p.isBot) boxColor = [UIColor cyanColor];
        if (p.hp <= 0) boxColor = [UIColor yellowColor];

        if (gShowBox) {
            CGContextSetStrokeColorWithColor(ctx, boxColor.CGColor);
            CGContextSetLineWidth(ctx, 1.5);
            CGContextStrokeRect(ctx, CGRectMake(x, y, wid, hgt));
        }
        if (gShowLines) {
            CGContextSetStrokeColorWithColor(ctx, [boxColor colorWithAlphaComponent:0.7f].CGColor);
            CGContextMoveToPoint(ctx, rect.size.width * 0.5, rect.size.height);
            CGContextAddLineToPoint(ctx, p.pos.x, y + hgt);
            CGContextStrokePath(ctx);
        }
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
        if (gShowName || gShowDistance) {
            NSString *info = [NSString stringWithFormat:@"%s [%dm]", p.name, (int)p.dist];
            [info drawAtPoint:CGPointMake(x, MAX(0, y - 15)) withAttributes:@{
                NSFontAttributeName: [UIFont boldSystemFontOfSize:10.5],
                NSForegroundColorAttributeName: boxColor
            }];
        }
        if (gShowHealth && p.maxHp > 0) {
            float r = fmaxf(0, fminf(1, p.hp / p.maxHp));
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
// 7. ESP CONTROLLER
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
        for (UIWindow *w in [UIApplication sharedApplication].windows) if (w.isKeyWindow) { win = w; break; }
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
    if (!self.overlay || gUnityBase == 0 || !p_local_player || !p_cam_main) return;
    void *cam = p_cam_main();
    void *localP = p_local_player();
    if (!cam || !localP) return;

    int localTeam = getPlayerTeam(localP);
    CGSize scr = self.overlay.bounds.size;

    if (gAimEnabled) {
        CGFloat cx = scr.width / 2.0, cy = scr.height / 2.0;
        UIBezierPath *path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(cx, cy) radius:gAimFov startAngle:0 endAngle:M_PI*2 clockwise:YES];
        self.fovLayer.path = path.CGPath;
        self.fovLayer.position = CGPointZero;
        self.fovLayer.hidden = NO;
    } else self.fovLayer.hidden = YES;

    ESPPlayer_t outPlayers[50];
    memset(outPlayers, 0, sizeof(outPlayers));
    NSInteger validCount = 0;

    pthread_mutex_lock(&gPlayerLock);
    std::vector<void *> snapshot = gPlayers;
    pthread_mutex_unlock(&gPlayerLock);

    for (void *p : snapshot) {
        if (!p || p == localP || isPlayerDead(p)) continue;
        if (!p_get_hp || p_get_hp(p) <= 0) continue;
        int team = getPlayerTeam(p);
        if (gTeamCheck && team == localTeam) continue;
        BOOL bot = isPlayerBot(p);
        if (!gShowBots && bot) continue;

        void *go = *(void **)((uintptr_t)p + OFF_PLAYER_GAMEOBJECT);
        if (!go || !p_go_tf) continue;
        void *tf = p_go_tf(go);
        if (!tf) continue;
        Vector3_t pos = p_get_pos(tf);
        Vector3_t headPos = pos;
        void *bHead = *(void **)((uintptr_t)p + OFF_BONE_HEAD);
        if (bHead) { headPos = p_get_pos(bHead); headPos.y += 0.2f; }
        else headPos.y += 1.8f;

        void *localGo = *(void **)((uintptr_t)localP + OFF_PLAYER_GAMEOBJECT);
        if (!localGo || !p_go_tf) continue;
        void *localTf = p_go_tf(localGo);
        if (!localTf) continue;
        Vector3_t localPos = p_get_pos(localTf);

        float dx = pos.x - localPos.x, dy = pos.y - localPos.y, dz = pos.z - localPos.z;
        float dist = sqrtf(dx*dx + dy*dy + dz*dz);
        if (dist > gMaxDist) continue;
        if (!p_w2s) continue;
        Vector3_t sp = p_w2s(cam, pos, 0);
        Vector3_t hsp = p_w2s(cam, headPos, 0);
        if (sp.z < 0.1f || hsp.z < 0.1f) continue;

        ESPPlayer_t ep;
        memset(&ep, 0, sizeof(ep));
        ep.valid = YES; ep.isBot = bot; ep.team = team;
        ep.hp = (float)p_get_hp(p);
        ep.maxHp = p_get_maxhp ? (float)p_get_maxhp(p) : 100.0f;
        ep.dist = dist;
        ep.pos = (Vector2_t){ sp.x, sp.y };
        ep.head = (Vector2_t){ hsp.x, hsp.y };
        ep.visible = (dist < 150.0f);
        getPlayerName(p, ep.name, sizeof(ep.name));

        if (gShowBones) {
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
                Vector3_t sh = p_w2s(cam, p_get_pos(bHead), 0);
                Vector3_t sn = p_w2s(cam, p_get_pos(bNeck), 0);
                Vector3_t ss = p_w2s(cam, p_get_pos(bSpine), 0);
                Vector3_t ship = p_w2s(cam, p_get_pos(bHips), 0);
                Vector3_t sal = p_w2s(cam, p_get_pos(bArmL), 0);
                Vector3_t sar = p_w2s(cam, p_get_pos(bArmR), 0);
                Vector3_t sll = p_w2s(cam, p_get_pos(bLegL), 0);
                Vector3_t slr = p_w2s(cam, p_get_pos(bLegR), 0);
                Vector3_t sfl = p_w2s(cam, p_get_pos(bFootL), 0);
                Vector3_t sfr = p_w2s(cam, p_get_pos(bFootR), 0);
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
    }
    [self.overlay updateWithPlayers:outPlayers count:validCount];
}
@end

// ============================================================================
// 8. MENU UI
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
        case 22: gAimTeamCheck = sw.isOn; break;
        case 23: gAimWallCheck = sw.isOn; break;
        case 24: gAimHold = sw.isOn; break;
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
        @{@"t": @"Aimbot Enable", @"tag": @21, @"on": @(gAimEnabled)},
        @{@"t": @"Aim Team Check", @"tag": @22, @"on": @(gAimTeamCheck)},
        @{@"t": @"Aim Wallcheck", @"tag": @23, @"on": @(gAimWallCheck)},
        @{@"t": @"Hold to Aim", @"tag": @24, @"on": @(gAimHold)}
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
// 9. RESOLVE & HOOKS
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
    @autoreleasepool {
        HOOK("stat",    hook_stat,    orig_stat);
        HOOK("lstat",   hook_lstat,   orig_lstat);
        HOOK("access",  hook_access,  orig_access);
        HOOK("fopen",   hook_fopen,   orig_fopen);
        HOOK("_dyld_get_image_name", hook_dyld_get_image_name, orig_dyld_get_image_name);
        HOOK("dladdr",  hook_dladdr,  orig_dladdr);
        HOOK("dlsym",   hook_dlsym,   orig_dlsym);
        HOOK("dlopen",  hook_dlopen,  orig_dlopen);
        HOOK("sysctl",  hook_sysctl,  orig_sysctl);
        HOOK("proc_pidinfo", hook_proc_pidinfo, orig_proc_pidinfo);
        HOOK("ptrace",  hook_ptrace,  orig_ptrace);
        HOOK("getppid", hook_getppid, orig_getppid);
        HOOK("connect", hook_connect, orig_connect);
        HOOK("pthread_getname_np", hook_pthread_getname_np, orig_pthread_getname_np);
        HOOK("read",    hook_read,    orig_read);

        Class app = objc_getClass("UIApplication");
        if (app) MSHookMessageEx(app, @selector(canOpenURL:), (IMP)hook_canOpenURL, (IMP *)&orig_canOpenURL);
        Class fm = objc_getClass("NSFileManager");
        if (fm) {
            MSHookMessageEx(fm, @selector(fileExistsAtPath:), (IMP)hook_fileExists, (IMP *)&orig_fileExists);
            MSHookMessageEx(fm, @selector(contentsOfDirectoryAtPath:error:), (IMP)hook_contentsOfDir, (IMP *)&orig_contentsOfDir);
        }

        ResolveUnitySymbols();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            ResolveUnitySymbols();
            ffEraseSelfHeader();
        });
    }
}
