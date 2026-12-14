#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <PhotosUI/PhotosUI.h>
#import <AdSupport/AdSupport.h>
#import <Security/Security.h>
#import <mach/mach.h>
#import <mach/vm_map.h>
#import <mach-o/dyld.h>
#import <sys/sysctl.h>
#import <sys/stat.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <substrate.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <unistd.h>
#include <math.h>

#ifndef PT_DENY_ATTACH
#define PT_DENY_ATTACH 31
#endif

// Fix ptrace C++ mangling
extern "C" int ptrace(int request, pid_t pid, caddr_t addr, int data);

// ============================================================================
// 1. CONFIG & MEMORY OFFSETS
// ============================================================================
static uintptr_t OFF_LocalPlayer  = 0x0;
static uintptr_t OFF_EntityList   = 0x0;
static uintptr_t OFF_ViewMatrix   = 0x0;
static uintptr_t OFF_PlayerPos    = 0x0;
static uintptr_t OFF_PlayerHealth = 0x0;
static uintptr_t OFF_PlayerName   = 0x0;

static uintptr_t OFF_BoneHead       = 0x0;
static uintptr_t OFF_BoneUpperTorso = 0x0;
static uintptr_t OFF_BoneLowerTorso = 0x0;
static uintptr_t OFF_BoneLeftFoot   = 0x0;
static uintptr_t OFF_BoneRightFoot  = 0x0;

static BOOL gEspEnabled = YES;
static BOOL gShowBox = YES;
static BOOL gShowBones = YES;
static BOOL gShowLines = YES;
static BOOL gShowDistance = YES;
static BOOL gShowName = YES;
static BOOL gShowCount = YES;

static BOOL gShieldDebug = YES;
static BOOL gShieldHideDylib = YES;
static BOOL gShieldAntiFrida = YES;
static BOOL gShieldSpoofHWID = YES;
static BOOL gShieldHideFiles = YES;

static BOOL gWaveGlow = YES;
static float gWaveSpeed = 3.0f;

__attribute__((unused)) static void SuppressUnusedOffsets(void) {
    volatile uintptr_t dummy = OFF_LocalPlayer + OFF_EntityList + OFF_ViewMatrix +
                               OFF_PlayerPos + OFF_PlayerHealth + OFF_PlayerName +
                               OFF_BoneHead + OFF_BoneUpperTorso + OFF_BoneLowerTorso +
                               OFF_BoneLeftFoot + OFF_BoneRightFoot;
    (void)dummy;
}

// ============================================================================
// 2. DATA STRUCTURES & MEMORY READER
// ============================================================================
typedef struct { float x, y, z; } Vector3_t;
typedef struct { float x, y; } Vector2_t;
typedef struct { float m[4][4]; } ViewMatrix4x4_t;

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
    float dx = a.x - b.x, dy = a.y - b.y, dz = a.z - b.z;
    return sqrtf(dx*dx + dy*dy + dz*dz);
}

static BOOL WorldToScreen(Vector3_t pos, const ViewMatrix4x4_t *m, CGSize screen, Vector2_t *out) {
    if (!m || !out || screen.width <= 0 || screen.height <= 0) return NO;
    float w = pos.x * m->m[0][3] + pos.y * m->m[1][3] + pos.z * m->m[2][3] + m->m[3][3];
    if (w < 0.01f) return NO;
    float x = pos.x * m->m[0][0] + pos.y * m->m[1][0] + pos.z * m->m[2][0] + m->m[3][0];
    float y = pos.x * m->m[0][1] + pos.y * m->m[1][1] + pos.z * m->m[2][1] + m->m[3][1];
    out->x = (screen.width * 0.5f) * (1.0f + x / w);
    out->y = (screen.height * 0.5f) * (1.0f - y / w);
    return YES;
}

// ============================================================================
// 3. CUSTOM BACKGROUND IMAGE PATH
// ============================================================================
static NSString *ffCustomImagePath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/ff_custom_bg.png"];
}

