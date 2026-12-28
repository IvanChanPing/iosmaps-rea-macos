// PinSlow - loaded into Apple's Maps in the iOS Simulator only (never on a phone): makes the map pin's own animation SLOW times slower,
// because the simulator's recorder loses pictures at normal speed and missed the pin's entrance (owner, 2026-12-28).
// Curves, order and sizes stay Apple's; only delays and durations of the pin's parts are multiplied.
// What it changes: VectorKit's animation table (24B156: animationParams 0x1b772e938). One entry of 0x8c bytes per type: the type number, then
// "in" at +4 and "out" at +0x48; each side has 4 tracks (alpha, size, place, turn) of curve, delay, a third time and duration, 4 bytes each,
// the first one byte group in. Found by its layout: type numbers 1..16 one after the other, and 1.5 s for the swing of type 11.
// Loaded by: SIMCTL_CHILD_DYLD_INSERT_LIBRARIES=PinSlow.dylib xcrun simctl launch UDID com.apple.Maps (ios-sim-film.yml).
// Says what it did in /tmp/pinslow.txt; film_server.py /helper reads that and FilmTests puts it in the "ready" message.
#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <dlfcn.h>

#define SLOW 20.0f
enum { STRIDE = 0x8c, FIRST = 10, LAST = 16 };   // 10 small icon, 11 head, 12 tail, 13 dot, 14 picture, 15 and 16 leaving without a new icon

static void say(NSString *line) {
    FILE *f = fopen("/tmp/pinslow.txt", "a");
    if (f) { fprintf(f, "%s\n", line.UTF8String); fclose(f); }
}

static BOOL isTable(const uint8_t *base) {
    for (uint32_t t = 1; t <= LAST; t++) if (*(const uint32_t *)(base + t * STRIDE) != t) return NO;
    return *(const float *)(base + 11 * STRIDE + 4 + 16 * 4) == 1.5f;
}

static void slow(uint8_t *base, NSString *where) {
    vm_address_t from = trunc_page((vm_address_t)base), to = round_page((vm_address_t)base + (LAST + 1) * STRIDE);
    kern_return_t k = vm_protect(mach_task_self(), from, to - from, false, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (k) { say([NSString stringWithFormat:@"table in %@ but not writable: %s", where, mach_error_string(k)]); return; }
    int changed = 0;
    for (int t = FIRST; t <= LAST; t++)
        for (int side = 0; side < 2; side++) {
            float *w = (float *)(base + t * STRIDE + (side ? 0x48 : 4));
            for (int track = 0; track < 4; track++)
                for (int time = 2; time <= 4; time++) {
                    float *v = w + track * 4 + time;
                    if (*v > 0.001f && *v < 10.0f) { *v *= SLOW; changed++; }
                }
        }
    vm_protect(mach_task_self(), from, to - from, false, VM_PROT_READ);
    say([NSString stringWithFormat:@"table in %@: %d times made %g times longer; head swing now %g s", where, changed, SLOW, *(float *)(base + 11 * STRIDE + 4 + 16 * 4)]);
}

static void image(const struct mach_header *mh, intptr_t slide) {
    Dl_info info;
    if (!dladdr(mh, &info) || !info.dli_fname || !strstr(info.dli_fname, "/VectorKit.framework/")) return;
    say([NSString stringWithFormat:@"VectorKit at %s", info.dli_fname]);
    const struct load_command *lc = (const void *)((const struct mach_header_64 *)mh + 1);
    int found = 0;
    for (uint32_t i = 0; i < mh->ncmds; i++, lc = (const void *)((const uint8_t *)lc + lc->cmdsize)) {
        if (lc->cmd != LC_SEGMENT_64) continue;
        const struct segment_command_64 *sg = (const void *)lc;
        const struct section_64 *s = (const void *)(sg + 1);
        for (uint32_t n = 0; n < sg->nsects; n++, s++) {
            if (!strncmp(s->sectname, "__text", 16) || (s->flags & SECTION_TYPE) == S_ZEROFILL || s->size < (LAST + 1) * STRIDE) continue;
            uint8_t *p = (uint8_t *)(s->addr + slide), *end = p + s->size - (LAST + 1) * STRIDE;
            for (; p <= end; p += 4)
                if (isTable(p)) { slow(p, [NSString stringWithFormat:@"%.16s,%.16s", s->segname, s->sectname]); found++; p += LAST * STRIDE; }
        }
    }
    if (!found) say(@"table NOT found");
}

__attribute__((constructor)) static void begin(void) {
    say([NSString stringWithFormat:@"loaded into %@ pid %d", NSProcessInfo.processInfo.processName, getpid()]);
    _dyld_register_func_for_add_image(image);
}
