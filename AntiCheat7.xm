// AntiCheat7.xm — module bypass 7 lop cho FreeFire iOS
// 1) FileSystem  : an file/thu muc jailbreak + chinh dylib cua minh
// 2) Dyld        : an image khoi _dyld_image_count / dladdr / dlsym
// 3) Sysctl/proc : fake P_TRACED, proc_pidinfo, task_info
// 4) UrlScheme   : chan canOpenURL (cydia/sileo/unc0ver...)
// 5) AntiDebug   : vo hieu ptrace(PT_DENY_ATTACH), chan attach
// 6) Frida/Instr : chan port 27042/27043, an thread name, chan dlopen frida
// 7) Il2Cpp/Hook : tu xoa Mach-O header cua chinh minh trong bo nho + chan scan prologue
//
// Tat ca hook deu dung MSHookFunction tren libSystem (ellekit/substrate patch thang vao ham)

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <substrate.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <sys/ptrace.h>
#import <libproc.h>
#import <mach/mach.h>
#import <mach/vm_map.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <dlfcn.h>
#import <string.h>
#import <errno.h>
#import <pthread.h>

// ── ten rieng cua module (doi khi build) ────────────────────────
static const char *kSelfImage = "FFTweak.dylib";

// ── danh sach path can an ───────────────────────────────────────
static const char *kHidePaths[] = {
    "/Applications/Cydia.app",
    "/Applications/Sileo.app",
    "/Applications/Zebra.app",
    "/Applications/TrollStore.app",
    "/Library/MobileSubstrate",
    "/Library/MobileSubstrate/MobileSubstrate.dylib",
    "/var/jb",
    "/var/lib/dpkg",
    "/var/cache/apt",
    "/var/lib/cydia",
    "/var/log/syslog",
    "/private/var/lib/apt",
    "/private/var/stash",
    "/usr/sbin/sshd",
    "/usr/bin/ssh",
    "/bin/bash",
    "/bin/sh",
    "/etc/apt",
    "/etc/ssh",
    "/usr/libexec/cydia",
    "/usr/lib/libsubstrate.dylib",
    "/usr/lib/libhooker.dylib",
    "/usr/lib/libellekit.dylib",
    "/usr/lib/libfrida-gadget.dylib",
    "/usr/lib/libcycript.dylib",
    "/System/Library/LaunchDaemons/com.ikey.bbot.plist",
    "/System/Library/LaunchDaemons/com.saurik.Cydia.Startup.plist",
    NULL
};

static const char *kHideSubstr[] = {
    "substrate", "Substrate", "ellekit", "libhooker", "cycript",
    "frida", "Frida", "FFTweak", "TweakInject", "MobileSubstrate", "jbroot"
};

static BOOL pathIsHidden(const char *path) {
    if (!path) return NO;
    for (int i = 0; kHidePaths[i]; i++) {
        if (strcmp(path, kHidePaths[i]) == 0) return YES;
    }
    for (int i = 0; kHideSubstr[i]; i++) {
        if (strstr(path, kHideSubstr[i])) return YES;
    }
    return NO;
}

static BOOL strIsHidden(const char *s) {
    if (!s) return NO;
    for (int i = 0; kHideSubstr[i]; i++) {
        if (strstr(s, kHideSubstr[i])) return YES;
    }
    return NO;
}

#pragma mark - Layer 1: file system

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

#pragma mark - Layer 2: dyld image hiding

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
        info->dli_sname = NULL;
        info->dli_saddr = 0;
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

#pragma mark - Layer 3: sysctl / proc info

static int (*orig_sysctl)(int *, u_int, void *, size_t *, void *, size_t);
static int hook_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp,
                       void *newp, size_t newlen) {
    int r = orig_sysctl(name, namelen, oldp, oldlenp, newp, newlen);
    if (r != 0 || namelen < 4) return r;

    // CTL_KERN / KERN_PROC / KERN_PROC_PID -> xoa P_TRACED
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

#pragma mark - Layer 4: URL scheme / file manager

static BOOL (*orig_canOpenURL)(id, SEL, NSURL *);
static BOOL hook_canOpenURL(id self, SEL _cmd, NSURL *url) {
    NSString *s = url.absoluteString.lowercaseString;
    NSArray *bad = @[@"cydia://", @"sileo://", @"zbra://", @"filza://",
                     @"undecimus://", @"activator://", @"frida://"];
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

#pragma mark - Layer 5: anti debug

static int (*orig_ptrace)(int, pid_t, caddr_t, int);
static int hook_ptrace(int req, pid_t pid, caddr_t addr, int data) {
    if (req == PT_DENY_ATTACH) return 0;      // vo hieu tu-chan debugger
    return orig_ptrace(req, pid, addr, data);
}

static pid_t (*orig_getppid)(void);
static pid_t hook_getppid(void) { return 1; }     // parent = launchd

#pragma mark - Layer 6: frida / instrumentation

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

#pragma mark - Layer 7: self image erase + hook scan defence

// Xoa Mach-O header cua chinh dylib trong bo nho (khong the unlink file tren disk)
static void ffEraseSelfHeader(void) {
    Dl_info info;
    if (!dladdr((void *)&ffEraseSelfHeader, &info)) return;
    if (!info.dli_fbase) return;
    struct mach_header_64 *hdr = (struct mach_header_64 *)info.dli_fbase;
    // Page __TEXT thuong read-only -> mprotect tam thoi
    vm_size_t page = 0x4000;
    uintptr_t start = (uintptr_t)hdr & ~(page - 1);
    kern_return_t kr = vm_protect(mach_task_self(), start, page,
                                  false, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr == KERN_SUCCESS) {
        memset(hdr, 0, sizeof(struct mach_header_64));
        vm_protect(mach_task_self(), start, page, false, VM_PROT_READ);
    }
}

// Chan scan prologue: neu ai do doc 16 byte dau cua ham bi hook
// (anti-cheat kieu "check first bytes") -> tra ve prologue goc
// (O day chi minh hoa co che: giu bang backup cho cac ham minh hook)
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
    // co gang tra prologue goc neu buffer trung vung code da backup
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

#pragma mark - Install

#define HOOK(name, hookfn, orig) do {                                     \
    void *p = dlsym(RTLD_DEFAULT, name);                                  \
    if (p) MSHookFunction(p, (void *)hookfn, (void **)&orig);             \
} while (0)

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

        // swizzle ObjC
        Class app = objc_getClass("UIApplication");
        if (app) {
            Method m = class_getInstanceMethod(app, @selector(canOpenURL:));
            if (m) MSHookMessageEx(app, @selector(canOpenURL:),
                                   (IMP)hook_canOpenURL, (IMP *)&orig_canOpenURL);
        }
        Class fm = objc_getClass("NSFileManager");
        if (fm) {
            MSHookMessageEx(fm, @selector(fileExistsAtPath:),
                            (IMP)hook_fileExists, (IMP *)&orig_fileExists);
            MSHookMessageEx(fm, @selector(contentsOfDirectoryAtPath:error:),
                            (IMP)hook_contentsOfDir, (IMP *)&orig_contentsOfDir);
        }

        // lop 7: xoa header sau khi moi hook da cai
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            ffEraseSelfHeader();
        });
    }
}
