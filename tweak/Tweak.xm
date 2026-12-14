#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <UIKit/UIKit.h>
#import <CallKit/CallKit.h>
#import <sys/stat.h>
#import <time.h>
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
    MotoNotifyLog(@"tweak loaded pid=%d", (int)getpid());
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
}
