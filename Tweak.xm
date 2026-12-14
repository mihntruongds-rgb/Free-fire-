#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <AdSupport/AdSupport.h>
#import <Security/Security.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <sys/sysctl.h>
#import <sys/stat.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <substrate.h>
#include <fcntl.h>
#include <unistd.h>

// Forward declarations for dyld
static const char *(*orig__dyld_get_image_name)(uint32_t image_index);

static NSString * const kSwiftLicenseKeyName = @"swift_license_key";
static NSString * const kSwiftExpectedLicense = @"SWIFT-2025-VIP";

extern int ptrace(int request, pid_t pid, caddr_t addr, int data);

static NSString *SwiftRandomUUIDString(void) {
    return [[NSUUID UUID] UUIDString];
}

static BOOL SwiftPathShouldHide(const char *path) {
    if (!path) return NO;
    NSString *p = [NSString stringWithUTF8String:path];
    if (!p) return NO;
    NSArray *blocked = @[@"/var/jb", @"/jb", @"/Applications/Cydia.app", @"/Applications/Sileo.app", @"/Library/MobileSubstrate", @"/usr/sbin/sshd", @"/usr/bin/ssh", @"/etc/apt", @"SwiftSoftware", @"Tweak.dylib"];
    for (NSString *needle in blocked) {
        if ([p localizedCaseInsensitiveContainsString:needle]) return YES;
    }
    return NO;
}

static BOOL SwiftQueryTargetsDeviceID(CFDictionaryRef query) {
    if (!query || CFGetTypeID(query) != CFDictionaryGetTypeID()) return NO;
    NSDictionary *dict = (__bridge NSDictionary *)query;
    NSString *account = [dict objectForKey:(__bridge id)kSecAttrAccount];
    NSString *service = [dict objectForKey:(__bridge id)kSecAttrService];
    NSArray *terms = @[@"device", @"uuid", @"hwid", @"idfa", @"idfv", @"ff", @"garena", @"account"];
    for (NSString *t in terms) {
        if ([account isKindOfClass:[NSString class]] && [account localizedCaseInsensitiveContainsString:t]) return YES;
        if ([service isKindOfClass:[NSString class]] && [service localizedCaseInsensitiveContainsString:t]) return YES;
    }
    return NO;
}

#pragma mark - Memory ESP Engine

#define MAX_PLAYERS 50
static CAShapeLayer *espLayer = nil;
static UILabel *countLabel = nil;
static BOOL espEnabled = YES;

// Mock Offsets (M phải thay bằng offset thật của FF bản hiện tại)
static uint64_t OFF_LocalPlayer = 0x0; 
static uint64_t OFF_EntityList = 0x0;
static uint64_t OFF_Matrix = 0x0;

static void DrawESP() {
    if (!espEnabled || !espLayer) return;
    
    // Xóa các hình vẽ cũ
    espLayer.path = nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        [espLayer.sublayers makeObjectsPerformSelector:@selector(removeFromSuperlayer)];
        if (countLabel) countLabel.text = @"Players: 0";
    });
    
    // Tạo path mới cho Box và Bone
    UIBezierPath *path = [UIBezierPath bezierPath];
    int playerCount = 0;
    
    // CODE ĐỌC MEMORY Ở ĐÂY:
    // (Tạm thời comment lại vì thiếu offset thật)
    /*
    uint64_t baseAddr = _dyld_get_image_vmaddr_slide(0);
    // Đọc matrix, localplayer, entitylist...
    // Nếu thấy player khác team:
    // playerCount++;
    // Tính toán screen coords -> vẽ box, bone.
    */
    
    // Demo vẽ 1 cái box ở giữa màn hình để test UI
    CGRect screen = [UIScreen mainScreen].bounds;
    [path appendPath:[UIBezierPath bezierPathWithRect:CGRectMake(screen.size.width/2 - 50, 200, 100, 200)]];
    
    dispatch_async(dispatch_get_main_queue(), ^{
        espLayer.path = path.CGPath;
        espLayer.strokeColor = [UIColor greenColor].CGColor;
        espLayer.fillColor = [UIColor clearColor].CGColor;
        espLayer.lineWidth = 2.0;
        if (countLabel) countLabel.text = [NSString stringWithFormat:@"Players: %d", playerCount];
    });
}

