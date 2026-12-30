// Load the real bundles, as separate classes in one host. Exercise the
// non-preview rendering path without fetching data or changing preferences.
#import <ScreenSaver/ScreenSaver.h>
#import <WebKit/WebKit.h>
#import <objc/runtime.h>

static void check(BOOL condition, NSString *reason) {
    if (!condition) { NSLog(@"FAIL %@", reason); exit(1); }
}
static void pump(NSTimeInterval seconds) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (end.timeIntervalSinceNow > 0) {
        @autoreleasepool {
            [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:end];
        }
    }
}
static void waitForFrame(ScreenSaverView *saver) {
    for (int i = 0; i < 80; i++) {
        pump(0.1);
        if ([saver valueForKey:@"web"] && ![saver valueForKey:@"poster"]) return;
    }
    check(NO, @"No frame was submitted");
}
static void skipFetch(id self, SEL cmd, NSDate *date) {}
static NSNumber *secondScreen(id self, SEL cmd) { return @100002; }
static ScreenSaverView *makeView(Class cls, NSView *parent) {
    ScreenSaverView *saver = [[cls alloc] initWithFrame:parent.bounds isPreview:NO];
    [parent addSubview:saver];
    return saver;
}
static void checkStopped(ScreenSaverView *saver) {
    check(!saver.isAnimating, @"Retained view still animating");
    for (NSString *key in @[@"web", @"poster", @"sceneHTML", @"refreshTimer", @"download", @"animationActivity"]) {
        check(![saver valueForKey:key], [NSString stringWithFormat:@"Stopped view still owns %@", key]);
    }
}
int main(int argc, const char **argv) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        NSString *root = argc > 1 ? @(argv[1]) : @"build";
        if (!root.isAbsolutePath) root = [NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:root];
        NSMutableArray<Class> *classes = [NSMutableArray array];
        for (NSString *name in @[@"Policy Proximity", @"Returns Spectrum", @"The Ledger", @"One Second"]) {
            NSString *file = [root stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"saver"]];
            Class cls = [NSBundle bundleWithPath:file].principalClass;
            check([cls isSubclassOfClass:ScreenSaverView.class], name);
            class_replaceMethod(cls, @selector(refreshDataForPublication:), (IMP)skipFetch, "v@:@");
            [classes addObject:cls];
        }
        NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,640,400)
            styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        [window orderFrontRegardless];
        NSView *parent = window.contentView;
        NSMutableArray<ScreenSaverView *> *views = [NSMutableArray array];
        for (int i=0; i<78; i++) {
            ScreenSaverView *view = makeView(classes[i%4], parent);
            [views addObject:view];
            [view startAnimation];
            [view stopAnimation];
        }
        for (ScreenSaverView *view in views) [view startAnimation];
        ScreenSaverView *current = makeView(classes.lastObject, parent);
        [current startAnimation];
        [current startAnimation];
        for (ScreenSaverView *view in views.reverseObjectEnumerator) [view startAnimation];
        waitForFrame(current);
        for (ScreenSaverView *view in views) checkStopped(view);
        check([current valueForKey:@"refreshTimer"] != nil, @"Weekly schedule missing");
        WKWebView *web = [current valueForKey:@"web"];
        __block BOOL tested = NO;
        [web evaluateJavaScript:@"!!window.__capitolGPU" completionHandler:^(id result, NSError *error) {
            check(!error && [result boolValue], @"Expected GPU path");
            tested = YES;
        }];
        for (int i=0; i<30 && !tested; i++) pump(0.1);
        check(tested, @"GPU query timed out");
        [web.navigationDelegate webViewWebContentProcessDidTerminate:web];
        waitForFrame(current);
        tested = NO;
        [web evaluateJavaScript:@"!!window.__capitolForceCPU && !window.__capitolGPU && document.querySelector('canvas').width>0"
              completionHandler:^(id result, NSError *error) {
            check(!error && [result boolValue], @"CPU recovery did not render"); tested = YES;
        }];
        for (int i=0; i<30 && !tested; i++) pump(0.1);
        check(tested, @"Recovery query timed out");
        [current stopAnimation];
        checkStopped(current);
        [current startAnimation];
        waitForFrame(current);
        ScreenSaverView *ledger = makeView(classes[2], parent);
        [ledger startAnimation];
        waitForFrame(ledger);
        checkStopped(current);
        class_replaceMethod(classes[0], @selector(displayNumber), (IMP)secondScreen, "@@:");
        ScreenSaverView *other = makeView(classes[0], parent);
        [other startAnimation];
        waitForFrame(other);
        check([ledger valueForKey:@"web"] != nil, @"Second display disabled the first");
        [other removeFromSuperview];
        [ledger stopAnimation];
        checkStopped(other);
        checkStopped(ledger);
        [current startAnimation];
        [current stopAnimation];
        pump(0.5);
        checkStopped(current);
        puts("Passed 78 retained views, restart, CPU recovery, switching, simulated second display and cleanup.");
    }
    return 0;
}
