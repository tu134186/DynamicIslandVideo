#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <AVFoundation/AVFoundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <stdarg.h>

#define DIV_VER "1.0.11"
#define DIV_PREF  "com.minis.div"
#define DIV_PROBE "com.minis.divprobe"
#define DIV_NOTIFY "com.minis.div.changed"
#define DIV_TAG 0x444956
#define DIV_DIR "/var/mobile/Library/DIV/videos"

#pragma mark - 日志（写到探针偏好域，方便排障）

static NSMutableString *gLog = nil;
static NSMutableSet *gSeen = nil;

static NSString *DIVLogPath(void) { return @"/var/mobile/Library/DIV/div.log"; }

// SpringBoard 有沙盒：普通文件路径会被拒，偏好域是放行的（KZSA 已验证）
static void DIVFlush(void) {
    if (!gLog) return;
    NSString *dump = [[gLog copy] length] > 40000 ? [[gLog copy] substringFromIndex:[gLog length] - 40000] : [gLog copy];
    CFPreferencesSetAppValue(CFSTR("dump"), (__bridge CFStringRef)dump, CFSTR(DIV_PROBE));
    CFPreferencesSetAppValue(CFSTR("ver"), (__bridge CFStringRef)[NSString stringWithUTF8String:DIV_VER], CFSTR(DIV_PROBE));
    CFPreferencesAppSynchronize(CFSTR(DIV_PROBE));

    // 顺手也写一份文件（沙盒拦了就拦了，不影响上面那条）
    @try {
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:@"/var/mobile/Library/DIV" withIntermediateDirectories:YES attributes:nil error:nil];
        [dump writeToFile:DIVLogPath() atomically:YES encoding:NSUTF8StringEncoding error:nil];
    } @catch (...) {}
}

static void DIVLog(NSString *fmt, ...) {
    if (!gLog) gLog = [NSMutableString string];
    va_list ap; va_start(ap, fmt);
    NSString *body = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (gLog.length < 60000) [gLog appendFormat:@"%@\n", body];
    static double lastFlush = 0;
    double now = CACurrentMediaTime();
    if (now - lastFlush < 1.0) return;      // 每秒最多落盘一次
    lastFlush = now;
    DIVFlush();
}
static void DIVOnce(NSString *key, NSString *msg) {
    if (!gSeen) gSeen = [NSMutableSet set];
    if ([gSeen containsObject:key]) return;
    [gSeen addObject:key];
    if (msg.length) DIVLog(@"%@", msg);
}

#pragma mark - 偏好读取

static id DIVPrefRaw(NSString *key) {
    CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key, CFSTR(DIV_PREF));
    return v ? (__bridge_transfer id)v : nil;
}
static double DIVPrefNum(NSString *key, double dflt) {
    id v = DIVPrefRaw(key);
    if ([v isKindOfClass:[NSNumber class]]) return [v doubleValue];
    if ([v isKindOfClass:[NSString class]]) return [(NSString *)v doubleValue];
    return dflt;
}
static BOOL DIVPrefBool(NSString *key, BOOL dflt) {
    id v = DIVPrefRaw(key);
    if ([v isKindOfClass:[NSNumber class]]) return [v boolValue];
    if ([v isKindOfClass:[NSString class]]) return [(NSString *)v boolValue];
    return dflt;
}
static NSString *DIVPrefStr(NSString *key) {
    id v = DIVPrefRaw(key);
    return [v isKindOfClass:[NSString class]] ? v : nil;
}

#pragma mark - 视频文件

static BOOL DIVIsVideoName(NSString *n) {
    NSString *l = n.lowercaseString;
    return [l hasSuffix:@".mp4"] || [l hasSuffix:@".mov"] || [l hasSuffix:@".m4v"] || [l hasSuffix:@".3gp"];
}

