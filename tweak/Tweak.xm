#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <UIKit/UIKit.h>
#import <CallKit/CallKit.h>
#import <CoreLocation/CoreLocation.h>
#import <QuartzCore/QuartzCore.h>
#import <sys/stat.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <netinet/tcp.h>
#import <arpa/inet.h>
#import <unistd.h>
#import <time.h>
#import <math.h>
#import <string.h>
#import <notify.h>
#import <objc/runtime.h>

// LaunchServices 私有接口：用于找到 App 自己的数据容器。池文件写在
// App/Documents 下，即使 App 仍有沙盒也一定能读到，不依赖 TrollStore 的
// 非沙盒权限。
@interface LSApplicationProxy : NSObject
+ (instancetype)applicationProxyForIdentifier:(NSString *)identifier;
@property(nonatomic, readonly) NSURL *dataContainerURL;
@end

// 圆屏通知桥：SpringBoard 里截获系统通知横幅与来电状态，序列化成 plist 后
// 通过 CFMessagePort 发给 MotoGPS App，由 App 走 BLE 送到圆屏。只转发文字，
// 不做任何通知内容持久化。
//
// 诊断：所有关键步骤追加写入 /var/mobile/Documents/MotoNotifyBridge.log，
// 用 Filza 打开即可确认插件是否加载、钩子是否触发、端口发送是否成功。

static void MotoNotifyLog(NSString *format, ...);

static void MotoNotifyLogMethods(Class cls, NSString *keyword) {
    if (cls == Nil) return;
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    for (unsigned int i = 0; i < count; ++i) {
        NSString *name = NSStringFromSelector(method_getName(methods[i]));
        if ([name rangeOfString:keyword options:NSCaseInsensitiveSearch].location !=
            NSNotFound) {
            MotoNotifyLog(@"method %@ %@", NSStringFromClass(cls), name);
        }
    }
    free(methods);
}

#define kMotoNotifyPort CFSTR("org.example.motogps.notifybridge")
#define kMotoNotifyLogPath "/var/mobile/Documents/MotoNotifyBridge.log"
// 事件池：CFMessagePort 跨 bootstrap namespace 常被系统限制，App 侧读不到
// SpringBoard 注册的端口。每条事件同时以「4 字节小端长度 + 二进制 plist」
// 追加到池文件，App 轮询读取后清空，作为兜底通道。
#define kMotoNotifySpoolPath "/var/mobile/Documents/MotoNotifyBridge.spool"
#define kMotoNotifyDarwinEvent "org.example.motogps.notify.spool"
#define kMotoNotifySpoolLimit (32 * 1024)

static NSArray<NSString *> *MotoNotifySpoolFilePaths(void) {
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    Class proxyClass = NSClassFromString(@"LSApplicationProxy");
    if (proxyClass != Nil) {
        LSApplicationProxy *proxy =
            [proxyClass applicationProxyForIdentifier:@"org.example.motogps"];
        NSString *container = proxy.dataContainerURL.path;
        if (container.length > 0) {
            [paths addObject:[container
                stringByAppendingPathComponent:@"Documents/MotoNotifyBridge.spool"]];
        }
    }
    // 公共路径保留双写：兼容旧版 App，也避免 LaunchServices 返回的容器与
    // TrollStore 实际数据目录不一致导致 App 永远读不到。
    if (![paths containsObject:@kMotoNotifySpoolPath]) {
        [paths addObject:@kMotoNotifySpoolPath];
    }
    return paths;
}

enum {
    MotoNoticeKindMessage = 0,
    MotoNoticeKindCallRinging = 1,
    MotoNoticeKindCallAnswered = 2,
    MotoNoticeKindCallEnded = 3,
    MotoNoticeKindClear = 4,
};

static uint32_t gMotoNoticeToken = 1;

static void MotoNotifyLog(NSString *format, ...) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      struct stat st;
      if (stat(kMotoNotifyLogPath, &st) == 0 && st.st_size > 128 * 1024) {
          remove(kMotoNotifyLogPath);
      }
    });
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSString *stamped = [NSString
        stringWithFormat:@"%@ %@\n", [NSDate date], line];
    FILE *file = fopen(kMotoNotifyLogPath, "a");
    if (file) {
        fputs(stamped.UTF8String, file);
        fclose(file);
    }
    NSLog(@"[MotoNotify] %@", line);
}

static void MotoNotifySpool(NSData *data) {
    BOOL written = NO;
    for (NSString *path in MotoNotifySpoolFilePaths()) {
        const char *filename = path.fileSystemRepresentation;
        struct stat st;
        if (stat(filename, &st) == 0 && st.st_size > kMotoNotifySpoolLimit) {
            // 超出上限（App 长时间没读）就重开，避免无限增长。
            FILE *reset = fopen(filename, "w");
            if (reset != NULL) fclose(reset);
        }
        FILE *file = fopen(filename, "a");
        if (file == NULL) {
            MotoNotifyLog(@"spool open failed path=%@", path);
            continue;
        }
        uint32_t length = (uint32_t)data.length;
        fwrite(&length, sizeof(length), 1, file);
        fwrite(data.bytes, 1, length, file);
        fclose(file);
        written = YES;
        MotoNotifyLog(@"spool written path=%@ bytes=%u", path,
                      (unsigned int)(length + 4));
    }
    if (written) {
        // Darwin 通知只负责叫 App 立即来读，事件本体仍在池文件中。
        notify_post(kMotoNotifyDarwinEvent);
    }
}

static SInt32 MotoNotifySend(int kind, NSString *app, NSString *title,
                             NSString *body, NSData *iconPNG,
                             uint32_t iconCRC) {
    static CFMessagePortRef port = NULL;
    if (port == NULL) {
        port = CFMessagePortCreateRemote(kCFAllocatorDefault, kMotoNotifyPort);
    }
    NSMutableDictionary *payload = [NSMutableDictionary dictionary];
    payload[@"kind"] = @(kind);
    payload[@"token"] = @(gMotoNoticeToken++);
    payload[@"unix"] = @((uint32_t)time(NULL));
    payload[@"app"] = app.length > 0 ? app : @"";
    payload[@"title"] = title.length > 0 ? title : @"";
    payload[@"body"] = body.length > 0 ? body : @"";
    // 图标只在变化时携带，池文件体积才可控；icon_crc 始终携带供 App 侧
    // 缓存比对。
    if (iconPNG.length > 0) {
        payload[@"icon"] = iconPNG;
        payload[@"icon_crc"] = @(iconCRC);
    }
    NSData *data = [NSPropertyListSerialization
        dataWithPropertyList:payload
                      format:NSPropertyListBinaryFormat_v1_0
                     options:0
                       error:NULL];
    if (data == nil) {
        MotoNotifyLog(@"send kind=%d plist=nil", kind);
        return -1;
    }
    // 池文件是独立兜底通道：无论 CFMessagePort 是否存在都必须先写入。
    MotoNotifySpool(data);
    if (port == NULL) {
        MotoNotifyLog(@"send kind=%d app=%@ spool=written port=missing", kind,
                      app);
        return -1;
    }
    SInt32 status = CFMessagePortSendRequest(
        port, 0, (__bridge CFDataRef)data, 0.1, 0.1, NULL, NULL);
    MotoNotifyLog(@"send kind=%d app=%@ title=%@ status=%d", kind, app, title,
                  (int)status);
    if (status != kCFMessagePortSuccess) {
        // App 未运行或重启后端口失效：释放缓存，下次事件重建。
        CFRelease(port);
        port = NULL;
    }
    return status;
}

