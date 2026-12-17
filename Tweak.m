// RetouchBack 0.1 — диагностика: собирает отчёт о панели Retouch.
// Только читает объекты и имена классов, ничего в TikTok не меняет.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <sys/utsname.h>

static const NSUInteger kMaxReport = 1500000;
static const NSUInteger kMaxObjects = 3000;

static BOOL RBInteresting(const char *name) {
    static const char *keys[] = {"Beauty", "Retouch", "Reshape", "IESEffectModel", "IESCategoryModel"};
    for (size_t i = 0; i < sizeof(keys) / sizeof(*keys); i++)
        if (strstr(name, keys[i])) return YES;
    return NO;
}

static void RBDumpProperties(id obj, NSMutableString *out) {
    for (Class c = [obj class]; c && c != [NSObject class] && c != [UIResponder class] &&
         c != [UIView class] && c != [UIViewController class]; c = class_getSuperclass(c)) {
        unsigned int n = 0;
        objc_property_t *props = class_copyPropertyList(c, &n);
        for (unsigned int i = 0; i < n; i++) {
            const char *attr = property_getAttributes(props[i]);
            if (!attr) continue;
            BOOL simple = !strncmp(attr, "T@\"NSString\"", 12) || !strncmp(attr, "T@\"NSNumber\"", 12) ||
                          (attr[1] && strchr("BcCiIqQfd", attr[1]));
            if (!simple) continue;
            NSString *key = @(property_getName(props[i]));
            @try {
                NSString *value = [[obj valueForKey:key] description];
                if (value.length > 200) value = [value substringToIndex:200];
                if (value.length) [out appendFormat:@"    %@ = %@\n", key, value];
            } @catch (__unused NSException *e) {}
        }
        free(props);
    }
}

static void RBCollectViews(UIView *view, NSMutableArray *queue) {
    if (RBInteresting(object_getClassName(view))) [queue addObject:view];
    id next = view.nextResponder;
    if ([next isKindOfClass:[UIViewController class]] && RBInteresting(object_getClassName(next)))
        [queue addObject:next];
    for (UIView *sub in view.subviews) RBCollectViews(sub, queue);
}

static void RBDumpLiveObjects(NSMutableString *out) {
    NSMutableArray *queue = [NSMutableArray array];
    for (UIWindow *w in UIApplication.sharedApplication.windows) RBCollectViews(w, queue);
    [out appendFormat:@"\n===== LIVE (roots: %lu) =====\n", (unsigned long)queue.count];

    NSHashTable *seen = [NSHashTable hashTableWithOptions:
        NSPointerFunctionsStrongMemory | NSPointerFunctionsObjectPointerPersonality];
    for (NSUInteger head = 0; head < queue.count && head < kMaxObjects && out.length < kMaxReport; head++) {
        id obj = queue[head];
        if ([seen containsObject:obj]) continue;
        [seen addObject:obj];

        if ([obj isKindOfClass:[NSArray class]] || [obj isKindOfClass:[NSSet class]]) {
            NSUInteger i = 0;
            for (id item in obj) { [queue addObject:item]; if (++i >= 300) break; }
            continue;
        }
        if ([obj isKindOfClass:[NSDictionary class]]) {
            [queue addObjectsFromArray:[obj allValues]];
            continue;
        }
        if (!RBInteresting(object_getClassName(obj))) continue;

        [out appendFormat:@"\n<%s %p>\n", object_getClassName(obj), obj];
        RBDumpProperties(obj, out);

        for (Class c = [obj class]; c && c != [NSObject class] && c != [UIResponder class] &&
             c != [UIView class] && c != [UIViewController class]; c = class_getSuperclass(c)) {
            unsigned int n = 0;
            Ivar *ivars = class_copyIvarList(c, &n);
            for (unsigned int i = 0; i < n; i++) {
                const char *type = ivar_getTypeEncoding(ivars[i]);
                if (!type || type[0] != '@' || type[1] == '?') continue;
                id child = object_getIvar(obj, ivars[i]);
                if (!child) continue;
                [out appendFormat:@"    ivar %s -> %s %p\n", ivar_getName(ivars[i]),
                    object_getClassName(child), child];
                [queue addObject:child];
            }
            free(ivars);
        }
    }
}

static void RBDumpMethods(Class cls, char prefix, NSMutableString *out) {
    unsigned int n = 0;
    Method *methods = class_copyMethodList(cls, &n);
    for (unsigned int i = 0; i < n; i++) {
        const char *types = method_getTypeEncoding(methods[i]);
        [out appendFormat:@"  %c %s  %s\n", prefix, sel_getName(method_getName(methods[i])), types ?: ""];
    }
    free(methods);
}

static void RBDumpClasses(NSMutableString *out) {
    unsigned int n = 0;
    Class *classes = objc_copyClassList(&n);
    [out appendString:@"\n===== CLASSES =====\n"];
    for (unsigned int i = 0; i < n && out.length < kMaxReport; i++) {
        const char *name = class_getName(classes[i]);
        if (!strstr(name, "ComposerBeauty") && !strstr(name, "ACCBeauty") &&
            !strstr(name, "Retouch") && !strstr(name, "Reshape")) continue;
        [out appendFormat:@"\n@ %s\n", name];
        RBDumpMethods(object_getClass(classes[i]), '+', out);
        RBDumpMethods(classes[i], '-', out);
    }
    free(classes);
}

@interface RBButton : UIButton
@end

@implementation RBButton
- (void)report {
    struct utsname u;
    uname(&u);
    NSMutableString *out = [NSMutableString stringWithFormat:@"RetouchBack 0.1\nTikTok %@\niOS %@\n%s\n",
        [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"],
        UIDevice.currentDevice.systemVersion, u.machine];
    RBDumpLiveObjects(out);
    RBDumpClasses(out);

    NSURL *file = [NSURL fileURLWithPath:
        [NSTemporaryDirectory() stringByAppendingPathComponent:@"retouch_report.txt"]];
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
