#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <AdSupport/AdSupport.h>
#import <Security/Security.h>
#import <mach/mach.h>
#import <mach/vm_map.h>
#import <mach-o/dyld.h>
#import <sys/sysctl.h>
#import <sys/stat.h>
#import <unistd.h>
#import <stdlib.h>
#import <string.h>
#import <math.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <substrate.h>
#include <dlfcn.h>
#include <fcntl.h>

#ifndef PT_DENY_ATTACH
#define PT_DENY_ATTACH 31
#endif

// ============================================================================
// OFFSETS & DATA STRUCTURES
// ============================================================================

static const uintptr_t OFF_LocalPlayer  = 0x0;
static const uintptr_t OFF_EntityList   = 0x0;
static const uintptr_t OFF_ViewMatrix   = 0x0;
static const uintptr_t OFF_PlayerPos    = 0x0;
static const uintptr_t OFF_PlayerHealth = 0x0;
static const uintptr_t OFF_PlayerName   = 0x0;

// Optional bone offsets
static const uintptr_t OFF_BoneHead      = 0x0;
static const uintptr_t OFF_BoneUpperTorso = 0x0;
static const uintptr_t OFF_BoneLowerTorso = 0x0;
static const uintptr_t OFF_BoneLeftFoot  = 0x0;
static const uintptr_t OFF_BoneRightFoot = 0x0;

// Suppress unused variable warnings for offsets
__attribute__((unused)) static void SuppressOffsetWarnings(void) {
    (void)OFF_LocalPlayer; (void)OFF_EntityList; (void)OFF_ViewMatrix;
    (void)OFF_PlayerPos; (void)OFF_PlayerHealth; (void)OFF_PlayerName;
    (void)OFF_BoneHead; (void)OFF_BoneUpperTorso; (void)OFF_BoneLowerTorso;
    (void)OFF_BoneLeftFoot; (void)OFF_BoneRightFoot;
}

typedef struct {
    float x, y, z;
} Vector3_t;

typedef struct {
    float x, y;
} Vector2_t;

typedef struct {
    float m[4][4];
} ViewMatrix4x4_t;

typedef struct {
    BOOL valid;
    Vector3_t pos3D;
    Vector2_t screenPos;
    Vector2_t headScreenPos;
    float health;
    float distance;
    char name[64];
    BOOL hasBones;
    Vector2_t boneHead2D;
    Vector2_t boneUpperTorso2D;
    Vector2_t boneLowerTorso2D;
    Vector2_t boneLeftFoot2D;
    Vector2_t boneRightFoot2D;
} ESPPlayer_t;

// ============================================================================
// MEMORY READER
// ============================================================================

static BOOL ReadMemory(uintptr_t address, void *buffer, size_t size) {
    if (address == 0 || buffer == NULL || size == 0) return NO;
    vm_size_t outSize = 0;
    kern_return_t kr = vm_read_overwrite(
        mach_task_self(),
        (vm_address_t)address,
        (vm_size_t)size,
        (vm_address_t)buffer,
        &outSize
    );
    return (kr == KERN_SUCCESS && outSize == size);
}

static float CalculateDistance3D(Vector3_t a, Vector3_t b) {
    float dx = a.x - b.x;
    float dy = a.y - b.y;
    float dz = a.z - b.z;
    return sqrtf(dx * dx + dy * dy + dz * dz);
}

static BOOL WorldToScreen(Vector3_t worldPos, const ViewMatrix4x4_t *matrix, CGSize screenSize, Vector2_t *outScreen) {
    if (!matrix || !outScreen || screenSize.width <= 0 || screenSize.height <= 0) return NO;

    float clipW = worldPos.x * matrix->m[0][3] + worldPos.y * matrix->m[1][3] + worldPos.z * matrix->m[2][3] + matrix->m[3][3];
    if (clipW < 0.01f) return NO;

    float clipX = worldPos.x * matrix->m[0][0] + worldPos.y * matrix->m[1][0] + worldPos.z * matrix->m[2][0] + matrix->m[3][0];
    float clipY = worldPos.x * matrix->m[0][1] + worldPos.y * matrix->m[1][1] + worldPos.z * matrix->m[2][1] + matrix->m[3][1];

    float ndcX = clipX / clipW;
    float ndcY = clipY / clipW;

    outScreen->x = (float)((screenSize.width * 0.5f) * (1.0f + ndcX));
    outScreen->y = (float)((screenSize.height * 0.5f) * (1.0f - ndcY));

    return YES;
}

