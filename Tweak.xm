// FFMenuController.m — FreeFire iOS, il2cpp v31, UnityFramework arm64
// Nối tiếp FFESPController.m — dùng chung base/symbol đã resolve
// Hook-safe: hook qua Player.PostUpdate để gom player, không patch game code

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <substrate.h>
#import <mach/mach.h>
#import "FFOffsets.h"

// ═════════════════════════════════════════════════════════════════════════════
// SHARED — khớp với FFESPController.m (copy y nguyên, không đổi tên)
// ═════════════════════════════════════════════════════════════════════════════
typedef struct { float x, y, z; } Vector3_t;
typedef struct { float x, y; } Vector2_t;
typedef struct { float x, y, z, w; } Quaternion_t;
typedef struct { char klass[0x10]; int32_t length; uint16_t chars[1]; } Il2CppString_t;

extern uintptr_t gBase;
extern void *gCamMain(void);
extern void *gLocalPlayer(void);
extern void *gCurrentMatch(void);
extern Vector3_t tfPos(void *tf);
extern Vector3_t w2v(void *cam, Vector3_t p);
extern void *playerHeadTf(void *p);
extern int playerCurHp(void *p);
extern int playerMaxHp(void *p);
extern bool playerIsVisible(void *p);
extern bool playerIsDieing(void *p);
extern bool playerIsReallyDead(void *p);
extern void playerNick(void *p, char *out, size_t n);
extern int playerTeam(void *p);
extern Quaternion_t playerAimRot(void *p);
extern void playerSetAimRot(void *p, Quaternion_t q, bool b);
extern bool safeReadPtr(uintptr_t a, void **o);

// ═════════════════════════════════════════════════════════════════════════════
// CONFIG — lưu qua NSUserDefaults để không mất khi respring
// ═════════════════════════════════════════════════════════════════════════════
#define FF_DEFS @"ff_esp_cfg"

@interface FFConfig : NSObject
@property (nonatomic, assign) BOOL  espOn, boxOn, bonesOn, linesOn;
@property (nonatomic, assign) BOOL  nameOn, distOn, healthOn, countOn;
@property (nonatomic, assign) BOOL  teamCheck, showBots, visColor, waveGlow;
@property (nonatomic, assign) float maxDist, fov, aimSmooth, aimFovSlider;
@property (nonatomic, assign) BOOL  aimOn, silentOn, silentKill;
@property (nonatomic, assign) BOOL  wallCheck, scopeOnly, autoFire, scopeFire;
@property (nonatomic, assign) BOOL  aimKeyOn; // nút aim riêng
@property (nonatomic, assign) int   aimBone;  // 0=head, 1=chest, 2=neck
+ (instancetype)shared;
- (void)load;
- (void)save;
@end