// ============================================================================
// 4. ESP OVERLAY VIEW & CONTROLLER
// ============================================================================
@interface SwiftESPOverlay : UIView
@property (nonatomic, assign) NSInteger activeCount;
@property (nonatomic, assign) BOOL demoMode;
@property (nonatomic, strong) NSArray<NSValue *> *snapshots;
- (void)updateWithPlayers:(const ESPPlayer_t *)players count:(NSInteger)count demo:(BOOL)demo;
@end

@implementation SwiftESPOverlay

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = NO;
        self.opaque = NO;
        _activeCount = 0;
        _demoMode = YES;
        _snapshots = @[];
    }
    return self;
}

- (void)updateWithPlayers:(const ESPPlayer_t *)players count:(NSInteger)count demo:(BOOL)demo {
    self.activeCount = count;
    self.demoMode = demo;
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:MAX(0, count)];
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
        NSString *countTxt = [NSString stringWithFormat:@"Swift Software | Players: %ld", (long)self.activeCount];
        NSDictionary *attrs = @{
            NSFontAttributeName: [UIFont boldSystemFontOfSize:13.0],
            NSForegroundColorAttributeName: [UIColor whiteColor],
            NSBackgroundColorAttributeName: [[UIColor blackColor] colorWithAlphaComponent:0.6]
        };
        [countTxt drawAtPoint:CGPointMake(16, 44) withAttributes:attrs];
    }

    if (self.demoMode) {
        CGFloat bw = 90, bh = 150;
        CGFloat bx = (rect.size.width - bw) * 0.5;
        CGFloat by = (rect.size.height - bh) * 0.5;
        CGContextSetStrokeColorWithColor(ctx, [UIColor cyanColor].CGColor);
        CGContextSetLineWidth(ctx, 2);
        CGContextStrokeRect(ctx, CGRectMake(bx, by, bw, bh));
        if (gShowLines) {
            CGContextMoveToPoint(ctx, rect.size.width * 0.5, rect.size.height);
            CGContextAddLineToPoint(ctx, bx + bw * 0.5, by + bh);
            CGContextStrokePath(ctx);
        }
        if (gShowBones) {
            CGContextSetStrokeColorWithColor(ctx, [UIColor yellowColor].CGColor);
            CGContextMoveToPoint(ctx, bx + bw*0.5, by + bh*0.1);
            CGContextAddLineToPoint(ctx, bx + bw*0.5, by + bh*0.55);
            CGContextAddLineToPoint(ctx, bx + bw*0.35, by + bh*0.9);
            CGContextMoveToPoint(ctx, bx + bw*0.5, by + bh*0.55);
            CGContextAddLineToPoint(ctx, bx + bw*0.65, by + bh*0.9);
            CGContextStrokePath(ctx);
        }
        if (gShowName) {
            NSString *lbl = @"Swift Demo [0x0]";
            [lbl drawAtPoint:CGPointMake(bx, by - 16) withAttributes:@{
                NSFontAttributeName: [UIFont boldSystemFontOfSize:11],
                NSForegroundColorAttributeName: [UIColor yellowColor]
            }];
        }
        if (gShowDistance) {
            NSString *d = @"25.0m";
            [d drawAtPoint:CGPointMake(bx + bw*0.3, by + bh + 4) withAttributes:@{
                NSFontAttributeName: [UIFont systemFontOfSize:11],
                NSForegroundColorAttributeName: [UIColor whiteColor]
            }];
        }
        return;
    }

    NSDictionary *labelAttrs = @{
        NSFontAttributeName: [UIFont systemFontOfSize:11 weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName: [UIColor whiteColor]
    };

    for (NSValue *val in self.snapshots) {
        ESPPlayer_t p;
        [val getValue:&p];
        if (!p.valid) continue;

        float hgt = fabsf(p.screenPos.y - p.headScreenPos.y);
        if (hgt < 6.0f) hgt = 24.0f;
        float wid = hgt * 0.55f;
        float x = p.screenPos.x - wid * 0.5f;
        float y = p.headScreenPos.y;

        if (gShowBox) {
            CGContextSetStrokeColorWithColor(ctx, [UIColor redColor].CGColor);
            CGContextSetLineWidth(ctx, 1.5);
            CGContextStrokeRect(ctx, CGRectMake(x, y, wid, hgt));
        }
        if (gShowLines) {
            CGContextSetStrokeColorWithColor(ctx, [[UIColor greenColor] colorWithAlphaComponent:0.8f].CGColor);
            CGContextMoveToPoint(ctx, rect.size.width * 0.5, rect.size.height);
            CGContextAddLineToPoint(ctx, p.screenPos.x, y + hgt);
            CGContextStrokePath(ctx);
        }
        if (gShowBones && p.hasBones) {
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
        if (gShowName) {
            NSString *nm = (p.name[0] != '\0') ? [NSString stringWithUTF8String:p.name] : @"Player";
            [nm drawAtPoint:CGPointMake(x, MAX(0.0f, y - 15.0f)) withAttributes:labelAttrs];
        }
        if (gShowDistance) {
            NSString *dst = [NSString stringWithFormat:@"[%.1fm]", p.distance];
            [dst drawAtPoint:CGPointMake(x, y + hgt + 2.0f) withAttributes:labelAttrs];
        }
    }
}

@end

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
        if (!self.link) {
            self.link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick)];
            [self.link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        }
    });
}

