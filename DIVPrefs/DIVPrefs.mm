#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <AVKit/AVKit.h>
#import <AVFoundation/AVFoundation.h>
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
#import <Preferences/PSTableCell.h>
#import <notify.h>
#import <objc/message.h>

#define DIV_DOMAIN @"com.minis.div"
#define DIV_NOTIFY "com.minis.div.changed"
#define DIV_DIR @"/var/mobile/Library/DIV/videos"

#pragma mark - 偏好读写

static NSString *DIVPrefStr(NSString *key) {
    CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)DIV_DOMAIN);
    if (!v) return nil;
    NSString *s = [NSString stringWithFormat:@"%@", (__bridge id)v];
    CFRelease(v);
    return s;
}
static id DIVPrefObj(NSString *key) {
    CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)DIV_DOMAIN);
    return v ? (__bridge_transfer id)v : nil;
}
static void DIVPrefSet(NSString *key, id value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)value, (__bridge CFStringRef)DIV_DOMAIN);
    CFPreferencesAppSynchronize((__bridge CFStringRef)DIV_DOMAIN);
}
static void DIVPrefClear(NSString *key) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key, NULL, (__bridge CFStringRef)DIV_DOMAIN);
    CFPreferencesAppSynchronize((__bridge CFStringRef)DIV_DOMAIN);
}
static void DIVPost(void) { notify_post(DIV_NOTIFY); }

static BOOL DIVIsVideo(NSString *n) {
    NSString *l = n.lowercaseString;
    return [l hasSuffix:@".mp4"] || [l hasSuffix:@".mov"] || [l hasSuffix:@".m4v"] || [l hasSuffix:@".3gp"];
}

static NSArray<NSString *> *DIVFiles(void) {
    NSArray *fs = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:DIV_DIR error:nil];
    if (![fs isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *n in fs) if (DIVIsVideo(n)) [out addObject:n];
    return [out sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
}

static NSString *DIVHumanSize(NSString *name) {
    NSDictionary *a = [[NSFileManager defaultManager] attributesOfItemAtPath:[DIV_DIR stringByAppendingPathComponent:name] error:nil];
    unsigned long long sz = [a fileSize];
    if (sz > 1024ULL * 1024ULL) return [NSString stringWithFormat:@"%.1f MB", sz / 1048576.0];
    return [NSString stringWithFormat:@"%.0f KB", sz / 1024.0];
}

@interface PSSpecifier (DIV)
- (id)performGetter;
- (void)performSetterWithValue:(id)value;
- (void)setCellClass:(Class)cls;
@end

#pragma mark - 滑块行

@interface DIVStepperCell : PSTableCell
@end

@implementation DIVStepperCell {
    UISlider *_slider;
    UILabel *_value;
    UILabel *_name;
    UIButton *_minus;
    UIButton *_plus;
    double _min, _max, _step;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier
                    specifier:(PSSpecifier *)specifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _min = [[specifier propertyForKey:@"min"] doubleValue];
        _max = [[specifier propertyForKey:@"max"] doubleValue];
        _step = [[specifier propertyForKey:@"step"] doubleValue];
        if (_step <= 0) _step = 0.02;
        if (_max <= _min) { _min = 0; _max = 1; }

        _name = [[UILabel alloc] init];
        _name.font = [UIFont systemFontOfSize:16];

        _value = [[UILabel alloc] init];
        _value.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightRegular];
        _value.textColor = [UIColor secondaryLabelColor];
        _value.textAlignment = NSTextAlignmentRight;

        _slider = [[UISlider alloc] init];
        _slider.minimumValue = (float)_min;
        _slider.maximumValue = (float)_max;
        [_slider addTarget:self action:@selector(sliderMoved:) forControlEvents:UIControlEventValueChanged];

        _minus = [self mkBtn:@"\u2212"];
        [_minus addTarget:self action:@selector(stepDown) forControlEvents:UIControlEventTouchUpInside];
        _plus = [self mkBtn:@"+"];
        [_plus addTarget:self action:@selector(stepUp) forControlEvents:UIControlEventTouchUpInside];

        for (UIView *v in @[ _name, _value, _slider, _minus, _plus ]) [self.contentView addSubview:v];
        [self refreshCellContentsWithSpecifier:specifier];
    }
    return self;
}