// ============================================================================
// ESP OVERLAY VIEW & ENGINE
// ============================================================================

@interface SwiftESPOverlayView : UIView
@property (nonatomic, assign) NSInteger activePlayerCount;
@property (nonatomic, assign) BOOL showDemoBox;
@property (nonatomic, assign) NSArray<NSValue *> *renderSnapshots;
- (void)updateWithPlayers:(const ESPPlayer_t *)players count:(NSInteger)count demoMode:(BOOL)demoMode;
@end

@implementation SwiftESPOverlayView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
        self.opaque = NO;
        _activePlayerCount = 0;
        _showDemoBox = NO;
        _renderSnapshots = @[];
    }
    return self;
}

- (void)updateWithPlayers:(const ESPPlayer_t *)players count:(NSInteger)count demoMode:(BOOL)demoMode {
    self.activePlayerCount = count;
    self.showDemoBox = demoMode;

    NSMutableArray<NSValue *> *arr = [NSMutableArray arrayWithCapacity:(NSUInteger)MAX(0, count)];
    for (NSInteger i = 0; i < count; i++) {
        ESPPlayer_t p = players[i];
        [arr addObject:[NSValue valueWithBytes:&p objCType:@encode(ESPPlayer_t)]];
    }
    self.renderSnapshots = arr;
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)rect {
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) return;

    CGContextClearRect(ctx, rect);

    NSString *countText = [NSString stringWithFormat:@"Swift Software ESP | Players: %ld", (long)self.activePlayerCount];
    NSDictionary *badgeAttrs = @{
        NSFontAttributeName: [UIFont boldSystemFontOfSize:13.0],
        NSForegroundColorAttributeName: [UIColor whiteColor],
        NSBackgroundColorAttributeName: [[UIColor blackColor] colorWithAlphaComponent:0.65]
    };
    [countText drawAtPoint:CGPointMake(16.0, 44.0) withAttributes:badgeAttrs];

    if (self.showDemoBox) {
        CGFloat boxW = 90.0;
        CGFloat boxH = 150.0;
        CGFloat boxX = (rect.size.width - boxW) * 0.5;
        CGFloat boxY = (rect.size.height - boxH) * 0.5;
        CGRect demoRect = CGRectMake(boxX, boxY, boxW, boxH);

        CGContextSetStrokeColorWithColor(ctx, [UIColor cyanColor].CGColor);
        CGContextSetLineWidth(ctx, 2.0);
        CGContextStrokeRect(ctx, demoRect);

        CGContextMoveToPoint(ctx, rect.size.width * 0.5, rect.size.height);
        CGContextAddLineToPoint(ctx, boxX + boxW * 0.5, boxY + boxH);
        CGContextStrokePath(ctx);

        NSString *demoLabel = @"Swift Demo [0x0] - 25m";
        NSDictionary *demoAttrs = @{
            NSFontAttributeName: [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold],
            NSForegroundColorAttributeName: [UIColor yellowColor]
        };
        [demoLabel drawAtPoint:CGPointMake(boxX, boxY - 16.0) withAttributes:demoAttrs];
        return;
    }

    CGContextSetLineWidth(ctx, 1.5);
    NSDictionary *labelAttrs = @{
        NSFontAttributeName: [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: [UIColor whiteColor]
    };

    for (NSValue *val in self.renderSnapshots) {
        ESPPlayer_t p;
        [val getValue:&p];
        if (!p.valid) continue;

        float height = fabsf(p.screenPos.y - p.headScreenPos.y);
        if (height < 6.0f) height = 24.0f;
        float width = height * 0.55f;
        float x = p.screenPos.x - (width * 0.5f);
        float y = p.headScreenPos.y;

        CGContextSetStrokeColorWithColor(ctx, [UIColor redColor].CGColor);
        CGContextStrokeRect(ctx, CGRectMake(x, y, width, height));

        CGContextSetStrokeColorWithColor(ctx, [[UIColor greenColor] colorWithAlphaComponent:0.8].CGColor);
        CGContextMoveToPoint(ctx, rect.size.width * 0.5, rect.size.height);
        CGContextAddLineToPoint(ctx, p.screenPos.x, y + height);
        CGContextStrokePath(ctx);

        if (p.hasBones) {
            CGContextSetStrokeColorWithColor(ctx, [UIColor cyanColor].CGColor);
            CGContextMoveToPoint(ctx, p.boneHead2D.x, p.boneHead2D.y);
            CGContextAddLineToPoint(ctx, p.boneUpperTorso2D.x, p.boneUpperTorso2D.y);
            CGContextAddLineToPoint(ctx, p.boneLowerTorso2D.x, p.boneLowerTorso2D.y);
            CGContextMoveToPoint(ctx, p.boneLowerTorso2D.x, p.boneLowerTorso2D.y);
            CGContextAddLineToPoint(ctx, p.boneLeftFoot2D.x, p.boneLeftFoot2D.y);
            CGContextMoveToPoint(ctx, p.boneLowerTorso2D.x, p.boneLowerTorso2D.y);
            CGContextAddLineToPoint(ctx, p.boneRightFoot2D.x, p.boneRightFoot2D.y);
            CGContextStrokePath(ctx);
        }

        NSString *playerName = (p.name[0] != '\0') ? [NSString stringWithUTF8String:p.name] : @"Player";
        NSString *infoText = [NSString stringWithFormat:@"%@ [%.1fm]", playerName, p.distance];
        [infoText drawAtPoint:CGPointMake(x, MAX(0.0f, y - 15.0f)) withAttributes:labelAttrs];
    }
}