static NSArray<NSString *> *DIVVideoNames(void) {
    NSArray *fs = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:@DIV_DIR error:nil];
    if (![fs isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *n in fs) if (DIVIsVideoName(n)) [out addObject:n];
    return [out sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
}

// 目录扫描有开销，缓存 3 秒
static NSString *DIVCurrentVideoPath(void) {
    static NSString *cached = nil;
    static double cachedAt = 0;
    double now = CACurrentMediaTime();
    if (cached && (now - cachedAt) < 3.0 && [[NSFileManager defaultManager] fileExistsAtPath:cached]) return cached;

    NSString *f = DIVPrefStr(@"videoFile");
    NSString *p = nil;
    if (f.length) {
        NSString *cand = [@DIV_DIR stringByAppendingPathComponent:f];
        if ([[NSFileManager defaultManager] fileExistsAtPath:cand]) p = cand;
    }
    if (!p) {
        NSString *first = DIVVideoNames().firstObject;
        if (first.length) p = [@DIV_DIR stringByAppendingPathComponent:first];
    }
    cached = p;
    cachedAt = now;
    return p;
}

#pragma mark - 录屏判定

static BOOL DIVCaptured(void) {
    @try {
        for (UIScreen *s in [UIScreen screens]) if (s.isCaptured) return YES;
    } @catch (...) {}
    return NO;
}

#pragma mark - 视频视图

@interface DIVVideoView : UIView
@property (nonatomic, strong) AVPlayer *player;
@property (nonatomic, strong) AVPlayerLayer *pl;
@property (nonatomic, strong) UIView *dim;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, strong) id endObs;
@property (nonatomic) BOOL holeMode;
@property (nonatomic) CGFloat holeW;
@property (nonatomic) CGFloat holeCenterX;
@end

@implementation DIVVideoView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.tag = DIV_TAG;
        self.userInteractionEnabled = NO;
        self.clipsToBounds = YES;
        self.backgroundColor = [UIColor blackColor];
        self.layer.cornerCurve = kCACornerCurveContinuous;

        _pl = [AVPlayerLayer layer];
        _pl.videoGravity = AVLayerVideoGravityResizeAspectFill;
        _pl.backgroundColor = [UIColor blackColor].CGColor;
        _pl.masksToBounds = YES;
        [self.layer addSublayer:_pl];

        _dim = [[UIView alloc] initWithFrame:self.bounds];
        _dim.userInteractionEnabled = NO;
        _dim.backgroundColor = [UIColor blackColor];
        _dim.alpha = 0.0;
        _dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:_dim];
    }
    return self;
}

- (void)divLoad:(NSString *)path {
    if (path.length == 0) {
        DIVOnce(@"no-video", @"[video] 没有可用视频文件");
        return;
    }
    if ([path isEqualToString:_path] && _player) return;
    [self divStop];

    _path = [path copy];
    AVPlayerItem *item = [AVPlayerItem playerItemWithURL:[NSURL fileURLWithPath:path]];
    if (!item) { DIVLog(@"[video] item 创建失败 %@", path); return; }

    AVPlayer *p = [AVPlayer playerWithPlayerItem:item];
    p.muted = YES;
    p.volume = 0.0f;
    p.actionAtItemEnd = AVPlayerActionAtItemEndNone;
    if (@available(iOS 10.0, *)) p.automaticallyWaitsToMinimizeStalling = NO;
    _player = p;
    _pl.player = p;

    __weak typeof(self) weakSelf = self;
    _endObs = [[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerItemDidPlayToEndTimeNotification
                                                               object:item
                                                                queue:[NSOperationQueue mainQueue]
                                                           usingBlock:^(NSNotification *note) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s.player) return;
        [s.player seekToTime:kCMTimeZero toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
        [s.player play];
    }];
    [p play];
    DIVOnce([NSString stringWithFormat:@"play-%@", path.lastPathComponent],
            [NSString stringWithFormat:@"[video] 播放 %@", path.lastPathComponent]);
}

- (void)divSetHole:(BOOL)on width:(CGFloat)w centerX:(CGFloat)cx {
    if (on == _holeMode && fabs(w - _holeW) < 0.5 && fabs(cx - _holeCenterX) < 0.5) return;
    _holeMode = on;
    _holeW = w;
    _holeCenterX = cx;
    [self setNeedsLayout];
}