- (UIButton *)mkBtn:(NSString *)t {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:t forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    b.backgroundColor = [UIColor secondarySystemBackgroundColor];
    b.layer.cornerRadius = 11;
    return b;
}

- (double)cur {
    id v = [self.specifier performGetter];
    if (!v) v = [self.specifier propertyForKey:@"default"];
    double d = [v respondsToSelector:@selector(doubleValue)] ? [v doubleValue] : _min;
    if (d < _min) d = _min;
    if (d > _max) d = _max;
    return d;
}

- (void)write:(double)v {
    if (v < _min) v = _min;
    if (v > _max) v = _max;
    [self.specifier performSetterWithValue:@(v)];
    _slider.value = (float)v;
    _value.text = [NSString stringWithFormat:@"%.2f", v];
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    if (!_slider) return;
    _name.text = [specifier propertyForKey:@"label"];
    double d = [self cur];
    _slider.value = (float)d;
    _value.text = [NSString stringWithFormat:@"%.2f", d];
}

- (void)sliderMoved:(UISlider *)s { [self write:round(s.value / _step) * _step]; }
- (void)stepDown { [self write:[self cur] - _step]; }
- (void)stepUp { [self write:[self cur] + _step]; }

- (void)layoutSubviews {
    [super layoutSubviews];
    self.textLabel.hidden = YES;
    self.detailTextLabel.hidden = YES;
    CGRect b = self.contentView.bounds;
    CGFloat w = b.size.width, h = b.size.height;
    CGFloat valueW = 50, gap = 8, btn = 22;
    CGFloat valueX = w - 14 - valueW;
    CGFloat plusX = valueX - gap - btn;
    CGFloat sliderX = 108 + btn + gap;
    CGFloat sliderW = plusX - gap - sliderX;
    _name.frame = CGRectMake(14, (h - 20) / 2.0, sliderX - 14 - 6, 20);
    _minus.frame = CGRectMake(108, (h - btn) / 2.0, btn, btn);
    _slider.frame = CGRectMake(sliderX, (h - 30) / 2.0, MAX(sliderW, 40), 30);
    _plus.frame = CGRectMake(plusX, (h - btn) / 2.0, btn, btn);
    _value.frame = CGRectMake(valueX, (h - 18) / 2.0, valueW, 18);
}

@end

#pragma mark - 根控制器

@interface DIVRootListController : PSListController
@end

@implementation DIVRootListController

- (id)specifiers {
    if (_specifiers == nil) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
        Class stepper = NSClassFromString(@"DIVStepperCell");
        for (PSSpecifier *s in _specifiers) {
            if ([s propertyForKey:@"action"]) [s setTarget:self];
            if ([s propertyForKey:@"step"] && stepper) {
                [s setProperty:stepper forKey:@"cellClass"];
                if ([s respondsToSelector:@selector(setCellClass:)]) [s setCellClass:stepper];
            }
            NSString *key = [s propertyForKey:@"key"];
            NSArray *optKeys = @[@"mode", @"trigger", @"layer", @"canvas"];
            if (key && [optKeys containsObject:key]) {
                NSArray *vals = [s propertyForKey:@"values"];
                NSArray *titles = [s propertyForKey:@"titles"];
                id curOpt = DIVPrefObj(key) ?: [s propertyForKey:@"default"];
                NSString *curS = [curOpt respondsToSelector:@selector(stringValue)]
                                 ? [curOpt stringValue] : [curOpt description];
                for (NSUInteger i = 0; i < vals.count && i < titles.count; i++) {
                    id v = vals[i];
                    NSString *vs = [v respondsToSelector:@selector(stringValue)] ? [v stringValue] : [v description];
                    if ([vs isEqualToString:(curS ?: @"")]) {
                        [s setName:[NSString stringWithFormat:@"%@ · %@", [s propertyForKey:@"label"] ?: @"", titles[i]]];
                        break;
                    }
                }
            }
            if ([key isEqualToString:@"videoFile"]) {
                NSString *cur = DIVPrefStr(@"videoFile");
                if (!cur.length) cur = DIVFiles().firstObject;
                [s setName:cur.length ? [NSString stringWithFormat:@"当前视频 · %@", cur]
                                      : @"当前视频 · 还没导入"];
            }
        }
    }
    return _specifiers;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _specifiers = nil;
    [self reloadSpecifiers];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    if (!key) return;
    DIVPrefSet(key, value);
    DIVPost();
}

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *key = [specifier propertyForKey:@"key"];
    id v = key ? DIVPrefObj(key) : nil;
    if (!v) v = [specifier propertyForKey:@"default"];
    return v;
}