@end

@interface SwiftESPController : NSObject
@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic, strong) SwiftESPOverlayView *overlayView;
+ (instancetype)sharedInstance;
- (void)start;
- (void)drawESP;
@end

@implementation SwiftESPController

+ (instancetype)sharedInstance {
    static SwiftESPController *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[SwiftESPController alloc] init];
    });
    return instance;
}

- (void)start {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *targetWindow = nil;
        for (UIWindow *win in [UIApplication sharedApplication].windows) {
            if (win.isKeyWindow) { targetWindow = win; break; }
        }
        if (!targetWindow) targetWindow = [UIApplication sharedApplication].windows.firstObject;
        if (!targetWindow) return;

        if (!self.overlayView) {
            self.overlayView = [[SwiftESPOverlayView alloc] initWithFrame:targetWindow.bounds];
            self.overlayView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [targetWindow addSubview:self.overlayView];
        }

        if (!self.displayLink) {
            self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(drawESP)];
            [self.displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        }
    });
}

- (void)drawESP {
    if (!self.overlayView) return;

    CGSize screenSize = self.overlayView.bounds.size;

    if (OFF_LocalPlayer == 0x0 && OFF_EntityList == 0x0 && OFF_ViewMatrix == 0x0) {
        [self.overlayView updateWithPlayers:NULL count:1 demoMode:YES];
        return;
    }

    ViewMatrix4x4_t viewMatrix;
    memset(&viewMatrix, 0, sizeof(viewMatrix));
    if (!ReadMemory(OFF_ViewMatrix, &viewMatrix, sizeof(viewMatrix))) {
        [self.overlayView updateWithPlayers:NULL count:0 demoMode:NO];
        return;
    }

    uintptr_t localPlayerPtr = 0;
    Vector3_t localPos = {0, 0, 0};
    if (ReadMemory(OFF_LocalPlayer, &localPlayerPtr, sizeof(localPlayerPtr)) && localPlayerPtr != 0) {
        ReadMemory(localPlayerPtr + OFF_PlayerPos, &localPos, sizeof(localPos));
    }

    uintptr_t entityListBase = 0;
    if (!ReadMemory(OFF_EntityList, &entityListBase, sizeof(entityListBase)) || entityListBase == 0) {
        [self.overlayView updateWithPlayers:NULL count:0 demoMode:NO];
        return;
    }

    ESPPlayer_t players[50];
    memset(players, 0, sizeof(players));
    NSInteger validCount = 0;

    const int maxEntities = 50;
    for (int i = 0; i < maxEntities; i++) {
        uintptr_t entityPtr = 0;
        uintptr_t entryAddr = entityListBase + (uintptr_t)(i * sizeof(uintptr_t));
        if (!ReadMemory(entryAddr, &entityPtr, sizeof(entityPtr)) || entityPtr == 0) continue;
        if (entityPtr == localPlayerPtr) continue;

        float health = 100.0f;
        if (OFF_PlayerHealth != 0x0) {
            if (!ReadMemory(entityPtr + OFF_PlayerHealth, &health, sizeof(health)) || health <= 0.0f) continue;
        }

        Vector3_t pos3D = {0, 0, 0};
        if (OFF_PlayerPos != 0x0) {
            if (!ReadMemory(entityPtr + OFF_PlayerPos, &pos3D, sizeof(pos3D))) continue;
        }

        Vector2_t footScreen = {0, 0};
        Vector3_t headWorld = {pos3D.x, pos3D.y + 1.8f, pos3D.z};
        Vector2_t headScreen = {0, 0};

        if (!WorldToScreen(pos3D, &viewMatrix, screenSize, &footScreen)) continue;
        if (!WorldToScreen(headWorld, &viewMatrix, screenSize, &headScreen)) {
            headScreen.x = footScreen.x;
            headScreen.y = footScreen.y - 40.0f;
        }

        ESPPlayer_t p;
        memset(&p, 0, sizeof(p));
        p.valid = YES;
        p.pos3D = pos3D;
        p.screenPos = footScreen;
        p.headScreenPos = headScreen;
        p.health = health;
        p.distance = CalculateDistance3D(localPos, pos3D);

        if (OFF_PlayerName != 0x0) {
            uintptr_t namePtr = 0;
            if (ReadMemory(entityPtr + OFF_PlayerName, &namePtr, sizeof(namePtr)) && namePtr != 0) {
                ReadMemory(namePtr, p.name, sizeof(p.name) - 1);
            } else {
                ReadMemory(entityPtr + OFF_PlayerName, p.name, sizeof(p.name) - 1);
            }
        }

        if (OFF_BoneHead != 0x0 && OFF_BoneUpperTorso != 0x0 && OFF_BoneLowerTorso != 0x0 && OFF_BoneLeftFoot != 0x0 && OFF_BoneRightFoot != 0x0) {
            Vector3_t bHead = {0}, bUpper = {0}, bLower = {0}, bLFoot = {0}, bRFoot = {0};
            BOOL okH = ReadMemory(entityPtr + OFF_BoneHead, &bHead, sizeof(bHead));
            BOOL okU = ReadMemory(entityPtr + OFF_BoneUpperTorso, &bUpper, sizeof(bUpper));
            BOOL okL = ReadMemory(entityPtr + OFF_BoneLowerTorso, &bLower, sizeof(bLower));
            BOOL okLF = ReadMemory(entityPtr + OFF_BoneLeftFoot, &bLFoot, sizeof(bLFoot));
            BOOL okRF = ReadMemory(entityPtr + OFF_BoneRightFoot, &bRFoot, sizeof(bRFoot));

            if (okH && okU && okL && okLF && okRF &&
                WorldToScreen(bHead, &viewMatrix, screenSize, &p.boneHead2D) &&
                WorldToScreen(bUpper, &viewMatrix, screenSize, &p.boneUpperTorso2D) &&
                WorldToScreen(bLower, &viewMatrix, screenSize, &p.boneLowerTorso2D) &&
                WorldToScreen(bLFoot, &viewMatrix, screenSize, &p.boneLeftFoot2D) &&
                WorldToScreen(bRFoot, &viewMatrix, screenSize, &p.boneRightFoot2D)) {
                p.hasBones = YES;
            }
        }

        players[validCount++] = p;
    }

    [self.overlayView updateWithPlayers:players count:validCount demoMode:NO];
}