- (void)tick {
    if (!self.overlay || !gEspEnabled) return;
    CGSize scr = self.overlay.bounds.size;

    if (OFF_LocalPlayer == 0x0 && OFF_EntityList == 0x0 && OFF_ViewMatrix == 0x0) {
        [self.overlay updateWithPlayers:NULL count:1 demo:YES];
        return;
    }

    ViewMatrix4x4_t mat;
    memset(&mat, 0, sizeof(mat));
    if (!ReadMemory(OFF_ViewMatrix, &mat, sizeof(mat))) {
        [self.overlay updateWithPlayers:NULL count:0 demo:NO];
        return;
    }

    uintptr_t localPtr = 0;
    Vector3_t localPos = {0,0,0};
    if (ReadMemory(OFF_LocalPlayer, &localPtr, sizeof(localPtr)) && localPtr) {
        ReadMemory(localPtr + OFF_PlayerPos, &localPos, sizeof(localPos));
    }

    uintptr_t entityBase = 0;
    if (!ReadMemory(OFF_EntityList, &entityBase, sizeof(entityBase)) || !entityBase) {
        [self.overlay updateWithPlayers:NULL count:0 demo:NO];
        return;
    }

    ESPPlayer_t players[50];
    memset(players, 0, sizeof(players));
    NSInteger validCnt = 0;

    for (int i = 0; i < 50; i++) {
        uintptr_t entPtr = 0;
        if (!ReadMemory(entityBase + (uintptr_t)(i * sizeof(uintptr_t)), &entPtr, sizeof(entPtr)) || !entPtr) continue;
        if (entPtr == localPtr) continue;

        float hp = 100.0f;
        if (OFF_PlayerHealth != 0x0) {
            if (!ReadMemory(entPtr + OFF_PlayerHealth, &hp, sizeof(hp)) || hp <= 0.0f) continue;
        }

        Vector3_t pos = {0,0,0};
        if (OFF_PlayerPos != 0x0) {
            if (!ReadMemory(entPtr + OFF_PlayerPos, &pos, sizeof(pos))) continue;
        }

        Vector2_t foot = {0,0}, head = {0,0};
        Vector3_t headWorld = {pos.x, pos.y + 1.8f, pos.z};
        if (!WorldToScreen(pos, &mat, scr, &foot)) continue;
        if (!WorldToScreen(headWorld, &mat, scr, &head)) {
            head.x = foot.x; head.y = foot.y - 40.0f;
        }

        ESPPlayer_t p;
        memset(&p, 0, sizeof(p));
        p.valid = YES;
        p.pos3D = pos;
        p.screenPos = foot;
        p.headScreenPos = head;
        p.health = hp;
        p.distance = CalculateDistance3D(localPos, pos);

        if (OFF_PlayerName != 0x0) {
            uintptr_t namePtr = 0;
            if (ReadMemory(entPtr + OFF_PlayerName, &namePtr, sizeof(namePtr)) && namePtr) {
                ReadMemory(namePtr, p.name, sizeof(p.name)-1);
            } else {
                ReadMemory(entPtr + OFF_PlayerName, p.name, sizeof(p.name)-1);
            }
        }

        if (OFF_BoneHead != 0 && OFF_BoneUpperTorso != 0 && OFF_BoneLowerTorso != 0 && OFF_BoneLeftFoot != 0 && OFF_BoneRightFoot != 0) {
            Vector3_t bh={0}, bu={0}, bl={0}, blf={0}, brf={0};
            BOOL ok = ReadMemory(entPtr + OFF_BoneHead, &bh, sizeof(bh)) &&
                      ReadMemory(entPtr + OFF_BoneUpperTorso, &bu, sizeof(bu)) &&
                      ReadMemory(entPtr + OFF_BoneLowerTorso, &bl, sizeof(bl)) &&
                      ReadMemory(entPtr + OFF_BoneLeftFoot, &blf, sizeof(blf)) &&
                      ReadMemory(entPtr + OFF_BoneRightFoot, &brf, sizeof(brf));
            if (ok && WorldToScreen(bh,&mat,scr,&p.boneHead2D) &&
                WorldToScreen(bu,&mat,scr,&p.boneUpperTorso2D) &&
                WorldToScreen(bl,&mat,scr,&p.boneLowerTorso2D) &&
                WorldToScreen(blf,&mat,scr,&p.boneLeftFoot2D) &&
                WorldToScreen(brf,&mat,scr,&p.boneRightFoot2D)) {
                p.hasBones = YES;
            }
        }
        players[validCnt++] = p;
    }
    [self.overlay updateWithPlayers:players count:validCnt demo:NO];
}

