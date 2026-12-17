// RetouchBack 0.4 — кнопка FACE: свои ползунки формы лица поверх пакета эффекта,
// который уже скачан на устройство. Применяет через ACCBeautyWrapper самого TikTok.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static __weak id gWrapper;
static Class gNodeClass;          // класс элементов, которые TikTok сам передаёт в append
static NSMutableString *gFaceLog;
static NSMutableSet *gFaceSeen;

static void RBLog(NSString *line) {
    @synchronized (gFaceSeen) {
        if (gFaceLog.length > 120000 || [gFaceSeen containsObject:line]) return;
        [gFaceSeen addObject:line];
        [gFaceLog appendFormat:@"%@\n", line];
    }
}

static NSString *RBDescribe(id value) {
    id item = [value isKindOfClass:NSArray.class] ? [value firstObject] : value;
    NSMutableString *text = [NSMutableString stringWithFormat:@"%@ first=%@ %@",
        NSStringFromClass([value class]), NSStringFromClass([item class]), item];
    for (NSString *name in @[@"node", @"tag", @"path", @"key"]) {
        if ([item respondsToSelector:NSSelectorFromString(name)])
            [text appendFormat:@" %@=%@", name, [item valueForKey:name]];
    }
    return text.length > 700 ? [text substringToIndex:700] : text;
}

#pragma mark - Перехват

static Method RBOwnMethod(Class cls, NSString *name) {
    Method method = class_getInstanceMethod(cls, NSSelectorFromString(name));
    if (method) RBLog([NSString stringWithFormat:@"[method] %@ %s", name, method_getTypeEncoding(method)]);
    else RBLog([NSString stringWithFormat:@"[method] %@ нет", name]);
    return method;
}

// Метод с одним объектным аргументом и без результата.
static void RBWatchObject(Class cls, NSString *name) {
    Method method = RBOwnMethod(cls, name);
    if (!method || method_getNumberOfArguments(method) != 3) return;
    char arg[16] = {0}, ret[16] = {0};
    method_getArgumentType(method, 2, arg, sizeof(arg));
    method_getReturnType(method, ret, sizeof(ret));
    if (arg[0] != '@' || arg[1] == '?' || ret[0] != 'v') return;
    SEL sel = method_getName(method);
    IMP original = method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^(id self, id value) {
        gWrapper = self;
        if ([name hasSuffix:@"ComposerNodesWithTags:"] && [value isKindOfClass:NSArray.class] && [value count]) {
            if ([name hasPrefix:@"append"]) gNodeClass = [[value firstObject] class];
            RBLog([NSString stringWithFormat:@"%@ %@", name, RBDescribe(value)]);
        }
        ((void (*)(id, SEL, id))original)(self, sel, value);
    }));
}

static void RBWatchUpdate(Class cls) {
    Method method = RBOwnMethod(cls, @"updateComposerNode:key:value:");
    if (!method || method_getNumberOfArguments(method) != 5) return;
    char a[16] = {0}, b[16] = {0}, c[16] = {0};
    method_getArgumentType(method, 2, a, sizeof(a));
    method_getArgumentType(method, 3, b, sizeof(b));
    method_getArgumentType(method, 4, c, sizeof(c));
    if (a[0] != '@' || b[0] != '@') return;
    SEL sel = method_getName(method);
    IMP original = method_getImplementation(method);
    if (c[0] == 'd') {
        method_setImplementation(method, imp_implementationWithBlock(^(id self, id node, id key, double v) {
            gWrapper = self;
            RBLog([NSString stringWithFormat:@"update node=%@ key=%@ value=%.2f", node, key, v]);
            ((void (*)(id, SEL, id, id, double))original)(self, sel, node, key, v);
        }));
    } else if (c[0] == 'f') {
        method_setImplementation(method, imp_implementationWithBlock(^(id self, id node, id key, float v) {
            gWrapper = self;
            RBLog([NSString stringWithFormat:@"update node=%@ key=%@ value=%.2f", node, key, v]);
            ((void (*)(id, SEL, id, id, float))original)(self, sel, node, key, v);
        }));
    }
}