- (void)divStop {
    if (_endObs) {
        [[NSNotificationCenter defaultCenter] removeObserver:_endObs];
        _endObs = nil;
    }
    if (_player) {
        [_player pause];
        _pl.player = nil;
        _player = nil;
    }
    _path = nil;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect b = self.bounds;
    if (b.size.width < 2 || b.size.height < 2) return;

    double z = DIVPrefNum(@"zoom", 1.0);
    if (z < 0.6) z = 0.6;
    if (z > 2.0) z = 2.0;

    double cf = DIVPrefNum(@"corner", 1.0);
    if (cf < 0.0) cf = 0.0;
    if (cf > 1.0) cf = 1.0;

    double dimA = DIVPrefNum(@"dim", 0.0);
    if (dimA < 0.0) dimA = 0.0;
    if (dimA > 0.85) dimA = 0.85;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGFloat w = b.size.width * z, h = b.size.height * z;
    _pl.frame = CGRectMake((b.size.width - w) / 2.0, (b.size.height - h) / 2.0, w, h);

    if (_holeMode && b.size.width > 80) {
        // 绕过硬件挖孔：视频整幅绘制，只在挖孔左右两块显示，中间那条带留空
        CGFloat gap = _holeW > 4 ? _holeW : 38.0;
        if (gap > b.size.width - 30) gap = b.size.width - 30;
        CGFloat cx = _holeCenterX;
        if (cx <= 4 || cx >= b.size.width - 4) cx = b.size.width / 2.0;
        CGFloat leftEdge = MAX(0.0, cx - gap / 2.0);
        CGFloat rightEdge = MIN(b.size.width, cx + gap / 2.0);
        CGFloat hgt = b.size.height;

        UIBezierPath *path = [UIBezierPath bezierPath];
        if (leftEdge > 2) {
            CGFloat rrL = MIN(hgt / 2.0, leftEdge / 2.0);
            [path appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, leftEdge, hgt)
                                                   byRoundingCorners:UIRectCornerTopLeft | UIRectCornerBottomLeft
                                                         cornerRadii:CGSizeMake(rrL, rrL)]];
        }
        if (b.size.width - rightEdge > 2) {
            CGFloat rrR = MIN(hgt / 2.0, (b.size.width - rightEdge) / 2.0);
            [path appendPath:[UIBezierPath bezierPathWithRoundedRect:
                              CGRectMake(rightEdge, 0, b.size.width - rightEdge, hgt)
                                                   byRoundingCorners:UIRectCornerTopRight | UIRectCornerBottomRight
                                                         cornerRadii:CGSizeMake(rrR, rrR)]];
        }
        CAShapeLayer *maskLayer = [CAShapeLayer layer];
        maskLayer.path = path.CGPath;
        maskLayer.fillColor = [UIColor whiteColor].CGColor;
        self.layer.mask = maskLayer;
        self.layer.cornerRadius = 0.0;
        _pl.cornerRadius = 0.0;
    } else {
        if (self.layer.mask) self.layer.mask = nil;
        _pl.cornerRadius = MIN(b.size.width, b.size.height) / 2.0 * cf;
        self.layer.cornerRadius = MIN(b.size.width, b.size.height) / 2.0 * cf;
    }
    [CATransaction commit];

    _dim.alpha = dimA;
    [self bringSubviewToFront:_dim];
}

- (void)dealloc { [self divStop]; }

@end

#pragma mark - 找岛

static NSArray<UIWindow *> *DIVWindows(void) {
    NSMutableArray *out = [NSMutableArray array];
    @try {
        for (UIScene *sc in [[UIApplication sharedApplication] connectedScenes]) {
            if ([sc isKindOfClass:[UIWindowScene class]]) {
                [out addObjectsFromArray:((UIWindowScene *)sc).windows];
            }
        }
    } @catch (...) {}
    return out;
}

static BOOL DIVIsPillClass(NSString *cn) {
    if ([cn rangeOfString:@"SBSystemApertureContainerView"].location == NSNotFound) return NO;
    if ([cn rangeOfString:@"ContentView"].location != NSNotFound) return NO;
    return YES;
}

// 扫全窗口找所有药丸容器，去掉互相嵌套的（只留最外层 = 整个岛的形状）
static NSArray<UIView *> *DIVPills(void) {
    NSMutableArray *all = [NSMutableArray array];
    NSMutableArray *stack = [NSMutableArray array];
    for (UIWindow *w in DIVWindows()) [stack addObject:w];

    NSInteger guard = 0;
    while (stack.count && guard++ < 8000) {
        UIView *v = [stack lastObject];
        [stack removeLastObject];
        if (DIVIsPillClass(NSStringFromClass(v.class))) {
            if (v.window && !v.hidden && v.alpha > 0.01) [all addObject:v];
        }
        for (UIView *sub in v.subviews) [stack addObject:sub];
    }

    NSMutableArray *out = [NSMutableArray array];
    for (UIView *v in all) {
        BOOL nested = NO;
        for (UIView *o in all) {
            if (o == v) continue;
            if ([v isDescendantOfView:o]) { nested = YES; break; }
        }
        if (!nested) [out addObject:v];
    }
    return out;
}