@end

// ============================================================================
// 5. WAVE TEXT HELPER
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
        textLayer.shadowRadius = 8;
        textLayer.shadowOpacity = 1;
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

// ============================================================================
// 6. FULL HORIZONTAL MENU UI
// ============================================================================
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
    self.bgView.layer.cornerRadius = 18;
    self.bgView.clipsToBounds = YES;
    self.bgView.layer.borderWidth = 1.5;
    self.bgView.layer.borderColor = [UIColor colorWithRed:0.7 green:0.4 blue:1 alpha:0.5].CGColor;
    [self addSubview:self.bgView];

    self.bgImage = [[UIImageView alloc] initWithFrame:self.bgView.bounds];
    self.bgImage.contentMode = UIViewContentModeScaleAspectFill;
    self.bgImage.clipsToBounds = YES;
    self.bgImage.backgroundColor = [UIColor clearColor];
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
    NSArray *titles = @[@"Func", @"ESP", @"Custom", @"Shield", @"Info"];
    self.tabBtns = [NSMutableArray array];
    for (int i = 0; i < 5; i++) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.frame = CGRectMake(i * tw, 52, tw, 26);
        btn.tag = i;
        [btn addTarget:self action:@selector(tabPressed:) forControlEvents:UIControlEventTouchUpInside];
        UILabel *l = [[UILabel alloc] initWithFrame:btn.bounds];
        l.text = titles[i];
        l.font = [UIFont boldSystemFontOfSize:10.5];
        l.textColor = [UIColor whiteColor];
        l.textAlignment = NSTextAlignmentCenter;
        l.tag = 100;
        [btn addSubview:l];
        [self.headerView addSubview:btn];
        [self.tabBtns addObject:btn];
    }

    self.scrollView = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 80, w, h - 80)];
    self.scrollView.showsVerticalScrollIndicator = YES;
    [self.bgView addSubview:self.scrollView];

    [self selectTab:0];
}

