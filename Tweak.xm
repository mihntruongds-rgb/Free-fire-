#import <Foundation/Foundation.h>
#pragma clang diagnostic ignored "-Wunused-variable"
#pragma clang diagnostic ignored "-Wunused-function"
#import <UIKit/UIKit.h>
#import <mach/mach.h>
#import <mach/vm_map.h>
#import <mach-o/dyld.h>
#import <objc/runtime.h>

// ── Safe read ────────────────────────────────────────────────────────────────
static bool SafeRead(uintptr_t addr, void *buf, size_t size) {
    if (!addr || !buf || !size) return false;
    vm_size_t out = 0;
    kern_return_t kr = vm_read_overwrite(mach_task_self(), (vm_address_t)addr,
                                         (vm_size_t)size, (vm_address_t)buf, &out);
    return (kr == KERN_SUCCESS && out == size);
}
static bool SafeReadPtr(uintptr_t addr, void **out) { return SafeRead(addr, out, sizeof(void*)); }
static bool SafeReadInt(uintptr_t addr, int *out)  { return SafeRead(addr, out, sizeof(int)); }

// ── RVA ──────────────────────────────────────────────────────────────────────
static const uintptr_t RVA_CURRENT_MATCH     = 0x05DB7F50;
static const uintptr_t RVA_CURRENT_LOCAL     = 0x05DB83E4;
static const uintptr_t RVA_GET_HEAD_TF       = 0x05BB5D34;
static const uintptr_t RVA_TF_GET_POS        = 0x08DA9F3C;
static const uintptr_t RVA_GET_MAIN_CAM      = 0x08D444B8;
static const uintptr_t RVA_WORLD_TO_VIEWPORT = 0x08D43E38;
static const uintptr_t OFF_CUR_MATCH_DICT    = 0x148;

typedef struct { float x, y, z; } Vector3_t;

static uintptr_t gUnityBase = 0;

typedef Vector3_t  (*fn_get_pos)(void *tf, void *method);
typedef Vector3_t  (*fn_w2v)(void *cam, Vector3_t pos, void *method);
typedef void*      (*fn_cam_main)(void *method);
typedef void*      (*fn_local_player)(void *method);
typedef void*      (*fn_cur_match)(void *method);
typedef void*      (*fn_get_tf)(void *p, void *method);

static fn_get_pos      p_get_pos      = NULL;
static fn_w2v          p_w2v          = NULL;
static fn_cam_main     p_cam_main     = NULL;
static fn_local_player p_local_player = NULL;
static fn_cur_match    p_cur_match    = NULL;
static fn_get_tf       p_get_head_tf  = NULL;

static void *resolve_sym(uintptr_t rva) {
    if (!gUnityBase) return NULL;
    return (void *)(gUnityBase + rva);
}

// ═════════════════════════════════════════════════════════════════════════════
// LOG FILE — ghi vào Documents/ffprobe.log
// Mở bằng app Files: On My iPhone → FreeFire → ffprobe.log
// ═════════════════════════════════════════════════════════════════════════════
static NSString *gLogPath = nil;

static void logInit(void) {
    if (gLogPath) return;
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *docDir = paths.firstObject;
    gLogPath = [docDir stringByAppendingPathComponent:@"ffprobe.log"];
    // xoá file cũ mỗi lần chạy
    [[NSFileManager defaultManager] removeItemAtPath:gLogPath error:nil];
}