static NSString *MotoAppDisplayName(NSString *section) {
    static NSDictionary<NSString *, NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      names = @{
          @"com.apple.MobileSMS" : @"短信",
          @"com.apple.mobilemail" : @"邮件",
          @"com.apple.mobilephone" : @"电话",
          @"com.apple.mobileslideshow" : @"照片",
          @"com.apple.reminders" : @"提醒事项",
          @"com.apple.mobilecal" : @"日历",
          @"com.apple.AppStore" : @"App Store",
          @"com.apple.MobileAddressBook" : @"通讯录",
          @"com.apple.mobiletimer" : @"时钟",
          @"com.tencent.xin" : @"微信",
          @"com.tencent.mqq" : @"QQ",
          @"com.tencent.wework" : @"企业微信",
          @"com.alipay.iphoneclient" : @"支付宝",
          @"com.taobao.taobao4iphone" : @"淘宝",
          @"com.ss.iphone.ugc.Aweme" : @"抖音",
          @"com.sina.weibo" : @"微博",
          @"com.bilibili.bilibili" : @"哔哩哔哩",
          @"com.tencent.qqmusic" : @"QQ音乐",
          @"com.netease.cloudmusic" : @"网易云音乐",
      };
    });
    NSString *name = names[section];
    if (name.length > 0) return name;
    NSString *tail = [section componentsSeparatedByString:@"."].lastObject;
    return tail.length > 0 ? tail : @"通知";
}

// ---- 通知应用图标 -----------------------------------------------------------
// SpringBoard 里取 App 图标渲染成 60x60 圆角 PNG。优先走 SBIconModel（拿到
// 的是系统真实图标），失败时回退到 App Bundle 内的原始图标文件。全程私有
// API，统一包 @try。

static UIImage *MotoIconForSection(NSString *section) {
    UIImage *icon = nil;
    @try {
        Class modelClass = NSClassFromString(@"SBIconModel");
        id model = nil;
        if (modelClass) {
            if ([modelClass respondsToSelector:@selector(sharedInstance)]) {
                model = [modelClass performSelector:@selector(sharedInstance)];
            }
            if (!model &&
                [modelClass respondsToSelector:@selector(applicationIconModel)]) {
                model = [modelClass performSelector:@selector(applicationIconModel)];
            }
        }
        if (model) {
            id sbIcon = nil;
            if ([model respondsToSelector:@selector(iconForApplicationIdentifier:)]) {
                sbIcon = [model performSelector:@selector(iconForApplicationIdentifier:)
                                     withObject:section];
            }
            if (!sbIcon && [model respondsToSelector:@selector(iconForSectionID:)]) {
                sbIcon = [model performSelector:@selector(iconForSectionID:)
                                     withObject:section];
            }
            if (sbIcon &&
                [sbIcon respondsToSelector:@selector(_applicationIconImage)]) {
                icon = [sbIcon performSelector:@selector(_applicationIconImage)];
            }
        }
        if (!icon) {
            Class proxyClass = NSClassFromString(@"LSApplicationProxy");
            if (proxyClass) {
                LSApplicationProxy *proxy =
                    [proxyClass applicationProxyForIdentifier:section];
                // iconFileURL 是私有属性，编译期不可见，走 performSelector。
                NSURL *iconURL = [proxy respondsToSelector:@selector(iconFileURL)]
                                     ? [proxy performSelector:@selector(iconFileURL)]
                                     : nil;
                if (iconURL.path.length > 0) {
                    icon = [UIImage imageWithContentsOfFile:iconURL.path];
                }
            }
        }
    } @catch (NSException *exception) {
        MotoNotifyLog(@"icon exception %@", exception);
        return nil;
    }
    return icon;
}

// 缩放成 60x60、圆角半径与 iOS 一致（22.5%）的 PNG，圆角外保持透明。
static NSData *MotoIconPNG(UIImage *icon) {
    if (!icon) return nil;
    const CGFloat side = 60.0;
    UIGraphicsImageRendererFormat *format =
        [UIGraphicsImageRendererFormat defaultFormat];
    format.opaque = NO;
    format.scale = 1.0;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)
                                               format:format];
    UIImage *result = [renderer imageWithActions:
        ^(UIGraphicsImageRendererContext *context) {
          UIBezierPath *path = [UIBezierPath
              bezierPathWithRoundedRect:CGRectMake(0, 0, side, side)
                           cornerRadius:side * 0.225];
          [path addClip];
          [icon drawInRect:CGRectMake(0, 0, side, side)];
        }];
    return UIImagePNGRepresentation(result);
}

static uint32_t MotoIconCRC(NSData *data) {
    uint32_t crc = 0xFFFFFFFFU;
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    for (NSUInteger i = 0; i < data.length; ++i) {
        crc ^= bytes[i];
        for (int bit = 0; bit < 8; ++bit) {
            crc = (crc & 1U) ? (crc >> 1) ^ 0xEDB88320U : crc >> 1;
        }
    }
    return ~crc;
}

// BBObserver 与 SBNotificationBannerDestination 两路都可能拿到同一条通知，
// 用 2 秒窗口去重，避免圆屏重复弹两次。
static NSString *gMotoLastKey = nil;
static NSTimeInterval gMotoLastAt = 0;

// 每个 App 的图标 PNG 缓存与「上次已发送」的 CRC，图标不变时不重复携带。
static NSMutableDictionary<NSString *, NSData *> *gMotoIconPNGs = nil;
static NSMutableDictionary<NSString *, NSNumber *> *gMotoIconSentCRCs = nil;

static void MotoNotifyEmitMessage(NSString *section, NSString *title,
                                  NSString *body, NSString *source) {
    if (section.length == 0) {
        MotoNotifyLog(@"skip src=%@ empty section", source);
        return;
    }
    if ([section isEqualToString:@"com.apple.springboard"]) return;
    if (title.length == 0 && body.length == 0) {
        MotoNotifyLog(@"skip src=%@ section=%@ empty text", source, section);
        return;
    }
    NSString *key = [NSString stringWithFormat:@"%@|%@|%@", section, title, body];
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (gMotoLastKey != nil && [gMotoLastKey isEqualToString:key] &&
        now - gMotoLastAt < 2.0) {
        MotoNotifyLog(@"dedupe src=%@ section=%@", source, section);
        return;
    }
    gMotoLastKey = key;
    gMotoLastAt = now;
    NSData *iconPNG = nil;
    uint32_t iconCRC = 0;
    static dispatch_once_t iconOnce;
    dispatch_once(&iconOnce, ^{
      gMotoIconPNGs = [NSMutableDictionary dictionary];
      gMotoIconSentCRCs = [NSMutableDictionary dictionary];
    });
    if (gMotoIconPNGs[section] == nil) {
        NSData *rendered = MotoIconPNG(MotoIconForSection(section));
        if (rendered.length > 0) gMotoIconPNGs[section] = rendered;
    }
    iconPNG = gMotoIconPNGs[section];
    if (iconPNG.length > 0) {
        iconCRC = MotoIconCRC(iconPNG);
        NSNumber *sent = gMotoIconSentCRCs[section];
        if (sent != nil && sent.unsignedIntValue == iconCRC) {
            // 图标没变：只带 CRC 让 App 侧命中缓存。
            iconPNG = nil;
        } else {
            gMotoIconSentCRCs[section] = @(iconCRC);
        }
    }
    MotoNotifyLog(@"emit src=%@ section=%@ titleLen=%lu bodyLen=%lu icon=%u",
                  source, section, (unsigned long)title.length,
                  (unsigned long)body.length,
                  (unsigned int)(iconPNG ? iconPNG.length : 0));
    MotoNotifySend(MotoNoticeKindMessage, MotoAppDisplayName(section), title,
                   body, iconPNG, iconCRC);
}

// 只声明用到的字段，避免依赖完整的 BulletinBoard 私有头。
@interface BBBulletin : NSObject
- (NSString *)sectionID;
- (NSString *)title;
- (NSString *)message;
@end

@interface BBBulletinUpdate : NSObject
- (BBBulletin *)bulletin;
@end

@interface NCNotificationContent : NSObject
- (NSString *)title;
- (NSString *)message;
@end

@interface NCNotificationRequest : NSObject
- (NSString *)sectionIdentifier;
- (NCNotificationContent *)content;
@end

@interface SBNotificationBannerDestination : NSObject
- (void)presentNotificationRequest:(NCNotificationRequest *)request;
@end

@interface MotoNotifyCallObserver : NSObject <CXCallObserverDelegate>
@property(nonatomic, strong) CXCallObserver *observer;
@property(nonatomic, strong) NSMutableSet<NSUUID *> *ringing;
@end

@implementation MotoNotifyCallObserver

+ (instancetype)shared {
    static MotoNotifyCallObserver *shared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      shared = [[MotoNotifyCallObserver alloc] init];
    });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) {
        _ringing = [NSMutableSet set];
        _observer = [[CXCallObserver alloc] init];
        [_observer setDelegate:self queue:dispatch_get_main_queue()];
        MotoNotifyLog(@"call observer ready");
    }
    return self;
}