- (void)updateWaveTitle {
    ApplyWaveToTitle(self.titleLayer, self.titleGrad, @"minhtruong ios", 22.0f, gWaveGlow, gWaveSpeed);
}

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
    else if (idx == 2) [self buildCustomTab];
    else if (idx == 3) [self buildShieldTab];
    else [self buildInfoTab];
}

- (UIView *)makeCard:(CGRect)frame title:(NSString *)title isOn:(BOOL)on tag:(NSInteger)tag {
    UIView *c = [[UIView alloc] initWithFrame:frame];
    c.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    c.layer.cornerRadius = 10;
    c.layer.borderWidth = 1;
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
        case 7: gShowCount = sw.isOn; break;
        case 8: gWaveGlow = sw.isOn; [self updateWaveTitle]; break;
        case 101: gShieldDebug = sw.isOn; break;
        case 102: gShieldHideDylib = sw.isOn; break;
        case 103: gShieldAntiFrida = sw.isOn; break;
        case 104: gShieldSpoofHWID = sw.isOn; break;
        case 105: gShieldHideFiles = sw.isOn; break;
    }
}

- (void)buildFuncTab {
    CGFloat w = self.scrollView.bounds.size.width;
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(16, 16, w-32, 40)];
    l.text = @"Swift Software v7.0\nAll systems active."; l.numberOfLines = 2;
    l.textColor = [UIColor whiteColor]; l.font = [UIFont systemFontOfSize:13];
    [self.scrollView addSubview:l];
    self.scrollView.contentSize = CGSizeMake(w, 80);
}

- (void)buildEspTab {
    CGFloat w = self.scrollView.bounds.size.width;
    CGFloat y = 8;
    NSArray *arr = @[
        @{@"t": @"Enable ESP", @"tag": @1, @"on": @(gEspEnabled)},
        @{@"t": @"Box", @"tag": @2, @"on": @(gShowBox)},
        @{@"t": @"Bones", @"tag": @3, @"on": @(gShowBones)},
        @{@"t": @"Lines", @"tag": @4, @"on": @(gShowLines)},
        @{@"t": @"Name", @"tag": @5, @"on": @(gShowName)},
        @{@"t": @"Distance", @"tag": @6, @"on": @(gShowDistance)},
        @{@"t": @"Count", @"tag": @7, @"on": @(gShowCount)}
    ];
    for (NSDictionary *d in arr) {
        [self.scrollView addSubview:[self makeCard:CGRectMake(12, y, w-24, 44) title:d[@"t"] isOn:[d[@"on"] boolValue] tag:[d[@"tag"] integerValue]]];
        y += 50;
    }
    self.scrollView.contentSize = CGSizeMake(w, y+10);
}