static id DIVProbeObj(NSString *key) {
    CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key, CFSTR("com.minis.divprobe"));
    return v ? (__bridge_transfer id)v : nil;
}

- (void)importTestPattern {
    NSString *name = @"测试图案-白底网格.mp4";
    NSString *dst = [DIV_DIR stringByAppendingPathComponent:name];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:DIV_DIR withIntermediateDirectories:YES attributes:nil error:nil];
    if (![fm fileExistsAtPath:dst]) {
        NSString *src = [[NSBundle bundleForClass:self.class] pathForResource:@"test" ofType:@"mp4"];
        if (!src) { [self alert:@"测试视频没打进包里，请告诉我"]; return; }
        NSError *err = nil;
        if (![fm copyItemAtPath:src toPath:dst error:&err]) {
            [self alert:[NSString stringWithFormat:@"拷贝失败：%@", err.localizedDescription ?: @""]];
            return;
        }
    }
    DIVPrefSet(@"videoFile", name);
    DIVPost();
    _specifiers = nil;
    [self reloadSpecifiers];
    [self alert:@"已选用测试图案。\n\n前 2 秒纯白（看孔的位置和大小），后 4 秒网格+十字（看画面有没有被拉歪、孔盖住多少）。\n\n录屏发我。"];
}

- (void)checkStatus {
    NSString *ver = DIVProbeObj(@"ver");
    NSString *beat = DIVProbeObj(@"beat");
    NSString *dump = DIVProbeObj(@"dump");
    if (!ver.length && !beat.length) {
        [self alert:@"插件没有在运行。\n\n1) 装完后必须 killall -9 SpringBoard 一次\n2) 若已重启还是没有，说明 dylib 没被注入，把这条结果发我"];
        return;
    }
    NSString *tree = DIVProbeObj(@"tree");
    NSString *full = [NSString stringWithFormat:@"运行版本：%@\n最近心跳：%@\n模式/缩放：%@\n\n===== 视图树 =====\n%@\n\n===== 日志 =====\n%@",
                      ver ?: @"?", beat ?: @"?", DIVPrefStr(@"mode") ?: @"0", tree ?: @"(无)", dump ?: @"(无)"];

    DIVLogViewController *vc = [[DIVLogViewController alloc] init];
    vc.logText = full;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)reloadVideos {
    DIVPost();
    _specifiers = nil;
    [self reloadSpecifiers];
    [self alert:@"已让插件重新加载视频，等一下看岛上的效果。"];
}

- (void)resetAll {
    for (NSString *k in @[@"enabled", @"videoFile", @"mode", @"trigger", @"zoom", @"corner", @"dim", @"layer"]) {
        DIVPrefClear(k);
    }
    DIVPost();
    _specifiers = nil;
    [self reloadSpecifiers];
}

- (void)alert:(NSString *)msg {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:nil message:msg
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

@end

#pragma mark - 视频列表（选用 / 重命名 / 删除 / 导入）

@interface DIVVideoListController : PSListController <UIDocumentPickerDelegate>
@end

@implementation DIVVideoListController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"灵动岛视频";
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"+ 导入"
                                          style:UIBarButtonItemStylePlain
                                         target:self
                                         action:@selector(importVideo)];
    UILongPressGestureRecognizer *lp =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(longPress:)];
    lp.minimumPressDuration = 0.5;
    [self.table addGestureRecognizer:lp];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _specifiers = nil;
    [self reloadSpecifiers];
}