- (void)callObserver:(CXCallObserver *)callObserver callChanged:(CXCall *)call {
    if (call.isOutgoing) return;
    if (call.hasEnded) {
        [self.ringing removeObject:call.UUID];
        MotoNotifySend(MotoNoticeKindCallEnded, @"电话", @"通话结束", @"", nil, 0);
    } else if (call.hasConnected) {
        MotoNotifySend(MotoNoticeKindCallAnswered, @"电话", @"通话中", @"", nil, 0);
    } else if (![self.ringing containsObject:call.UUID]) {
        [self.ringing addObject:call.UUID];
        MotoNotifySend(MotoNoticeKindCallRinging, @"电话", @"来电", @"", nil, 0);
    }
}

@end

// ============================================================================
// 导航桥（高德 App 进程 / CarPlay）
// ----------------------------------------------------------------------------
// 目的：高德导航（手机屏导航或 CarPlay 里的高德）运行时，把「转向 + 指令 +
// 到下一动作距离 + 剩余距离/时间 + 路名 + 限速 + 车速 + 方位」写进
// CFPreferences 域 org.example.motogps.navbridge，App 轮询读取后转成 BLE
// 导航报文投给圆屏。
//
// 为什么用 CFPreferences 而不是池文件：高德是沙盒 App，写不了
// /var/mobile/Documents（MotoNotifyLog/池文件那条路在高德里必然失败）。
// CFPreferences 由 cfprefsd 代写，App 侧用同一 user/host 读同一个域即可，
// 不依赖容器路径，也不受沙盒读写限制。
//
// 为什么不 %hook 私有类：AMapNaviKit 的类名/方法签名跨版本会变，%hook 在类
// 不存在时直接让进程崩掉。这里全部走 objc runtime 反射 + 方法交换，找不到
// 就只写 probe 诊断，绝不影响高德本身的 UI 与导航。
//
// 注意：本段代码只在高德进程里跑，不碰 SBIconModel / BBObserver 等
// SpringBoard 私有类（见 %ctor 的进程分流）。
// ============================================================================

#define kMotoNavDomain CFSTR("org.example.motogps.navbridge")
// 与 App 约定的「现在有导航数据」通知名；失败无妨，App 本来也轮询。
#define kMotoNavDarwinEvent "org.example.motogps.nav.update"
#define kMotoNavProbeLimit 1000

static uint32_t gMotoNavSeq = 1;
static BOOL gMotoNavHasEmitted = NO;
static BOOL gMotoNavLastActive = NO;
static NSString *gMotoNavLastManeuver = nil;
static NSString *gMotoNavLastInstruction = nil;
static NSString *gMotoNavLastSource = nil;
static NSString *gMotoNavLastSignature = nil;
static NSTimeInterval gMotoNavLastEmitAt = 0;
static NSTimeInterval gMotoNavLastSignatureAt = 0;
// 车速/方位由 CLLocationManager 在主队列刷新，nav 事件发出时顺手带上。
static uint32_t gMotoNavSpeedKph = 0;
static uint32_t gMotoNavHeadingDeg = 0;

static BOOL gMotoNavCarPlayInstalled = NO;
// 原 IMP 按「实际拥有该方法的类 + selector」存，替换实现里沿 self 的继承链
// 查回来。键用字符串而不是 Method 指针，便于记录与排查。
static NSMutableDictionary<NSString *, NSValue *> *gMotoNavOriginals = nil;
static NSMutableSet<NSValue *> *gMotoNavSwizzledMethods = nil;

// ---- 诊断 ------------------------------------------------------------------
// 高德进程里写不了 /var/mobile/Documents，所以诊断只走 NSLog + CFPreferences
// 的 probe 键（App/工具可用 defaults 读出来），不做落盘。
static void MotoNavProbe(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[MotoNav] probe %@", line);
    static NSMutableString *buffer = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      buffer = [NSMutableString string];
    });
    if (buffer.length > 0) [buffer appendString:@"\n"];
    [buffer appendString:line];
    if (buffer.length > kMotoNavProbeLimit) {
        // 只保留尾部：诊断只关心最近发生的事，也避免该值无上限地变大。
        [buffer deleteCharactersInRange:NSMakeRange(0, buffer.length - kMotoNavProbeLimit)];
    }
    CFPreferencesSetValue(CFSTR("probe"),
                          (__bridge CFPropertyListRef)[NSString stringWithString:buffer],
                          kMotoNavDomain, kCFPreferencesCurrentUser,
                          kCFPreferencesCurrentHost);
    CFPreferencesAppSynchronize(kMotoNavDomain);
}

// ---- 字段取值小工具 --------------------------------------------------------
// 高德 SDK 的属性在不同版本里名字略有差异，全部走 KVC 并逐个 @try，读不到
// 就当 0/空，绝不把异常抛给高德自己的回调。
static id MotoNavKVC(id obj, NSString *key) {
    if (obj == nil || key.length == 0) return nil;
    @try {
        return [obj valueForKey:key];
    } @catch (NSException *exception) {
        return nil;
    }
}

static uint32_t MotoNavUInt(id obj, NSString *key) {
    id value = MotoNavKVC(obj, key);
    if ([value isKindOfClass:[NSNumber class]]) {
        double d = [value doubleValue];
        if (d != d || d <= 0) return 0;  // NaN / 负数一律当 0（车速 -1 表示无效）
        if (d > 4.0e9) return 4000000000u;
        return (uint32_t)d;
    }
    if ([value isKindOfClass:[NSString class]]) {
        return (uint32_t)[value intValue];
    }
    return 0;
}

// 依次尝试多个键，取第一条非空文本（数组取第一项，覆盖 instructionVariants）。
static NSString *MotoNavText(id obj, NSArray<NSString *> *keys) {
    for (NSString *key in keys) {
        id value = MotoNavKVC(obj, key);
        if ([value isKindOfClass:[NSString class]] && [value length] > 0) {
            return value;
        }
        if ([value isKindOfClass:[NSArray class]]) {
            for (id item in (NSArray *)value) {
                if ([item isKindOfClass:[NSString class]] && [item length] > 0) {
                    return item;
                }
            }
        }
        if ([value isKindOfClass:[NSAttributedString class]]) {
            NSString *string = [(NSAttributedString *)value string];
            if (string.length > 0) return string;
        }
    }
    return nil;
}

// ---- 转向映射 --------------------------------------------------------------
static NSString *MotoNavNormalizeManeuver(NSString *maneuver) {
    static NSSet<NSString *> *allowed = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      allowed = [NSSet setWithArray:@[
          @"continue", @"slight_left", @"left", @"sharp_left", @"u_turn_left",
          @"slight_right", @"right", @"sharp_right", @"u_turn_right",
          @"roundabout", @"exit", @"arrive", @"unknown"
      ]];
    });
    if (maneuver.length > 0 && [allowed containsObject:maneuver]) return maneuver;
    return @"unknown";
}

// 常见 AMapNaviIconType 取值。未知给 nil，让调用方去用文本兜底。
static NSString *MotoNavManeuverFromIcon(NSInteger icon) {
    switch (icon) {
        case 1:
            return @"continue";  // 起步
        case 2:
            return @"arrive";
        case 3:
            return @"left";
        case 4:
            return @"right";
        case 5:
            return @"u_turn_left";
        case 6:
            return @"continue";  // 直行
        case 7:
            return @"slight_right";
        case 8:
            return @"slight_left";
        case 9:
            return @"sharp_right";
        case 10:
            return @"sharp_left";
        case 11:
            return @"roundabout";
        default:
            return nil;
    }
}