static UIView *DIVBestPill(NSArray<UIView *> *pills, NSInteger mode) {
    UIView *best = nil;
    CGFloat bestArea = -1;
    for (UIView *p in pills) {
        CGRect b = p.bounds;
        CGFloat w = b.size.width, h = b.size.height;
        if (w < 18 || h < 10) continue;
        if (mode == 2) {
            if (w > 70) continue;              // 小圆岛：接近圆形
        } else if (mode == 1) {
            if (w < 190) continue;             // 展开态：长条
        }
        CGFloat area = w * h;
        if (area > bestArea) { bestArea = area; best = p; }
    }
    return best;
}

static NSString *DIVNeighbors(UIView *v, NSInteger depth) {
    NSMutableString *s = [NSMutableString string];
    UIView *cur = v;
    NSInteger i = 0;
    while (cur && i++ < depth) {
        UIView *p = cur.superview;
        if (!p) break;
        [s appendFormat:@"\n[L%ld] 父=%@ %.0fx%.0f 子视图%lu个",
         (long)i, NSStringFromClass(p.class),
         CGRectGetWidth(p.bounds), CGRectGetHeight(p.bounds), (unsigned long)p.subviews.count];
        for (UIView *sib in p.subviews) {
            [s appendFormat:@"\n  %@ %@ %.0fx%.0f a=%.2f",
             (sib == cur ? @">>" : @"  "), NSStringFromClass(sib.class),
             CGRectGetWidth(sib.bounds), CGRectGetHeight(sib.bounds), sib.alpha];
        }
        cur = p;
    }
    return s;
}

static NSString *DIVParentChain(UIView *v) {
    NSMutableString *s = [NSMutableString string];
    UIView *cur = v.superview;
    NSInteger i = 0;
    while (cur && i++ < 8) {
        [s appendFormat:@"\n  ^ %@ %.0fx%.0f", NSStringFromClass(cur.class),
         CGRectGetWidth(cur.bounds), CGRectGetHeight(cur.bounds)];
        cur = cur.superview;
    }
    return s;
}

// 命中的容器可能只是岛的「左槽」；往上找到真正的岛容器（类名仍带 SystemAperture、宽度不超过屏宽）
static UIView *DIVWidenToIsland(UIView *v) {
    if (!v) return nil;
    UIView *best = v;
    UIView *cur = v;
    CGFloat maxW = v.window ? CGRectGetWidth(v.window.bounds) * 0.95 : 4000.0;
    NSInteger i = 0;
    while (cur.superview && i++ < 10) {
        UIView *p = cur.superview;
        NSString *cn = NSStringFromClass(p.class);
        if ([cn rangeOfString:@"SystemAperture"].location == NSNotFound) break;
        CGFloat w = CGRectGetWidth(p.bounds);
        if (w > 0 && w < maxW && w >= CGRectGetWidth(best.bounds)) best = p;
        cur = p;
    }
    return best;
}

static void DIVDumpWalk(UIView *v, NSInteger d, NSInteger maxD, NSMutableString *out) {
    if (!v || d > maxD) return;
    NSMutableString *ind = [NSMutableString string];
    for (NSInteger i = 0; i < d; i++) [ind appendString:@"  "];
    CGFloat r = 0, g = 0, b = 0, a = 0;
    UIColor *c = v.backgroundColor;
    NSString *col = @"-";
    if (c && [c getRed:&r green:&g blue:&b alpha:&a]) {
        col = [NSString stringWithFormat:@"%.2f,%.2f,%.2f,%.2f", r, g, b, a];
    }
    [out appendFormat:@"\n%@%@ %.0fx%.0f a=%.2f hid=%d bg=%@",
     ind, NSStringFromClass(v.class), CGRectGetWidth(v.frame), CGRectGetHeight(v.frame),
     v.alpha, (int)v.hidden, col];
    for (UIView *sub in v.subviews) DIVDumpWalk(sub, d + 1, maxD, out);
}

