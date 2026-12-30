#import <ScreenSaver/ScreenSaver.h>
#import <WebKit/WebKit.h>
#import <os/log.h>
#import "RefreshSchedule.h"

@interface WKWebView (PolicyCompatibility)
- (void)_setWindowOcclusionDetectionEnabled:(BOOL)enabled;
@end

#ifndef SAVER_VIEW
#define SAVER_VIEW PolicyProximityView
#endif

// One Second indexes symbols by signed, one-based indices and draws one cell per
// eligible record. Reject incomplete updates before replacing the local copy.
static BOOL CapitolValidBatches(NSDictionary *payload) {
    NSNumber *eligible = payload[@"eligible"];
    if (![eligible isKindOfClass:NSNumber.class] || eligible.integerValue < 1 ||
        eligible.integerValue > 1000000 || eligible.doubleValue != eligible.integerValue) return NO;
    NSISO8601DateFormatter *timestamp = [NSISO8601DateFormatter new];
    NSISO8601DateFormatter *date = [NSISO8601DateFormatter new];
    date.formatOptions = NSISO8601DateFormatWithFullDate;
    NSUInteger count = 0;
    for (NSDictionary *batch in payload[@"batches"]) {
        if (![batch isKindOfClass:NSDictionary.class] ||
            ![batch[@"published"] isKindOfClass:NSString.class] ||
            ![batch[@"published"] hasSuffix:@"Z"] ||
            ![batch[@"issuerCount"] isKindOfClass:NSNumber.class] ||
            ![batch[@"days"] isKindOfClass:NSArray.class] || ![batch[@"days"] count] ||
            ![batch[@"symbols"] isKindOfClass:NSArray.class]) return NO;
        NSDate *published = [timestamp dateFromString:batch[@"published"]];
        if (!published) return NO;
        NSUInteger symbols = [batch[@"symbols"] count];
        for (NSString *symbol in batch[@"symbols"]) {
            if (![symbol isKindOfClass:NSString.class] || !symbol.length) return NO;
        }
        NSUInteger batchCount = 0;
        NSDate *previous = nil;
        for (NSArray *day in batch[@"days"]) {
            if (![day isKindOfClass:NSArray.class] || day.count != 2 ||
                ![day[0] isKindOfClass:NSString.class] ||
                ![day[1] isKindOfClass:NSArray.class] || ![day[1] count]) return NO;
            NSDate *traded = [date dateFromString:day[0]];
            if (!traded || [traded compare:published] == NSOrderedDescending ||
                (previous && [traded compare:previous] != NSOrderedDescending)) return NO;
            previous = traded;
            batchCount += [day[1] count];
            for (NSNumber *trade in day[1]) {
                if (![trade isKindOfClass:NSNumber.class] || trade.integerValue == 0 ||
                    fabs(trade.doubleValue) > symbols || trade.doubleValue != trade.integerValue) return NO;
            }
        }
        count += batchCount;
        for (NSString *key in @[@"members", @"owners"]) {
            if (![batch[key] isKindOfClass:NSArray.class]) return NO;
            NSUInteger subtotal = 0;
            for (NSArray *entry in batch[key]) {
                if (![entry isKindOfClass:NSArray.class] || entry.count != 2 ||
                    ![entry[0] isKindOfClass:NSString.class] ||
                    ![entry[1] isKindOfClass:NSNumber.class] ||
                    [entry[1] doubleValue] != [entry[1] integerValue] ||
                    [entry[1] integerValue] < 1 || [entry[1] unsignedIntegerValue] > batchCount) return NO;
                subtotal += [entry[1] unsignedIntegerValue];
            }
            if (subtotal != batchCount) return NO;
        }
    }
    return count <= eligible.unsignedIntegerValue;
}

static BOOL CapitolValidJSON(NSString *json, NSArray<NSString *> *requiredArrays) {
    if (!json) return NO;
    NSDictionary *payload = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    if (![payload isKindOfClass:NSDictionary.class] || !requiredArrays.count) return NO;
    for (NSString *key in requiredArrays) {
        if (![payload[key] isKindOfClass:NSArray.class] || [payload[key] count] == 0) return NO;
    }
    return ![requiredArrays containsObject:@"batches"] || CapitolValidBatches(payload);
}

// All four bundles can coexist in legacyScreenSaver. A process-local
// notification lets them arbitrate a display even across bundle boundaries.
static NSString *const DisplayClaim = @"app.capitolalpha.claimDisplay";