// 中文关键词兜底：iconType 缺失或取值被高德改过时，靠文本也能认出来。
// 「驶出/出口」放在环岛之前，否则「驶出环岛」会被判成环岛。
static NSString *MotoNavManeuverFromText(NSString *text) {
    if (text.length == 0) return nil;
    if ([text containsString:@"驶出"] || [text containsString:@"出口"]) return @"exit";
    if ([text containsString:@"掉头"]) return @"u_turn_left";
    if ([text containsString:@"环岛"]) return @"roundabout";
    if ([text containsString:@"左前方"] || [text containsString:@"靠左"]) return @"slight_left";
    if ([text containsString:@"右前方"] || [text containsString:@"靠右"]) return @"slight_right";
    if ([text containsString:@"左后"]) return @"sharp_left";
    if ([text containsString:@"右后"]) return @"sharp_right";
    if ([text containsString:@"左转"]) return @"left";
    if ([text containsString:@"右转"]) return @"right";
    if ([text containsString:@"到达"] || [text containsString:@"终点"]) return @"arrive";
    if ([text containsString:@"直行"] || [text containsString:@"继续"] || [text containsString:@"沿"]) {
        return @"continue";
    }
    return nil;
}

// CarPlay maneuver 图标名（symbolName）映射。先判唯一的（掉头/环岛/到达/出口），
// 再按「程度 + 方向」组合，最后才是普通的左右转。
static NSString *MotoNavManeuverFromSymbol(NSString *symbol) {
    if (symbol.length == 0) return nil;
    NSString *s = symbol.lowercaseString;
    if ([s containsString:@"uturn"] || [s containsString:@"u-turn"] ||
        [s containsString:@"u_turn"]) {
        return @"u_turn_left";
    }
    if ([s containsString:@"roundabout"] || [s containsString:@"rotary"]) return @"roundabout";
    if ([s containsString:@"arrive"] || [s containsString:@"destination"]) return @"arrive";
    if ([s containsString:@"offramp"] || [s containsString:@"exit"]) return @"exit";
    BOOL left = [s containsString:@"left"];
    BOOL right = [s containsString:@"right"];
    BOOL mild = [s containsString:@"slight"] || [s containsString:@"fork"] ||
                [s containsString:@"merge"] || [s containsString:@"branch"] ||
                [s containsString:@"turn.up"];
    if (left && mild) return @"slight_left";
    if (right && mild) return @"slight_right";
    if (left && [s containsString:@"sharp"]) return @"sharp_left";
    if (right && [s containsString:@"sharp"]) return @"sharp_right";
    if (left) return @"left";
    if (right) return @"right";
    if ([s containsString:@"straight"] || [s containsString:@"continue"] ||
        [s containsString:@"depart"]) {
        return @"continue";
    }
    if ([s containsString:@"merge"] || [s containsString:@"branch"]) return @"continue";
    return nil;
}

// ---- nav 事件写入（节流 + 去重） -------------------------------------------
// 节流规则（与 App 侧约定）：
//   * 同一 active 状态下最小间隔 0.7s；
//   * maneuver / instruction 变化、active 翻转、source 切换 → 立即发；
//   * 内容完全相同的重复回调，1s 内直接丢弃（超过 1s 允许当作心跳重发）。
static void MotoNavEmit(BOOL active, NSString *source, NSString *maneuver,
                        NSString *instruction, NSString *road, NSString *nextRoad,
                        uint32_t distanceM, uint32_t remainM, uint32_t remainS,
                        uint32_t limitKph, uint32_t exitNo) {
    @autoreleasepool {
        NSString *src = source.length > 0 ? source : @"amap";
        NSString *man = MotoNavNormalizeManeuver(maneuver);
        NSString *ins = instruction.length > 0 ? instruction : @"";
        NSString *rd = road.length > 0 ? road : @"";
        NSString *nrd = nextRoad.length > 0 ? nextRoad : @"";
        if (!active) {
            // 结束导航：除 seq/ts/source 外全部清零，App 收到就收起导航页。
            man = @"unknown";
            ins = @"";
            rd = @"";
            nrd = @"";
            distanceM = 0;
            remainM = 0;
            remainS = 0;
            limitKph = 0;
            exitNo = 0;
        }
        NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
        NSString *signature = [NSString
            stringWithFormat:@"%d|%@|%@|%@|%@|%@|%u|%u|%u|%u|%u|%u|%u",
                             active ? 1 : 0, src, man, ins, rd, nrd, distanceM,
                             remainM, remainS, limitKph, exitNo, gMotoNavSpeedKph,
                             gMotoNavHeadingDeg];
        BOOL flipped = (!gMotoNavHasEmitted) || (active != gMotoNavLastActive) ||
                       ![gMotoNavLastSource isEqualToString:src];
        BOOL keyChanged = ![gMotoNavLastManeuver isEqualToString:man] ||
                          ![gMotoNavLastInstruction isEqualToString:ins];
        if ([signature isEqualToString:gMotoNavLastSignature] &&
            now - gMotoNavLastSignatureAt < 1.0) {
            return;  // 完全相同且 1s 内：丢弃
        }
        if (!flipped && !keyChanged && now - gMotoNavLastEmitAt < 0.7) {
            return;  // 同状态下未到 0.7s
        }
        uint32_t seq = gMotoNavSeq++;
        NSDictionary *nav = @{
            @"seq" : @(seq),
            @"ts" : @((uint32_t)time(NULL)),
            @"active" : @(active),
            @"source" : src,
            @"maneuver" : man,
            @"instruction" : ins,
            @"road" : rd,
            @"next_road" : nrd,
            @"distance_m" : @(distanceM),
            @"remain_m" : @(remainM),
            @"remain_s" : @(remainS),
            @"speed_kph" : @(gMotoNavSpeedKph),
            @"heading_deg" : @(gMotoNavHeadingDeg),
            @"limit_kph" : @(limitKph),
            @"exit" : @(exitNo),
        };
        // 字典里只有 NSNumber/NSString，一定能过 CFPropertyList 校验。
        CFPreferencesSetValue(CFSTR("nav"), (__bridge CFPropertyListRef)nav,
                              kMotoNavDomain, kCFPreferencesCurrentUser,
                              kCFPreferencesCurrentHost);
        CFPreferencesAppSynchronize(kMotoNavDomain);
        // Darwin 通知只是让 App 立刻来读，读不到也没关系（App 另有轮询）。
        notify_post(kMotoNavDarwinEvent);
        NSLog(@"[MotoNav] nav seq=%u active=%d src=%@ man=%@ dist=%um "
              @"remain=%um/%us spd=%u hdg=%u lim=%u ins=%@",
              seq, active ? 1 : 0, src, man, distanceM, remainM, remainS,
              gMotoNavSpeedKph, gMotoNavHeadingDeg, limitKph, ins);
        gMotoNavHasEmitted = YES;
        gMotoNavLastActive = active;
        gMotoNavLastManeuver = man;
        gMotoNavLastInstruction = ins;
        gMotoNavLastSource = src;
        gMotoNavLastSignature = signature;
        gMotoNavLastEmitAt = now;
        gMotoNavLastSignatureAt = now;
    }
}

// ---- runtime 方法交换基础设施 ---------------------------------------------
static void MotoNavSwizzleInit(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      gMotoNavOriginals = [NSMutableDictionary dictionary];
      gMotoNavSwizzledMethods = [NSMutableSet set];
    });
}

static NSString *MotoNavOriginalKey(Class cls, SEL sel) {
    return [NSString stringWithFormat:@"%s|%s", class_getName(cls), sel_getName(sel)];
}

// 找到「真正声明了 sel 的那个类」。不这样做的话，对继承来的方法做交换会把
// 原 IMP 记在错误的类名下，替换实现里沿 self 的继承链就查不回来（甚至把自
// 己记成原实现 → 无限递归）。
static Class MotoNavOwningClass(Class cls, SEL sel) {
    for (Class c = cls; c != Nil; c = class_getSuperclass(c)) {
        unsigned int count = 0;
        BOOL found = NO;
        Method *methods = class_copyMethodList(c, &count);
        for (unsigned int i = 0; i < count; ++i) {
            if (method_getName(methods[i]) == sel) {
                found = YES;
                break;
            }
        }
        if (methods != NULL) free(methods);
        if (found) return c;
    }
    return Nil;
}

// 替换实现里用 self 反查原 IMP：self 可能是子类实例（甚至 NSProxy/元类的
// 场景），所以沿继承链找。
static IMP MotoNavOriginalIMP(id self, SEL sel) {
    if (gMotoNavOriginals.count == 0) return NULL;
    for (Class c = object_getClass(self); c != Nil; c = class_getSuperclass(c)) {
        NSValue *value = gMotoNavOriginals[MotoNavOriginalKey(c, sel)];
        if (value != nil) return (IMP)value.pointerValue;
    }
    return NULL;
}