static NSString *DIVDumpTree(UIView *root, NSInteger maxDepth) {
    NSMutableString *s = [NSMutableString string];
    DIVDumpWalk(root, 0, maxDepth, s);
    return s;
}

#pragma mark - 挂载 / 摘除

static NSMapTable *gMap = nil;   // pill(弱) -> DIVVideoView(强)

static void DIVEnsureMap(void) {
    if (!gMap) gMap = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
                                            valueOptions:NSPointerFunctionsStrongMemory];
}

static UIView *DIVFindBackdrop(UIView *pill) {
    UIView *best = nil;
    CGFloat bestArea = 0;
    CGRect pb = pill.bounds;
    if (pb.size.width < 4 || pb.size.height < 4) return nil;
    for (UIView *s in pill.subviews) {
        if (s.tag == DIV_TAG) continue;
        NSString *cn = NSStringFromClass(s.class);
        if ([cn rangeOfString:@"ContentView"].location != NSNotFound) continue;
        CGFloat w = s.frame.size.width, h = s.frame.size.height;
        if (w < pb.size.width * 0.5 || h < pb.size.height * 0.5) continue;
        CGFloat area = w * h;
        if (area > bestArea) { bestArea = area; best = s; }
    }
    return best;
}

// 真正画黑底的是「内容视图的父层」：它下面有黑色底、上面是系统图标
static UIView *DIVFindContentHost(UIView *pill) {
    NSMutableArray *stack = [NSMutableArray arrayWithObject:pill];
    NSInteger guard = 0;
    while (stack.count && guard++ < 400) {
        UIView *v = [stack lastObject];
        [stack removeLastObject];
        NSString *cn = NSStringFromClass(v.class);
        if ([cn rangeOfString:@"ContentView"].location != NSNotFound && v.superview && v.superview != pill) {
            return v.superview;
        }
        for (UIView *s in v.subviews) [stack addObject:s];
    }
    return nil;
}

static void DIVHideCurtains(UIView *host);