- (void)buildCustomTab {
    CGFloat w = self.scrollView.bounds.size.width;
    CGFloat y = 10;
    UIButton *pick = [UIButton buttonWithType:UIButtonTypeSystem];
    pick.frame = CGRectMake(12, y, w-24, 42);
    pick.backgroundColor = [UIColor colorWithRed:0.6 green:0.3 blue:1 alpha:1];
    [pick setTitle:@"Pick Custom Background" forState:UIControlStateNormal];
    [pick setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    pick.layer.cornerRadius = 10;
    [pick addTarget:self action:@selector(openPicker) forControlEvents:UIControlEventTouchUpInside];
    [self.scrollView addSubview:pick];
    y += 52;
    [self.scrollView addSubview:[self makeCard:CGRectMake(12, y, w-24, 44) title:@"RGB Wave Glow" isOn:gWaveGlow tag:8]];
    self.scrollView.contentSize = CGSizeMake(w, y+60);
}

- (void)buildShieldTab {
    CGFloat w = self.scrollView.bounds.size.width;
    CGFloat y = 8;
    NSArray *arr = @[
        @{@"t": @"Anti-Debug (ptrace)", @"tag": @101, @"on": @(gShieldDebug)},
        @{@"t": @"Hide Dylib (_dyld)", @"tag": @102, @"on": @(gShieldHideDylib)},
        @{@"t": @"Anti-Frida (getenv)", @"tag": @103, @"on": @(gShieldAntiFrida)},
        @{@"t": @"Spoof HWID / UUID", @"tag": @104, @"on": @(gShieldSpoofHWID)},
        @{@"t": @"Hide Jailbreak Files", @"tag": @105, @"on": @(gShieldHideFiles)}
    ];
    for (NSDictionary *d in arr) {
        [self.scrollView addSubview:[self makeCard:CGRectMake(12, y, w-24, 44) title:d[@"t"] isOn:[d[@"on"] boolValue] tag:[d[@"tag"] integerValue]]];
        y += 50;
    }
    self.scrollView.contentSize = CGSizeMake(w, y+10);
}

- (void)buildInfoTab {
    CGFloat w = self.scrollView.bounds.size.width;
    UILabel *l = [[UILabel alloc] initWithFrame:CGRectMake(16, 16, w-32, 80)];
    l.numberOfLines = 0;
    l.textColor = [UIColor whiteColor];
    l.font = [UIFont fontWithName:@"Menlo" size:11];
    l.text = @"Swift Software v7.0\nAuthor: minhtruong ios\nStatus: Undetected";
    [self.scrollView addSubview:l];
    self.scrollView.contentSize = CGSizeMake(w, 100);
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
// 7. RESET GUEST ACCOUNT & ANTI-CHEAT HOOKS
// ============================================================================
static void ResetGuestAccount(void) {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier];
    if (bid) [[NSUserDefaults standardUserDefaults] removePersistentDomainForName:bid];
    NSArray *cls = @[(__bridge id)kSecClassGenericPassword, (__bridge id)kSecClassInternetPassword];
    for (id c in cls) SecItemDelete((__bridge CFDictionaryRef)@{ (__bridge id)kSecClass: c });
    exit(0);
}

static BOOL IsBlockedPath(const char *path) {
    if (!path) return NO;
    NSString *s = [NSString stringWithUTF8String:path];
    NSArray *arr = @[@"Cydia", @"var/jb", @"Substrate", @"SwiftSoftware", @"/bin/bash"];
    for (NSString *n in arr) if ([s localizedCaseInsensitiveContainsString:n]) return YES;
    return NO;
}

static BOOL IsHiddenImage(const char *name) {
    if (!name) return NO;
    NSString *s = [NSString stringWithUTF8String:name];
    NSArray *arr = @[@"SwiftSoftware", @"Substrate", @"ellekit"];
    for (NSString *n in arr) if ([s localizedCaseInsensitiveContainsString:n]) return YES;
    return NO;
}

static FILE *(*orig_fopen)(const char *, const char *);
static FILE *hooked_fopen(const char *p, const char *m) {
    if (gShieldHideFiles && IsBlockedPath(p)) { errno = ENOENT; return NULL; }
    return orig_fopen ? orig_fopen(p, m) : NULL;
}

static int (*orig_stat)(const char *, struct stat *);
static int hooked_stat(const char *p, struct stat *b) {
    if (gShieldHideFiles && IsBlockedPath(p)) { errno = ENOENT; return -1; }
    return orig_stat ? orig_stat(p, b) : -1;
}

static int (*orig_access)(const char *, int);
static int hooked_access(const char *p, int m) {
    if (gShieldHideFiles && IsBlockedPath(p)) { errno = ENOENT; return -1; }
    return orig_access ? orig_access(p, m) : -1;
}

static char *(*orig_getenv)(const char *);
static char *hooked_getenv(const char *n) {
    if (gShieldAntiFrida && n && (strcasecmp(n, "DYLD_INSERT_LIBRARIES") == 0 || strcasestr(n, "FRIDA"))) return NULL;
    return orig_getenv ? orig_getenv(n) : NULL;
}

static int hooked_ptrace(int req, pid_t pid, caddr_t addr, int data) {
    (void)pid; (void)addr; (void)data;
    if (gShieldDebug && req == PT_DENY_ATTACH) return 0;
    return 0;
}

static int (*orig_sysctl)(int *, u_int, void *, size_t *, void *, size_t);
static int hooked_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    int ret = orig_sysctl ? orig_sysctl(name, namelen, oldp, oldlenp, newp, newlen) : -1;
    if (ret == 0 && name && namelen >= 3 && oldp && oldlenp && *oldlenp >= sizeof(struct kinfo_proc)) {
        if (name[0] == CTL_KERN && name[1] == KERN_PROC && name[2] == KERN_PROC_PID) {
            struct kinfo_proc *info = (struct kinfo_proc *)oldp;
            info->kp_proc.p_flag &= ~P_TRACED;
        }
    }
    return ret;
}