#pragma mark - Пакеты

static NSString *RBText(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
}

// Папки с config.json, в котором описаны ключи изменения формы.
static NSArray<NSString *> *RBPackages(void) {
    NSString *root = [NSHomeDirectory() stringByAppendingPathComponent:
        @"Documents/com.bytedance.ies-effects-test/effects"];
    NSMutableArray *result = [NSMutableArray array];
    for (NSString *path in [NSFileManager.defaultManager enumeratorAtPath:root]) {
        if (![path.lastPathComponent isEqualToString:@"config.json"]) continue;
        NSString *full = [root stringByAppendingPathComponent:path];
        if ([RBText(full) containsString:@"composerKey"])
            [result addObject:full.stringByDeletingLastPathComponent];
    }
    return result;
}

static NSArray<NSString *> *RBMatches(NSString *text, NSString *pattern) {
    NSMutableArray *result = [NSMutableArray array];
    if (!text) return result;
    NSRegularExpression *regex = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
    for (NSTextCheckingResult *m in [regex matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        NSString *value = [text substringWithRange:[m rangeAtIndex:1]];
        if (![result containsObject:value]) [result addObject:value];
    }
    return result;
}

// Сначала общие ключи групп, затем отдельные теги.
static NSArray<NSString *> *RBKeys(NSString *package) {
    NSString *config = RBText([package stringByAppendingPathComponent:@"config.json"]);
    NSMutableArray *keys = [NSMutableArray array];
    for (NSString *group in RBMatches(config, @"\"composerKey\"\\s*:\\s*\\[([^\\]]*)\\]"))
        for (NSString *key in RBMatches(group, @"\"([^\"]+)\""))
            if (![keys containsObject:key]) [keys addObject:key];
    for (NSString *key in RBMatches(config, @"\"(DISTORTION_[A-Z0-9_]+)\""))
        if (![keys containsObject:key]) [keys addObject:key];
    return keys;
}

#pragma mark - Применение

static BOOL RBInvoke(id target, NSString *name, NSArray *objects, double number, BOOL hasNumber) {
    SEL sel = NSSelectorFromString(name);
    NSMethodSignature *signature = [target methodSignatureForSelector:sel];
    NSUInteger expected = 2 + objects.count + (hasNumber ? 1 : 0);
    if (!signature || signature.numberOfArguments != expected) return NO;
    NSInvocation *call = [NSInvocation invocationWithMethodSignature:signature];
    call.target = target;
    call.selector = sel;
    for (NSUInteger i = 0; i < objects.count; i++) {
        id object = objects[i];
        [call setArgument:&object atIndex:2 + i];
    }
    if (hasNumber) {
        const char *type = [signature getArgumentTypeAtIndex:2 + objects.count];
        double d = number;
        float f = (float)number;
        if (type[0] == 'd') [call setArgument:&d atIndex:2 + objects.count];
        else if (type[0] == 'f') [call setArgument:&f atIndex:2 + objects.count];
        else return NO;
    }
    [call retainArguments];
    [call invoke];
    return YES;
}

static id RBNode(NSString *package) {
    Class cls = gNodeClass ?: NSClassFromString(@"VEComposerInfo");
    if (!cls || [cls isSubclassOfClass:NSString.class]) return package;
    id node = [[cls alloc] init];
    if (![node respondsToSelector:NSSelectorFromString(@"setNode:")]) return package;
    [node setValue:package forKey:@"node"];
    if ([node respondsToSelector:NSSelectorFromString(@"setTag:")]) [node setValue:@"" forKey:@"tag"];
    return node;
}

#pragma mark - Панель

@interface RBFacePanel : UIView
@property (nonatomic) NSArray<NSString *> *packages;
@property (nonatomic) NSUInteger index;
@property (nonatomic) UILabel *status;
@property (nonatomic) UIScrollView *scroll;
@property (nonatomic) NSMutableSet *appended;
@end

static RBFacePanel *gPanel;

@implementation RBFacePanel

- (UIButton *)button:(NSString *)title x:(CGFloat)x action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.frame = CGRectMake(x, 4, 80, 32);
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:button];
    return button;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.backgroundColor = [UIColor colorWithWhite:0 alpha:0.6];
    self.layer.cornerRadius = 12;
    self.appended = [NSMutableSet set];
    [self button:@"Пакет" x:4 action:@selector(nextPackage)];
    [self button:@"Сброс" x:88 action:@selector(reset)];
    [self button:@"Отчёт" x:172 action:@selector(report)];
    [self button:@"Закрыть" x:frame.size.width - 84 action:@selector(close)];
    self.status = [[UILabel alloc] initWithFrame:CGRectMake(8, 38, frame.size.width - 16, 34)];
    self.status.textColor = UIColor.yellowColor;
    self.status.font = [UIFont systemFontOfSize:12];
    self.status.numberOfLines = 2;
    [self addSubview:self.status];
    self.scroll = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 74, frame.size.width, frame.size.height - 78)];
    [self addSubview:self.scroll];
    return self;
}

