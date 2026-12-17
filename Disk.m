// RetouchBack 0.3 — кнопка MENU: общий отчёт (следы старого набора Retouch,
// классы эффектов) и переключаемые эксперименты без пересборки.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static const NSUInteger kMaxReport = 1800000;
static NSString * const kAB = @"RBx_ab";
static NSString * const kVersion = @"RBx_version";
static NSString * const kPanel = @"RBx_panel";
static NSString * const kPending = @"RBx_pending";

static NSMutableString *gLab;
static NSMutableSet *gSeen;

static void RBNote(NSString *line) {
    @synchronized (gSeen) {
        if ([gSeen containsObject:line] || gLab.length > 100000) return;
        [gSeen addObject:line];
        [gLab appendFormat:@"%@\n", line];
    }
}

static NSString *RBSetting(NSString *key) {
    NSString *v = [NSUserDefaults.standardUserDefaults stringForKey:key];
    return v.length ? v : nil;
}

static NSString *RBCut(NSString *s, NSUInteger max) {
    return s.length > max ? [s substringToIndex:max] : s;
}

#pragma mark - Подмены

// Подменяет геттер без аргументов, только если класс реализует его сам.
static BOOL RBHookGetter(Class cls, SEL sel, NSString *key) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    Method found = NULL;
    for (unsigned int i = 0; i < count; i++)
        if (method_getName(methods[i]) == sel) found = methods[i];
    free(methods);
    if (!found || method_getNumberOfArguments(found) != 2) return NO;

    char type[16] = {0};
    method_getReturnType(found, type, sizeof(type));
    IMP original = method_getImplementation(found);
    NSString *name = [NSString stringWithFormat:@"%s.%@", class_getName(cls), NSStringFromSelector(sel)];

    if (type[0] == '@') {
        method_setImplementation(found, imp_implementationWithBlock(^id(id self) {
            id value = ((id (*)(id, SEL))original)(self, sel);
            NSString *forced = RBSetting(key);
            RBNote([NSString stringWithFormat:@"%@ = %@ (замена: %@)", name, value, forced ?: @"нет"]);
            if (!forced) return value;
            if ([value isKindOfClass:NSNumber.class]) return @(forced.longLongValue);
            return forced;
        }));
    } else if (strchr("qQiIlLsS", type[0])) {
        method_setImplementation(found, imp_implementationWithBlock(^long long(id self) {
            long long value = ((long long (*)(id, SEL))original)(self, sel);
            NSString *forced = RBSetting(key);
            RBNote([NSString stringWithFormat:@"%@ = %lld (замена: %@)", name, value, forced ?: @"нет"]);
            return forced ? forced.longLongValue : value;
        }));
    } else {
        return NO;
    }
    RBNote([NSString stringWithFormat:@"[hook] %@ тип %s", name, type]);
    return YES;
}

static void RBInstallHooks(void) {
    RBHookGetter(NSClassFromString(@"ACCBeautyDataHandler"), NSSelectorFromString(@"currentABGroup"), kAB);
    RBHookGetter(NSClassFromString(@"AWEComposerBeautyEffectViewModel"), NSSelectorFromString(@"panelName"), kPanel);

    unsigned int count = 0;
    Class *classes = objc_copyClassList(&count);
    for (unsigned int i = 0; i < count; i++) {
        if (strncmp(class_getName(classes[i]), "IESEffect", 9) != 0) continue;
        RBHookGetter(classes[i], NSSelectorFromString(@"appVersion"), kVersion);
    }
    free(classes);
}

#pragma mark - Отчёт

static NSString *RBPrintable(NSData *data, NSRange range) {
    NSMutableData *copy = [[data subdataWithRange:range] mutableCopy];
    unsigned char *bytes = copy.mutableBytes;
    for (NSUInteger i = 0; i < copy.length; i++)
        if (bytes[i] < 32 && bytes[i] != '\n') bytes[i] = '.';
    return [[NSString alloc] initWithData:copy encoding:NSUTF8StringEncoding]
        ?: [[NSString alloc] initWithData:copy encoding:NSISOLatin1StringEncoding] ?: @"";
}

