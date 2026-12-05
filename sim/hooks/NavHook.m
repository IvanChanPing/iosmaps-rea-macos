// NavHook — a tiny add-on loaded into Apple's Maps app in the iOS Simulator (never on a phone) so that Maps believes
// the simulated device supports turn-by-turn navigation and shows "Go" instead of only "Steps".
// Why: VERIFIED by disassembly (iOS 26.1 24B156 shared cache): -[GEOPlatform supportsNavigation] returns a cached
//   MGGetBoolAnswer("DeviceSupportsNavigation"); route cards in the Simulator show only "Steps" even from My Location
//   with a moving GPS fix. Hypothesis (not proven): the Simulator answers NO for that device check.
// What it does: replaces these Objective-C methods with ones that call the original, log the original answer, and
//   return YES: GEOPlatform supportsNavigation / _deviceSupportsNavigation, GEOCountryConfiguration
//   currentCountrySupportsNavigation / currentCountrySupportsNavigationIgnoringDevice.
// Loaded by: SIMCTL_CHILD_DYLD_INSERT_LIBRARIES=<path>/NavHook.dylib xcrun simctl launch <udid> com.apple.Maps
//   (.github/workflows/ios-sim-remote.yml). Logging: os_log lines starting "NAVHOOK" (first 5 calls per method), read
//   back with `simctl spawn <udid> log show --predicate 'eventMessage CONTAINS "NAVHOOK"'` (sh verb "hooklog").
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <os/log.h>

static os_log_t L;

static BOOL hookBool(NSString *cls, NSString *selName) {
    Class c = NSClassFromString(cls);
    if (!c) { os_log(L, "NAVHOOK class missing %{public}@", cls); return NO; }
    SEL sel = NSSelectorFromString(selName);
    Method m = class_getInstanceMethod(c, sel);
    const char *kind = "instance";
    if (!m) { m = class_getClassMethod(c, sel); kind = "class"; }
    if (!m) { os_log(L, "NAVHOOK method missing %{public}@ %{public}@", cls, selName); return NO; }
    typedef BOOL (*BoolFn)(id, SEL);
    BoolFn orig = (BoolFn)method_getImplementation(m);
    NSString *tag = [NSString stringWithFormat:@"%@ %@ (%s)", cls, selName, kind];
    __block int calls = 0;
    IMP repl = imp_implementationWithBlock(^BOOL(id self) {
        BOOL was = orig(self, sel);
        if (calls < 5) { calls++; os_log(L, "NAVHOOK call %{public}@ original=%d -> returning 1", tag, was); }
        return YES;
    });
    method_setImplementation(m, repl);
    os_log(L, "NAVHOOK hooked %{public}@", tag);
    return YES;
}

static void installAll(void) {
    hookBool(@"GEOPlatform", @"supportsNavigation");
    hookBool(@"GEOPlatform", @"_deviceSupportsNavigation");
    hookBool(@"GEOCountryConfiguration", @"currentCountrySupportsNavigation");
    hookBool(@"GEOCountryConfiguration", @"currentCountrySupportsNavigationIgnoringDevice");
}

__attribute__((constructor)) static void navhook_init(void) {
    L = os_log_create("com.iosmaps.navhook", "hook");
    os_log(L, "NAVHOOK loaded into %{public}@ pid %d", NSProcessInfo.processInfo.processName, getpid());
    if (NSClassFromString(@"GEOPlatform")) installAll();
    else dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ installAll(); });
}