// 返回：1 新装、0 已经装过、-1 类/方法不存在。
static NSInteger MotoNavSwizzle(Class cls, SEL sel, IMP replacement) {
    if (cls == Nil || sel == NULL || replacement == NULL) return -1;
    MotoNavSwizzleInit();
    Method method = class_getInstanceMethod(cls, sel);
    if (method == NULL) return -1;
    Class owner = MotoNavOwningClass(cls, sel);
    if (owner == Nil) return -1;
    NSValue *handle = [NSValue valueWithPointer:method];
    if ([gMotoNavSwizzledMethods containsObject:handle]) return 0;
    IMP original = method_getImplementation(method);
    gMotoNavOriginals[MotoNavOriginalKey(owner, sel)] =
        [NSValue valueWithPointer:(void *)original];
    method_setImplementation(method, replacement);
    [gMotoNavSwizzledMethods addObject:handle];
    MotoNavProbe(@"swizzle %s -%s", class_getName(owner), sel_getName(sel));
    return 1;
}

// ---- 高德手机导航 ----------------------------------------------------------
static NSArray<NSString *> *MotoNavUpdateSelectorNames(void) {
    static NSArray<NSString *> *names = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      names = @[
          @"driveManager:updateNaviInfo:", @"rideManager:updateNaviInfo:",
          @"walkManager:updateNaviInfo:", @"naviManager:updateNaviInfo:"
      ];
    });
    return names;
}

static NSArray<NSString *> *MotoNavArrivedSelectorNames(void) {
    static NSArray<NSString *> *names = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      names = @[
          @"driveManagerOnArrivedDestination:", @"rideManagerOnArrivedDestination:",
          @"walkManagerOnArrivedDestination:"
      ];
    });
    return names;
}

static void MotoNavHandleAMapUpdate(id manager, id naviInfo) {
    if (naviInfo == nil) return;
    NSNumber *iconNumber = MotoNavKVC(naviInfo, @"iconType");
    NSString *road = MotoNavText(naviInfo, @[ @"curRoadName", @"currentRoadName" ]);
    NSString *nextRoad = MotoNavText(naviInfo, @[ @"nextRoadName" ]);
    // 不同 SDK 版本里「指令文本」叫法不同，按可能性排序列出。
    NSString *instruction = MotoNavText(naviInfo, @[
        @"instructionVariants", @"instruction", @"naviText", @"guideText",
        @"simpleGuideText"
    ]);
    // AMap SDK 的距离单位是米。
    uint32_t remainM = MotoNavUInt(naviInfo, @"remainDistance");
    uint32_t remainS = MotoNavUInt(naviInfo, @"remainTime");
    uint32_t segM = MotoNavUInt(naviInfo, @"currentSegmentRemainDistance");
    if (segM == 0 && MotoNavKVC(naviInfo, @"currentSegmentRemainDistance") == nil) {
        segM = remainM;  // 老版本没有分段剩余距离，退化用总剩余
    }
    uint32_t limit = MotoNavUInt(naviInfo, @"speedLimit");
    if (limit == 0) limit = MotoNavUInt(manager, @"speedLimit");
    uint32_t exitNo = MotoNavUInt(naviInfo, @"roundaboutExitDirection");
    // naviMode：0 未导航 / 1 模拟导航 / 2 GPS 导航，取不到就按「在导航」处理
    // （能收到 updateNaviInfo 本身就说明导航在跑）。
    BOOL active = YES;
    id mode = MotoNavKVC(manager, @"naviMode");
    if ([mode isKindOfClass:[NSNumber class]] && [mode integerValue] == 0) {
        active = NO;
    }
    NSString *man = nil;
    if ([iconNumber isKindOfClass:[NSNumber class]]) {
        man = MotoNavManeuverFromIcon([iconNumber integerValue]);
    }
    if (man == nil) man = MotoNavManeuverFromText(instruction);
    if (man == nil) man = MotoNavManeuverFromText(road);
    if (man == nil) man = MotoNavManeuverFromText(nextRoad);
    if (man == nil) man = @"unknown";
    MotoNavEmit(active, @"amap", man, instruction, road, nextRoad, segM, remainM,
                remainS, limit, exitNo);
}

// 替换实现：必须先调原实现，否则高德自己的导航 UI 就不刷新了。
static void MotoNavUpdateHook(id self, SEL _cmd, id manager, id naviInfo) {
    IMP original = MotoNavOriginalIMP(self, _cmd);
    if (original != NULL) {
        ((void (*)(id, SEL, id, id))original)(self, _cmd, manager, naviInfo);
    }
    @try {
        MotoNavHandleAMapUpdate(manager, naviInfo);
    } @catch (NSException *exception) {
        NSLog(@"[MotoNav] update exception %@", exception);
    }
}

static void MotoNavStopHook(id self, SEL _cmd) {
    IMP original = MotoNavOriginalIMP(self, _cmd);
    if (original != NULL) {
        ((void (*)(id, SEL))original)(self, _cmd);
    }
    @try {
        MotoNavEmit(NO, @"amap", @"unknown", @"", @"", @"", 0, 0, 0, 0, 0);
    } @catch (NSException *exception) {
        NSLog(@"[MotoNav] stop exception %@", exception);
    }
}

static void MotoNavArrivedHook(id self, SEL _cmd, id manager) {
    IMP original = MotoNavOriginalIMP(self, _cmd);
    if (original != NULL) {
        ((void (*)(id, SEL, id))original)(self, _cmd, manager);
    }
    @try {
        MotoNavEmit(YES, @"amap", @"arrive", @"到达目的地", @"", @"", 0, 0, 0, 0, 0);
        // 到达后高德往往不再回调 updateNaviInfo，主动兜底复位，否则圆屏会一直
        // 停在导航页。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                         MotoNavEmit(NO, @"amap", @"unknown", @"", @"", @"", 0, 0,
                                     0, 0, 0);
                       });
    } @catch (NSException *exception) {
        NSLog(@"[MotoNav] arrived exception %@", exception);
    }
}

// CarPlay 里高德用的是公开框架，会话对象就是 CPNavigationSession。
static double MotoNavCPMeters(id estimates) {
    double meters = 0;
    @try {
        id distance = [estimates valueForKey:@"distanceRemaining"];
        if ([distance isKindOfClass:[NSNumber class]]) {
            meters = [distance doubleValue];
        } else if ([distance respondsToSelector:@selector(doubleValue)]) {
            // NSMeasurement：先取数值，再尽量按单位换算成米。
            meters = [distance doubleValue];
            id unit = nil;
            @try {
                unit = [distance valueForKey:@"unit"];
            } @catch (NSException *exception) {
                unit = nil;
            }
            NSString *symbol = nil;
            @try {
                symbol = [unit valueForKey:@"symbol"];
            } @catch (NSException *exception) {
                symbol = nil;
            }
            if ([symbol isEqualToString:@"km"]) {
                meters *= 1000.0;
            } else if ([symbol isEqualToString:@"mi"]) {
                meters *= 1609.344;
            } else if ([symbol isEqualToString:@"yd"]) {
                meters *= 0.9144;
            }
        }
    } @catch (NSException *exception) {
        meters = 0;
    }
    if (!(meters > 0) || meters > 4.0e9) return 0;  // 含 NaN
    return meters;
}

static void MotoNavHandleCPUpdate(id maneuver, id estimates) {
    NSString *instruction = MotoNavText(maneuver, @[
        @"instructionVariants", @"shortInstructionVariants", @"instruction"
    ]);
    NSString *symbol = MotoNavText(maneuver, @[ @"symbolName" ]);
    NSString *road = MotoNavText(maneuver, @[ @"roadName", @"roadFollowingManeuverVariants" ]);
    uint32_t exitNo = MotoNavUInt(maneuver, @"junctionExitNumber");
    uint32_t remainM = (uint32_t)MotoNavCPMeters(estimates);
    uint32_t remainS = MotoNavUInt(estimates, @"timeRemaining");
    NSString *man = MotoNavManeuverFromSymbol(symbol);
    if (man == nil) man = MotoNavManeuverFromText(instruction);
    if (man == nil) man = @"unknown";
    // CarPlay 的 travel estimates 只有「到目的地」的剩余量，没有「到下一动作」
    // 的距离，这里两者同值，由 App 侧按自己的展示习惯处理。
    MotoNavEmit(YES, @"carplay", man, instruction, road, nil, remainM, remainM,
                remainS, 0, exitNo);
}