@implementation FFConfig
+ (instancetype)shared { static FFConfig *c; static dispatch_once_t o; dispatch_once(&o, ^{ c = [self new]; [c load]; }); return c; }
- (void)load {
    NSDictionary *d = [[NSUserDefaults standardUserDefaults] dictionaryForKey:FF_DEFS];
    if (!d) {
        self.espOn = self.boxOn = self.bonesOn = self.linesOn = YES;
        self.nameOn = self.distOn = self.healthOn = self.countOn = YES;
        self.teamCheck = self.showBots = self.visColor = YES;
        self.waveGlow = YES;
        self.maxDist = 300.0f;
        self.fov = 180.0f;
        self.aimSmooth = 3.0f;
        self.aimFovSlider = 180.0f;
        self.aimOn = self.silentOn = self.silentKill = NO;
        self.wallCheck = self.scopeOnly = NO;
        self.autoFire = self.scopeFire = NO;
        self.aimKeyOn = NO;
        self.aimBone = 0;
        return;
    }
    self.espOn     = [d[@"espOn"] boolValue];
    self.boxOn     = [d[@"boxOn"] boolValue];
    self.bonesOn   = [d[@"bonesOn"] boolValue];
    self.linesOn   = [d[@"linesOn"] boolValue];
    self.nameOn    = [d[@"nameOn"] boolValue];
    self.distOn    = [d[@"distOn"] boolValue];
    self.healthOn  = [d[@"healthOn"] boolValue];
    self.countOn   = [d[@"countOn"] boolValue];
    self.teamCheck = [d[@"teamCheck"] boolValue];
    self.showBots  = [d[@"showBots"] boolValue];
    self.visColor  = [d[@"visColor"] boolValue];
    self.waveGlow  = [d[@"waveGlow"] boolValue];
    self.maxDist   = [d[@"maxDist"] floatValue];
    self.fov       = [d[@"fov"] floatValue];
    self.aimSmooth = [d[@"aimSmooth"] floatValue];
    self.aimFovSlider = [d[@"aimFovSlider"] floatValue];
    self.aimOn     = [d[@"aimOn"] boolValue];
    self.silentOn  = [d[@"silentOn"] boolValue];
    self.silentKill = [d[@"silentKill"] boolValue];
    self.wallCheck = [d[@"wallCheck"] boolValue];
    self.scopeOnly = [d[@"scopeOnly"] boolValue];
    self.autoFire  = [d[@"autoFire"] boolValue];
    self.scopeFire = [d[@"scopeFire"] boolValue];
    self.aimKeyOn  = [d[@"aimKeyOn"] boolValue];
    self.aimBone   = [d[@"aimBone"] intValue];
}
- (void)save {
    NSDictionary *d = @{
        @"espOn": @(self.espOn), @"boxOn": @(self.boxOn),
        @"bonesOn": @(self.bonesOn), @"linesOn": @(self.linesOn),
        @"nameOn": @(self.nameOn), @"distOn": @(self.distOn),
        @"healthOn": @(self.healthOn), @"countOn": @(self.countOn),
        @"teamCheck": @(self.teamCheck), @"showBots": @(self.showBots),
        @"visColor": @(self.visColor), @"waveGlow": @(self.waveGlow),
        @"maxDist": @(self.maxDist), @"fov": @(self.fov),
        @"aimSmooth": @(self.aimSmooth), @"aimFovSlider": @(self.aimFovSlider),
        @"aimOn": @(self.aimOn), @"silentOn": @(self.silentOn),
        @"silentKill": @(self.silentKill), @"wallCheck": @(self.wallCheck),
        @"scopeOnly": @(self.scopeOnly), @"autoFire": @(self.autoFire),
        @"scopeFire": @(self.scopeFire), @"aimKeyOn": @(self.aimKeyOn),
        @"aimBone": @(self.aimBone)
    };
    [[NSUserDefaults standardUserDefaults] setObject:d forKey:FF_DEFS];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
@end

// ═════════════════════════════════════════════════════════════════════════════
// AIMBOT — tính target, lerp aim, silent qua SetAimRotation
// ═════════════════════════════════════════════════════════════════════════════
@interface FFAimbot : NSObject
+ (instancetype)shared;
- (void)tick;
@end

@implementation FFAimbot

+ (instancetype)shared {
    static FFAimbot *a; static dispatch_once_t o;
    dispatch_once(&o, ^{ a = [self new]; });
    return a;
}

static inline float fov2d(Vector3_t cam, Vector3_t p) {
    Vector3_t c = w2v(cam, p);
    if (c.z <= 0.1f) return 9999.f;
    int sw = [[UIScreen mainScreen] bounds].size.width;
    int sh = [[UIScreen mainScreen] bounds].size.height;
    float dx = c.x - sw * 0.5f;
    float dy = c.y - sh * 0.5f;
    return sqrtf(dx*dx + dy*dy);
}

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

- (void)tick {
    FFConfig *cfg = [FFConfig shared];
    if (!cfg.aimOn && !cfg.silentOn && !cfg.silentKill) return;
    if (gBase == 0) return;

    void *cam    = gCamMain();
    void *localP = gLocalPlayer();
    void *match  = gCurrentMatch();
    if (!cam || !localP || !match) return;

    // scope guard
    if (cfg.scopeOnly) {
        bool sighting = false;
        // get_IsSighting — RVA PASS log 0x05B0F4BC
        typedef bool (*fn_bool_p)(void*, void*);
        static fn_bool_p p_sight = NULL;
        if (!p_sight) p_sight = (fn_bool_p)(gBase + 0x05B0F4BC);
        sighting = p_sight(localP, NULL);
        if (!sighting) return;
    }

    // iterate dictionary (copy từ ESP)
    uintptr_t dictAddr = (uintptr_t)match + 0x148;
    uintptr_t entries = 0; int count = 0;
    if (!safeReadPtr(dictAddr + 0x18, (void **)&entries)) return;
    if (!safeReadPtr(dictAddr + 0x20, (void **)&count)) return;
    if (count <= 0 || count > 200 || !entries) return;

    void *best = NULL; float bestFov = cfg.aimFovSlider;
    Vector3_t bestHead = {0,0,0};
    int localTeam = playerTeam(localP);
    Vector3_t localHead = tfPos(playerHeadTf(localP));

    for (int i = 0; i < count; i++) {
        uintptr_t e = entries + i * 24;
        int hash = 0; memcpy(&hash, (void*)e, 4);
        if (hash < 0) continue;
        void *p = NULL;
        if (!safeReadPtr(e + 16, &p) || !p || p == localP) continue;
        if (playerIsReallyDead(p) || playerIsDieing(p)) continue;
        if (cfg.teamCheck && playerTeam(p) == localTeam) continue;
        if (cfg.wallCheck && !playerIsVisible(p)) continue;

        void *hTf = playerHeadTf(p);
        if (!hTf) continue;
        Vector3_t hp = tfPos(hTf);
        float d = fov2d(cam, hp);
        if (d < bestFov) { bestFov = d; best = p; bestHead = hp; }
    }
    if (!best) return;

    // vector từ local head -> target head
    Vector3_t dir = { bestHead.x - localHead.x,
                      bestHead.y - localHead.y,
                      bestHead.z - localHead.z };
    float len = sqrtf(dir.x*dir.x + dir.y*dir.y + dir.z*dir.z);
    if (len < 1e-3f) return;
    dir.x/=len; dir.y/=len; dir.z/=len;

    Quaternion_t want = quatLookAt(dir);

    // silent = set trực tiếp, không lerp; aim = lerp theo smooth
    if (cfg.silentOn || cfg.silentKill) {
        // Silent aim: set aim cho local, để game engine bắn đúng hướng
        playerSetAimRot(localP, want, true);
    } else {
        Quaternion_t cur = playerAimRot(localP);
        float t = fmaxf(0.02f, fminf(1.0f, 1.0f / fmaxf(1.0f, cfg.aimSmooth)));
        Quaternion_t next = quatSlerp(cur, want, t);
        playerSetAimRot(localP, next, true);
    }
}
@end

// ═════════════════════════════════════════════════════════════════════════════
// HOOK — Player.PostUpdate: gom player, không patch engine
// ═════════════════════════════════════════════════════════════════════════════
static void (*orig_PostUpdate)(void *self, float dt, float tm);
static void hook_PostUpdate(void *self, float dt, float tm) {
    orig_PostUpdate(self, dt, tm);
    // placeholder — nếu cần per-player update logic sau này
}

static void installPostUpdateHook(void) {
    if (gBase == 0) return;
    MSHookFunction((void *)(gBase + F_PLAYER_POSTUPDATE),
                   (void *)hook_PostUpdate,
                   (void **)&orig_PostUpdate);
}

// ═════════════════════════════════════════════════════════════════════════════
// MENU — draggable, tabbed, keng
// ═════════════════════════════════════════════════════════════════════════════
@interface FFMenuView : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, strong) UISegmentedControl *tabs;
@property (nonatomic, strong) UIScrollView *content;
@property (nonatomic, assign) NSInteger currentTab;
@property (nonatomic, strong) NSMutableArray<UIView *> *rows;
- (void)rebuild;
@end

