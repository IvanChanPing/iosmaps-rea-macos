// MenuProbe - loaded into Apple's Maps in the iOS Simulator only (never on a phone): prints how the menu of a long press on a place moves.
// 1. The numbers UIKit itself uses for stretching the icon into the menu: _UIMorphAnimationSettings (liquidMorph = opening, liquidMorphShrink =
//    closing), read after its own setDefaultValues. The public 26.1 pseudocode shows the fields but lost the numbers.
// 2. The moments: finger down, how far the swelling is, click down, menu presented, end, in ms after the finger came down.
// Only reads and prints, changes nothing. Writes to /tmp/pinslow.txt, which film_server.py /helper returns ("look" in FilmTests adds it).
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <malloc/malloc.h>

static double down;

static void say(NSString *line) {
    FILE *f = fopen("/tmp/pinslow.txt", "a");
    if (f) { fprintf(f, "%s\n", line.UTF8String); fclose(f); }
}

static double ms(void) { return down ? (CACurrentMediaTime() - down) * 1000 : -1; }

// Every field of an object: 8-byte fields are a number or another object (told apart by whether it is a heap block), Swift gives no types.
static void dump(id o, NSString *path, int depth) {
    if (!o || depth > 4) return;
    for (Class c = object_getClass(o); c && c != NSObject.class; c = class_getSuperclass(c)) {
        if ([NSStringFromClass(c) hasPrefix:@"PT"] || [NSStringFromClass(c) isEqual:@"_UISettings"]) break;   // bookkeeping of the settings framework
        unsigned n = 0;
        Ivar *v = class_copyIvarList(c, &n);
        for (unsigned i = 0; i < n; i++) {
            const char *name = ivar_getName(v[i]), *type = ivar_getTypeEncoding(v[i]);
            ptrdiff_t at = ivar_getOffset(v[i]);
            const uint8_t *p = (const uint8_t *)(__bridge const void *)o + at;
            NSString *here = [NSString stringWithFormat:@"%@.%s", path, name ? name : "?"];
            if (type && (type[0] == 'B' || type[0] == 'c')) { say([NSString stringWithFormat:@"%@ = %d", here, *p]); continue; }
            if (at + 8 > (ptrdiff_t)class_getInstanceSize(object_getClass(o))) continue;
            uint64_t raw; memcpy(&raw, p, 8);
            double d; memcpy(&d, p, 8);
            if (raw && malloc_size((const void *)raw) > 0) {
                id sub = (__bridge id)(void *)raw;
                NSString *k = NSStringFromClass(object_getClass(sub));
                if ([k containsString:@"Settings"] || [k containsString:@"Spec"] || [k containsString:@"Morph"]) dump(sub, here, depth + 1);
            } else if (raw == 0 || (fabs(d) > 1e-7 && fabs(d) < 1e7)) say([NSString stringWithFormat:@"%@ = %g", here, d]);
        }
        free(v);
    }
}

static void settings(NSString *name) {
    Class c = NSClassFromString(name);
    if (!c) { say([name stringByAppendingString:@": no such class"]); return; }
    @try {
        id s = [[c alloc] init];
        if ([s respondsToSelector:NSSelectorFromString(@"setDefaultValues")]) ((void (*)(id, SEL))[s methodForSelector:NSSelectorFromString(@"setDefaultValues")])(s, NSSelectorFromString(@"setDefaultValues"));
        say([NSString stringWithFormat:@"== %@", name]);
        dump(s, @"", 0);
    } @catch (NSException *e) { say([NSString stringWithFormat:@"%@: %@", name, e.reason]); }
}

static void note(Class c, NSString *name) {
    SEL sel = NSSelectorFromString(name);
    Method m = class_getInstanceMethod(c, sel);
    if (!m) { say([NSString stringWithFormat:@"no %@", name]); return; }
    void (*old)(id, SEL) = (void *)method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^(id me) {
        say([NSString stringWithFormat:@"%7.1f ms %@", ms(), name]);
        old(me, sel);
    }));
}

static void hooks(void) {
    Method m = class_getInstanceMethod(UIApplication.class, @selector(sendEvent:));
    void (*send)(id, SEL, UIEvent *) = (void *)method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^(id me, UIEvent *e) {
        for (UITouch *t in e.type == UIEventTypeTouches ? e.allTouches : nil) {
            if (t.phase == UITouchPhaseBegan) { down = t.timestamp; say(@"---- finger down"); }
            else if (t.phase == UITouchPhaseEnded || t.phase == UITouchPhaseCancelled) say([NSString stringWithFormat:@"%7.1f ms finger %@", ms(), t.phase == UITouchPhaseEnded ? @"up" : @"taken over"]);
        }
        send(me, @selector(sendEvent:), e);
    }));
    Class c = NSClassFromString(@"_UIClickPresentationInteraction");
    if (!c) { say(@"no _UIClickPresentationInteraction"); return; }
    for (NSString *n in @[@"_driverClickedDown", @"_driverClickedUp", @"_driverEnded", @"_performPreviewPresentation", @"_performPresentation"]) note(c, n);
    SEL sel = NSSelectorFromString(@"clickDriver:didUpdateHighlightProgress:");
    Method p = class_getInstanceMethod(c, sel);
    if (p) {
        void (*old)(id, SEL, id, double) = (void *)method_getImplementation(p);
        method_setImplementation(p, imp_implementationWithBlock(^(id me, id driver, double progress) {
            say([NSString stringWithFormat:@"%7.1f ms swelling %.3f", ms(), progress]);
            old(me, sel, driver, progress);
        }));
    }
}

__attribute__((constructor)) static void begin(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        say(@"MenuProbe");
        settings(@"UIKit._UIMorphAnimationSettings");   // a Swift class: _TtC5UIKit25_UIMorphAnimationSettings
        hooks();
    });
}
