/* Purpose: test Apple's actual CPU renderers, then request them inside an analysis copy.
 * Invocation: nogpu.py builds a standalone platform probe and an injected trial dylib.
 * Contract: no fake graphics device or success result; CGL returns its actual error.
 * Core Image retains caller options except for its documented software-renderer key.
 * The OpenGL trial deliberately requests a minimal software format; compatibility is
 * experimental, and neither this probe nor startup admission proves iMovie parity.
 * Verification: GitHub clang, real bundled News.mov frame, native context results,
 * hook-load logs and the original application's native UI captures.
 */
#import <Cocoa/Cocoa.h>
#import <CoreImage/CoreImage.h>
#import <OpenGL/OpenGL.h>
#import <OpenGL/CGLRenderers.h>
#import <OpenGL/gl.h>

#ifdef PROBE_EXECUTABLE
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>

/* Purpose: distinguish platform CPU rendering from iMovie's startup decision.
 * Invocation: nogpu.py supplies the original News.mov and an output PNG path.
 * Contract: process an actual packaged frame; report every API failure as a failure.
 * Verification: JSON stdout, a real PNG when rendering succeeds, and GL renderer ID.
 */
int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 3) return 2;
        NSMutableDictionary *report = [NSMutableDictionary dictionary];
        NSMutableArray *devices = [NSMutableArray array];
        for (id<MTLDevice> device in MTLCopyAllDevices()) [devices addObject:device.name];
        report[@"metalDevices"] = devices;
        CGLPixelFormatAttribute attributes[] = {
            kCGLPFARendererID, (CGLPixelFormatAttribute)kCGLRendererGenericFloatID, 0
        };
        CGLPixelFormatObj format = NULL;
        GLint count = 0;
        CGLError status = CGLChoosePixelFormat(attributes, &format, &count);
        report[@"softwarePixelFormatStatus"] = @(status);
        report[@"softwarePixelFormats"] = @(count);
        if (status == kCGLNoError && format) {
            CGLContextObj context = NULL;
            status = CGLCreateContext(format, NULL, &context);
            report[@"softwareContextStatus"] = @(status);
            if (status == kCGLNoError && context) {
                status = CGLSetCurrentContext(context);
                report[@"makeCurrentStatus"] = @(status);
                if (status == kCGLNoError) {
                    const GLubyte *renderer = glGetString(GL_RENDERER);
                    report[@"glRenderer"] = renderer ? @((const char *)renderer) : @"<null>";
                    CGLSetCurrentContext(NULL);
                }
                CGLDestroyContext(context);
            }
            CGLDestroyPixelFormat(format);
        }
        @try {
            NSURL *url = [NSURL fileURLWithPath:@(argv[1])];
            AVAssetImageGenerator *generator = [[AVAssetImageGenerator alloc]
                initWithAsset:[AVURLAsset URLAssetWithURL:url options:nil]];
            NSError *error = nil;
            CGImageRef frame = [generator copyCGImageAtTime:kCMTimeZero actualTime:NULL error:&error];
            report[@"sourceFrameDecoded"] = @(frame != NULL);
            if (error) report[@"sourceFrameError"] = error.description;
            if (frame) {
                CIImage *image = [CIImage imageWithCGImage:frame];
                CIContext *context = [CIContext contextWithOptions:@{kCIContextUseSoftwareRenderer: @YES}];
                CGImageRef rendered = [context createCGImage:image fromRect:image.extent];
                report[@"coreImageSoftwareRendered"] = @(rendered != NULL);
                if (rendered) {
                    NSURL *output = [NSURL fileURLWithPath:@(argv[2])];
                    CGImageDestinationRef destination = CGImageDestinationCreateWithURL(
                        (__bridge CFURLRef)output, CFSTR("public.png"), 1, NULL);
                    if (destination) {
                        CGImageDestinationAddImage(destination, rendered, NULL);
                        report[@"pngSaved"] = @(CGImageDestinationFinalize(destination));
                        CFRelease(destination);
                    }
                    CGImageRelease(rendered);
                }
                CGImageRelease(frame);
            }
        } @catch (NSException *exception) {
            report[@"coreImageException"] = exception.description;
        }
        NSData *json = [NSJSONSerialization dataWithJSONObject:report options:0 error:NULL];
        puts([[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
    }
    return 0;
}
#else
#import <objc/runtime.h>
/* Apple's header is not installed in the observed Xcode26.6 SDK.
 * Exact upstream source: apple-oss-distributions/dyld revision
 * 3d96227e8b4626b8e6aa4b8b5e0765013ab510e9, include/mach-o/dyld-interposing.h.
 * Retain its complete upstream notices and bytes in the adjacent header.
 */
#import "dyld-interposing.h"
#include <stdatomic.h>

static FILE *trialLog;
static atomic_uint eventCount;
static id (*originalCIFactory)(id, SEL, NSDictionary *);

/* Purpose: retain a bounded trace of context creation on the box automatically.
 * Invocation: dylib initialization and the two actual renderer entry points below.
 * Contract: at most 2000 short records per trial; workflow uploads the log unchanged.
 * Verification: nogpu.py requires the constructor's load record before attributing results.
 */
static void record(const char *event, long result) {
    if (trialLog && atomic_fetch_add(&eventCount, 1) < 2000) {
        fprintf(trialLog, "%s %ld\n", event, result);
        fflush(trialLog);
    }
}

/* Purpose: request the actual Apple generic-float OpenGL software renderer.
 * Invocation: dyld interposition of CGLChoosePixelFormat in the experimental copy.
 * Contract: return the real CGL status and real format; no hardware capability spoofing.
 * Verification: logs, standalone renderer probe and the actual iMovie startup UI.
 */
static CGLError chooseSoftware(const CGLPixelFormatAttribute *requested,
                              CGLPixelFormatObj *format, GLint *count) {
    (void)requested;
    CGLPixelFormatAttribute software[] = {
        kCGLPFARendererID, (CGLPixelFormatAttribute)kCGLRendererGenericFloatID,
        kCGLPFAColorSize, 24, kCGLPFAAlphaSize, 8, kCGLPFADoubleBuffer, 0
    };
    CGLError status = CGLChoosePixelFormat(software, format, count);
    record("CGLChoosePixelFormat-software-status", status);
    return status;
}
DYLD_INTERPOSE(chooseSoftware, CGLChoosePixelFormat)

/* Purpose: force the documented CPU option when iMovie creates a Core Image context.
 * Invocation: CIContext's contextWithOptions: class factory after trial-only swizzling.
 * Contract: preserve other options and call the original implementation exactly once.
 * Both factory implementations use normal autoreleased-return ownership under ARC.
 * Verification: creation records and actual subsequent native rendering/UI evidence.
 */
static id softwareCIFactory(id object, SEL selector, NSDictionary *options) {
    NSMutableDictionary *software = options ? [options mutableCopy] : [NSMutableDictionary dictionary];
    software[kCIContextUseSoftwareRenderer] = @YES;
    record("CIContext-contextWithOptions-software", 1);
    return originalCIFactory(object, selector, software);
}

/* Purpose: install only the two explicit renderer changes for the CPU trial.
 * Invocation: dyld loads the trial dylib using the Mac2 launch environment capability.
 * Contract: no global preferences, device fabrication or persistent system changes.
 * Verification: mandatory loaded record plus actual selector availability in the log.
 */
__attribute__((constructor)) static void installSoftwareTrial(void) {
    const char *path = getenv("IMOVIE_PROBE_LOG");
    if (path) trialLog = fopen(path, "a");
    record("cpu-renderer-dylib-loaded", 1);
    Method factory = class_getClassMethod([CIContext class], @selector(contextWithOptions:));
    if (factory) {
        originalCIFactory = (void *)method_setImplementation(factory, (IMP)softwareCIFactory);
        record("CIContext-hook-installed", 1);
    } else {
        record("CIContext-hook-unavailable", 0);
    }
}
#endif