static void DIVAttach(UIView *pill) {
    if (!pill) return;
    DIVEnsureMap();

    NSInteger layerMode = (NSInteger)DIVPrefNum(@"layer", 3.0);
    static BOOL migrated = NO;
    if (!migrated && layerMode == 2) {
        layerMode = 3;              // 2 是旧默认值，自动升到「覆盖整岛」
        migrated = YES;
        CFPreferencesSetAppValue(CFSTR("layer"), (__bridge CFPropertyListRef)@(3), CFSTR(DIV_PREF));
        CFPreferencesAppSynchronize(CFSTR(DIV_PREF));
        DIVLog(@"[migrate] layer 2 -> 3（覆盖整岛）");
    }
    UIView *host = pill;
    UIView *backdrop = nil;
    NSInteger insertIndex = 0;
    if (layerMode == 3) {
        UIView *par = pill.superview;
        if (par) host = par;
    } else if (layerMode == 2) {
        UIView *contentHost = DIVFindContentHost(pill);
        if (contentHost && contentHost.bounds.size.width > 20 && contentHost.bounds.size.height > 12) {
            host = contentHost;      // 插到内容层最底下：黑底之上、图标之下
        } else {
            backdrop = DIVFindBackdrop(pill);
            if (backdrop) {
                NSInteger bi = (NSInteger)[pill.subviews indexOfObject:backdrop];
                if (bi >= 0) insertIndex = bi + 1;
            }
        }
    }

    DIVVideoView *v = [gMap objectForKey:pill];
    if (!v) {
        v = [[DIVVideoView alloc] initWithFrame:host.bounds];
        if (layerMode == 1) {
            [pill addSubview:v];
            host = pill;
        } else if (layerMode == 3) {
            [host addSubview:v];
        } else {
            [host insertSubview:v atIndex:insertIndex];
        }
        [gMap setObject:v forKey:pill];
        DIVOnce([NSString stringWithFormat:@"attach-%p", pill],
                [NSString stringWithFormat:@"[attach] layer=%ld host=%@ %.0fx%.0f in %@ %.0fx%.0f 子视图%@",
                 (long)layerMode, NSStringFromClass(host.class),
                 CGRectGetWidth(host.bounds), CGRectGetHeight(host.bounds),
                 NSStringFromClass(pill.class),
                 CGRectGetWidth(pill.bounds), CGRectGetHeight(pill.bounds),
                 [NSString stringWithFormat:@"%@%@", DIVDumpTree(pill, 4), DIVParentChain(pill)]]);
    } else if (v.superview != host) {
        [v removeFromSuperview];
        [host insertSubview:v atIndex:(layerMode >= 1 ? host.subviews.count : insertIndex)];
        DIVOnce([NSString stringWithFormat:@"move-%p", pill],
                [NSString stringWithFormat:@"[relayer] 视频挪到 %@", NSStringFromClass(host.class)]);
    }

    CGRect vr = host.bounds;
    if (layerMode == 3 && host != pill) {
        vr = [pill convertRect:pill.bounds toView:host];
    }

    // 画面外扩：比硬件岛画得更大（系统不裁剪祖先，KZSA 已验证）
    CGFloat padX = DIVPrefNum(@"padX", 24.0);
    CGFloat padY = DIVPrefNum(@"padY", 8.0);
    if (padX < 0) padX = 0; if (padX > 80) padX = 80;
    if (padY < 0) padY = 0; if (padY > 40) padY = 40;
    if (padX > 0 || padY > 0) vr = CGRectInset(vr, -padX, -padY);

    CGFloat screenW = host.window ? host.window.bounds.size.width : vr.size.width;
    CGPoint po = host.window ? [host convertPoint:CGPointZero toView:host.window] : CGPointZero;
    CGFloat centerInViewX = screenW / 2.0 - po.x - vr.origin.x;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    v.hidden = NO;
    if (layerMode != 3 || CGRectIsEmpty(v.frame)) {
        v.frame = vr;          // 模式 3 交给 CADisplayLink 逐帧跟，避免两套坐标打架
    }
    [CATransaction commit];

    static UIView *lastLoggedHost = nil;
    if (lastLoggedHost != host) {
        lastLoggedHost = host;
        NSMutableString *tree = [NSMutableString string];
        [tree appendFormat:@"host=%@ %.0fx%.0f", NSStringFromClass(host.class),
         CGRectGetWidth(host.bounds), CGRectGetHeight(host.bounds)];
        [tree appendString:DIVDumpTree(pill, 6)];
        [tree appendString:DIVNeighbors(pill, 4)];
        CFPreferencesSetAppValue(CFSTR("tree"), (__bridge CFStringRef)[tree copy], CFSTR(DIV_PROBE));
        CFPreferencesAppSynchronize(CFSTR(DIV_PROBE));
    }

    if (layerMode == 3 && host == v.superview && host.subviews.lastObject != v) {
        [host bringSubviewToFront:v];
    }

    DIVHideCurtains(pill);

    BOOL hole = (DIVPrefNum(@"canvas", 1.0) >= 1.0) && CGRectGetWidth(vr) > 90;
    [v divSetHole:hole width:(CGFloat)DIVPrefNum(@"holeW", 30.0) centerX:centerInViewX];
    [v setNeedsLayout];
    [v divLoad:DIVCurrentVideoPath()];
}

// 系统黑幕（苹果叫 Magicians Curtain）是它把岛画黑的，把它藏掉视频才露得出来
static NSMapTable *gCurtains = nil;

static void DIVHideCurtains(UIView *host) {
    if (!DIVPrefBool(@"hideCurtain", YES)) return;
    if (!gCurtains) gCurtains = [NSMapTable weakToStrongObjectsMapTable];
    NSMutableArray *stack = [NSMutableArray arrayWithObject:host];
    NSInteger guard = 0;
    while (stack.count && guard++ < 300) {
        UIView *v = [stack lastObject];
        [stack removeLastObject];
        NSString *cn = NSStringFromClass(v.class);
        BOOL isCurtain = ([cn rangeOfString:@"Curtain"].location != NSNotFound) ||
                         ([cn rangeOfString:@"GainMap"].location != NSNotFound);
        if (isCurtain) {
            if (![gCurtains objectForKey:v]) {
                [gCurtains setObject:@(v.alpha) forKey:v];
                DIVOnce([NSString stringWithFormat:@"curtain-%p", v],
                        [NSString stringWithFormat:@"[curtain] %@ %.0fx%.0f alpha=%.2f -> 隐藏",
                         cn, CGRectGetWidth(v.frame), CGRectGetHeight(v.frame), v.alpha]);
            }
            v.alpha = 0.0;
        }
        for (UIView *sub in v.subviews) [stack addObject:sub];
    }
}

