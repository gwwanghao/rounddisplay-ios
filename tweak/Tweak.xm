#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CallKit/CallKit.h>
#import <time.h>

// 圆屏通知桥：SpringBoard 里截获系统通知横幅与来电状态，序列化成 plist 后
// 通过 CFMessagePort 发给 MotoGPS App，由 App 走 BLE 送到圆屏。只转发文字，
// 不做任何通知内容持久化。

#define kMotoNotifyPort CFSTR("org.example.motogps.notifybridge")

enum {
    MotoNoticeKindMessage = 0,
    MotoNoticeKindCallRinging = 1,
    MotoNoticeKindCallAnswered = 2,
    MotoNoticeKindCallEnded = 3,
    MotoNoticeKindClear = 4,
};

static uint32_t gMotoNoticeToken = 1;

static void MotoNotifySend(int kind, NSString *app, NSString *title,
                           NSString *body) {
    static CFMessagePortRef port = NULL;
    if (port == NULL) {
        port = CFMessagePortCreateRemote(kCFAllocatorDefault, kMotoNotifyPort);
        if (port == NULL) return;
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
    if (data == nil) return;
    SInt32 status = CFMessagePortSendRequest(
        port, 0, (__bridge CFDataRef)data, 0.1, 0.1, NULL, NULL);
    if (status != kCFMessagePortSuccess) {
        // App 未运行或重启后端口失效：释放缓存，下次事件重建。
        CFRelease(port);
        port = NULL;
    }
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

// 只声明用到的字段，避免依赖完整的 BulletinBoard 私有头。
@interface BBBulletin : NSObject
- (NSString *)sectionID;
- (NSString *)title;
- (NSString *)message;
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
    if (feed != 1) return;  // BulletinFeedNotification
    NSString *section = [bulletin sectionID];
    if (section.length == 0) return;
    if ([section isEqualToString:@"com.apple.springboard"]) return;
    NSString *title = [bulletin title];
    NSString *body = [bulletin message];
    if (title.length == 0 && body.length == 0) return;
    MotoNotifySend(MotoNoticeKindMessage, MotoAppDisplayName(section), title,
                   body);
}

%end

%ctor {
    [MotoNotifyCallObserver shared];
}