@end

// ============================================================================
// RESET GUEST ACCOUNT
// ============================================================================

void SwiftResetGuestAccount(void) {
    @try {
        NSString *bundleId = [[NSBundle mainBundle] bundleIdentifier];
        if (bundleId) [[NSUserDefaults standardUserDefaults] removePersistentDomainForName:bundleId];
        
        NSDictionary *defaultsDict = [[NSUserDefaults standardUserDefaults] dictionaryRepresentation];
        for (id key in defaultsDict) {
            [[NSUserDefaults standardUserDefaults] removeObjectForKey:key];
        }
        [[NSUserDefaults standardUserDefaults] synchronize];

        NSArray *secClasses = @[
            (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecClassInternetPassword,
            (__bridge id)kSecClassCertificate,
            (__bridge id)kSecClassKey,
            (__bridge id)kSecClassIdentity
        ];
        for (id secClass in secClasses) {
            NSDictionary *spec = @{ (__bridge id)kSecClass: secClass };
            SecItemDelete((__bridge CFDictionaryRef)spec);
        }

        NSFileManager *fm = [NSFileManager defaultManager];
        NSArray<NSString *> *cachePaths = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
        for (NSString *cacheDir in cachePaths) {
            NSArray<NSString *> *contents = [fm contentsOfDirectoryAtPath:cacheDir error:nil];
            for (NSString *item in contents) {
                [fm removeItemAtPath:[cacheDir stringByAppendingPathComponent:item] error:nil];
            }
        }
    } @catch (NSException *exception) {}
    exit(0);
}

// ============================================================================
// ANTI-CHEAT BYPASS & SPOOFING
// ============================================================================

static BOOL SwiftIsBlockedPath(const char *path) {
    if (!path) return NO;
    NSString *s = [NSString stringWithUTF8String:path];
    if (!s) return NO;
    NSArray<NSString *> *blocked = @[@"/var/jb", @"/Library/MobileSubstrate", @"/usr/libexec/cydia", @"/Applications/Cydia.app", @"/bin/bash", @"/bin/sh", @"/etc/apt", @"/private/var/lib/apt", @"Cydia", @"SwiftSoftware.dylib"];
    for (NSString *needle in blocked) {
        if ([s rangeOfString:needle options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    }
    return NO;
}

static BOOL SwiftIsHiddenImageName(const char *name) {
    if (!name) return NO;
    NSString *s = [NSString stringWithUTF8String:name];
    if (!s) return NO;
    NSArray<NSString *> *tokens = @[@"SwiftSoftware", @"Substrate", @"CydiaSubstrate", @"ellekit", @"TweakInject"];
    for (NSString *token in tokens) {
        if ([s rangeOfString:token options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    }
    return NO;
}

static FILE *(*orig_fopen)(const char *, const char *) = NULL;
static int (*orig_stat)(const char *, struct stat *) = NULL;
static int (*orig_lstat)(const char *, struct stat *) = NULL;
static int (*orig_access)(const char *, int) = NULL;
static uint32_t (*orig__dyld_image_count)(void) = NULL;
static const char *(*orig__dyld_get_image_name)(uint32_t) = NULL;
static char *(*orig_getenv)(const char *) = NULL;
static char ***(*orig__NSGetEnviron)(void) = NULL;
static int (*orig_ptrace)(int, pid_t, caddr_t, int) = NULL;
static int (*orig_sysctl)(int *, u_int, void *, size_t *, void *, size_t) = NULL;
static int (*orig_sysctlbyname)(const char *, void *, size_t *, void *, size_t) = NULL;

static FILE *replaced_fopen(const char *filename, const char *mode) {
    if (SwiftIsBlockedPath(filename)) { errno = ENOENT; return NULL; }
    return orig_fopen ? orig_fopen(filename, mode) : NULL;
}

static int replaced_stat(const char *path, struct stat *buf) {
    if (SwiftIsBlockedPath(path)) { errno = ENOENT; return -1; }
    return orig_stat ? orig_stat(path, buf) : -1;
}

static int replaced_lstat(const char *path, struct stat *buf) {
    if (SwiftIsBlockedPath(path)) { errno = ENOENT; return -1; }
    return orig_lstat ? orig_lstat(path, buf) : -1;
}

static int replaced_access(const char *path, int amode) {
    if (SwiftIsBlockedPath(path)) { errno = ENOENT; return -1; }
    return orig_access ? orig_access(path, amode) : -1;
}

static uint32_t replaced__dyld_image_count(void) {
    if (!orig__dyld_image_count || !orig__dyld_get_image_name) return 0;
    uint32_t total = orig__dyld_image_count();
    uint32_t visible = 0;
    for (uint32_t i = 0; i < total; i++) {
        if (!SwiftIsHiddenImageName(orig__dyld_get_image_name(i))) visible++;
    }
    return visible;
}

static const char *replaced__dyld_get_image_name(uint32_t image_index) {
    if (!orig__dyld_image_count || !orig__dyld_get_image_name) return "/usr/lib/system/libdyld.dylib";
    uint32_t total = orig__dyld_image_count();
    uint32_t visible = 0;
    for (uint32_t i = 0; i < total; i++) {
        const char *img = orig__dyld_get_image_name(i);
        if (!SwiftIsHiddenImageName(img)) {
            if (visible == image_index) return img;
            visible++;
        }
    }
    return "/usr/lib/system/libdyld.dylib";
}

static char *replaced_getenv(const char *name) {
    if (name && (strcasecmp(name, "DYLD_INSERT_LIBRARIES") == 0 || strcasestr(name, "FRIDA") != NULL)) {
        return NULL;
    }
    return orig_getenv ? orig_getenv(name) : NULL;
}

static char ***replaced__NSGetEnviron(void) {
    static char *emptyEnv[1] = { NULL };
    if (!orig__NSGetEnviron) return (char ***)&emptyEnv;
    char ***envPtr = orig__NSGetEnviron();
    if (!envPtr || !(*envPtr)) return envPtr;
    char **envp = *envPtr;
    size_t writeIdx = 0;
    for (size_t i = 0; envp[i] != NULL; i++) {
        if (strncasecmp(envp[i], "DYLD_INSERT_LIBRARIES=", 22) == 0 || strcasestr(envp[i], "FRIDA") != NULL) continue;
        envp[writeIdx++] = envp[i];
    }
    envp[writeIdx] = NULL;
    return envPtr;
}

extern "C" int replaced_ptrace(int _request, pid_t _pid, caddr_t _addr, int _data) {
    if (_request == PT_DENY_ATTACH) return 0;
    return orig_ptrace ? orig_ptrace(_request, _pid, _addr, _data) : 0;
}

static int replaced_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    int ret = orig_sysctl ? orig_sysctl(name, namelen, oldp, oldlenp, newp, newlen) : -1;
    if (ret != 0 || !name || namelen < 3) return ret;

    if (name[0] == CTL_KERN && name[1] == KERN_PROC && name[2] == KERN_PROC_PID && oldp && oldlenp && *oldlenp >= sizeof(struct kinfo_proc)) {
        struct kinfo_proc *info = (struct kinfo_proc *)oldp;
        info->kp_proc.p_flag &= ~P_TRACED;
    }

    if (name[0] == CTL_KERN && name[1] == KERN_PROC && name[2] == KERN_PROC_ALL && oldp && oldlenp && *oldlenp >= sizeof(struct kinfo_proc)) {
        size_t count = *oldlenp / sizeof(struct kinfo_proc);
        struct kinfo_proc *procs = (struct kinfo_proc *)oldp;
        size_t kept = 0;
        const char *hidden[] = { "frida", "cycript", "gdb" };
        for (size_t i = 0; i < count; i++) {
            const char *comm = procs[i].kp_proc.p_comm;
            BOOL hide = NO;
            for (size_t k = 0; k < 3; k++) {
                if (strcasestr(comm, hidden[k]) != NULL) { hide = YES; break; }
            }
            if (!hide) {
                procs[i].kp_proc.p_flag &= ~P_TRACED;
                procs[kept++] = procs[i];
            }
        }
        *oldlenp = kept * sizeof(struct kinfo_proc);
    }
    return ret;
}

static int replaced_sysctlbyname(const char *name, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    int ret = orig_sysctlbyname ? orig_sysctlbyname(name, oldp, oldlenp, newp, newlen) : -1;
    if (name && strcmp(name, "en0") == 0 && oldp && oldlenp && *oldlenp >= 6) {
        uint8_t mac[6] = { 0x02, 0x1A, 0x2B, 0x3C, 0x4D, 0x5E };
        memcpy(oldp, mac, 6);
        *oldlenp = 6;
        return 0;
    }
    return ret;
}

// ============================================================================
// HOOKS & CONSTRUCTOR
// ============================================================================

%hook NSFileManager
- (BOOL)fileExistsAtPath:(NSString *)path {
    @try {
        if (path && SwiftIsBlockedPath([path UTF8String])) return NO;
        return %orig;
    } @catch (NSException *e) { return NO; }
}
%end

%hook UIDevice
- (NSUUID *)identifierForVendor {
    @try {
        (void)%orig;
        static NSUUID *spoofed = nil;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{ spoofed = [[NSUUID alloc] initWithUUIDString:@"9F4A2B1C-3D4E-4F5A-8B9C-0D1E2F3A4B5C"]; });
        return spoofed;
    } @catch (NSException *e) { return [NSUUID UUID]; }
}
%end

%hook ASIdentifierManager
- (NSUUID *)advertisingIdentifier {
    @try {
        (void)%orig;
        static NSUUID *spoofed = nil;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{ spoofed = [[NSUUID alloc] initWithUUIDString:@"A1B2C3D4-E5F6-4789-ABCD-112233445566"]; });
        return spoofed;
    } @catch (NSException *e) { return [NSUUID UUID]; }
}
%end

static OSStatus (*orig_SecItemCopyMatching)(CFDictionaryRef, CFTypeRef *) = NULL;
static OSStatus (*orig_SecItemAdd)(CFDictionaryRef, CFTypeRef *) = NULL;

static OSStatus replaced_SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    @try {
        if (!orig_SecItemCopyMatching) return errSecItemNotFound;
        return orig_SecItemCopyMatching(query, result);
    } @catch (NSException *e) { return errSecItemNotFound; }
}

static OSStatus replaced_SecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
    @try {
        if (!orig_SecItemAdd) return errSecSuccess;
        return orig_SecItemAdd(attributes, result);
    } @catch (NSException *e) { return errSecSuccess; }
}