static void RBScanDefaults(NSMutableString *out) {
    [out appendString:@"\n===== DEFAULTS =====\n"];
    NSDictionary *all = NSUserDefaults.standardUserDefaults.dictionaryRepresentation;
    NSUInteger start = out.length;
    for (NSString *key in [all.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if ([key rangeOfString:@"ComposerBeauty" options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
        [out appendFormat:@"%@ = %@\n", key, RBCut([all[key] description], 600)];
        if (out.length - start > 250000) break;
    }
}

static void RBScanEffects(NSString *root, NSMutableString *out) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray *folders = [fm contentsOfDirectoryAtPath:root error:nil];
    [out appendFormat:@"\n===== EFFECTS (%lu) =====\n", (unsigned long)folders.count];
    NSUInteger start = out.length;
    for (NSString *name in folders) {
        @autoreleasepool {
            NSString *folder = [root stringByAppendingPathComponent:name];
            NSDate *date = [fm attributesOfItemAtPath:folder error:nil].fileModificationDate;
            NSMutableString *detail = [NSMutableString string];
            for (NSString *path in [fm enumeratorAtPath:folder]) {
                [detail appendFormat:@"  %@\n", path];
                if (detail.length > 5000) break;
                if (![path.pathExtension isEqualToString:@"json"]) continue;
                NSData *data = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:path]];
                if (data.length && data.length < 30000)
                    [detail appendFormat:@"  >> %@\n", RBCut(RBPrintable(data, NSMakeRange(0, data.length)), 2000)];
            }
            if (out.length - start < 500000) {
                [out appendFormat:@"%@ %@\n", name, date];
                BOOL reshape = [detail rangeOfString:@"reshape" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                               [detail rangeOfString:@"distortion" options:NSCaseInsensitiveSearch].location != NSNotFound;
                if (reshape) [out appendString:detail];
            }
        }
    }
}

static void RBScanCaches(NSString *home, NSMutableString *out) {
    [out appendString:@"\n===== CACHED BEAUTY DATA =====\n"];
    NSData *needle = [@"beautify" dataUsingEncoding:NSUTF8StringEncoding];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSUInteger found = 0, start = out.length;
    for (NSString *top in @[@"Library", @"Documents"]) {
        NSString *root = [home stringByAppendingPathComponent:top];
        for (NSString *path in [fm enumeratorAtPath:root]) {
            @autoreleasepool {
                if (found >= 30 || out.length - start > 600000) return;
                if ([path containsString:@"ies-effects"]) continue;
                NSString *full = [root stringByAppendingPathComponent:path];
                NSDictionary *info = [fm attributesOfItemAtPath:full error:nil];
                if (![info.fileType isEqualToString:NSFileTypeRegular]) continue;
                if (info.fileSize < 20 || info.fileSize > 12000000) continue;
                NSData *data = [NSData dataWithContentsOfFile:full options:NSDataReadingMappedIfSafe error:nil];
                if (!data) continue;
                NSRange hit = [data rangeOfData:needle options:0 range:NSMakeRange(0, data.length)];
                if (hit.location == NSNotFound) continue;
                found++;
                [out appendFormat:@"\n--- %@/%@ size=%llu date=%@\n", top, path,
                    info.fileSize, info.fileModificationDate];
                for (int i = 0; i < 4 && hit.location != NSNotFound; i++) {
                    NSUInteger from = hit.location > 1500 ? hit.location - 1500 : 0;
                    NSUInteger end = MIN(data.length, hit.location + 2500);
                    [out appendFormat:@"%@\n...\n", RBPrintable(data, NSMakeRange(from, end - from))];
                    hit = [data rangeOfData:needle options:0 range:NSMakeRange(end, data.length - end)];
                }
            }
        }
    }
}

// Имена методов классов эффектов и Retouch: по ним пишутся точные хуки.
static void RBDumpClasses(NSMutableString *out) {
    [out appendString:@"\n===== CLASSES =====\n"];
    NSUInteger start = out.length;
    unsigned int count = 0;
    Class *classes = objc_copyClassList(&count);
    for (unsigned int i = 0; i < count && out.length - start < 400000; i++) {
        const char *name = class_getName(classes[i]);
        if (strncmp(name, "IESEffect", 9) != 0 && !strstr(name, "ComposerBeauty") && !strstr(name, "ACCBeauty")) continue;
        [out appendFormat:@"\n@%s : %s\n", name,
            class_getSuperclass(classes[i]) ? class_getName(class_getSuperclass(classes[i])) : "-"];
        unsigned int methodCount = 0;
        Method *methods = class_copyMethodList(classes[i], &methodCount);
        for (unsigned int j = 0; j < methodCount; j++)
            [out appendFormat:@" %s", sel_getName(method_getName(methods[j]))];
        free(methods);
        [out appendString:@"\n"];
    }
    free(classes);
}

static NSString *RBBuildReport(void) {
    NSString *home = NSHomeDirectory();
    NSMutableString *out = [NSMutableString stringWithFormat:@"RetouchBack 0.3 ALL\nab=%@ version=%@ panel=%@\n",
        RBSetting(kAB), RBSetting(kVersion), RBSetting(kPanel)];
    @synchronized (gSeen) { [out appendFormat:@"\n===== HOOKS =====\n%@", gLab]; }
    RBScanDefaults(out);
    RBScanCaches(home, out);
    RBScanEffects([home stringByAppendingPathComponent:@"Documents/com.bytedance.ies-effects-test/effects"], out);
    RBDumpClasses(out);
    return RBCut(out, kMaxReport);
}

#pragma mark - Сброс настроек панели с копией

static NSString *RBBackupPath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/RB_backup.plist"];
}