- (id)specifiers {
    if (_specifiers == nil) {
        NSMutableArray *arr = [NSMutableArray array];
        NSArray *files = DIVFiles();
        NSString *cur = DIVPrefStr(@"videoFile");
        if (!cur.length) cur = files.firstObject;

        if (!files.count) {
            [arr addObject:[PSSpecifier groupSpecifierWithName:@"还没有视频"]];
            [arr addObject:[PSSpecifier groupSpecifierWithName:
                @"点右上角「+ 导入」，从「文件」里挑 mp4/mov。也可以用 Filza 把视频丢进 /var/mobile/Library/DIV/videos 目录，然后回来刷新。"]];
        } else {
            [arr addObject:[PSSpecifier groupSpecifierWithName:
                @"点一下选用，长按可重命名 / 预览 / 删除。建议 600×600 以内、10 秒左右的短片段，省电也不烫。"]];
            for (NSString *f in files) {
                NSString *title = [NSString stringWithFormat:@"%@%@   (%@)",
                                   [f isEqualToString:cur] ? @"✓  " : @"", f, DIVHumanSize(f)];
                PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:title
                                                                target:self
                                                                   set:nil
                                                                   get:nil
                                                                  detail:nil
                                                                    cell:PSButtonCell
                                                                  edit:nil];
                [s setButtonAction:@selector(pickVideo:)];
                [s setProperty:f forKey:@"divFile"];
                [arr addObject:s];
            }
        }
        [arr addObject:[PSSpecifier groupSpecifierWithName:@""]];
        PSSpecifier *imp = [PSSpecifier preferenceSpecifierNamed:@"导入视频…"
                                                          target:self set:nil get:nil detail:nil
                                                            cell:PSButtonCell edit:nil];
        [imp setButtonAction:@selector(importVideo)];
        [arr addObject:imp];
        _specifiers = arr;
    }
    return _specifiers;
}

- (NSString *)fileFromSender:(id)sender {
    @try {
        if ([sender respondsToSelector:@selector(propertyForKey:)]) {
            id v = [sender propertyForKey:@"divFile"];
            if ([v isKindOfClass:[NSString class]]) return v;
        }
        if ([sender isKindOfClass:[UITableViewCell class]]) {
            id sp = nil;
            @try { sp = [(UITableViewCell *)sender valueForKey:@"specifier"]; } @catch (...) {}
            if ([sp respondsToSelector:@selector(propertyForKey:)]) {
                id v = [sp propertyForKey:@"divFile"];
                if ([v isKindOfClass:[NSString class]]) return v;
            }
        }
    } @catch (...) {}
    return nil;
}

- (void)pickVideo:(id)sender {
    NSString *f = [self fileFromSender:sender];
    if (!f.length) return;
    DIVPrefSet(@"videoFile", f);
    DIVPost();
    [self alert:[NSString stringWithFormat:@"已选用 %@\n\n回到岛上就能看到（记得有系统活动时才有岛）。", f]];
    _specifiers = nil;
    [self reloadSpecifiers];
}

- (void)longPress:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    CGPoint pt = [g locationInView:self.table];
    NSIndexPath *ip = [self.table indexPathForRowAtPoint:pt];
    if (!ip) return;
    UITableViewCell *cell = [self.table cellForRowAtIndexPath:ip];
    NSString *f = [self fileFromSender:cell];
    if (!f.length) return;

    UIAlertController *a = [UIAlertController alertControllerWithTitle:f message:nil
                                                        preferredStyle:UIAlertControllerStyleActionSheet];
    [a addAction:[UIAlertAction actionWithTitle:@"预览" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        [self previewFile:f];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"重命名" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        [self renameFile:f];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) {
        [self deleteFile:f];
    }]];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