%hook GarenaReportManager
- (void)reportPlayer:(id)player reason:(id)reason {
    (void)player; (void)reason;
}
%end

%hook LocalPlayer
- (NSString *)getPlayerName {
    @try { (void)%orig; return @"Swift Software"; } @catch (NSException *e) { return @"Swift Software"; }
}
- (NSInteger)getRank {
    @try { (void)%orig; return 999; } @catch (NSException *e) { return 999; }
}
%end

%ctor {
    @try {
        MSHookFunction((void *)fopen, (void *)replaced_fopen, (void **)&orig_fopen);
        MSHookFunction((void *)stat, (void *)replaced_stat, (void **)&orig_stat);
        MSHookFunction((void *)lstat, (void *)replaced_lstat, (void **)&orig_lstat);
        MSHookFunction((void *)access, (void *)replaced_access, (void **)&orig_access);
        MSHookFunction((void *)_dyld_image_count, (void *)replaced__dyld_image_count, (void **)&orig__dyld_image_count);
        MSHookFunction((void *)_dyld_get_image_name, (void *)replaced__dyld_get_image_name, (void **)&orig__dyld_get_image_name);
        MSHookFunction((void *)getenv, (void *)replaced_getenv, (void **)&orig_getenv);
        
        void *nsGetEnvironSym = dlsym(RTLD_DEFAULT, "_NSGetEnviron");
        if (nsGetEnvironSym) {
            MSHookFunction(nsGetEnvironSym, (void *)replaced__NSGetEnviron, (void **)&orig__NSGetEnviron);
        }

        extern "C" int ptrace(int, pid_t, caddr_t, int);
        MSHookFunction((void *)ptrace, (void *)replaced_ptrace, (void **)&orig_ptrace);
        MSHookFunction((void *)sysctl, (void *)replaced_sysctl, (void **)&orig_sysctl);
        MSHookFunction((void *)sysctlbyname, (void *)replaced_sysctlbyname, (void **)&orig_sysctlbyname);

        MSHookFunction((void *)SecItemCopyMatching, (void *)replaced_SecItemCopyMatching, (void **)&orig_SecItemCopyMatching);
        MSHookFunction((void *)SecItemAdd, (void *)replaced_SecItemAdd, (void **)&orig_SecItemAdd);

        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification * _Nonnull note) {
            (void)note;
            [[SwiftESPController sharedInstance] start];
        }];
    } @catch (NSException *e) {}
}
