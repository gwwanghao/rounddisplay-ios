#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CallKit/CallKit.h>
#import <sys/stat.h>
#import <time.h>

// 圆屏通知桥：SpringBoard 里截获系统通知横幅与来电状态，序列化成 plist 后
// 通过 CFMessagePort 发给 MotoGPS App，由 App 走 BLE 送到圆屏。只转发文字，
// 不做任何通知内容持久化。
//
// 诊断：所有关键步骤追加写入 /var/mobile/Documents/MotoNotifyBridge.log，
// 用 Filza 打开即可确认插件是否加载、钩子是否触发、端口发送是否成功。

#define kMotoNotifyPort CFSTR("org.example.motogps.notifybridge")
#define kMotoNotifyLogPath "/var/mobile/Documents/MotoNotifyBridge.log"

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

static SInt32 MotoNotifySend(int kind, NSString *app, NSString *title,
                             NSString *body) {
    static CFMessagePortRef port = NULL;
    if (port == NULL) {
        port = CFMessagePortCreateRemote(kCFAllocatorDefault, kMotoNotifyPort);
        if (port == NULL) {
            MotoNotifyLog(@"send kind=%d port=missing", kind);
            return -1;
        }
    }
    NSDictionary *payload = @{
        @"kind" : @(kind),
        @"token" : @(gMotoNoticeToken++),
        @"unix" : @((uint32_t)time(NULL)),
        @"app" : app.length > 0 ? app : @"",
        @"title" : title.length > 0 ? title : @"",
        @"body" : body.length > 0 ? body : @"",
    };
    NSData *data = [NSPropertyListSerialization
        dataWithPropertyList:payload
                      format:NSPropertyListBinaryFormat_v1_0
                     options:0
                       error:NULL];
    if (data == nil) {
        MotoNotifyLog(@"send kind=%d plist=nil", kind);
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

// BBObserver 与 SBNotificationBannerDestination 两路都可能拿到同一条通知，
// 用 2 秒窗口去重，避免圆屏重复弹两次。
static NSString *gMotoLastKey = nil;
static NSTimeInterval gMotoLastAt = 0;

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
    NSTimeInterval now = [NSDate timeIntervalSince1970];
    if (gMotoLastKey != nil && [gMotoLastKey isEqualToString:key] &&
        now - gMotoLastAt < 2.0) {
        MotoNotifyLog(@"dedupe src=%@ section=%@", source, section);
        return;
    }
    gMotoLastKey = key;
    gMotoLastAt = now;
    MotoNotifyLog(@"emit src=%@ section=%@ titleLen=%lu bodyLen=%lu", source,
                  section, (unsigned long)title.length,
                  (unsigned long)body.length);
    MotoNotifySend(MotoNoticeKindMessage, MotoAppDisplayName(section), title,
                   body);
}

// 只声明用到的字段，避免依赖完整的 BulletinBoard 私有头。
@interface BBBulletin : NSObject
- (NSString *)sectionID;
- (NSString *)title;
- (NSString *)message;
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
        MotoNotifySend(MotoNoticeKindCallEnded, @"电话", @"通话结束", @"");
    } else if (call.hasConnected) {
        MotoNotifySend(MotoNoticeKindCallAnswered, @"电话", @"通话中", @"");
    } else if (![self.ringing containsObject:call.UUID]) {
        [self.ringing addObject:call.UUID];
        MotoNotifySend(MotoNoticeKindCallRinging, @"电话", @"来电", @"");
    }
}

@end

%hook BBObserver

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

%end

%hook SBNotificationBannerDestination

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

%ctor {
    MotoNotifyLog(@"tweak loaded pid=%d", (int)getpid());
    [MotoNotifyCallObserver shared];
}