static void DIVRestoreCurtains(void) {
    if (!gCurtains) return;
    for (id k in [[gCurtains keyEnumerator] allObjects]) {
        UIView *v = k;
        NSNumber *saved = [gCurtains objectForKey:k];
        if (v && saved) v.alpha = saved.doubleValue;
    }
    [gCurtains removeAllObjects];
}

// 岛变形是 CA 动画，模型值不变、只有 presentationLayer 在动；
// 每帧读 presentation 才能跟上 60fps，不然就是 0.2 秒跳一格
static void DIVFollowTick(void) {
    if (!gMap) return;
    for (id key in [[gMap keyEnumerator] allObjects]) {
        UIView *pill = (UIView *)key;
        DIVVideoView *v = [gMap objectForKey:key];
        if (!v || !pill) continue;
        if (v.superview == nil || v.superview != pill.superview) continue;

        CALayer *pl = (CALayer *)pill.layer.presentationLayer;
        if (!pl) pl = pill.layer;
        CGRect b = pl.bounds;
        CGPoint pos = pl.position;
        CGRect f = CGRectMake(pos.x - b.size.width * pl.anchorPoint.x,
                              pos.y - b.size.height * pl.anchorPoint.y,
                              b.size.width, b.size.height);
        // 变形有时带缩放，按 transform 的缩放量补一下
        CATransform3D tf = pl.transform;
        CGFloat sx = sqrt(tf.m11 * tf.m11 + tf.m12 * tf.m12);
        CGFloat sy = sqrt(tf.m21 * tf.m21 + tf.m22 * tf.m22);
        if (sx > 0.01 && sy > 0.01 && (fabs(sx - 1.0) > 0.01 || fabs(sy - 1.0) > 0.01)) {
            f.size.width *= sx;
            f.size.height *= sy;
            f.origin.x = pos.x - f.size.width * pl.anchorPoint.x;
            f.origin.y = pos.y - f.size.height * pl.anchorPoint.y;
        }

        if (f.size.width < 8 || f.size.height < 6) continue;

        CGFloat padX = DIVPrefNum(@"padX", 24.0);
        CGFloat padY = DIVPrefNum(@"padY", 8.0);
        if (padX < 0) padX = 0;
        if (padY < 0) padY = 0;
        f = CGRectInset(f, -padX, -padY);

        if (CGRectEqualToRect(v.frame, f)) continue;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        v.frame = f;
        [CATransaction commit];
        [v setNeedsLayout];
    }
}

@interface DIVDisplayLinkProxy : NSObject
- (void)step:(CADisplayLink *)link;
@end

@implementation DIVDisplayLinkProxy
- (void)step:(CADisplayLink *)link {
    @try { DIVFollowTick(); } @catch (...) {}
}
@end

static DIVDisplayLinkProxy *gLinkProxy = nil;
static CADisplayLink *gLink = nil;

static void DIVDetachAll(void) {
    DIVRestoreCurtains();
    if (!gMap) return;
    for (id key in [[gMap keyEnumerator] allObjects]) {
        DIVVideoView *v = [gMap objectForKey:key];
        [v divStop];
        [v removeFromSuperview];
    }
    [gMap removeAllObjects];
}

// 递归扫全窗口清掉残留（父视图重建时 gMap 可能已失联）
static void DIVSweep(UIView *v, NSInteger depth, NSMutableSet *keep) {
    if (!v || depth > 26) return;
    for (UIView *s in [v.subviews copy]) {
        if (s.tag == DIV_TAG && ![keep containsObject:s]) {
            [(DIVVideoView *)s divStop];
            [s removeFromSuperview];
            continue;
        }
        DIVSweep(s, depth + 1, keep);
    }
}

static void DIVSweepStrays(void) {
    NSMutableSet *keep = [NSMutableSet set];
    if (gMap) for (id k in [[gMap keyEnumerator] allObjects]) {
        id v = [gMap objectForKey:k];
        if (v) [keep addObject:v];
    }
    for (UIWindow *w in DIVWindows()) DIVSweep(w, 0, keep);
}

#pragma mark - Tick

static BOOL gWasActive = NO;