// Use IsHiddenImage
static uint32_t (*orig__dyld_image_count)(void);
static uint32_t hooked__dyld_image_count(void) {
    if (!gShieldHideDylib || !orig__dyld_image_count || !orig__dyld_get_image_name) return orig__dyld_image_count();
    uint32_t total = orig__dyld_image_count();
    uint32_t visible = 0;
    for (uint32_t i = 0; i < total; i++) {
        if (!IsHiddenImage(orig__dyld_get_image_name(i))) visible++;
    }
    return visible;
}

static const char *(*orig__dyld_get_image_name)(uint32_t);
static const char *hooked__dyld_get_image_name(uint32_t idx) {
    if (!gShieldHideDylib || !orig__dyld_image_count || !orig__dyld_get_image_name) return orig__dyld_get_image_name(idx);
    uint32_t total = orig__dyld_image_count();
    uint32_t visible = 0;
    for (uint32_t i = 0; i < total; i++) {
        const char *name = orig__dyld_get_image_name(i);
        if (!IsHiddenImage(name)) {
            if (visible == idx) return name;
            visible++;
        }
    }
    return "/usr/lib/system/libdyld.dylib";
}

%hook NSFileManager
- (BOOL)fileExistsAtPath:(NSString *)path {
    if (gShieldHideFiles && path && IsBlockedPath([path UTF8String])) return NO;
    return %orig;
}
%end

%hook UIDevice
- (NSUUID *)identifierForVendor {
    return gShieldSpoofHWID ? [NSUUID UUID] : %orig;
}
%end

%hook ASIdentifierManager
- (NSUUID *)advertisingIdentifier {
    return gShieldSpoofHWID ? [NSUUID UUID] : %orig;
}
%end

%hook GarenaReportManager
- (void)reportPlayer:(id)p reason:(id)r {}
%end

%hook LocalPlayer
- (NSString *)getPlayerName { return @"Swift Software"; }
- (int)getRank { return 999; }
%end

%hook UIWindow
- (void)makeKeyAndVisible {
    %orig;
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
        CGFloat mw = MIN(500, self.bounds.size.width - 40);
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
    // Use ResetGuestAccount
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"reset_guest"]) {
        [[NSUserDefaults standardUserDefaults] setBool:NO forKey:@"reset_guest"];
        ResetGuestAccount();
    }
    
    MSHookFunction((void *)fopen, (void *)hooked_fopen, (void **)&orig_fopen);
    MSHookFunction((void *)stat, (void *)hooked_stat, (void **)&orig_stat);
    MSHookFunction((void *)access, (void *)hooked_access, (void **)&orig_access);
    MSHookFunction((void *)getenv, (void *)hooked_getenv, (void **)&orig_getenv);
    MSHookFunction((void *)ptrace, (void *)hooked_ptrace, NULL);
    MSHookFunction((void *)sysctl, (void *)hooked_sysctl, (void **)&orig_sysctl);
    MSHookFunction((void *)_dyld_image_count, (void *)hooked__dyld_image_count, (void **)&orig__dyld_image_count);
    MSHookFunction((void *)_dyld_get_image_name, (void *)hooked__dyld_get_image_name, (void **)&orig__dyld_get_image_name);
}