static void logLine(NSString *fmt, ...) {
    logInit();
    va_list args;
    va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);

    NSString *line = [NSString stringWithFormat:@"[%@] %@\n",
                      [NSDate date], msg];

    // append vào file
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:gLogPath];
    if (!fh) {
        [line writeToFile:gLogPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    } else {
        [fh seekToEndOfFile];
        [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [fh closeFile];
    }
    NSLog(@"FFPROBE: %@", msg);
}

// ═════════════════════════════════════════════════════════════════════════════
// PROBE
// ═════════════════════════════════════════════════════════════════════════════
static int gProbeStep = 0;

static void probe(void) {
    logLine(@"=== start === step=%d", gProbeStep);

    if (gProbeStep == 0) {
        gUnityBase = 0;
        for (uint32_t i = 0; i < _dyld_image_count(); i++) {
            const char *nm = _dyld_get_image_name(i);
            if (!nm) continue;
            if (strstr(nm, "UnityFramework")) {
                gUnityBase = (uintptr_t)_dyld_get_image_header(i);
                break;
            }
        }
        logLine(@"[0] base = %p", (void*)gUnityBase);
        if (!gUnityBase) { logLine(@"base NULL — UnityFramework not found"); gProbeStep = 99; return; }

        p_get_pos      = (fn_get_pos)      resolve_sym(RVA_TF_GET_POS);
        p_w2v          = (fn_w2v)          resolve_sym(RVA_WORLD_TO_VIEWPORT);
        p_cam_main     = (fn_cam_main)     resolve_sym(RVA_GET_MAIN_CAM);
        p_local_player = (fn_local_player) resolve_sym(RVA_CURRENT_LOCAL);
        p_cur_match    = (fn_cur_match)    resolve_sym(RVA_CURRENT_MATCH);
        p_get_head_tf  = (fn_get_tf)       resolve_sym(RVA_GET_HEAD_TF);

        logLine(@"[0] cam=%p local=%p match=%p head=%p pos=%p w2v=%p",
                p_cam_main, p_local_player, p_cur_match, p_get_head_tf, p_get_pos, p_w2v);
        gProbeStep = 1;
    }

    if (gProbeStep == 1) {
        logLine(@"[1] calling p_cam_main(NULL)...");
        void *cam = p_cam_main(NULL);
        logLine(@"[1] cam = %p", cam);
        gProbeStep = 2;
    }

    if (gProbeStep == 2) {
        logLine(@"[2] calling p_local_player(NULL)...");
        void *localP = p_local_player(NULL);
        logLine(@"[2] localP = %p", localP);
        gProbeStep = 3;
    }

    if (gProbeStep == 3) {
        logLine(@"[3] calling p_cur_match(NULL)...");
        void *match = p_cur_match(NULL);
        logLine(@"[3] match = %p", match);
        gProbeStep = 4;
    }

    if (gProbeStep == 4) {
        void *match = p_cur_match(NULL);
        if (!match) { logLine(@"[4] match NULL, skip"); gProbeStep = 99; return; }
        uintptr_t dictAddr = (uintptr_t)match + OFF_CUR_MATCH_DICT;
        uintptr_t entries = 0; int count = 0;
        bool ok1 = SafeReadPtr(dictAddr + 0x18, (void **)&entries);
        bool ok2 = SafeReadInt(dictAddr + 0x20, &count);
        logLine(@"[4] dictAddr=%p ok1=%d entries=%p ok2=%d count=%d",
                (void*)dictAddr, ok1, (void*)entries, ok2, count);
        gProbeStep = 5;
    }

    if (gProbeStep == 5) {
        void *match = p_cur_match(NULL);
        void *localP = p_local_player(NULL);
        if (!match || !localP) { logLine(@"[5] skip"); gProbeStep = 99; return; }
        uintptr_t dictAddr = (uintptr_t)match + OFF_CUR_MATCH_DICT;
        uintptr_t entries = 0; int count = 0;
        if (!SafeReadPtr(dictAddr + 0x18, (void **)&entries) || !entries) { gProbeStep = 99; return; }
        if (!SafeReadInt(dictAddr + 0x20, &count) || count <= 0) { gProbeStep = 99; return; }

        void *firstPlayer = NULL; int foundAt = -1;
        for (int i = 0; i < count; i++) {
            uintptr_t entryAddr = entries + i * 24;
            int hash = 0;
            if (!SafeReadInt(entryAddr, &hash) || hash < 0) continue;
            void *p = NULL;
            if (!SafeReadPtr(entryAddr + 16, &p) || !p) continue;
            if (p == localP) continue;
            firstPlayer = p; foundAt = i; break;
        }
        logLine(@"[5] firstPlayer=%p at index %d", firstPlayer, foundAt);
        if (!firstPlayer) { gProbeStep = 99; return; }
        gProbeStep = 6;
    }

    if (gProbeStep == 6) {
        void *match = p_cur_match(NULL);
        void *localP = p_local_player(NULL);
        uintptr_t entries = 0; int count = 0;
        uintptr_t dictAddr = (uintptr_t)match + OFF_CUR_MATCH_DICT;
        SafeReadPtr(dictAddr + 0x18, (void **)&entries);
        SafeReadInt(dictAddr + 0x20, &count);
        void *firstPlayer = NULL;
        for (int i = 0; i < count; i++) {
            uintptr_t e = entries + i * 24;
            int hash = 0; if (!SafeReadInt(e, &hash) || hash < 0) continue;
            void *p = NULL; if (!SafeReadPtr(e + 16, &p) || !p || p == localP) continue;
            firstPlayer = p; break;
        }
        if (!firstPlayer) { gProbeStep = 99; return; }
        logLine(@"[6] calling p_get_head_tf(%p)...", firstPlayer);
        void *hTf = p_get_head_tf(firstPlayer, NULL);
        logLine(@"[6] hTf = %p", hTf);
        gProbeStep = 7;
    }

    if (gProbeStep == 7) {
        void *match = p_cur_match(NULL);
        void *localP = p_local_player(NULL);
        uintptr_t entries = 0; int count = 0;
        uintptr_t dictAddr = (uintptr_t)match + OFF_CUR_MATCH_DICT;
        SafeReadPtr(dictAddr + 0x18, (void **)&entries);
        SafeReadInt(dictAddr + 0x20, &count);
        void *firstPlayer = NULL;
        for (int i = 0; i < count; i++) {
            uintptr_t e = entries + i * 24;
            int hash = 0; if (!SafeReadInt(e, &hash) || hash < 0) continue;
            void *p = NULL; if (!SafeReadPtr(e + 16, &p) || !p || p == localP) continue;
            firstPlayer = p; break;
        }
        if (!firstPlayer) { gProbeStep = 99; return; }
        void *hTf = p_get_head_tf(firstPlayer, NULL);
        if (!hTf) { logLine(@"[7] hTf NULL, skip"); gProbeStep = 99; return; }
        logLine(@"[7] calling p_get_pos(%p)...", hTf);
        Vector3_t pos = p_get_pos(hTf, NULL);
        logLine(@"[7] pos = %.2f, %.2f, %.2f", pos.x, pos.y, pos.z);
        gProbeStep = 8;
    }

    if (gProbeStep == 8) {
        void *cam = p_cam_main(NULL);
        if (!cam) { logLine(@"[8] cam NULL, skip"); gProbeStep = 99; return; }
        Vector3_t testPos = { 100.0f, 100.0f, 0.0f };
        logLine(@"[8] calling p_w2v(%p, {100,100,0})...", cam);
        Vector3_t sp = p_w2v(cam, testPos, NULL);
        logLine(@"[8] sp = %.2f, %.2f, %.2f", sp.x, sp.y, sp.z);
        gProbeStep = 9;
    }

    if (gProbeStep == 9) {
        logLine(@"=== DONE — tất cả bước OK, không văng ===");
        gProbeStep = 99;
    }
    if (gProbeStep == 99) {
        logLine(@"=== DỪNG — xem log cuối để biết bước gây văng ===");
    }
}

__attribute__((constructor))
static void ffBoot(void) {
    logInit();
    logLine(@"ffBoot loaded. gLogPath = %@", gLogPath);

    // chạy 9 bước, mỗi bước cách nhau 200ms sau 4s chờ Unity
    for (int i = 0; i < 9; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((4.0 + 0.2 * i) * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ probe(); });
    }
}