static void MotoNavCPUpdateHook(id self, SEL _cmd, id estimates, id maneuver) {
    IMP original = MotoNavOriginalIMP(self, _cmd);
    if (original != NULL) {
        ((void (*)(id, SEL, id, id))original)(self, _cmd, estimates, maneuver);
    }
    @try {
        MotoNavHandleCPUpdate(maneuver, estimates);
    } @catch (NSException *exception) {
        NSLog(@"[MotoNav] cp update exception %@", exception);
    }
}

static void MotoNavCPEndHook(id self, SEL _cmd) {
    IMP original = MotoNavOriginalIMP(self, _cmd);
    if (original != NULL) {
        ((void (*)(id, SEL))original)(self, _cmd);
    }
    @try {
        MotoNavEmit(NO, @"carplay", @"unknown", @"", @"", @"", 0, 0, 0, 0, 0);
    } @catch (NSException *exception) {
        NSLog(@"[MotoNav] cp end exception %@", exception);
    }
}

static void MotoNavCPPauseHook(id self, SEL _cmd, NSUInteger reason, id description) {
    IMP original = MotoNavOriginalIMP(self, _cmd);
    if (original != NULL) {
        ((void (*)(id, SEL, NSUInteger, id))original)(self, _cmd, reason, description);
    }
    @try {
        MotoNavEmit(NO, @"carplay", @"unknown", @"", @"", @"", 0, 0, 0, 0, 0);
    } @catch (NSException *exception) {
        NSLog(@"[MotoNav] cp pause exception %@", exception);
    }
}

// ---- 安装 ------------------------------------------------------------------
static NSUInteger MotoNavInstallAMapDelegates(void) {
    MotoNavSwizzleInit();
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) {
        MotoNavProbe(@"classes=0");
        return 0;
    }
    Class *classes = (Class *)malloc(sizeof(Class) * (size_t)count);
    if (classes == NULL) {
        MotoNavProbe(@"classes=malloc-failed");
        return 0;
    }
    count = objc_getClassList(classes, count);
    Protocol *driveProtocol = NSProtocolFromString(@"AMapNaviDriveManagerDelegate");
    Protocol *rideProtocol = NSProtocolFromString(@"AMapNaviRideManagerDelegate");
    Protocol *walkProtocol = NSProtocolFromString(@"AMapNaviWalkManagerDelegate");
    NSArray<NSString *> *updateSelectors = MotoNavUpdateSelectorNames();
    NSMutableSet<NSString *> *candidates = [NSMutableSet set];
    for (int i = 0; i < count; ++i) {
        Class cls = classes[i];
        if (cls == Nil) continue;
        const char *name = class_getName(cls);
        if (name == NULL) continue;
        BOOL match = NO;
        if (driveProtocol && class_conformsToProtocol(cls, driveProtocol)) match = YES;
        if (!match && rideProtocol && class_conformsToProtocol(cls, rideProtocol)) match = YES;
        if (!match && walkProtocol && class_conformsToProtocol(cls, walkProtocol)) match = YES;
        if (!match) {
            // 协议名跨版本可能改动：只要实现了任一更新回调，就当作委托类。
            // 但只对名字里带 Navi 的类做这个兜底 —— 对全部类逐个
            // class_getInstanceMethod 会拖慢启动，而导航委托类的名字必然带
            // Navi（AMapNaviXxx）。
            BOOL naviNamed = (strstr(name, "Navi") != NULL) || (strstr(name, "navi") != NULL);
            if (naviNamed) {
                for (NSString *selectorName in updateSelectors) {
                    if (class_getInstanceMethod(cls, NSSelectorFromString(selectorName)) != NULL) {
                        match = YES;
                        break;
                    }
                }
            }
        }
        if (match) [candidates addObject:[NSString stringWithUTF8String:name]];
    }
    free(classes);
    NSUInteger hooked = 0;
    for (NSString *name in candidates) {
        Class cls = NSClassFromString(name);
        if (cls == Nil) continue;
        for (NSString *selectorName in updateSelectors) {
            if (MotoNavSwizzle(cls, NSSelectorFromString(selectorName),
                               (IMP)MotoNavUpdateHook) > 0) {
                hooked++;
            }
        }
        for (NSString *selectorName in MotoNavArrivedSelectorNames()) {
            MotoNavSwizzle(cls, NSSelectorFromString(selectorName),
                           (IMP)MotoNavArrivedHook);
        }
    }
    MotoNavProbe(@"classes=%d delegates=%lu hooked=%lu", count,
                 (unsigned long)candidates.count, (unsigned long)hooked);
    return hooked;
}

// 结束导航：stopNavi / stopEmulatorNavi 挂在 manager 单例上。
static void MotoNavInstallAMapStopHooks(void) {
    NSArray<NSString *> *managerNames =
        @[ @"AMapNaviDriveManager", @"AMapNaviRideManager", @"AMapNaviWalkManager" ];
    for (NSString *name in managerNames) {
        Class cls = NSClassFromString(name);
        if (cls == Nil) continue;
        MotoNavSwizzle(cls, NSSelectorFromString(@"stopNavi"), (IMP)MotoNavStopHook);
        MotoNavSwizzle(cls, NSSelectorFromString(@"stopEmulatorNavi"), (IMP)MotoNavStopHook);
    }
}

static void MotoNavTryInstallCarPlay(void) {
    if (gMotoNavCarPlayInstalled) return;
    Class cls = NSClassFromString(@"CPNavigationSession");
    if (cls == Nil) {
        // CarPlay 框架可能晚于插件加载，交给 2s/5s 重试。
        MotoNavProbe(@"carplay class=nil");
        return;
    }
    NSInteger travel = MotoNavSwizzle(cls, NSSelectorFromString(@"updateTravelEstimates:forManeuver:"),
                                      (IMP)MotoNavCPUpdateHook);
    NSInteger estimates = MotoNavSwizzle(cls, NSSelectorFromString(@"updateEstimates:forManeuver:"),
                                         (IMP)MotoNavCPUpdateHook);
    NSInteger finish = MotoNavSwizzle(cls, NSSelectorFromString(@"finishTrip"),
                                      (IMP)MotoNavCPEndHook);
    NSInteger cancel = MotoNavSwizzle(cls, NSSelectorFromString(@"cancelTrip"),
                                      (IMP)MotoNavCPEndHook);
    NSInteger pause = MotoNavSwizzle(cls, NSSelectorFromString(@"pauseTripForReason:description:"),
                                     (IMP)MotoNavCPPauseHook);
    if (travel >= 0 || estimates >= 0 || finish >= 0 || cancel >= 0 || pause >= 0) {
        gMotoNavCarPlayInstalled = YES;
        MotoNavProbe(@"carplay hooked travel=%ld estimates=%ld finish=%ld cancel=%ld pause=%ld",
                     (long)travel, (long)estimates, (long)finish, (long)cancel, (long)pause);
    } else {
        MotoNavProbe(@"carplay methods=none");
    }
}

// ---- 位置 / 车速 -----------------------------------------------------------
// 高德自己已有定位权限，同进程再开一个 CLLocationManager 直接复用该权限。
// 只取 speed/course，坐标不落盘也不进 nav 字典。
@interface MotoNavLocation : NSObject <CLLocationManagerDelegate>
@property(nonatomic, strong) CLLocationManager *manager;
@end

@implementation MotoNavLocation

+ (instancetype)shared {
    static MotoNavLocation *shared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      shared = [[MotoNavLocation alloc] init];
    });
    return shared;
}

- (instancetype)init {
    if ((self = [super init])) {
        _manager = [[CLLocationManager alloc] init];
        _manager.desiredAccuracy = kCLLocationAccuracyBest;
        _manager.distanceFilter = 1.0;
        _manager.delegate = self;
        // 不主动 requestWhenInUseAuthorization：高德自己会请求，重复请求只会
        // 制造额外弹窗；授权状态变化后本实例会自动开始收到更新。
        [_manager startUpdatingLocation];
        NSLog(@"[MotoNav] location manager started");
    }
    return self;
}