@implementation FFMenuView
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
    self.rows = [NSMutableArray array];
    CGFloat y = 6;
    CGFloat w = self.content.bounds.size.width;
    FFConfig *c = [FFConfig shared];

    auto = ^(NSString *title, BOOL val, void (^cb)(BOOL)) {
        UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectMake(w - 60, y, 51, 31)];
        sw.on = val;
        sw.onTintColor = [UIColor colorWithRed:0.3 green:0.9 blue:0.6 alpha:1];
        sw.tag = self.rows.count;
        [self.content addSubview:sw];
        UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(14, y, w - 80, 31)];
        l.text = title;
        l.textColor = [UIColor whiteColor];
        l.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
        [self.content addSubview:l];
        [self.rows addObject:sw];
        y += 40;
        // store cb via block via objc_setAssociatedObject
        objc_setAssociatedObject(sw, "cb", cb, OBJC_ASSOCIATION_COPY_NONATOMIC);
        [sw addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    };

    if (self.currentTab == 0) {
        [self addSwitch:@"ESP ON"     val:c.espOn     cb:^(BOOL v){ c.espOn = v; }];
        [self addSwitch:@"Box"        val:c.boxOn     cb:^(BOOL v){ c.boxOn = v; }];
        [self addSwitch:@"Bones"      val:c.bonesOn   cb:^(BOOL v){ c.bonesOn = v; }];
        [self addSwitch:@"Lines"      val:c.linesOn   cb:^(BOOL v){ c.linesOn = v; }];
        [self addSwitch:@"Name"       val:c.nameOn    cb:^(BOOL v){ c.nameOn = v; }];
        [self addSwitch:@"Distance"   val:c.distOn    cb:^(BOOL v){ c.distOn = v; }];
        [self addSwitch:@"Health"     val:c.healthOn  cb:^(BOOL v){ c.healthOn = v; }];
        [self addSwitch:@"Count"      val:c.countOn   cb:^(BOOL v){ c.countOn = v; }];
        [self addSwitch:@"Team Check" val:c.teamCheck cb:^(BOOL v){ c.teamCheck = v; }];
        [self addSwitch:@"Show Bots"  val:c.showBots  cb:^(BOOL v){ c.showBots = v; }];
        [self addSwitch:@"Vis Color"  val:c.visColor  cb:^(BOOL v){ c.visColor = v; }];
        [self addSwitch:@"Wave Glow"  val:c.waveGlow  cb:^(BOOL v){ c.waveGlow = v; }];
        [self addSlider:@"Max Dist"   val:c.maxDist   min:50 max:600 cb:^(float v){ c.maxDist = v; }];
    } else if (self.currentTab == 1) {
        [self addSwitch:@"Aimbot"     val:c.aimOn     cb:^(BOOL v){ c.aimOn = v; }];
        [self addSwitch:@"Scope Only" val:c.scopeOnly cb:^(BOOL v){ c.scopeOnly = v; }];
        [self addSwitch:@"Wall Check" val:c.wallCheck cb:^(BOOL v){ c.wallCheck = v; }];
        [self addSwitch:@"Auto Fire"  val:c.autoFire  cb:^(BOOL v){ c.autoFire = v; }];
        [self addSwitch:@"Scope Fire" val:c.scopeFire cb:^(BOOL v){ c.scopeFire = v; }];
        [self addSlider:@"FOV"        val:c.fov       min:10 max:360 cb:^(float v){ c.fov = v; }];
        [self addSlider:@"Aim FOV"    val:c.aimFovSlider min:10 max:360 cb:^(float v){ c.aimFovSlider = v; }];
        [self addSlider:@"Smooth"     val:c.aimSmooth min:1 max:20 cb:^(float v){ c.aimSmooth = v; }];
        [self addSwitch:@"Aim Key"    val:c.aimKeyOn  cb:^(BOOL v){ c.aimKeyOn = v; }];
    } else if (self.currentTab == 2) {
        [self addSwitch:@"Silent Aim" val:c.silentOn   cb:^(BOOL v){ c.silentOn = v; }];
        [self addSwitch:@"Silent Kill" val:c.silentKill cb:^(BOOL v){ c.silentKill = v; }];
        [self addSwitch:@"Auto Fire"  val:c.autoFire   cb:^(BOOL v){ c.autoFire = v; }];
        [self addSwitch:@"Wall Check" val:c.wallCheck  cb:^(BOOL v){ c.wallCheck = v; }];
    } else {
        [self addSwitch:@"Team Check" val:c.teamCheck cb:^(BOOL v){ c.teamCheck = v; }];
        [self addSwitch:@"Show Bots"  val:c.showBots  cb:^(BOOL v){ c.showBots = v; }];
        [self addSwitch:@"Vis Color"  val:c.visColor  cb:^(BOOL v){ c.visColor = v; }];
        [self addSwitch:@"Wave Glow"  val:c.waveGlow  cb:^(BOOL v){ c.waveGlow = v; }];
    }
    self.content.contentSize = CGSizeMake(w, y + 10);
}
- (void)addSwitch:(NSString *)title val:(BOOL)val cb:(void (^)(BOOL))cb {
    CGFloat w = self.content.bounds.size.width;
    CGFloat y = self.content.contentSize.height;
    UISwitch *sw = [[UISwitch alloc] initWithFrame:CGRectMake(w - 60, y, 51, 31)];
    sw.on = val;
    sw.onTintColor = [UIColor colorWithRed:0.3 green:0.9 blue:0.6 alpha:1];
    objc_setAssociatedObject(sw, "cb", cb, OBJC_ASSOCIATION_COPY_NONATOMIC);
    [sw addTarget:self action:@selector(switched:) forControlEvents:UIControlEventValueChanged];
    [self.content addSubview:sw];
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(14, y, w - 80, 31)];
    l.text = title;
    l.textColor = [UIColor whiteColor];
    l.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    [self.content addSubview:l];
    self.content.contentSize = CGSizeMake(w, y + 40);
}
- (void)addSlider:(NSString *)title val:(float)val min:(float)mn max:(float)mx cb:(void (^)(float))cb {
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
    objc_setAssociatedObject(sl, "cb", cb, OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(sl, "lbl", l, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [sl addTarget:self action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];
    [self.content addSubview:sl];
    self.content.contentSize = CGSizeMake(w, y + 62);
}
- (void)switched:(UISwitch *)s {
    void (^cb)(BOOL) = objc_getAssociatedObject(s, "cb");
    if (cb) cb(s.isOn);
    [[FFConfig shared] save];
}
- (void)sliderChanged:(UISlider *)s {
    void (^cb)(float) = objc_getAssociatedObject(s, "cb");
    if (cb) cb(s.value);
    UILabel *l = objc_getAssociatedObject(s, "lbl");
    if (l) l.text = [NSString stringWithFormat:@"%@: %.0f", l.text, s.value];
    [[FFConfig shared] save];
}
@end

// ═════════════════════════════════════════════════════════════════════════════
// BOOT — wire các thứ lại với nhau, dispatch tick
// ═════════════════════════════════════════════════════════════════════════════
__attribute__((constructor))
static void ffMenuBoot(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        installPostUpdateHook();

        // menu overlay
        UIWindow *win = nil;
        for (UIWindow *w in [UIApplication sharedApplication].windows)
            if (w.isKeyWindow) { win = w; break; }
        if (!win) win = [UIApplication sharedApplication].windows.firstObject;
        if (!win) return;
        FFMenuView *m = [[FFMenuView alloc] initWithFrame:CGRectMake(20, 90, 260, 420)];
        [win addSubview:m];

        // aim tick loop — 60 Hz
        CADisplayLink *link = [CADisplayLink displayLinkWithTarget:[FFAimbot shared]
                                                           selector:@selector(tick)];
        [link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    });
}
