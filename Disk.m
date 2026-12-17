// RetouchBack 0.3 — кнопка DISK: ищет на устройстве следы старого набора Retouch
// (настройки, пакеты эффектов, кэш ответа сервера). Только читает.
#import <UIKit/UIKit.h>

static const NSUInteger kMaxDisk = 1200000;

static NSString *RBCut(NSString *s, NSUInteger max) {
    return s.length > max ? [s substringToIndex:max] : s;
}

// Кусок файла как текст: управляющие байты заменяются точками.
static NSString *RBPrintable(NSData *data, NSRange range) {
    NSMutableData *copy = [[data subdataWithRange:range] mutableCopy];
    unsigned char *bytes = copy.mutableBytes;
    for (NSUInteger i = 0; i < copy.length; i++)
        if (bytes[i] < 32 && bytes[i] != '\n') bytes[i] = '.';
    return [[NSString alloc] initWithData:copy encoding:NSUTF8StringEncoding]
        ?: [[NSString alloc] initWithData:copy encoding:NSISOLatin1StringEncoding] ?: @"";
}

static void RBScanDefaults(NSMutableString *out) {
    [out appendString:@"===== DEFAULTS =====\n"];
    NSDictionary *all = NSUserDefaults.standardUserDefaults.dictionaryRepresentation;
    NSUInteger count = 0;
    for (NSString *key in [all.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if ([key rangeOfString:@"ComposerBeauty" options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
        [out appendFormat:@"%@ = %@\n", key, RBCut([all[key] description], 600)];
        if (++count >= 1500 || out.length > 300000) break;
    }
}

static void RBScanEffects(NSString *root, NSMutableString *out) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray *folders = [fm contentsOfDirectoryAtPath:root error:nil];
    [out appendFormat:@"\n===== EFFECTS (%lu) =====\n", (unsigned long)folders.count];
    for (NSString *name in folders) {
        @autoreleasepool {
            NSString *folder = [root stringByAppendingPathComponent:name];
            NSDate *date = [fm attributesOfItemAtPath:folder error:nil].fileModificationDate;
            NSMutableString *detail = [NSMutableString string];
            for (NSString *path in [fm enumeratorAtPath:folder]) {
                [detail appendFormat:@"  %@\n", path];
                if (detail.length > 6000) break;
                if (![path.pathExtension isEqualToString:@"json"]) continue;
                NSData *data = [NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:path]];
                if (data.length && data.length < 30000)
                    [detail appendFormat:@"  >> %@\n", RBCut(RBPrintable(data, NSMakeRange(0, data.length)), 2500)];
            }
            [out appendFormat:@"%@ %@\n", name, date];
            // Подробности только для пакетов, меняющих форму лица.
            BOOL reshape = [detail rangeOfString:@"reshape" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                           [detail rangeOfString:@"distortion" options:NSCaseInsensitiveSearch].location != NSNotFound;
            if (reshape && out.length < 800000) [out appendString:detail];
        }
    }
}

static void RBScanCaches(NSString *home, NSMutableString *out) {
    [out appendString:@"\n===== CACHED BEAUTY DATA =====\n"];
    NSData *needle = [@"beautify" dataUsingEncoding:NSUTF8StringEncoding];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSUInteger found = 0;
    for (NSString *top in @[@"Library", @"Documents"]) {
        NSString *root = [home stringByAppendingPathComponent:top];
        for (NSString *path in [fm enumeratorAtPath:root]) {
            @autoreleasepool {
                if (found >= 25 || out.length > kMaxDisk) return;
                if ([path containsString:@"ies-effects"]) continue;
                NSString *full = [root stringByAppendingPathComponent:path];
                NSDictionary *info = [fm attributesOfItemAtPath:full error:nil];
                if (![info.fileType isEqualToString:NSFileTypeRegular]) continue;
                if (info.fileSize < 20 || info.fileSize > 8000000) continue;
                NSData *data = [NSData dataWithContentsOfFile:full options:NSDataReadingMappedIfSafe error:nil];
                if (!data) continue;
                NSRange hit = [data rangeOfData:needle options:0 range:NSMakeRange(0, data.length)];
                if (hit.location == NSNotFound) continue;
                found++;
                [out appendFormat:@"\n--- %@/%@ size=%llu date=%@\n", top, path,
                    info.fileSize, info.fileModificationDate];
                for (int i = 0; i < 4 && hit.location != NSNotFound; i++) {
                    NSUInteger start = hit.location > 1500 ? hit.location - 1500 : 0;
                    NSUInteger end = MIN(data.length, hit.location + 2500);
                    [out appendFormat:@"%@\n...\n", RBPrintable(data, NSMakeRange(start, end - start))];
                    hit = [data rangeOfData:needle options:0 range:NSMakeRange(end, data.length - end)];
                }
            }
        }
    }
}

@interface RBDiskButton : UIButton
@end

@implementation RBDiskButton
- (void)scan {
    self.enabled = NO;
    [self setTitle:@"..." forState:UIControlStateNormal];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *home = NSHomeDirectory();
        NSMutableString *out = [NSMutableString stringWithString:@"RetouchBack 0.3 DISK\n"];
        RBScanDefaults(out);
        RBScanEffects([home stringByAppendingPathComponent:
            @"Documents/com.bytedance.ies-effects-test/effects"], out);
        RBScanCaches(home, out);
        NSURL *file = [NSURL fileURLWithPath:
            [NSTemporaryDirectory() stringByAppendingPathComponent:@"retouch_disk.txt"]];
        [out writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:nil];

        dispatch_async(dispatch_get_main_queue(), ^{
            self.enabled = YES;
            [self setTitle:@"DISK" forState:UIControlStateNormal];
            UIViewController *top = self.window.rootViewController;
            while (top.presentedViewController) top = top.presentedViewController;
            UIActivityViewController *share =
                [[UIActivityViewController alloc] initWithActivityItems:@[file] applicationActivities:nil];
            share.popoverPresentationController.sourceView = self;
            [top presentViewController:share animated:YES completion:nil];
        });
    });
}
@end

static RBDiskButton *gDiskButton;

__attribute__((constructor)) static void RBDiskInit(void) {
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
        object:nil queue:NSOperationQueue.mainQueue usingBlock:^(__unused NSNotification *note) {
        if (gDiskButton) return;
        gDiskButton = [RBDiskButton buttonWithType:UIButtonTypeSystem];
        gDiskButton.frame = CGRectMake(70, 110, 54, 34);
        gDiskButton.backgroundColor = [UIColor colorWithWhite:0 alpha:0.7];
        gDiskButton.layer.cornerRadius = 8;
        [gDiskButton setTitle:@"DISK" forState:UIControlStateNormal];
        [gDiskButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        [gDiskButton addTarget:gDiskButton action:@selector(scan) forControlEvents:UIControlEventTouchUpInside];
        [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(__unused NSTimer *t) {
            for (UIWindow *w in UIApplication.sharedApplication.windows) {
                if (!w.isKeyWindow) continue;
                if (gDiskButton.superview != w) [w addSubview:gDiskButton];
                [w bringSubviewToFront:gDiskButton];
                break;
            }
        }];
    }];
}