- (void)locationManager:(CLLocationManager *)manager
     didUpdateLocations:(NSArray<CLLocation *> *)locations {
    CLLocation *location = locations.lastObject;
    if (location == nil) return;
    double speed = location.speed;  // m/s，负值表示本次无效
    gMotoNavSpeedKph = speed > 0 ? (uint32_t)lround(speed * 3.6) : 0;
    double course = location.course;  // 度，负值表示无效
    gMotoNavHeadingDeg = (course >= 0 && course < 360) ? ((uint32_t)lround(course) % 360) : 0;
}

- (void)locationManager:(CLLocationManager *)manager didFailWithError:(NSError *)error {
    NSLog(@"[MotoNav] location error %@", error.localizedDescription);
}

@end

// ---- 车道级实时画面（live 模式）-------------------------------------------
// App 在设置里选「实时画面」后，把 mode=live 写进 org.example.motogps.navmode。
// 这里以约 2.5fps 截取高德进程自己的窗口（手机前台，或 CarPlay 的
// CPTemplateApplicationScene），中心方形裁剪后缩放到 232x232 JPEG，经回环
// TCP 发给 App，再由 App 分块走 BLE 送到圆屏。只截高德自己的窗口，不使用
// 系统截屏接口，也不会碰到其他 App 的画面。
//
// 帧格式（与 App 侧 NavFrameReceiver 一致）：
//   "MFR1"(4) + frameID(u32 BE) + width(u16 BE) + height(u16 BE)
//   + jpegLen(u32 BE) + JPEG。

#define kMotoNavModeDomain CFSTR("org.example.motogps.navmode")
#define kMotoNavLivePort 47823
#define kMotoNavLiveNoSigPipe 0x1022  // SO_NOSIGPIPE

static const CGFloat kMotoNavLiveSide = 232.0;
static const NSTimeInterval kMotoNavLiveInterval = 0.4;

static int gMotoNavLiveSocket = -1;
static uint32_t gMotoNavLiveFrameID = 0;
static NSTimer *gMotoNavLiveTimer = nil;

// 开关与模式都由 App 经 CFPreferences 写入；cfprefsd 跨进程可见。
// 键缺失时按「关闭」处理，避免用户没装新版 App 时插件空转。
static BOOL MotoNavLiveModeEnabled(void) {
    CFPropertyListRef modeValue = CFPreferencesCopyValue(
        CFSTR("mode"), kMotoNavModeDomain, kCFPreferencesCurrentUser,
        kCFPreferencesCurrentHost);
    CFPropertyListRef enabledValue = CFPreferencesCopyValue(
        CFSTR("enabled"), kMotoNavModeDomain, kCFPreferencesCurrentUser,
        kCFPreferencesCurrentHost);
    BOOL live = NO;
    if (modeValue != NULL) {
        if (CFGetTypeID(modeValue) == CFStringGetTypeID()) {
            live = CFStringCompare((CFStringRef)modeValue, CFSTR("live"), 0) ==
                   kCFCompareEqualTo;
        }
        CFRelease(modeValue);
    }
    BOOL enabled = NO;
    if (enabledValue != NULL) {
        if (CFGetTypeID(enabledValue) == CFStringGetTypeID()) {
            enabled = CFStringCompare((CFStringRef)enabledValue, CFSTR("0"), 0) !=
                      kCFCompareEqualTo;
        } else if (CFGetTypeID(enabledValue) == CFNumberGetTypeID()) {
            int flag = 0;
            CFNumberGetValue((CFNumberRef)enabledValue, kCFNumberIntType, &flag);
            enabled = flag != 0;
        }
        CFRelease(enabledValue);
    }
    return live && enabled;
}

static int MotoNavLiveConnect(void) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, kMotoNavLiveNoSigPipe, &yes, sizeof(yes));
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, sizeof(yes));
    // 回环对端（App）没在监听时不能阻塞主线程等重试。
    struct timeval tv = {0, 50 * 1000};
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(kMotoNavLivePort);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static BOOL MotoNavLiveWriteAll(const uint8_t *bytes, size_t length) {
    while (length > 0) {
        ssize_t sent = send(gMotoNavLiveSocket, bytes, length, 0);
        if (sent <= 0) {
            close(gMotoNavLiveSocket);
            gMotoNavLiveSocket = -1;
            return NO;
        }
        bytes += sent;
        length -= (size_t)sent;
    }
    return YES;
}

static void MotoNavLiveSend(NSData *jpeg, uint16_t width, uint16_t height) {
    if (jpeg.length == 0) return;
    if (gMotoNavLiveSocket < 0) {
        gMotoNavLiveSocket = MotoNavLiveConnect();
        if (gMotoNavLiveSocket < 0) return;
    }
    uint8_t header[16];
    header[0] = 'M';
    header[1] = 'F';
    header[2] = 'R';
    header[3] = '1';
    uint32_t frameID = ++gMotoNavLiveFrameID;
    uint32_t length = (uint32_t)jpeg.length;
    header[4] = (uint8_t)(frameID >> 24);
    header[5] = (uint8_t)(frameID >> 16);
    header[6] = (uint8_t)(frameID >> 8);
    header[7] = (uint8_t)frameID;
    header[8] = (uint8_t)(width >> 8);
    header[9] = (uint8_t)width;
    header[10] = (uint8_t)(height >> 8);
    header[11] = (uint8_t)height;
    header[12] = (uint8_t)(length >> 24);
    header[13] = (uint8_t)(length >> 16);
    header[14] = (uint8_t)(length >> 8);
    header[15] = (uint8_t)length;
    if (!MotoNavLiveWriteAll(header, sizeof(header)) ||
        !MotoNavLiveWriteAll((const uint8_t *)jpeg.bytes, jpeg.length)) {
        return;
    }
}

// CarPlay 场景优先（车机正在导航时手机本体会被收起），其次是手机前台场景。
static UIWindow *MotoNavLiveCaptureWindow(void) {
    UIWindow *best = nil;
    NSInteger bestScore = -1;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        NSString *sceneName = NSStringFromClass([scene class]);
        NSInteger score = 0;
        if ([sceneName containsString:@"TemplateApplicationScene"] ||
            [sceneName containsString:@"CarPlay"]) {
            score = 2;
        } else if (scene.activationState == UISceneActivationStateForegroundActive) {
            score = 1;
        } else {
            continue;
        }
        for (UIWindow *window in windowScene.windows) {
            if (window.hidden || window.alpha <= 0.01) continue;
            CGSize size = window.bounds.size;
            if (size.width < 100 || size.height < 100) continue;
            if (score > bestScore || (score == bestScore && window.isKeyWindow)) {
                best = window;
                bestScore = score;
            }
        }
    }
    return best;
}

static UIImage *MotoNavLiveCapture(UIWindow *window) {
    CGRect bounds = window.bounds;
    CGFloat side = MIN(bounds.size.width, bounds.size.height);
    if (!(side >= 32.0)) return nil;
    UIGraphicsImageRendererFormat *format =
        [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(kMotoNavLiveSide,
                                                                 kMotoNavLiveSide)
                                               format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
      CGContextRef cg = context.CGContext;
      CGFloat scale = kMotoNavLiveSide / side;
      CGContextScaleCTM(cg, scale, scale);
      CGContextTranslateCTM(cg, -(bounds.origin.x + (bounds.size.width - side) / 2.0),
                            -(bounds.origin.y + (bounds.size.height - side) / 2.0));
      BOOL drew = NO;
      @try {
          // 地图是 GPU 图层，renderInContext 会漏内容，优先走视图快照。
          drew = [window drawViewHierarchyInRect:bounds afterScreenUpdates:NO];
      } @catch (NSException *exception) {
          drew = NO;
      }
      if (!drew) {
          @try {
              [window.layer renderInContext:cg];
          } @catch (NSException *exception) {
              NSLog(@"[MotoNav] live render exception %@", exception);
          }
      }
    }];
}