static NSString *RBResetPanel(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSDictionary *all = defaults.dictionaryRepresentation;
    NSMutableDictionary *backup = [NSMutableDictionary dictionary];
    for (NSString *key in all)
        if ([key containsString:@"ComposerBeauty"]) backup[key] = all[key];
    if (!backup.count) return @"Настроек панели не найдено.";
    // Первую копию не перезаписываем.
    if (![NSFileManager.defaultManager fileExistsAtPath:RBBackupPath()] &&
        ![backup writeToFile:RBBackupPath() atomically:YES])
        return @"Не удалось сохранить копию, ничего не удалено.";
    for (NSString *key in backup) [defaults removeObjectForKey:key];
    [defaults synchronize];
    return [NSString stringWithFormat:@"Удалено ключей: %lu. Копия сохранена. Перезапустите TikTok.",
        (unsigned long)backup.count];
}

static NSString *RBRestorePanel(void) {
    NSDictionary *backup = [NSDictionary dictionaryWithContentsOfFile:RBBackupPath()];
    if (!backup) return @"Копии нет.";
    for (NSString *key in backup)
        [NSUserDefaults.standardUserDefaults setObject:backup[key] forKey:key];
    [NSUserDefaults.standardUserDefaults synchronize];
    return @"Настройки возвращены. Перезапустите TikTok.";
}

#pragma mark - Меню

@interface RBMenuButton : UIButton
@end

@implementation RBMenuButton
- (void)present:(UIViewController *)controller {
    UIViewController *top = self.window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    controller.popoverPresentationController.sourceView = self;
    [top presentViewController:controller animated:YES completion:nil];
}

- (void)message:(NSString *)text {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"RetouchBack"
        message:text preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    [self present:alert];
}

- (void)ask:(NSString *)title key:(NSString *)key hint:(NSString *)hint {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
        message:@"Пусто = выключено. После изменения перезапустите TikTok."
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = hint;
        field.text = RBSetting(key);
    }];
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:@"Сохранить" style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *a) {
        [NSUserDefaults.standardUserDefaults setObject:weakAlert.textFields.firstObject.text ?: @"" forKey:key];
        [NSUserDefaults.standardUserDefaults synchronize];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Отмена" style:UIAlertActionStyleCancel handler:nil]];
    [self present:alert];
}