static void SetupESP(UIWindow *window) {
    if (!window || espLayer) return;
    espLayer = [CAShapeLayer layer];
    espLayer.frame = window.bounds;
    [window.layer addSublayer:espLayer];
    
    countLabel = [[UILabel alloc] initWithFrame:CGRectMake(16, 80, 200, 26)];
    countLabel.text = @"Players: 0";
    countLabel.textColor = [UIColor greenColor];
    countLabel.font = [UIFont boldSystemFontOfSize:14.0];
    [window addSubview:countLabel];
    
    CADisplayLink *displayLink = [CADisplayLink displayLinkWithTarget:[UIApplication sharedApplication] selector:@selector(espTick)];
    [displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
}

@interface UIApplication (ESP)
- (void)espTick;
@end
@implementation UIApplication (ESP)
- (void)espTick { DrawESP(); }
@end

#pragma mark - Watermark UI

static void SwiftAttachWatermark(UIWindow *window) {
    if (!window) return;
    static const NSInteger kTag = 0x53574950;
    if ([window viewWithTag:kTag] != nil) return;

    BOOL licensed = [[[NSUserDefaults standardUserDefaults] stringForKey:kSwiftLicenseKeyName] isEqualToString:kSwiftExpectedLicense];
    UILabel *badge = [[UILabel alloc] initWithFrame:CGRectMake(window.bounds.size.width - 236, 48, 220, 26)];
    badge.tag = kTag;
    badge.text = licensed ? @"Swift Software VIP" : @"License Invalid";
    badge.textAlignment = NSTextAlignmentCenter;
    badge.font = [UIFont boldSystemFontOfSize:13.0];
    badge.textColor = licensed ? [UIColor cyanColor] : [UIColor systemRedColor];
    badge.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.55];
    badge.layer.cornerRadius = 6.0;
    badge.layer.masksToBounds = YES;
    badge.userInteractionEnabled = NO;
    [window addSubview:badge];
}

%hook UIWindow
- (void)makeKeyAndVisible {
    %orig;
    @try {
        SwiftAttachWatermark(self);
        SetupESP(self);
    } @catch (__unused NSException *ex) {}
}
%end

#pragma mark - Anti-Report & Fake ID/Rank

// Hook API Report (Ví dụ)
%hook GarenaReportManager
- (void)reportPlayer:(NSString *)playerID reason:(int)reason {
    @try {
        // Chặn đéo cho gửi report
        NSLog(@"[SwiftSoftware] Blocked report against %@", playerID);
        return;
    } @catch (__unused NSException *ex) {}
    %orig;
}
%end

%hook LocalPlayer
- (NSString *)getPlayerName {
    @try {
        return @"Swift Software";
    } @catch (__unused NSException *ex) { return %orig; }
}
- (int)getRank {
    @try {
        return 999; // Fake rank Grandmaster
    } @catch (__unused NSException *ex) { return %orig; }
}
%end

#pragma mark - HWID Spoof

static OSStatus (*orig_SecItemCopyMatching)(CFDictionaryRef query, CFTypeRef *result);
static OSStatus hooked_SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    @try {
        if (SwiftQueryTargetsDeviceID(query) && result != NULL) {
            NSString *uuidStr = SwiftRandomUUIDString();
            NSData *data = [uuidStr dataUsingEncoding:NSUTF8StringEncoding];
            *result = CFBridgingRetain(data);
            return errSecSuccess;
        }
    } @catch (__unused NSException *ex) {}
    return orig_SecItemCopyMatching(query, result);
}

static OSStatus (*orig_SecItemAdd)(CFDictionaryRef attributes, CFTypeRef *result);
static OSStatus hooked_SecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
    @try {
        if (SwiftQueryTargetsDeviceID(attributes)) {
            if (result != NULL) *result = NULL;
            return errSecSuccess;
        }
    } @catch (__unused NSException *ex) {}
    return orig_SecItemAdd(attributes, result);
}

%hook UIDevice
- (NSUUID *)identifierForVendor {
    @try { return [NSUUID UUID]; } @catch (__unused NSException *ex) { return %orig; }
}
%end

%hook ASIdentifierManager
- (NSUUID *)advertisingIdentifier {
    @try { return [NSUUID UUID]; } @catch (__unused NSException *ex) { return %orig; }
}
%end

#pragma mark - Anti-Cheat

%hook NSFileManager
- (BOOL)fileExistsAtPath:(NSString *)path {
    @try { if (path && SwiftPathShouldHide([path UTF8String])) return NO; } @catch (__unused NSException *ex) {}
    return %orig;
}
%end

static FILE *(*orig_fopen)(const char *path, const char *mode);
static FILE *hooked_fopen(const char *path, const char *mode) {
    @try { if (SwiftPathShouldHide(path)) { errno = ENOENT; return NULL; } } @catch (__unused NSException *ex) {}
    return orig_fopen(path, mode);
}

