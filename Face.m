// RetouchBack 0.5 — ползунки формы лица внутри экрана Retouch, без кнопок на экране.
// Полоса появляется над родной панелью и исчезает вместе с ней.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static __weak id gWrapper;
static NSString * const kNodeClass = @"RB_nodeClass";

#pragma mark - Перехват

// Метод с одним объектным аргументом и без результата: запоминаем обёртку камеры
// и то, в каком виде TikTok передаёт ей эффекты.
static void RBWatchObject(Class cls, NSString *name) {
    Method method = class_getInstanceMethod(cls, NSSelectorFromString(name));
    if (!method || method_getNumberOfArguments(method) != 3) return;
    char arg[16] = {0}, ret[16] = {0};
    method_getArgumentType(method, 2, arg, sizeof(arg));
    method_getReturnType(method, ret, sizeof(ret));
    if (arg[0] != '@' || arg[1] == '?' || ret[0] != 'v') return;
    SEL sel = method_getName(method);
    IMP original = method_getImplementation(method);
    method_setImplementation(method, imp_implementationWithBlock(^(id self, id value) {
        gWrapper = self;
        if ([name hasPrefix:@"append"] && [value isKindOfClass:NSArray.class] && [value count]) {
            id first = [value firstObject];
            NSString *cls = [first isKindOfClass:NSString.class] ? @"NSString" : NSStringFromClass([first class]);
            [NSUserDefaults.standardUserDefaults setObject:cls forKey:kNodeClass];
        }
        ((void (*)(id, SEL, id))original)(self, sel, value);
    }));
}

#pragma mark - Пакет

static NSString *RBText(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
}