- (void)report {
    self.enabled = NO;
    [self setTitle:@"..." forState:UIControlStateNormal];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSURL *file = [NSURL fileURLWithPath:
            [NSTemporaryDirectory() stringByAppendingPathComponent:@"retouch_all.txt"]];
        [RBBuildReport() writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.enabled = YES;
            [self setTitle:@"MENU" forState:UIControlStateNormal];
            [self present:[[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil]];
        });
    });
}

- (void)menu {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"RetouchBack 0.3"
        message:[NSString stringWithFormat:@"AB: %@   версия: %@   панель: %@",
            RBSetting(kAB) ?: @"-", RBSetting(kVersion) ?: @"-", RBSetting(kPanel) ?: @"-"]
        preferredStyle:UIAlertControllerStyleActionSheet];
    void (^add)(NSString *, void (^)(void)) = ^(NSString *title, void (^run)(void)) {
        [sheet addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *a) { run(); }]];
    };
    add(@"1. Отчёт: всё сразу", ^{ [self report]; });
    add(@"2. AB-группа", ^{ [self ask:@"AB-группа" key:kAB hint:@"сейчас 20; пробуйте 0, 1, 2, 10"]; });
    add(@"3. Версия для эффектов", ^{ [self ask:@"Версия для эффектов" key:kVersion hint:@"например 42.0.0"]; });
    add(@"4. Имя панели", ^{ [self ask:@"Имя панели" key:kPanel hint:@"composer, composer2, beauty"]; });
    add(@"5. Сбросить настройки Retouch (с копией)", ^{ [self message:RBResetPanel()]; });
    add(@"6. Вернуть настройки Retouch", ^{ [self message:RBRestorePanel()]; });
    add(@"Выключить все эксперименты", ^{
        for (NSString *key in @[kAB, kVersion, kPanel]) [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
        [self message:@"Выключено. Перезапустите TikTok."];
    });
    [sheet addAction:[UIAlertAction actionWithTitle:@"Закрыть" style:UIAlertActionStyleCancel handler:nil]];
    [self present:sheet];
}
@end

static RBMenuButton *gMenuButton;

__attribute__((constructor)) static void RBLabInit(void) {
    gLab = [NSMutableString string];
    gSeen = [NSMutableSet set];

    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
        object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        BOOL active = RBSetting(kAB) || RBSetting(kVersion) || RBSetting(kPanel);
        // Защита: если прошлый запуск с экспериментом не прожил 8 секунд, выключаем всё.
        if (active && [defaults boolForKey:kPending]) {
            for (NSString *key in @[kAB, kVersion, kPanel]) [defaults removeObjectForKey:key];
            active = NO;
            RBNote(@"Эксперименты выключены после неудачного запуска");
        }
        [defaults setBool:active forKey:kPending];
        [defaults synchronize];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [defaults setBool:NO forKey:kPending];
        });
        RBInstallHooks();
    }];

    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
        if (gMenuButton) return;
        gMenuButton = [RBMenuButton buttonWithType:UIButtonTypeSystem];
        gMenuButton.frame = CGRectMake(70, 110, 64, 34);
        gMenuButton.backgroundColor = [UIColor colorWithWhite:0 alpha:0.7];
        gMenuButton.layer.cornerRadius = 8;
        [gMenuButton setTitle:@"MENU" forState:UIControlStateNormal];
        [gMenuButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        [gMenuButton addTarget:gMenuButton action:@selector(menu) forControlEvents:UIControlEventTouchUpInside];
        [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(__unused NSTimer *t) {
            for (UIWindow *w in UIApplication.sharedApplication.windows) {
                if (!w.isKeyWindow) continue;
                if (gMenuButton.superview != w) [w addSubview:gMenuButton];
                [w bringSubviewToFront:gMenuButton];
                break;
            }
        }];
    }];
}