- (void)load {
    for (UIView *view in self.scroll.subviews) [view removeFromSuperview];
    if (!self.packages.count) {
        self.status.text = @"Пакеты с формой лица не найдены";
        return;
    }
    NSString *package = self.packages[self.index];
    NSArray *keys = RBKeys(package);
    CGFloat y = 0, width = self.bounds.size.width;
    for (NSString *key in keys) {
        UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(10, y, width - 20, 16)];
        label.textColor = UIColor.whiteColor;
        label.font = [UIFont systemFontOfSize:11];
        label.text = [key stringByReplacingOccurrencesOfString:@"DISTORTION_V3_NEW_QINGYAN_" withString:@""];
        [self.scroll addSubview:label];
        UISlider *slider = [[UISlider alloc] initWithFrame:CGRectMake(10, y + 16, width - 20, 28)];
        slider.minimumValue = -1;
        slider.maximumValue = 1;
        slider.accessibilityIdentifier = key;
        [slider addTarget:self action:@selector(changed:) forControlEvents:UIControlEventValueChanged];
        [self.scroll addSubview:slider];
        y += 46;
    }
    self.scroll.contentSize = CGSizeMake(width, y);
    self.status.text = [NSString stringWithFormat:@"Пакет %lu/%lu %@ · камера: %@",
        (unsigned long)self.index + 1, (unsigned long)self.packages.count,
        package.lastPathComponent, gWrapper ? @"есть" : @"нет — откройте Retouch и нажмите любой эффект"];
}

- (void)changed:(UISlider *)slider {
    id wrapper = gWrapper;
    if (!wrapper || !self.packages.count) {
        self.status.text = @"Камера не поймана: откройте Retouch и нажмите любой эффект";
        return;
    }
    NSString *package = self.packages[self.index];
    @try {
        if (![self.appended containsObject:package]) {
            id node = RBNode(package);
            BOOL ok = RBInvoke(wrapper, @"appendComposerNodesWithTags:", @[@[node]], 0, NO);
            RBLog([NSString stringWithFormat:@"мой append %@ ok=%d", RBDescribe(@[node]), ok]);
            if (ok) [self.appended addObject:package];
        }
        BOOL ok = RBInvoke(wrapper, @"updateComposerNode:key:value:",
            @[package, slider.accessibilityIdentifier], slider.value, YES);
        self.status.text = [NSString stringWithFormat:@"%@ = %.2f (%@)",
            slider.accessibilityIdentifier, slider.value, ok ? @"отправлено" : @"метод не подошёл"];
    } @catch (NSException *exception) {
        self.status.text = exception.reason;
        RBLog([NSString stringWithFormat:@"исключение: %@", exception]);
    }
}

- (void)reset {
    id wrapper = gWrapper;
    for (NSString *package in self.appended) {
        @try {
            if (wrapper) RBInvoke(wrapper, @"removeComposerNodesWithTags:", @[@[RBNode(package)]], 0, NO);
        } @catch (NSException *exception) {
            RBLog([NSString stringWithFormat:@"исключение: %@", exception]);
        }
    }
    [self.appended removeAllObjects];
    [self load];
}