// Пакеты с ключами изменения формы; сначала те, что с полным набором.
static NSArray<NSString *> *RBPackages(void) {
    NSString *root = [NSHomeDirectory() stringByAppendingPathComponent:
        @"Documents/com.bytedance.ies-effects-test/effects"];
    NSMutableArray *result = [NSMutableArray array];
    for (NSString *path in [NSFileManager.defaultManager enumeratorAtPath:root]) {
        if (![path.lastPathComponent isEqualToString:@"config.json"]) continue;
        NSString *full = [root stringByAppendingPathComponent:path];
        NSString *text = RBText(full);
        if (![text containsString:@"composerKey"]) continue;
        NSString *folder = full.stringByDeletingLastPathComponent;
        if ([text containsString:@"DISTORTION_V3_NEW_QINGYAN"]) [result insertObject:folder atIndex:0];
        else [result addObject:folder];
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

static NSString *RBTitle(NSString *key) {
    NSDictionary *names = @{
        @"Face_ALL": @"Лицо", @"Nose_ALL": @"Нос", @"LipEnhance_ALL": @"Губы", @"JumpEyebrow_ALL": @"Брови",
        @"FAR_EYE": @"Расст. глаз", @"MOVE_NOSE": @"Высота носа", @"MOVE_MOUTH": @"Высота рта",
        @"ZOOM_MOUTH": @"Размер рта", @"ZOOM_FACE": @"Размер лица", @"CUT_FACE": @"Овал",
        @"SMALL_FACE": @"Узкое лицо", @"POINTY_CHIN": @"Подбородок", @"ZOOM_NOSE": @"Размер носа",
        @"LIP_ENHANCE": @"Объём губ", @"JUMP_EYEBROW": @"Подъём бровей"};
    NSString *shortKey = [key stringByReplacingOccurrencesOfString:@"DISTORTION_V3_NEW_QINGYAN_" withString:@""];
    return names[shortKey] ?: shortKey;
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
    NSString *name = [NSUserDefaults.standardUserDefaults stringForKey:kNodeClass];
    if ([name isEqualToString:@"NSString"]) return package;
    Class cls = (name ? NSClassFromString(name) : nil) ?: NSClassFromString(@"VEComposerInfo");
    if (!cls) return package;
    id node = [[cls alloc] init];
    if (![node respondsToSelector:NSSelectorFromString(@"setNode:")]) return package;
    [node setValue:package forKey:@"node"];
    if ([node respondsToSelector:NSSelectorFromString(@"setTag:")]) [node setValue:@"" forKey:@"tag"];
    return node;
}

static NSString *RBValueKey(NSString *key) {
    return [@"RBv_" stringByAppendingString:key];
}

#pragma mark - Полоса ползунков

@interface RBBar : UIView
@property (nonatomic, copy) NSString *package;
@property (nonatomic) NSArray<NSString *> *keys;
@property (nonatomic, copy) NSString *selected;
@property (nonatomic) UILabel *caption;
@property (nonatomic) UISlider *slider;
@property (nonatomic) UIScrollView *chips;
@property (nonatomic) BOOL appended;
@end

static RBBar *gBar;

@implementation RBBar

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    self.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
    self.layer.cornerRadius = 14;
    self.clipsToBounds = YES;
    CGFloat width = frame.size.width;
    self.caption = [[UILabel alloc] initWithFrame:CGRectMake(12, 4, width - 90, 22)];
    self.caption.textColor = UIColor.whiteColor;
    self.caption.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    [self addSubview:self.caption];
    UIButton *reset = [UIButton buttonWithType:UIButtonTypeSystem];
    reset.frame = CGRectMake(width - 76, 4, 68, 22);
    [reset setTitle:@"Сброс" forState:UIControlStateNormal];
    [reset setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    [reset addTarget:self action:@selector(reset) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:reset];
    self.slider = [[UISlider alloc] initWithFrame:CGRectMake(16, 28, width - 32, 30)];
    self.slider.minimumValue = -1;
    self.slider.maximumValue = 1;
    [self.slider addTarget:self action:@selector(changed) forControlEvents:UIControlEventValueChanged];
    [self addSubview:self.slider];
    self.chips = [[UIScrollView alloc] initWithFrame:CGRectMake(0, 62, width, 34)];
    self.chips.showsHorizontalScrollIndicator = NO;
    [self addSubview:self.chips];
    return self;
}

- (void)buildChips {
    for (UIView *view in self.chips.subviews) [view removeFromSuperview];
    CGFloat x = 8;
    for (NSUInteger i = 0; i < self.keys.count; i++) {
        NSString *title = RBTitle(self.keys[i]);
        UIButton *chip = [UIButton buttonWithType:UIButtonTypeCustom];
        chip.titleLabel.font = [UIFont systemFontOfSize:13];
        [chip setTitle:title forState:UIControlStateNormal];
        CGFloat width = [title sizeWithAttributes:@{NSFontAttributeName: chip.titleLabel.font}].width + 22;
        chip.frame = CGRectMake(x, 2, width, 28);
        chip.layer.cornerRadius = 14;
        chip.tag = i;
        [chip addTarget:self action:@selector(pick:) forControlEvents:UIControlEventTouchUpInside];
        [self.chips addSubview:chip];
        x += width + 6;
    }
    self.chips.contentSize = CGSizeMake(x, 34);
}

- (void)refresh {
    for (UIView *view in self.chips.subviews) {
        if (![view isKindOfClass:UIButton.class]) continue;
        BOOL active = [self.keys[view.tag] isEqualToString:self.selected];
        view.backgroundColor = active ? [UIColor colorWithRed:0.99 green:0.17 blue:0.33 alpha:1]
                                      : [UIColor colorWithWhite:1 alpha:0.18];
    }
    float value = [NSUserDefaults.standardUserDefaults floatForKey:RBValueKey(self.selected ?: @"")];
    self.slider.value = value;
    self.caption.text = self.selected
        ? [NSString stringWithFormat:@"%@: %d", RBTitle(self.selected), (int)(value * 100)]
        : @"Пакет формы лица не найден";
}

- (void)pick:(UIButton *)chip {
    self.selected = self.keys[chip.tag];
    [self refresh];
}

// Камера готова и известно, в каком виде передавать ей эффект.
- (BOOL)ready {
    return gWrapper && ([NSUserDefaults.standardUserDefaults stringForKey:kNodeClass] ||
                        NSClassFromString(@"VEComposerInfo"));
}

- (void)send:(NSString *)key value:(float)value {
    RBInvoke(gWrapper, @"updateComposerNode:key:value:", @[self.package, key], value, YES);
}

// Подключает пакет и возвращает сохранённые значения.
- (void)apply {
    if (self.appended || !self.package || ![self ready]) return;
    @try {
        RBInvoke(gWrapper, @"removeComposerNodesWithTags:", @[@[RBNode(self.package)]], 0, NO);
        self.appended = RBInvoke(gWrapper, @"appendComposerNodesWithTags:", @[@[RBNode(self.package)]], 0, NO);
        if (!self.appended) return;
        for (NSString *key in self.keys) {
            float value = [NSUserDefaults.standardUserDefaults floatForKey:RBValueKey(key)];
            if (value != 0) [self send:key value:value];
        }
    } @catch (NSException *exception) {
        self.caption.text = exception.reason;
    }
}

- (void)changed {
    if (!self.selected) return;
    float value = self.slider.value;
    [NSUserDefaults.standardUserDefaults setFloat:value forKey:RBValueKey(self.selected)];
    if (![self ready]) {
        self.caption.text = @"Нажмите любой эффект в Retouch один раз";
        return;
    }
    [self apply];
    @try {
        [self send:self.selected value:value];
        self.caption.text = [NSString stringWithFormat:@"%@: %d", RBTitle(self.selected), (int)(value * 100)];
    } @catch (NSException *exception) {
        self.caption.text = exception.reason;
    }
}

- (void)reset {
    for (NSString *key in self.keys) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:RBValueKey(key)];
        if (self.appended && gWrapper) {
            @try {
                [self send:key value:0];
            } @catch (NSException *exception) {
                self.caption.text = exception.reason;
            }
        }
    }
    [self refresh];
}