- (UIViewController *)topVC {
    UIViewController *vc = self;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

- (void)previewFile:(NSString *)f {
    NSString *p = [DIV_DIR stringByAppendingPathComponent:f];
    AVPlayer *player = [AVPlayer playerWithURL:[NSURL fileURLWithPath:p]];
    AVPlayerViewController *vc = [[AVPlayerViewController alloc] init];
    vc.player = player;
    [self presentViewController:vc animated:YES completion:^{ [player play]; }];
}

- (void)renameFile:(NSString *)f {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:@"重命名"
                                                              message:nil
                                                       preferredStyle:UIAlertControllerStyleAlert];
    NSString *ext = [f pathExtension];
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = [f stringByDeletingPathExtension];
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
        NSString *base = a.textFields.firstObject.text;
        base = [base stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!base.length) return;
        if ([base containsString:@"/"]) base = [base stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
        NSString *newName = ext.length ? [base stringByAppendingPathExtension:ext] : base;
        if ([newName isEqualToString:f]) return;
        NSError *err = nil;
        NSString *src = [DIV_DIR stringByAppendingPathComponent:f];
        NSString *dst = [DIV_DIR stringByAppendingPathComponent:newName];
        if ([[NSFileManager defaultManager] moveItemAtPath:src toPath:dst error:&err]) {
            NSString *cur = DIVPrefStr(@"videoFile");
            if ([cur isEqualToString:f]) DIVPrefSet(@"videoFile", newName);
            DIVPost();
            _specifiers = nil;
            [self reloadSpecifiers];
        } else {
            [self alert:[NSString stringWithFormat:@"改名失败：%@", err.localizedDescription ?: @"未知错误"]];
        }
    }]];
    [self presentViewController:a animated:YES completion:nil];
}

- (void)deleteFile:(NSString *)f {
    NSString *p = [DIV_DIR stringByAppendingPathComponent:f];
    [[NSFileManager defaultManager] removeItemAtPath:p error:nil];
    NSString *curFile = DIVPrefStr(@"videoFile") ?: @"";
    if ([curFile isEqualToString:f]) DIVPrefClear(@"videoFile");
    DIVPost();
    _specifiers = nil;
    [self reloadSpecifiers];
}

- (void)alert:(NSString *)msg {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:nil message:msg
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

#pragma mark 导入

- (void)importVideo {
    [[NSFileManager defaultManager] createDirectoryAtPath:DIV_DIR withIntermediateDirectories:YES
                                                           attributes:nil error:nil];

    NSMutableArray *types = [NSMutableArray array];
    Class UTTypeCls = NSClassFromString(@"UTType");
    if (UTTypeCls) {
        for (NSString *ident in @[@"public.mpeg-4", @"com.apple.quicktime-movie", @"public.movie"]) {
            id t = nil;
            @try { t = ((id (*)(id, SEL, id))objc_msgSend)(UTTypeCls, @selector(typeWithIdentifier:), ident); } @catch (...) {}
            if (t) [types addObject:t];
        }
    }
    UIDocumentPickerViewController *d = nil;
    if (types.count && [UIDocumentPickerViewController instancesRespondToSelector:@selector(initForOpeningContentTypes:asCopy:)]) {
        d = ((id (*)(id, SEL, id, BOOL))objc_msgSend)([UIDocumentPickerViewController alloc],
                                                      @selector(initForOpeningContentTypes:asCopy:), types, YES);
    } else if (types.count && [UIDocumentPickerViewController instancesRespondToSelector:@selector(initForOpeningContentTypes:)]) {
        d = ((id (*)(id, SEL, id))objc_msgSend)([UIDocumentPickerViewController alloc],
                                                @selector(initForOpeningContentTypes:), types);
    }
    if (!d) {
        [self alert:@"这个系统版本不支持从「文件」导入，请用 Filza 把视频放进 /var/mobile/Library/DIV/videos"];
        return;
    }
    d.delegate = self;
    d.allowsMultipleSelection = YES;
    [self presentViewController:d animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)c didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSInteger ok = 0;
    for (NSURL *u in urls) {
        if (!DIVIsVideo(u.lastPathComponent)) continue;
        BOOL access = [u startAccessingSecurityScopedResource];
        NSString *dst = [DIV_DIR stringByAppendingPathComponent:u.lastPathComponent];
        NSString *name = [u.lastPathComponent stringByDeletingPathExtension];
        NSString *ext = [u pathExtension];
        NSInteger n = 2;
        while ([[NSFileManager defaultManager] fileExistsAtPath:dst]) {
            dst = [DIV_DIR stringByAppendingPathComponent:
                   [NSString stringWithFormat:@"%@-%ld.%@", name, (long)n++, ext]];
        }
        NSError *err = nil;
        if ([[NSFileManager defaultManager] copyItemAtURL:u toURL:[NSURL fileURLWithPath:dst] error:&err]) ok++;
        if (access) [u stopAccessingSecurityScopedResource];
    }
    NSString *first = DIVFiles().firstObject;
    if (!DIVPrefStr(@"videoFile").length && first.length) DIVPrefSet(@"videoFile", first);
    DIVPost();
    _specifiers = nil;
    [self reloadSpecifiers];
    [self alert:ok ? [NSString stringWithFormat:@"导入了 %ld 个视频。", (long)ok] : @"没找到能用的视频文件（要 mp4 / mov）。"];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)c {}

@end

#pragma mark - 通用选项页（不用系统的 PSListItemsController，避免闪退）

@interface DIVOptionListController : PSListController
@end

@implementation DIVOptionListController

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _specifiers = nil;
    [self reloadSpecifiers];
}