static void DIVTick(void) {
    static double lastBeat = 0;
    double nowBeat = CACurrentMediaTime();
    if (nowBeat - lastBeat > 2.0) {
        lastBeat = nowBeat;
        NSDateFormatter *df = [[NSDateFormatter alloc] init];
        df.dateFormat = @"HH:mm:ss";
        NSString *stamp = [df stringFromDate:[NSDate date]];
        CFPreferencesSetAppValue(CFSTR("beat"), (__bridge CFStringRef)stamp, CFSTR(DIV_PROBE));
        CFPreferencesSetAppValue(CFSTR("ver"), (__bridge CFStringRef)[NSString stringWithUTF8String:DIV_VER], CFSTR(DIV_PROBE));
        CFPreferencesAppSynchronize(CFSTR(DIV_PROBE));
    }

    BOOL on = DIVPrefBool(@"enabled", YES);
    if (!on) {
        if (gWasActive || (gMap && gMap.count)) {
            DIVDetachAll();
            DIVSweepStrays();
            gWasActive = NO;
            DIVLog(@"[switch] 已关闭，视频已移除");
        }
        return;
    }

    NSInteger trigger = (NSInteger)DIVPrefNum(@"trigger", 0.0);
    if (trigger == 1 && !DIVCaptured()) {
        if (gWasActive) {
            DIVDetachAll();
            DIVSweepStrays();
            gWasActive = NO;
            DIVLog(@"[state] 不在录屏，已移除视频");
        }
        return;
    }

    NSInteger mode = (NSInteger)DIVPrefNum(@"mode", 0.0);
    NSArray<UIView *> *pills = DIVPills();
    UIView *best = DIVBestPill(pills, mode);
    if (best) best = DIVWidenToIsland(best);

    if (!best) {
        if (gWasActive) {
            DIVDetachAll();
            DIVSweepStrays();
            gWasActive = NO;
            DIVLog(@"[state] 没找到匹配的岛（mode=%ld 共 %lu 个容器）", (long)mode, (unsigned long)pills.count);
        }
        return;
    }

    if (!gWasActive) {
        gWasActive = YES;
        DIVLog(@"[state] 找到岛 mode=%ld %.0fx%.0f",
               (long)mode, CGRectGetWidth(best.bounds), CGRectGetHeight(best.bounds));
    }

    DIVAttach(best);
    DIVSweepStrays();
}

#pragma mark - 设置变更

static void DIVReapply(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        gSeen = nil;
        if (!DIVPrefBool(@"enabled", YES)) {
            DIVDetachAll();
            DIVSweepStrays();
            return;
        }
        @try { DIVTick(); } @catch (...) {}
        DIVLog(@"[apply] mode=%ld zoom=%.2f corner=%.2f dim=%.2f trigger=%ld layer=%ld",
               (long)DIVPrefNum(@"mode", 0), DIVPrefNum(@"zoom", 1.0), DIVPrefNum(@"corner", 1.0),
               DIVPrefNum(@"dim", 0.0), (long)DIVPrefNum(@"trigger", 0), (long)DIVPrefNum(@"layer", 0));
    });
}

static void DIVNotifyCB(CFNotificationCenterRef c, void *o, CFStringRef n, const void *ob, CFDictionaryRef i) {
    DIVReapply();
}

%ctor {
    {
        Dl_info di; NSString *path = @"?";
        if (dladdr((void *)&DIVTick, &di) && di.dli_fname) path = [NSString stringWithUTF8String:di.dli_fname];
        DIVLog(@"ctor v" DIV_VER " dylib=%@", path);
        CFPreferencesSetAppValue(CFSTR("ver"), (__bridge CFStringRef)[NSString stringWithUTF8String:DIV_VER], CFSTR(DIV_PROBE));
        CFPreferencesAppSynchronize(CFSTR(DIV_PROBE));
    }
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, DIVNotifyCB,
                                    CFSTR(DIV_NOTIFY), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        static NSTimer *timer = nil;
        if (timer && timer.valid) return;
        timer = [NSTimer timerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *t) {
            @try { DIVTick(); } @catch (NSException *e) { DIVLog(@"[tick] %@", e.reason); }
        }];
        [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];

        if (!gLink) {
            gLinkProxy = [DIVDisplayLinkProxy new];
            gLink = [CADisplayLink displayLinkWithTarget:gLinkProxy selector:@selector(step:)];
            [gLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
        }
        @try { DIVTick(); } @catch (...) {}
    });
}