static int (*orig_stat)(const char *path, struct stat *buf);
static int hooked_stat(const char *path, struct stat *buf) {
    @try { if (SwiftPathShouldHide(path)) { errno = ENOENT; return -1; } } @catch (__unused NSException *ex) {}
    return orig_stat(path, buf);
}

static int (*orig_access)(const char *path, int amode);
static int hooked_access(const char *path, int amode) {
    @try { if (SwiftPathShouldHide(path)) { errno = ENOENT; return -1; } } @catch (__unused NSException *ex) {}
    return orig_access(path, amode);
}

static uint32_t (*orig__dyld_image_count)(void);
static uint32_t hooked__dyld_image_count(void) {
    @try {
        uint32_t total = orig__dyld_image_count();
        uint32_t hidden = 0;
        for (uint32_t i = 0; i < total; i++) {
            if (SwiftPathShouldHide(orig__dyld_get_image_name(i))) hidden++;
        }
        return (total >= hidden) ? (total - hidden) : total;
    } @catch (__unused NSException *ex) { return orig__dyld_image_count(); }
}

static const char *hooked__dyld_get_image_name(uint32_t image_index) {
    @try {
        uint32_t total = orig__dyld_image_count();
        uint32_t visible = 0;
        for (uint32_t i = 0; i < total; i++) {
            const char *name = orig__dyld_get_image_name(i);
            if (!SwiftPathShouldHide(name)) {
                if (visible == image_index) return name;
                visible++;
            }
        }
    } @catch (__unused NSException *ex) {}
    return orig__dyld_get_image_name(image_index);
}

static int (*orig_ptrace)(int _request, pid_t _pid, caddr_t _addr, int _data);
static int hooked_ptrace(int _request, pid_t _pid, caddr_t _addr, int _data) {
    @try { if (_request == 31) return 0; } @catch (__unused NSException *ex) {}
    return orig_ptrace(_request, _pid, _addr, _data);
}

static int (*orig_sysctl)(int *name, u_int namelen, void *oldp, size_t *oldlenp, void *newp, size_t newlen);
static int hooked_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    @try {
        if (name && namelen >= 4 && name[0] == CTL_KERN && name[1] == KERN_PROC && name[2] == KERN_PROC_PID) {
            int ret = orig_sysctl(name, namelen, oldp, oldlenp, newp, newlen);
            if (ret == 0 && oldp != NULL && oldlenp != NULL && *oldlenp >= sizeof(struct kinfo_proc)) {
                struct kinfo_proc *info = (struct kinfo_proc *)oldp;
                info->kp_proc.p_flag &= ~P_TRACED;
            }
            return ret;
        }
    } @catch (__unused NSException *ex) {}
    return orig_sysctl(name, namelen, oldp, oldlenp, newp, newlen);
}

static int (*orig_sysctlbyname)(const char *name, void *oldp, size_t *oldlenp, void *newp, size_t newlen);
static int hooked_sysctlbyname(const char *name, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    @try {
        if (name && strstr(name, "en0") != NULL && oldp != NULL && oldlenp != NULL && *oldlenp >= 6) {
            uint8_t *mac = (uint8_t *)oldp;
            arc4random_buf(mac, 6);
            mac[0] = (mac[0] & 0xFC) | 0x02;
            *oldlenp = 6;
            return 0;
        }
    } @catch (__unused NSException *ex) {}
    return orig_sysctlbyname(name, oldp, oldlenp, newp, newlen);
}

#pragma mark - Constructor

%ctor {
    @try {
        MSHookFunction((void *)SecItemCopyMatching, (void *)hooked_SecItemCopyMatching, (void **)&orig_SecItemCopyMatching);
        MSHookFunction((void *)SecItemAdd, (void *)hooked_SecItemAdd, (void **)&orig_SecItemAdd);
        MSHookFunction((void *)fopen, (void *)hooked_fopen, (void **)&orig_fopen);
        MSHookFunction((void *)stat, (void *)hooked_stat, (void **)&orig_stat);
        MSHookFunction((void *)access, (void *)hooked_access, (void **)&orig_access);
        MSHookFunction((void *)_dyld_image_count, (void *)hooked__dyld_image_count, (void **)&orig__dyld_image_count);
        MSHookFunction((void *)_dyld_get_image_name, (void *)hooked__dyld_get_image_name, (void **)&orig__dyld_get_image_name);
        MSHookFunction((void *)ptrace, (void *)hooked_ptrace, (void **)&orig_ptrace);
        MSHookFunction((void *)sysctl, (void *)hooked_sysctl, (void **)&orig_sysctl);
        MSHookFunction((void *)sysctlbyname, (void *)hooked_sysctlbyname, (void **)&orig_sysctlbyname);
    } @catch (__unused NSException *ex) {}
}