- (id)specifiers {
    if (_specifiers == nil) {
        NSArray *vals = [self.specifier propertyForKey:@"values"];
        NSArray *titles = [self.specifier propertyForKey:@"titles"];
        if (![vals isKindOfClass:[NSArray class]]) vals = @[];
        if (![titles isKindOfClass:[NSArray class]]) titles = @[];
        NSString *key = [self.specifier propertyForKey:@"key"];
        id cur = key ? DIVPrefObj(key) : nil;
        if (!cur) cur = [self.specifier propertyForKey:@"default"];
        NSString *curS = [cur respondsToSelector:@selector(stringValue)] ? [cur stringValue] : [cur description];

        NSMutableArray *arr = [NSMutableArray array];
        [arr addObject:[PSSpecifier groupSpecifierWithName:@"点一下切换"]];
        for (NSUInteger i = 0; i < vals.count && i < titles.count; i++) {
            id v = vals[i];
            NSString *vs = [v respondsToSelector:@selector(stringValue)] ? [v stringValue] : [v description];
            NSString *t = titles[i];
            BOOL sel = [vs isEqualToString:(curS ?: @"")];
            NSString *title = sel ? [@"✓  " stringByAppendingString:t] : t;

            PSSpecifier *sp = [PSSpecifier preferenceSpecifierNamed:title
                                                              target:self set:nil get:nil detail:nil
                                                                cell:PSButtonCell edit:nil];
            [sp setButtonAction:@selector(pickOption:)];
            [sp setProperty:v forKey:@"divValue"];
            [arr addObject:sp];
        }
        _specifiers = arr;
    }
    return _specifiers;
}

- (void)pickOption:(PSSpecifier *)sender {
    id v = [sender propertyForKey:@"divValue"];
    NSString *key = [self.specifier propertyForKey:@"key"];
    if (!v || !key) return;
    DIVPrefSet(key, v);
    DIVPost();
    _specifiers = nil;
    [self reloadSpecifiers];
}

@end

@interface DIVLogViewController : UIViewController
@property (nonatomic, copy) NSString *logText;
@end

@implementation DIVLogViewController {
    UITextView *_tv;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"运行日志";
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    _tv = [[UITextView alloc] initWithFrame:self.view.bounds];
    _tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _tv.editable = NO;
    _tv.alwaysBounceVertical = YES;
    _tv.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    _tv.text = self.logText ?: @"";
    [self.view addSubview:_tv];
    self.navigationItem.rightBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"复制全部"
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(copyAll)];
    self.navigationItem.leftBarButtonItem =
        [[UIBarButtonItem alloc] initWithTitle:@"关闭"
                                         style:UIBarButtonItemStylePlain
                                        target:self
                                        action:@selector(closeMe)];
}
- (void)copyAll {
    [UIPasteboard generalPasteboard].string = _tv.text ?: @"";
    self.title = @"已复制";
}
- (void)closeMe { [self dismissViewControllerAnimated:YES completion:nil]; }
@end