- (void)nextPackage {
    if (!self.packages.count) return;
    [self reset];
    self.index = (self.index + 1) % self.packages.count;
    [self load];
}

- (void)close {
    self.hidden = YES;
}

- (void)report {
    NSMutableString *out = [NSMutableString stringWithString:@"RetouchBack 0.4 FACE\n"];
    @synchronized (gFaceSeen) { [out appendString:gFaceLog]; }
    for (NSString *package in self.packages) {
        [out appendFormat:@"\n===== %@ =====\nключи: %@\n", package.lastPathComponent,
            [RBKeys(package) componentsJoinedByString:@", "]];
        for (NSString *file in [NSFileManager.defaultManager enumeratorAtPath:package]) {
            if (![@[@"json", @"lua"] containsObject:file.pathExtension] || out.length > 700000) continue;
            NSString *text = RBText([package stringByAppendingPathComponent:file]);
            if (text.length > 40000) text = [text substringToIndex:40000];
            [out appendFormat:@"\n--- %@\n%@\n", file, text];
        }
    }
    NSURL *url = [NSURL fileURLWithPath:
        [NSTemporaryDirectory() stringByAppendingPathComponent:@"retouch_face.txt"]];
    [out writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:nil];
    UIViewController *top = self.window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    UIActivityViewController *share =
        [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    share.popoverPresentationController.sourceView = self;
    [top presentViewController:share animated:YES completion:nil];
}
@end

@interface RBFaceButton : UIButton
@end

@implementation RBFaceButton
- (void)open {
    UIWindow *window = self.window;
    if (!gPanel) {
        CGFloat width = window.bounds.size.width - 16;
        gPanel = [[RBFacePanel alloc] initWithFrame:CGRectMake(8, 150, width, 320)];
        gPanel.hidden = YES;
    }
    gPanel.hidden = !gPanel.hidden;
    if (gPanel.hidden) return;
    if (gPanel.superview != window) [window addSubview:gPanel];
    [window bringSubviewToFront:gPanel];
    gPanel.packages = RBPackages();
    if (gPanel.index >= gPanel.packages.count) gPanel.index = 0;
    [gPanel load];
}
@end

static RBFaceButton *gFaceButton;

__attribute__((constructor)) static void RBFaceInit(void) {
    gFaceLog = [NSMutableString string];
    gFaceSeen = [NSMutableSet set];

    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
        object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
        Class cls = NSClassFromString(@"ACCBeautyWrapper");
        RBLog([NSString stringWithFormat:@"ACCBeautyWrapper %@, VEComposerInfo %@",
            cls ? @"есть" : @"нет", NSClassFromString(@"VEComposerInfo") ? @"есть" : @"нет"]);
        if (!cls) return;
        for (NSString *name in @[@"setCameraProvider:", @"onCameraInit:", @"setCamera:",
            @"appendComposerNodesWithTags:", @"removeComposerNodesWithTags:"])
            RBWatchObject(cls, name);
        RBOwnMethod(cls, @"replaceComposerNodesWithNewTag:old:");
        RBWatchUpdate(cls);
    }];

    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
        if (gFaceButton) return;
        gFaceButton = [RBFaceButton buttonWithType:UIButtonTypeSystem];
        gFaceButton.frame = CGRectMake(150, 110, 64, 34);
        gFaceButton.backgroundColor = [UIColor colorWithWhite:0 alpha:0.7];
        gFaceButton.layer.cornerRadius = 8;
        [gFaceButton setTitle:@"FACE" forState:UIControlStateNormal];
        [gFaceButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        [gFaceButton addTarget:gFaceButton action:@selector(open) forControlEvents:UIControlEventTouchUpInside];
        [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(__unused NSTimer *t) {
            for (UIWindow *w in UIApplication.sharedApplication.windows) {
                if (!w.isKeyWindow) continue;
                if (gFaceButton.superview != w) [w addSubview:gFaceButton];
                [w bringSubviewToFront:gFaceButton];
                if (gPanel && !gPanel.hidden && gPanel.superview == w) [w bringSubviewToFront:gPanel];
                break;
            }
        }];
    }];
}