static void MotoNavLiveTick(void) {
    @autoreleasepool {
        if (!gMotoNavLastActive) return;  // 没在导航就别抓，省电也免得推错画面
        if (!MotoNavLiveModeEnabled()) return;
        UIWindow *window = MotoNavLiveCaptureWindow();
        if (window == nil) return;
        UIImage *image = MotoNavLiveCapture(window);
        if (image == nil) return;
        NSData *jpeg = UIImageJPEGRepresentation(image, 0.5);
        if (jpeg.length == 0 || jpeg.length > 96 * 1024) return;
        MotoNavLiveSend(jpeg, (uint16_t)kMotoNavLiveSide, (uint16_t)kMotoNavLiveSide);
    }
}

static void MotoNavLiveStart(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (gMotoNavLiveTimer != nil) return;
      gMotoNavLiveTimer = [NSTimer
          scheduledTimerWithTimeInterval:kMotoNavLiveInterval
                                 repeats:YES
                                   block:^(NSTimer *timer) {
                                     MotoNavLiveTick();
                                   }];
      gMotoNavLiveTimer.tolerance = 0.1;
      [[NSRunLoop mainRunLoop] addTimer:gMotoNavLiveTimer
                                forMode:NSRunLoopCommonModes];
      MotoNavProbe(@"live timer started %.0fms",
                   kMotoNavLiveInterval * 1000.0);
    });
}

static void MotoNavStart(void) {
    @autoreleasepool {
        MotoNavProbe(@"start pid=%d", (int)getpid());
        NSUInteger hooked = MotoNavInstallAMapDelegates();
        MotoNavInstallAMapStopHooks();
        MotoNavTryInstallCarPlay();
        MotoNavLiveStart();
        if (hooked == 0) {
            // AMapNaviKit 可能在启动稍后才加载，5 秒后补扫一次（交换本身幂等）。
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                             if (MotoNavInstallAMapDelegates() == 0) {
                                 MotoNavProbe(@"amap delegates still 0");
                             }
                             MotoNavInstallAMapStopHooks();
                             MotoNavTryInstallCarPlay();
                           });
        }
        // CarPlay 只在真正投屏时才加载框架，装过一次就不再装。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                         MotoNavTryInstallCarPlay();
                       });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
                         MotoNavTryInstallCarPlay();
                       });
        [MotoNavLocation shared];
        // 上次进程退出可能留下 active=1，启动先写一条 inactive 让 App 复位。
        MotoNavEmit(NO, @"amap", @"unknown", @"", @"", @"", 0, 0, 0, 0, 0);
    }
}

%group MotoNotificationHooks

%hook BBObserver

// 本机 iOS 的实际新增通知入口（由运行时方法列表确认）。参数是
// BBBulletinUpdate，真正的标题/正文在其 bulletin 中。
- (void)_queue_updateAddBulletin:(BBBulletinUpdate *)update
                       withReply:(id)reply {
    %orig;
    @try {
        BBBulletin *bulletin = [update bulletin];
        MotoNotifyLog(@"BBObserver queueAdd section=%@",
                      [bulletin sectionID]);
        MotoNotifyEmitMessage([bulletin sectionID], [bulletin title],
                              [bulletin message], @"BBObserverQueueAdd");
    } @catch (NSException *exception) {
        MotoNotifyLog(@"BBObserverQueueAdd exception %@", exception);
    }
}

- (void)observer:(id)observer
     addBulletin:(BBBulletin *)bulletin
        forFeed:(NSUInteger)feed {
    %orig;
    @try {
        MotoNotifyLog(@"BBObserver addBulletin feed=%lu", (unsigned long)feed);
        if (feed != 1) return;  // BulletinFeedNotification
        MotoNotifyEmitMessage([bulletin sectionID], [bulletin title],
                              [bulletin message], @"BBObserver");
    } @catch (NSException *exception) {
        MotoNotifyLog(@"BBObserver exception %@", exception);
    }
}

- (void)addBulletin:(BBBulletin *)bulletin
            forFeed:(NSUInteger)feed
playLightsAndSirens:(BOOL)playLightsAndSirens
          withReply:(id)reply {
    %orig;
    @try {
        MotoNotifyLog(@"BBObserver addBulletinLights feed=%lu",
                      (unsigned long)feed);
        MotoNotifyEmitMessage([bulletin sectionID], [bulletin title],
                              [bulletin message], @"BBObserverLights");
    } @catch (NSException *exception) {
        MotoNotifyLog(@"BBObserverLights exception %@", exception);
    }
}

- (void)addBulletinRequest:(BBBulletin *)request
           forDestinations:(NSUInteger)destinations
            withCompletion:(id)completion {
    %orig;
    @try {
        MotoNotifyLog(@"BBObserver addBulletinRequest destinations=%lu",
                      (unsigned long)destinations);
        MotoNotifyEmitMessage([request sectionID], [request title],
                              [request message], @"BBObserverRequest");
    } @catch (NSException *exception) {
        MotoNotifyLog(@"BBObserverRequest exception %@", exception);
    }
}

- (void)addBulletinRequest:(BBBulletin *)request
                   forFeed:(NSUInteger)feed
            withCompletion:(id)completion {
    %orig;
    @try {
        MotoNotifyLog(@"BBObserver addBulletinRequest feed=%lu",
                      (unsigned long)feed);
        MotoNotifyEmitMessage([request sectionID], [request title],
                              [request message], @"BBObserverRequestFeed");
    } @catch (NSException *exception) {
        MotoNotifyLog(@"BBObserverRequestFeed exception %@", exception);
    }
}

%end

%hook SBNotificationBannerDestination

- (void)postNotificationRequest:(NCNotificationRequest *)request {
    %orig;
    @try {
        NCNotificationContent *content = [request content];
        MotoNotifyLog(@"SBanner post section=%@", [request sectionIdentifier]);
        MotoNotifyEmitMessage([request sectionIdentifier], [content title],
                              [content message], @"SBannerPost");
    } @catch (NSException *exception) {
        MotoNotifyLog(@"SBannerPost exception %@", exception);
    }
}

- (void)presentNotificationRequest:(NCNotificationRequest *)request {
    %orig;
    @try {
        NCNotificationContent *content = [request content];
        MotoNotifyEmitMessage([request sectionIdentifier], [content title],
                              [content message], @"SBanner");
    } @catch (NSException *exception) {
        MotoNotifyLog(@"SBanner exception %@", exception);
    }
}

%end

%end  // MotoNotificationHooks

%ctor {
    // 同一份 dylib 会注入多个进程（plist 里两个 Bundle），必须按进程分流：
    // 通知/横幅/来电只在 SpringBoard 装，导航抓取只在高德装。否则高德进程
    // 也会发一遍来电事件，圆屏会重复弹两次。
    NSString *bundle = [[NSBundle mainBundle] bundleIdentifier];
    if ([bundle isEqualToString:@"com.apple.springboard"]) {
        MotoNotifyLog(@"tweak loaded pid=%d bundle=%@", (int)getpid(), bundle);
        // 等 SpringBoard 进入主队列后再取类并安装，避免构造阶段私有类尚未加载。
        dispatch_async(dispatch_get_main_queue(), ^{
          %init(MotoNotificationHooks);
          MotoNotifyLog(@"notification hooks initialized BBObserver=%@ SBanner=%@",
                        NSClassFromString(@"BBObserver"),
                        NSClassFromString(@"SBNotificationBannerDestination"));
          MotoNotifyLogMethods(NSClassFromString(@"BBObserver"), @"bulletin");
          MotoNotifyLogMethods(NSClassFromString(@"SBNotificationBannerDestination"),
                               @"notification");
        });
        [MotoNotifyCallObserver shared];
        return;
    }
    if ([bundle isEqualToString:@"com.autonavi.amap"]) {
        // 这里刻意不调用 MotoNotifyLog（沙盒里写不了 /var/mobile/Documents），
        // 也不初始化 BB/SB 私有类钩子与来电观察。
        NSLog(@"[MotoNav] tweak loaded pid=%d bundle=%@", (int)getpid(), bundle);
        dispatch_async(dispatch_get_main_queue(), ^{
          MotoNavStart();
        });
        return;
    }
    NSLog(@"[MotoNotify] skip pid=%d bundle=%@", (int)getpid(), bundle);
}