@interface SAVER_VIEW : ScreenSaverView <WKNavigationDelegate, WKScriptMessageHandler>
@property WKWebView *web;
@property NSImageView *poster;
@property NSTimeInterval createdAt;
@property NSNumber *claimedDisplay;
@property BOOL requested;
@property BOOL hasStarted;
@property BOOL usingFallback;
@property NSUInteger pageGeneration;
@property NSTimer *refreshTimer;
@property NSURLSessionDataTask *download;
@property NSString *currentJSON;
@property NSString *sceneHTML;
@property NSUInteger runGeneration;
@property NSString *preferencesModule;
@property NSString *dataPlaceholder;
@property NSString *dataPrefix;
@property NSArray<NSString *> *requiredArrays;
@property id<NSObject> animationActivity;
@end

@implementation SAVER_VIEW
- (instancetype)initWithFrame:(NSRect)frame isPreview:(BOOL)preview {
    self = [super initWithFrame:frame isPreview:preview];
    if (self) {
        self.createdAt = NSProcessInfo.processInfo.systemUptime;
        self.animationTimeInterval = 1.0;
        self.wantsLayer = YES;
        self.layer.backgroundColor = NSColor.blackColor.CGColor;
        NSBundle *bundle = [NSBundle bundleForClass:self.class];
        self.preferencesModule = bundle.bundleIdentifier;
        NSString *scene = [bundle objectForInfoDictionaryKey:@"CapitolScene"];
        self.dataPlaceholder = [NSString stringWithFormat:@"window.__CAPITOL_TRADES_%@__", scene];
        self.dataPrefix = [NSString stringWithFormat:@"window.CAPITOL_TRADES_%@=", scene];
        self.requiredArrays = [bundle objectForInfoDictionaryKey:@"CapitolRequiredArrays"];
    }
    return self;
}
- (BOOL)validJSON:(NSString *)json {
    return CapitolValidJSON(json, self.requiredArrays);
}
- (void)displayValidatedJSON:(NSString *)json {
    if ([json isEqualToString:self.currentJSON]) return;
    self.currentJSON = json;
    // Escape HTML end tags inside data before embedding in the trusted scene.
    NSString *safeJSON = [json stringByReplacingOccurrencesOfString:@"</" withString:@"<\\/"];
    NSString *html = [self.sceneHTML stringByReplacingOccurrencesOfString:self.dataPlaceholder withString:safeJSON];
    if (self.usingFallback) {
        html = [html stringByReplacingOccurrencesOfString:@"<head>" withString:@"<head><script>window.__capitolForceCPU=true;</script>"];
    }
    NSUInteger page = ++self.pageGeneration;
    [self.web loadHTMLString:html baseURL:nil];
    __weak SAVER_VIEW *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5*NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        SAVER_VIEW *view = weakSelf;
        if (view && page == view.pageGeneration) [view retryOnCPU];
    });
}
- (void)startAnimation {
    if (self.requested) return;
    self.requested = YES;
    self.runGeneration++;
    [super startAnimation];
    if (!self.isPreview) {
        [[NSDistributedNotificationCenter defaultCenter] addObserver:self selector:@selector(saverWillStop:) name:@"com.apple.screensaver.willstop" object:nil];
    }
    [self prepareRenderer];
}
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (!self.requested) return;
    if (!self.window) [self stopAnimation];
    else [self prepareRenderer];
}
- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    if (self.requested && !self.web) [self prepareRenderer];
}
- (NSNumber *)displayNumber {
    return self.window.screen.deviceDescription[@"NSScreenNumber"] ?: @0;
}
- (void)anotherViewStarting:(NSNotification *)note {
    NSMutableDictionary *claim = note.object;
    if (![claim[@"display"] isEqual:self.claimedDisplay]) return;
    if (self.createdAt > [claim[@"created"] doubleValue]) {
        claim[@"superseded"] = @YES;
    } else {
        [self stopAnimation];
    }
}
- (void)prepareRenderer {
    if (!self.requested || !self.window || NSIsEmptyRect(self.bounds) || self.web || self.claimedDisplay) return;
    if (self.isPreview) {
        [self startRenderer];
        return;
    }
    // macOS can restart every retained view before creating the visible
    // one. Claim the display before allocating a WebKit process or timer.
    self.claimedDisplay = [self displayNumber];
    NSMutableDictionary *claim = [@{@"display":self.claimedDisplay, @"created":@(self.createdAt)} mutableCopy];
    [NSNotificationCenter.defaultCenter postNotificationName:DisplayClaim object:claim];
    if ([claim[@"superseded"] boolValue]) {
        [self stopAnimation];
        return;
    }
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(anotherViewStarting:) name:DisplayClaim object:nil];
    NSUInteger generation = self.runGeneration;
    // Give a fresh view priority over reactivated views. A reused view
    // still works when the host resumes without creating a replacement.
    int64_t delay = self.hasStarted ? 350*NSEC_PER_MSEC : 60*NSEC_PER_MSEC;
    self.hasStarted = YES;
    __weak SAVER_VIEW *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay), dispatch_get_main_queue(), ^{
        SAVER_VIEW *view = weakSelf;
        if (view && generation == view.runGeneration) [view startRenderer];
    });
}
- (void)showPoster {
    if (self.poster) return;
    NSBundle *bundle = [NSBundle bundleForClass:self.class];
    self.poster = [[NSImageView alloc] initWithFrame:self.bounds];
    self.poster.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.poster.imageScaling = NSImageScaleProportionallyUpOrDown;
    self.poster.image = [[NSImage alloc] initWithContentsOfURL:[bundle URLForResource:@"thumbnail@2x" withExtension:@"png"]];
    [self addSubview:self.poster];
}
- (void)startRenderer {
    if (!self.requested || self.web || !self.window) return;
    NSBundle *bundle = [NSBundle bundleForClass:self.class];
    self.sceneHTML = [NSString stringWithContentsOfURL:[bundle URLForResource:@"scene" withExtension:@"html"] encoding:NSUTF8StringEncoding error:nil];
    self.usingFallback = NO;
    WKWebViewConfiguration *config = [WKWebViewConfiguration new];
    config.websiteDataStore = WKWebsiteDataStore.nonPersistentDataStore;
    [config.userContentController addScriptMessageHandler:self name:@"capitolFrame"];
    // The screensaver host can report the web view as inactive; never let
    // WebKit suspend or throttle its rendering for that reason.
    if (@available(macOS 14.0, *)) {
        config.preferences.inactiveSchedulingPolicy = WKInactiveSchedulingPolicyNone;
    }
    self.web = [[WKWebView alloc] initWithFrame:self.bounds configuration:config];
    self.web.navigationDelegate = self;
    self.web.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    // macOS 14+ may mark the screensaver's web view as occluded, pausing canvas.
    if ([self.web respondsToSelector:@selector(_setWindowOcclusionDetectionEnabled:)]) {
        [self.web _setWindowOcclusionDetectionEnabled:NO];
    }
    [self addSubview:self.web];
    [self showPoster];
    // Keep the active view out of App Nap without forcing latency-critical
    // scheduling throughout the session. Allow normal display/system sleep.
    if (!self.isPreview && !self.animationActivity) {
        self.animationActivity = [NSProcessInfo.processInfo
            beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep
                              reason:@"Capitol Alpha screensaver animation"];
    }
    self.currentJSON = nil;
    NSUserDefaults *prefs = [ScreenSaverDefaults defaultsForModuleWithName:self.preferencesModule];
    NSString *json = [prefs stringForKey:@"lastGoodDataset"];
    if (![self validJSON:json]) {
        json = [NSString stringWithContentsOfURL:[[NSBundle bundleForClass:self.class] URLForResource:@"fallback" withExtension:@"json"] encoding:NSUTF8StringEncoding error:nil];
        if (![self validJSON:json]) return;
    }
    [self displayValidatedJSON:json];
    if (!self.isPreview) [self checkWeeklyUpdate];
}
- (void)userContentController:(WKUserContentController *)controller didReceiveScriptMessage:(WKScriptMessage *)message {
    if (message.webView != self.web || !message.frameInfo.isMainFrame) return;
    if ([message.body isEqual:@"ready"]) {
        self.pageGeneration++;
        [self.poster removeFromSuperview];
        self.poster = nil;
        os_log(OS_LOG_DEFAULT, "Capitol Alpha %{public}@ rendered on display %{public}@, CPU recovery %d",
               self.preferencesModule, self.claimedDisplay, self.usingFallback);
    } else if ([message.body isEqual:@"failed"]) {
        [self retryOnCPU];
    }
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
    if (self.web == webView) [self retryOnCPU];
}
- (void)retryOnCPU {
    if (!self.web || !self.requested || !self.currentJSON) return;
    [self showPoster];
    if (self.usingFallback) return;
    self.usingFallback = YES;
    NSString *json = self.currentJSON;
    self.currentJSON = nil;
    [self displayValidatedJSON:json];
}
- (void)checkWeeklyUpdate {
    [self.refreshTimer invalidate];
    NSDate *now = [NSDate date];
    NSCalendar *calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone = NSTimeZone.localTimeZone;
    NSDate *due = PolicyPublicationDate(now, calendar, NO);
    NSDate *next = PolicyPublicationDate(now, calendar, YES);
    self.refreshTimer = [[NSTimer alloc] initWithFireDate:next interval:0 target:self selector:@selector(checkWeeklyUpdate) userInfo:nil repeats:NO];
    [[NSRunLoop mainRunLoop] addTimer:self.refreshTimer forMode:NSRunLoopCommonModes];
    NSUserDefaults *prefs = [ScreenSaverDefaults defaultsForModuleWithName:self.preferencesModule];
    NSDate *lastSuccess = [prefs objectForKey:@"lastSuccessfulPublication"];
    if (![lastSuccess isKindOfClass:NSDate.class] || [lastSuccess compare:due] == NSOrderedAscending) {
        [self refreshDataForPublication:due];
    }
}
- (void)refreshDataForPublication:(NSDate *)publication {
    if (self.download) return;
    NSURL *url = [NSURL URLWithString:@"https://capitolalpha.app/capitoltrades_data.js"];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30];
    [request setValue:@"no-cache" forHTTPHeaderField:@"Cache-Control"];
    NSString *prefix = self.dataPrefix;
    NSArray<NSString *> *requiredArrays = self.requiredArrays;
    NSUInteger generation = self.runGeneration;
    __weak SAVER_VIEW *weakSelf = self;
    self.download = [NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        __block NSString *json = nil;
        if (!error && [(NSHTTPURLResponse *)response statusCode] == 200 && data.length < 20 * 1024 * 1024) {
            NSString *js = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            [js enumerateLinesUsingBlock:^(NSString *line, BOOL *stop) {
                if (![line hasPrefix:prefix]) return;
                json = [[line substringFromIndex:prefix.length] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                if ([json hasSuffix:@";"]) json = [json substringToIndex:json.length - 1];
                *stop = YES;
            }];
        }
        // Parse the downloaded payload on the URL session's background queue.
        // The main queue only saves validated data and swaps the web document.
        if (!CapitolValidJSON(json, requiredArrays)) json = nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            SAVER_VIEW *view = weakSelf;
            if (!view || !view.web || view.runGeneration != generation) return;
            view.download = nil;
            if (!json) return;
            NSUserDefaults *prefs = [ScreenSaverDefaults defaultsForModuleWithName:view.preferencesModule];
            if (![json isEqualToString:view.currentJSON]) [prefs setObject:json forKey:@"lastGoodDataset"];
            [prefs setObject:publication forKey:@"lastSuccessfulPublication"];
            [prefs synchronize];
            [view displayValidatedJSON:json];
        });
    }];
    [self.download resume];
}
- (void)saverWillStop:(NSNotification *)notification { [self stopAnimation]; }
- (void)stopAnimation {
    self.requested = NO;
    [NSNotificationCenter.defaultCenter removeObserver:self name:DisplayClaim object:nil];
    self.claimedDisplay = nil;
    [super stopAnimation];
    self.runGeneration++;
    self.pageGeneration++;
    [self.refreshTimer invalidate];
    self.refreshTimer = nil;
    [self.download cancel];
    self.download = nil;
    [self.web.configuration.userContentController removeScriptMessageHandlerForName:@"capitolFrame"];
    self.web.navigationDelegate = nil;
    [self.web stopLoading];
    [self.web removeFromSuperview];
    self.web = nil;
    [self.poster removeFromSuperview];
    self.poster = nil;
    self.sceneHTML = nil;
    if (self.animationActivity) {
        [NSProcessInfo.processInfo endActivity:self.animationActivity];
        self.animationActivity = nil;
    }
    self.currentJSON = nil;
    [[NSDistributedNotificationCenter defaultCenter] removeObserver:self];
}
- (NSView *)hitTest:(NSPoint)point { return self; }
- (BOOL)acceptsFirstResponder { return NO; }
- (BOOL)hasConfigureSheet { return NO; }
@end