- (void)open {
    NSArray *packages = RBPackages();
    self.package = packages.firstObject;
    self.keys = self.package ? RBKeys(self.package) : @[];
    if (![self.keys containsObject:self.selected]) self.selected = self.keys.firstObject;
    self.appended = NO;
    [self buildChips];
    [self refresh];
    [self apply];
}
@end

#pragma mark - Поиск экрана Retouch

// Верхний край видимой панели Retouch по каждому из её контроллеров.
static void RBFind(UIView *view, NSMutableDictionary *found) {
    if (view.hidden || view.alpha < 0.05 || view == gBar) return;
    UIResponder *owner = view.nextResponder;
    if ([owner isKindOfClass:UIViewController.class]) {
        for (NSString *name in @[@"AWEComposerBeautyTopBarViewController",
            @"AWEComposerBeautySubItemsViewController", @"AWEComposerBeautyPanelViewController",
            @"AWEComposerBeautyViewController"]) {
            Class cls = NSClassFromString(name);
            if (!cls || ![owner isKindOfClass:cls]) continue;
            CGRect frame = [view convertRect:view.bounds toView:nil];
            CGFloat screen = UIScreen.mainScreen.bounds.size.height;
            if (frame.size.height < 10 || CGRectGetMinY(frame) > screen - 40) continue;
            found[name] = @(CGRectGetMinY(frame));
        }
    }
    for (UIView *child in view.subviews) RBFind(child, found);
}

static void RBTick(void) {
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    UIWindow *window = nil;
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        NSMutableDictionary *here = [NSMutableDictionary dictionary];
        RBFind(w, here);
        if (here.count) {
            found = here;
            window = w;
        }
    }
    if (!window) {
        gBar.hidden = YES;
        return;
    }
    CGSize size = window.bounds.size;
    CGFloat top = size.height * 0.55;
    for (NSString *name in @[@"AWEComposerBeautyTopBarViewController",
        @"AWEComposerBeautySubItemsViewController", @"AWEComposerBeautyPanelViewController",
        @"AWEComposerBeautyViewController"]) {
        CGFloat y = [found[name] doubleValue];
        // Контейнер на весь экран не годится как ориентир.
        if (found[name] && y > size.height * 0.3) {
            top = y;
            break;
        }
    }
    if (!gBar) {
        gBar = [[RBBar alloc] initWithFrame:CGRectMake(8, 0, size.width - 16, 100)];
        gBar.hidden = YES;
    }
    gBar.frame = CGRectMake(8, top - 106, size.width - 16, 100);
    if (gBar.superview != window) [window addSubview:gBar];
    [window bringSubviewToFront:gBar];
    if (gBar.hidden) {
        gBar.hidden = NO;
        [gBar open];
    } else {
        [gBar apply];
    }
}

__attribute__((constructor)) static void RBFaceInit(void) {
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
        object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
        Class cls = NSClassFromString(@"ACCBeautyWrapper");
        if (cls) {
            for (NSString *name in @[@"setCameraProvider:", @"onCameraInit:", @"setCamera:",
                @"appendComposerNodesWithTags:", @"removeComposerNodesWithTags:"])
                RBWatchObject(cls, name);
        }
        [NSTimer scheduledTimerWithTimeInterval:0.4 repeats:YES block:^(__unused NSTimer *t) {
            RBTick();
        }];
    }];
}
