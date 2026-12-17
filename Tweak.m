// RetouchBack 0.2 — диагностика: записывает, какие категории и пункты
// Retouch TikTok получил и какие отсеял. Поведение TikTok не меняет.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSMutableString *gLog;
static NSMutableSet *gSeen;

static void RBLog(NSString *block) {
    @synchronized (gLog) {
        if (gLog.length > 1000000 || [gSeen containsObject:block]) return;
        [gSeen addObject:block];
        [gLog appendFormat:@"%@\n", block];
    }
}

static id RBGet(id obj, NSString *key) {
    if (!obj || ![obj respondsToSelector:NSSelectorFromString(key)]) return nil;
    @try { return [obj valueForKey:key]; }
    @catch (__unused NSException *e) { return nil; }
}

static NSString *RBShort(id value) {
    NSString *s = [value description] ?: @"-";
    return s.length > 600 ? [s substringToIndex:600] : s;
}

// Подходит и для обёртки (effect, childEffects), и для IESEffectModel.
static void RBDescribeEffect(id item, NSUInteger depth, NSMutableString *out) {
    id model = RBGet(item, @"effect") ?: item;
    NSArray *children = RBGet(item, @"childEffects") ?: RBGet(model, @"childrenEffects");
    [out appendFormat:@"%*s- %@ id=%@ children=%lu items=%lu extra=%@\n", (int)(2 + depth * 2), "",
        RBShort(RBGet(model, @"effectName")), RBShort(RBGet(model, @"effectIdentifier")),
        (unsigned long)children.count, (unsigned long)[RBGet(item, @"items") count],
        RBShort(RBGet(model, @"extra"))];
    if (depth < 2)
        for (id child in children) RBDescribeEffect(child, depth + 1, out);
}

// Подходит и для обёртки категории, и для IESCategoryModel.
static NSString *RBDescribeCategory(id category) {
    id model = RBGet(category, @"category") ?: category;
    NSArray *effects = RBGet(category, @"effects");
    NSMutableString *out = [NSMutableString stringWithFormat:
        @"category %@ key=%@ gender=%@ effects=%lu extra=%@\n",
        RBShort(RBGet(category, @"categoryName")), RBShort(RBGet(model, @"categoryKey")),
        RBShort(RBGet(category, @"gender")), (unsigned long)effects.count,
        RBShort(RBGet(model, @"extra"))];
    for (id effect in effects) RBDescribeEffect(effect, 0, out);
    return out;
}

static Method RBMethod(const char *className, const char *selName) {
    Class cls = objc_getClass(className);
    Method m = cls ? class_getInstanceMethod(cls, sel_registerName(selName)) : NULL;
    if (!m) RBLog([NSString stringWithFormat:@"MISSING -[%s %s]", className, selName]);
    return m;
}

static void RBHookFilter(const char *className, const char *selName, BOOL isCategory) {
    Method m = RBMethod(className, selName);
    if (!m) return;
    SEL sel = method_getName(m);
    BOOL (*orig)(id, SEL, id) = (BOOL (*)(id, SEL, id))method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(^BOOL(id me, id arg) {
        BOOL result = orig(me, sel, arg);
        NSMutableString *out = [NSMutableString stringWithFormat:@"[%s] result=%d\n", selName, result];
        if (isCategory) [out appendString:RBDescribeCategory(arg)];
        else RBDescribeEffect(arg, 0, out);
        RBLog(out);
        return result;
    }));
}

static void RBLogResponse(id response) {
    NSArray *categories = [response isKindOfClass:[NSArray class]] ? response : RBGet(response, @"categories");
    NSMutableString *out = [NSMutableString stringWithFormat:@"[response] class=%@ categories=%lu\n",
        NSStringFromClass([response class]), (unsigned long)categories.count];
    for (id category in categories) [out appendString:RBDescribeCategory(category)];
    RBLog(out);
}

static void RBInstallHooks(void) {
    RBHookFilter("ACCBeautyDataHandler", "filterBeautyWithCategoryWrapper:", YES);
    RBHookFilter("ACCBeautyDataHandler", "filterBeautyWithEffectWrapper:", NO);
    RBHookFilter("ACCBeautyComponentConfigTiktok", "availableFilterBeautyWithCategoryWrapper:", YES);

    Method m = RBMethod("ACCBeautyDataHandler", "currentABGroup");
    if (m) {
        SEL sel = method_getName(m);
        long long (*orig)(id, SEL) = (long long (*)(id, SEL))method_getImplementation(m);
        method_setImplementation(m, imp_implementationWithBlock(^long long(id me) {
            long long group = orig(me, sel);
            RBLog([NSString stringWithFormat:@"currentABGroup=%lld", group]);
            return group;
        }));
    }

    m = RBMethod("AWEComposerBeautyEffectViewModel", "p_updateCategoriesWithResponse:fromPreApply:completion:");
    if (m) {
        SEL sel = method_getName(m);
        void (*orig)(id, SEL, id, BOOL, id) = (void (*)(id, SEL, id, BOOL, id))method_getImplementation(m);
        method_setImplementation(m, imp_implementationWithBlock(^(id me, id response, BOOL pre, id done) {
            RBLogResponse(response);
            orig(me, sel, response, pre, done);
        }));
    }

    m = RBMethod("AWEComposerBeautyEffectViewModel", "p_updateCategoriesWithResponse:completion:");
    if (m) {
        SEL sel = method_getName(m);
        void (*orig)(id, SEL, id, id) = (void (*)(id, SEL, id, id))method_getImplementation(m);
        method_setImplementation(m, imp_implementationWithBlock(^(id me, id response, id done) {
            RBLogResponse(response);
            orig(me, sel, response, done);
        }));
    }
}

@interface RBButton : UIButton
@end

@implementation RBButton
- (void)report {
    NSString *out;
    @synchronized (gLog) {
        out = [NSString stringWithFormat:@"RetouchBack 0.2\nTikTok %@\niOS %@\n\n%@",
            [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"],
            UIDevice.currentDevice.systemVersion, gLog];
    }
    NSURL *file = [NSURL fileURLWithPath:
        [NSTemporaryDirectory() stringByAppendingPathComponent:@"retouch_report2.txt"]];
    [out writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:nil];

    UIViewController *top = self.window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    UIActivityViewController *share =
        [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
    share.popoverPresentationController.sourceView = self;
    [top presentViewController:share animated:YES completion:nil];
}
@end

static RBButton *gButton;

static void RBKeepButtonOnTop(void) {
    UIWindow *key = nil;
    for (UIWindow *w in UIApplication.sharedApplication.windows)
        if (w.isKeyWindow) { key = w; break; }
    if (key) {
        if (gButton.superview != key) [key addSubview:gButton];
        [key bringSubviewToFront:gButton];
    }
}

__attribute__((constructor)) static void RBInit(void) {
    gLog = [NSMutableString string];
    gSeen = [NSMutableSet set];
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
        object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{ RBInstallHooks(); });
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
        if (gButton) return;
        gButton = [RBButton buttonWithType:UIButtonTypeSystem];
        gButton.frame = CGRectMake(10, 110, 54, 34);
        gButton.backgroundColor = [UIColor colorWithWhite:0 alpha:0.7];
        gButton.layer.cornerRadius = 8;
        [gButton setTitle:@"RB" forState:UIControlStateNormal];
        [gButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        [gButton addTarget:gButton action:@selector(report) forControlEvents:UIControlEventTouchUpInside];
        [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(__unused NSTimer *t) {
            RBKeepButtonOnTop();
        }];
    }];
}
