ESP-Mosaico 480×480 方屏改造 IPA 源码 —— 已修复可编译版标注
========================================================

【来源与标注】
- 基于用户提供的原始压缩包：
  ESP-Mosaico方屏改造_IPA侧源码_480x480_黑壳橙键白字_20261228.zip
  解压并修复后重新打包（原始压缩包未做任何修改）。
- 本源码已在本机 macOS + Xcode 14.2（Swift 5.7，iOS 16.2 SDK）实测完整编译通过：
  ** BUILD SUCCEEDED **
- 构建配置：Release、真机 arm64、无签名（适合 TrollStore 直接安装）。
- 构建脚本自检通过：二进制内不含「暗夜象牙」字符串。
- 对应编译出的 IPA（已放桌面）：
  文件名：ESP-Mosaico-480x480-方屏改造-SquareMini.ipa（约 42 MB）
  包内路径：Payload/rounddisplay.app（PRODUCT_NAME = rounddisplay）
  SHA-256：1cc6b594bd548afc341122853f4d94266b0a6f1cd9ae22599637debbe4a6aca9

【为兼容 Xcode 14.2 仅修改了以下 3 个源文件（不改功能与视觉样式）】
1. platforms/ios/App/Design/DeviceStage.swift（3D 展示模型，共修复 18 个编译错误）
   - addSlab(...) 调用处 10 处参数顺序修正：把无标签参数 material 放在 offset: 标签参数之前，
     符合函数签名 (z plateZ: Float, _ material: SCNMaterial, offset: SIMD2<Float> = ...)。
   - material.writesToDepth（iOS 17 才加入 SDK）加上 #if compiler(>=5.9) 条件编译保护。
   - text.isFlattened（iOS 17 才加入 SDK）加上 #if compiler(>=5.9) 条件编译保护。
   - text.boundingBox(&lo, max: &hi) 改为读取 Swift 属性 let box = text.boundingBox（box.min / box.max）。
   - eulerAngles 中的 .pi 显式写成 Float.pi，消除 Swift 5.7 类型推断歧义。

2. platforms/ios/App/Design/RoundFace.swift（修复 2 个编译错误）
   - 第 718~725 行两处边框：.inset(by: 26) / .inset(by: 1.5) 原先写在 .stroke(...) 之后
     （.stroke 返回 some View 没有 inset 方法），改为写在 RoundedRectangle 上、.stroke 之前，
     与同文件 1109 行的进度轨道环写法一致，视觉效果符合注释“贴屏缘内缩”。

3. platforms/ios/App/Screens/SettingsSheet.swift（修复 1 个编译错误）
   - private var rows: AnyView 的 switch group 分支原使用 Swift 5.9 隐式返回，
     在 Swift 5.7 下报 missing return。已为 8 个 case 全部加显式 return。

【解压与编译方法】
- 用系统自带归档工具或支持 UTF-8 的解压软件完整解压后，进入目录：
  cd platforms/ios
  xcodebuild -project SquareMini.xcodeproj -scheme SquareMini -configuration Release -sdk iphoneos \
    -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" -IDEPackageSupportDisableManifestSandbox=YES \
    -IDEPackageSupportDisablePluginExecutionSandbox=YES build
- 也可直接运行根目录的 build-ipa-trollstore.sh（默认会把 build-dd 与 dist 放在源码目录内，
  若系统盘空间不足可指定外置盘目录：DD=/外置路径/dd OUT=/外置路径/dist bash build-ipa-trollstore.sh）。

【本轮改动：moto-gps 全量改名 SquareMini + 换 logo + 小组件两格调整】

1) 改名（44 个文件、264 处，纯标识符/文件名，不改逻辑）
   - 品牌串：MotoGPS -> SquareMini；MOTO_GPS（模块名）-> SquareMini
   - Bundle ID：org.example.motogps[.widgets/.uitests/.unittests/.navbridge/.navmode/...]
     -> org.example.squaremini...；App Group -> group.org.example.squaremini
   - URL Scheme：motogps:// -> squaremini://（Info.plist、ContentView、小组件深链三处同步）
   - Info.plist 键：MOTOGPSAmapKey/MOTOGPSGatewayBaseURL -> SquareMiniAmapKey/SquareMiniGatewayBaseURL
   - UserDefaults 键前缀：MotoGPS.* -> SquareMini.*（含 .v1 后缀的键名不变）
   - 跨进程字面量：CFMessagePort 名、CFPreferences 域、Darwin 通知名、dispatch queue 标签
     全部两侧同步改名。另有两个单边调试文件顺带改了名（不是契约，只有一端在用）：
     squaremini_diag.log 只有 App 写（AppModel.swift:2698/2712，本轮清理后行号已前移），
     squaremini_live_frame.jpg 只有 tweak 写（Tweak.xm:2317/2470），App 侧不读
   - 工程与文件：MotoGPS.xcodeproj -> SquareMini.xcodeproj（含 MotoGPS.xcscheme）、
     MotoGPSApp.swift、MotoGPS.entitlements、MotoGPS-Bridging-Header.h、
     MotoGPSWidgets.entitlements、MotoGPSUITests.swift 全部改名，pbxproj/project.yml 引用同步
   - 未改：MotoNav / MotoNavigationCore / MotoMark / kMoto* 等内部类型名（不属于 moto-gps）；
     上游仓库名 moto-gps-waveshare 与字体 .c 里的生成路径注释（属出处记录，改了会失真）
   - 上面「对应编译出的 IPA」那一行的文件名是本轮改名脚本一并改掉的，桌面上实际那个
     旧产物仍叫 …-MotoGPS.ipa，且仍是旧 Bundle ID；要拿到 SquareMini 版需重新构建。
   - 影响：Bundle ID 变了，等于换一个全新 App。旧 org.example.motogps 的偏好、App Group
     数据、已注册的 URL Scheme 不会自动带过来；桌面那份旧 deb  tweak 也找不到新 App，
     需用本包 tweak/ 重新打包安装。

2) logo 全量替换（设计稿：桌面 方屏导航-logo/）
   - AppIcon.png = 白底黑标；AppIcon-Dark.png / AppIcon-Tinted.png = 黑底白标（1024x1024，无 alpha）
   - LaunchMark@1x/2x/3x.png = 透明底黑标（启动背景 LaunchBackground 亮色是 0.949 浅灰）
   - LaunchMark-Dark@1x/2x/3x.png = 透明底白标（深色启动背景 0.035）
   - App/Design/MotoMarkGeometry.swift 按设计稿重写：圆角方框（512 viewBox 里 44…468、rx 104、
     描边 26）+ 折返路线（24 格空间 scale(12.4)、描边 2、肘部半径 3.5）+ 两端空心圆点；
     半圆用两段四分之一贝塞尔拼，避开 addArc 方向参数在 y 向下坐标里的歧义。
     已用同一套公式采样渲染与设计稿逐像素比对，差异 >40/255 的像素占 2.63%（仅描边端点差异）。
   - MotoMark.swift 去掉 Part.arrow（新标志没有箭头），其余调用点不变。
   - 开机画面仍是文字字标「小方屏」（shared/nav_ui/src/moto_nav_ui.cpp:10269），设备侧无位图 logo。
   - 注意：Info.plist 的 UILaunchScreen 只配了 UIColorName，没有 UIImageName: LaunchLogo，
     所以 LaunchLogo 这组图当前不会被启动屏使用——是否挂上去等你确认，本轮没动。

3) 小组件（platforms/ios/Widgets/GlimpseWidget.swift，218 -> 206 行）
   - 删掉「画面通道」那一格，以及只服务于它的 channelIsWiFi 读取与 squaremini://transport/toggle 深链
   - 加 .contentMarginsDisabled()（部署目标 16.0，SDK 支持），白底板真正铺满、四周不留系统底色
   - iOS 16 上主题格仍用 Link（点了会打开 App 执行切换），iOS 17 仍是 AppIntent 就地切换
【本轮追加：deb 源码（tweak）与固件侧（shared/）同步改名】

1) tweak 自身身份（tweak/Makefile、control、filter plist）
   - TWEAK_NAME：MotoNotifyBridge -> SquareMiniNotifyBridge（Makefile 里连变量前缀共 4 处）
   - 注入过滤器文件同步改名：tweak/MotoNotifyBridge.plist -> tweak/SquareMiniNotifyBridge.plist
     theos 是按 <TWEAK_NAME>.plist 找 filter 的，只改变量名不改文件名 = 装上去不注入任何进程。
   - control：Package com.example.motonotifybridge -> com.example.squaremininotifybridge；
     Name「Moto Notify Bridge」->「SquareMini Notify Bridge」；Version 仍是 1.4.0，没动依赖。
   - .github/workflows/tweak-build.yml 产物名 moto-notify-bridge-deb -> squaremini-notify-bridge-deb

2) App <-> tweak 共用的文件名，两侧同一轮改成同一串（否则读写两端对不上）
   - MotoNotifyBridge.spool -> SquareMiniNotifyBridge.spool   tweak 2 处 / App 2 处
     （App 端：PhoneNotificationBridge.swift:31 legacy 路径 + :49 自己容器内 Documents）
   - MotoNotifyBridge.log   -> SquareMiniNotifyBridge.log     仅 tweak 写，App 不读
   - MotoTouchGesture.spool -> SquareMiniTouchGesture.spool   tweak 2 处 / App 2 处（:190/:193）
   - MotoMediaState.plist   -> SquareMiniMediaState.plist     tweak 4 处 / App 2 处
     （App 端读取方是 AppleMusicRemoteController.swift:785/786，不是 PhoneNotificationBridge，
      第一轮漏了这一处，本轮补上）
   - MotoSBTouchDiag.txt    -> SquareMiniSBTouchDiag.txt      当时 tweak 2 处 / App 2 处
     （App 端读取方是 DeviceScreens.swift 里 AmapMirrorSection 的 touchDiagText，
      该视图零引用、已在「清掉死代码」那一轮随整个 AmapMirrorSection 删除；
      所以现在这个文件只有 tweak 写、App 不读，和 squaremini_diag.log 一样是单侧串）
   - MotoNavDiag.txt        -> SquareMiniNavDiag.txt          仅 tweak 写，App 不读
     核对结果：改名后的文件名字面量两侧逐字一致（除上面已说明变成单侧的 SBTouchDiag），
     旧名在全树 0 残留（只有本说明与另一份说明文件按历史名叙述）。

3) tweak 里有意保留的 Moto 前缀
   - C 层符号（MotoNavDiag() / MotoNotifyLog() / MotoMediaStatePaths() / kMoto* 等，
     Tweak.xm 里共 1087 处、267 个不同名字）是纯内部函数与变量名，既不写进文件系统
     也不出现在界面上，改名只有 churn 没有收益。文件名形态的旧串已确认为 0 残留。
   - 进程间真正的标识（CFMessagePort 名、Darwin 通知名、CFPreferences 域、
     applicationProxyForIdentifier 的 Bundle ID、dispatch queue 标签）上一轮已全部是
     org.example.squaremini.*，本轮未动。

4) 固件侧 shared/ 只改人类可读品牌串（5 处）
   - shared/offline_map/ATTRIBUTION.txt:1「MOTO GPS Jinan Offline Map」
   - shared/offline_map/jinan-v1.sql:1 注释「-- MOTO GPS offline map database v1.」
   - shared/offline_map/README.md:5 / README.en.md:7 里的「MOTO GPS iPhone 端」
   - shared/protocol/map-scene.v1.schema.json:4 "title":「MOTO GPS offline map scene v1」
     （四个 schema 的 $id 已在上一轮改成 …/square-mini/schema/…）
   - 三个 .sqlite 二进制里逐字节确认不含品牌串，无需重编数据库。

5) 固件侧有意不改的东西（重要）
   - moto_nav_ui.cpp/.h、moto/ble_protocol、MOTO_UI_* 宏、moto_ui_state_t 这类 C 符号与文件名
     全部保留：设备那边是 platforms/esp32/main/CMakeLists.txt 按路径与符号名逐个引用的，
     本机没有那份 ESP-IDF 工程，只改这一侧会让「逐文件一致、可直接覆盖固件工程」这个前提失效，
     覆盖回去就编不过。要连 C 符号一起换名，得在设备工程里同步做，那是另一次改造。
   - AppModel+Presentation.swift:45 里那句 caseInsensitiveCompare("MOTO GPS") 保留：
     它是给旧固件留的兼容映射（旧固件广播名仍是 MOTO GPS，界面上显示成「小方屏」）。
   - 固件里唯一含 gps 的界面字符串是 "ACQUIRING GPS"（通用状态词，不是品牌）。

6) 安装顺序提醒
   - 新 IPA 与旧 deb 已完全不兼容（Bundle ID、端口名、共享文件名全换了）：
     先装本轮重打的 SquareMini deb，再装新 IPA；只装其中一个会出现「通知/导航不回传」。
   - tweak 与 App 都靠 /var/mobile/Documents 这层公共目录交换数据，越狱设备上 rootless 路径不变。
【本轮追加：清掉死代码（transport 深链 + 全树零引用声明）】

1) 你点名的两处
   - ContentView.swift 的 .onOpenURL 路由里删掉 case "transport" 那 3 行（337 -> 334 行）。
     小组件里的「画面通道」格子上一轮已经删了，App 端这条 squaremini://transport/toggle
     深链没有任何入口，属于纯死路由。剩下的 device/display/theme/demo/place/default 六条没动。
   - AppModel.setWiFiMirrorEnabled 里那段只写不读的 App Group 写入删掉（含注释共 3 行）：
     它往 group.org.example.squaremini 写 squaredisplay.channelWiFi，但小组件侧的读取方
     （channelIsWiFi）上一轮已随那一格一起删除，全树 0 个读取方。函数本身和里面的
     WidgetCenter.shared.reloadAllTimelines() 都保留。
   - 只被这条深链调用的 toggleTransportFromWidget() 一起删掉。

2) 全树零引用声明清扫（迭代 5 轮到收敛：40 + 14 + 11 + 10 + 2 = 77 处 / 1774 行 / 15 个文件）
   判定办法：本机没有 Xcode，用「整树 token 计数」——某个名字在全树（含注释、字符串字面量、
   project.pbxproj、测试、说明文档）只出现 1 次、且那一次就在它自己的声明行上，就等于零引用；
   每条候选再换一套独立计数器复核一遍，确认 TOTAL=1 才删。每轮删完重扫，把新暴露出来的孤儿再删，
   直到不再出现新候选。这一条只覆盖「名字在全树唯一」的声明，它看不见的两类由第 3) 条补上。

   删掉的东西按来源分（体量大的标了行数）：
   - 早就进不去的设置页与预览卡：CarouselSettingsView(135)、CarouselAssetPicker(103)、
     CarouselPhotoCropView(98)、CarouselVideoTrimView(91)、CarouselLoopingVideo(+其 View)、
     SpeedFaceView(247)、AmapMirrorSection(65)、ChannelSettingsView(33)、FaceExpressionsView(33)、
     TransportChannelSection(44)、BootLogoPreview(47)、ClassicFacePreview(39)、SpeedFacePreview、
     DeviceSettingsSection、DevicePagesLink、DeviceSwipeModePicker、NavSamplingView、
     CameraRecordingIndicator、SlotRef、settingsLabel、timeText
   - AppModel 上没人再读的展示型属性：phaseTitle、canStartNavigation、searchBiasAvailable、
     themeBackgroundsSummary、bluetoothAmapStatusText、displaySupportsNotificationPage、
     displaySupportsGtaTheme、hasSamples、exportText
   - 自测/诊断入口：sendTestNotification、sendTestIncomingCall、sendNotificationClear
   - OBD 轮页开关链：setObdRoundPageEnabled、roundPageEnabled、pageKey、syncObdAdapterInfo、hasLiveData
   - 「下载离线地图」的残留（下载入口之前已按你的要求摘掉，这些是没有调用方的尾巴）：
     downloadOpenStreetMapCity、downloadOpenStreetMapRoute、startOpenStreetMapDownload、
     saveBundledRegion、createBundledPack、importPack、isCoveredByBundledMap、isInsideBundledShaanxi
   - 随 transport 深链一起断掉的切换链：switchTransportToWiFi(63)、switchTransportToBluetooth、
     requestTransportMode、requestBluetoothTransport、scheduleWiFiSwitchFallback、
     setBluetoothAmapNavigationEnabled
   - 轮播/开机图上传尾巴：uploadCarouselAsset(64)、carouselUploadTask、uploadBootImage、
     bootUploadTask、carouselSyncTask、syncCarouselToDisplay(50)、setFaceExpression、
     faceExpressionNames、bleValue、maxVideoSeconds
   - 其他零碎：restorationID、motoKicker、rgbData、faceVideoURL、clearGroup、midFaceFrameBytes、
     legacyFaceFrameBytes、tripTint、sep、addLeftElbow、supportsTraffic、fixtureID、roadAttribution

3) 第 6 轮补扫：token 计数看不见的两类，再删 235 行 / 3 个文件
   盲区一「名字撞车」。count / info / preview / save / clear / key / transition 这些成员名，全树本来就被
   SwiftUI 修饰符和集合属性大量占用，计数远大于 1，所以第 2) 条的口径照不到它们。改按「CarouselStore.xxx
   这种限定引用」重查，确认轮播界面删掉之后：
   - CarouselSettings.swift 只剩 side、frameBytes、rgb565 三样还有别处在用（CustomAssetStore、
     CustomAssetSettingsView、AppModel、ESP32BLECentral）；root/directory/info/frames/preview/videoURL/
     save/clear/key/count/videoFPS/maxFrames/renderVideoFrames 以及 CarouselSlotInfo、CarouselTransitionOption
     全部无人引用，197 行 -> 56 行。
   - 跟着断掉的还有 ESP32BLECentral.carouselToken / bumpCarouselToken：全树只有上面那几处轮播存储函数调它，
     读它的代码不存在。BLEThemeBackgroundError、uploadCustomAsset、uploadThemeBackground 仍在用，没动。
   盲区二「只写不读」，和你点名的 channelWiFi 那一行同一类。把全树 @Published/@AppStorage 按读、写分开数，
   清掉 9 个只剩赋值的排障属性连同写入点：
   - bleLatest、producerLatest：连带整条采样链（NavSamplingModel 类本体、navSampling 实例、
     bluetooth.onNavSample、navFrameReceiver.onSample 两处回调赋值）一起删，AppModel.swift 2980 -> 2915 行。
   - isSyncingCarousel、carouselSyncProgress、carouselSyncError（轮播同步状态，界面已删）。
   - mirrorPluginConnected、mirrorListenerReady、mirrorTouchCount（镜像排障状态，界面已删；
     onPluginHello 里的 Diag.log 保留）。
   - mapGatewayBaseURL（只被赋值，没人读；SurroundingMapStore 用的是同一个局部变量，不受影响）。
   - 顺带删掉 ESP32BLECentral 里的 BLECarouselError 枚举和 supportsCarousel 能力位（只写不读）。
   删完复检：AppModel 66 个 @Published/@AppStorage 全部有读、0 个只写不读；全树 80 个 .swift 括号栈校验
   全过；上述名字含 NavSamplingModel、carouselToken、BLECarouselError、supportsCarousel 全树 0 残留。
   注释也顺手改成事实：AppModel 里蓝牙转发高德那段的「设置页关掉后写回 false」（开关已删，现在这个键
   只剩启动读一次，没存过的一律默认开启）、ESP32BLECentral 里「用户手动点切到 Wi-Fi 通道」（该入口已删，
   setWiFiMirrorEnabled 保留待接）、CustomAssetStore 里「抽帧复用 CarouselStore.rgb565/renderVideoFrames」
   （renderVideoFrames 已删）。
   有意保留的两样：一是 onNavSample / onSample / onListenerState 这几个回调在桥接层里的**声明**（只是现在
   没人赋值，属于适配层 API，删要连累 .h/.mm 协议文件，风险不值）；二是各文件顶部因此用不到的 import
   （例如 CarouselSettings 的 AVKit、PhotosUI、SwiftUI）。删 import 我在这台机器上无法编译验证，最多让
   Xcode 多几条 unused import 警告，所以没动，你要清我再按文件逐个来。

4) 有意没删的
   - WiFiNavSender.switchBackToBLE()：它是全树唯一记录「MWB1」这条 4 字节切回蓝牙通道指令的地方，
     shared/ 固件源码和文档里都搜不到 MWB1，删掉这条协议知识就断了。目前确实没有调用方
     （调用方 switchTransportToBluetooth 本轮已删），留着不影响编译。
   - 系统协议见证方法不算死代码：urlSession(...)、getSnapshot/getTimeline（Widget 的
     TimelineProvider）、dismantleUIView、gestureRecognizerShouldBegin——计数同样是 1，
     但它们是给系统回调用的，全部保留。
   - SPM 侧 platforms/ios/Sources/MotoNavigationCore 的 public API（NavigationSession 等）、
     Tests 目标、Widgets 扩展整体没动：project.yml 是按目录收源码的，删整文件要连 pbxproj 一起改，
     而且测试目标是独立 target。
   - 一个文件都没删，所以 project.pbxproj 不用改，源码树仍是 204 个文件。

5) 删完之后的功能影响（第 2) 条说 4 处，第 6 轮又添 3 处），要恢复哪一样说一声，我按备份单点还原
   - 触点诊断：App 侧读 SquareMiniSBTouchDiag.txt 的入口原本挂在 AmapMirrorSection 里（该视图
     本轮之前就已经进不去了）。现在这个文件只有 tweak 写，App 不再展示。
   - 「蓝牙转发高德导航」：bluetoothAmapNavigationEnabled 这个标记的读取方还在（AppModel
     setWiFiMirrorEnabled 里会用），但它的 setter setBluetoothAmapNavigationEnabled 只被那个
     死视图调用过，已一并删除；也就是说这个开关目前只能靠旧 UserDefaults 值带进来，界面上拨不动。
   - 轮播素材与开机图上传：uploadCarouselAsset / uploadBootImage 零引用（自定义素材走的是
     uploadCustomAsset，主题背景走 uploadThemeBackground，这两条都还在、没动），所以
     本轮删的是重复的旧通路，不影响现有上传能力。
   - 传输通道切换：switchTransportToWiFi / switchTransportToBluetooth 以及 BLE 侧
     requestTransportMode / requestBluetoothTransport 随那条 transport 深链一起删了。
     通道本身还是靠 Wi-Fi 投屏开关（setWiFiMirrorEnabled，仍在）和固件侧 NVS 启动分区走。
   - 轮播素材的本地存储层整块没了：slot 目录、clip.mov、过渡动画选项、按 videoFPS 抽帧的函数都在第 6 轮
     删掉（CarouselSlots 这个目录现在没有任何代码会创建或读取）。要恢复轮播，得把 CarouselSettings.swift
     和 uploadCarouselAsset、syncCarouselToDisplay 一起从备份还原，只还原界面不够。
   - 采样诊断链路没了：bluetooth.onNavSample、navFrameReceiver.onSample 不再有人赋值，投屏帧率与高德采集
     帧率的实时采样数字从此在 App 里看不到了（Diag.log 落盘的那份日志没受影响）。
   - 排障三兄弟没了：mirrorPluginConnected / mirrorListenerReady / mirrorTouchCount 的写入点删掉，
     插件是否注入、本地 47823 是否就绪、方屏手势到达次数这三个数不再在界面上显示。

6) 本轮校验
   - 第 6 轮另加两套口径：文件内可达性闭包（找 CarouselStore 那种孤岛）+ @Published/@AppStorage 读写
     分布（找只写不读），两套复检结果都是 0 命中；撞名成员只剩 SwiftUI/UIViewRepresentable 的见证方法
     （makeUIView / updateUIView / makeBody），这些必须留。
   - 80 个 .swift（含本轮新增的 CarStage.swift）：CRLF 统一、花括号/圆括号/方括号配平差均为 0；被删的 77 个名字全树 0 残留；
     squaredisplay.channelWiFi、toggleTransportFromWidget、case "transport" 全树 0 命中。
   - 本机没有 Xcode/theos，上面全是机械校验（结构配平 + 引用计数 + 逐块人工核对首尾行），
     不等于编译通过。真机编译若报 cannot find 'X' in scope，把名字发我，我按删除前的备份单点还原。
【本轮追加：首页顶部建模可以切换（3D 方屏 ↔ 3D 凡尔赛 C5 X 车模）】

1) 动到的文件（源码树 204 -> 206，project.pbxproj 本轮要改）
   - 新增 platforms/ios/App/Models/Versailles_C5X_silver.usdz（31.48MB / 33,012,817 字节，桌面
     凡尔赛C5X_太空银 目录里那份 iOS 首选包，逐字节拷贝，sha256 前 16 位 1777afdc517a95a2，
     与源文件一致）。几何是 USDA 纯文本，zip 压得动（在源码包里只占 12.32MB），整包 IPA 源码
     因此从 46.6MB 涨到 58.9MB；装进 .app 之后仍是解开的 31.5MB，桌面上那份 42MB 的 IPA 是
     加车模之前编译的（sha 1cc6b594…），重新编译后体积预计在 54MB 上下。
   - 新增 platforms/ios/App/Design/CarStage.swift：CarStage（SwiftUI hero）+ CarSceneView
     （UIViewRepresentable）+ CarStageController（SceneKit 机位、手势、转台、后台解包）。
   - 改 platforms/ios/App/Screens/HomeScreen.swift（420 -> 472 行）：hero 从写死
     LiveDeviceStage 改成 heroStage 二选一，右上角浮一对「方屏 / 车模」小开关
     （HomeStageSwitch，用现成的 motoGlass + MotoPressableStyle，不新增一行高度）。
   - 改 project.pbxproj：CarStage.swift 进 Sources、usdz 进 Resources、App 组下新增 Models 子组，
     共 5 处登记（PBXBuildFile x2、PBXFileReference x2、分组与构建阶段各 1）。
     project.yml 不用改——xcodegen 按目录收 App/ 下的源码和资源，Models 子目录会自动带上。
   - 改 THIRD_PARTY_NOTICES.md：补车模署名（3D Warehouse「2022 Citroen C5 X」by Ghøst + 链接）。

2) 切换与开关
   - 选的是哪台记在 squaredisplay.HomeStageCar（false=方屏，true=车模），冷启动保持，
     默认仍是方屏，首页其它部分（搜索、状态胶囊、重启按钮）逻辑一点没动。
   - 车模这台吃同一个 3D 总开关 squaredisplay.ThreeDStage：关掉或者 usdz 不在包里、
     或者解包失败，就退回 Assets.xcassets 里已有的 C5XCar 线稿，hero 不会空着。
   - 系统「减弱动态效果」开着时不自动转台，只剩手动拖。

3) 相对模型作者那份 C5XTurntableView.swift 改了四点（摄影棚立方体贴图和材质参数原样保留）
   - 背景从深灰改成透明，融进 Moto.canvas。
   - 解包从 init 里挪走：先等 240ms 让首帧/转场跑完，再到 global 队列解析 USDA 与合成
     6 面环境贴图，回主线程挂载后淡入。31.5MB 文本几何在主线程解析会把首页直接卡死。
   - 机位距离不再写死 9.4，改成按包围盒半尺寸和当前画幅算；横向取「转到任何角度都不出界」
     的对角半宽，所以自动转台时不会忽远忽近。zNear/zFar 跟着距离走，模型单位变了也不会裁掉。
   - 去掉双指缩放，只保留横向拖动，并和方屏那台共用同一条手势门槛（横向速度占优才接管，
     纵向留给页面滚动）。解好的节点和环境贴图缓存在静态属性上，来回切不重复解包（clone
     共享几何与材质）。

4) 只动了 iOS，固件侧一个字没改
   - 交付目录里的 lvgl/c5x_gltf_rotate.c 和两个 .glb 没有进包：ESP32-S3 跑不动这份满精度
     模型（作者自己估的显存约 45MB，8MB PSRAM 的板子不够），方屏那侧的开机车模继续用
     原有的 2D 位图（C5X 车模 / 镂空车模两个槽位，shared/nav_ui 不动）。

5) 本轮校验（仍然只是机械校验，本机没有 Xcode）
   - 80 个 .swift：CRLF 统一、括号栈（含字符串与注释感知、\(...) 插值两侧一起抹）配平差全 0；
     故意删掉一个右括号的负对照能报「未闭合 {」。
   - project.pbxproj：1217 -> 1233 行，改前花括号 265/265、圆括号 95/95，改后 270/270、96/96
     仍然配平，5 处登记逐一核对过上下文。改前的那份就是 work/dead_bak/project.pbxproj.car.bak
     （已确认与清理前备份包里的 pbxproj 逐字节相同），HomeScreen 改前面在
     work/dead_bak/HomeScreen.swift.car.bak，两处都能单独还回去。
   - usdz：拷贝前后 sha256 一致，PK 头与 30 个成员清单未动（仍是 STORE 不压缩，
     符合 AR Quick Look 规范，所以没法再压）。
   - HomeScreen 三处改动（@AppStorage、hero/heroStage、HomeStageSwitch）逐块核对，
     原有 topBar/searchRow/deviceStatusPill 的层级与搜索态收起逻辑保持原样。
   - 需要说清楚的边界：CarStage.swift 与 HomeScreen 的改动只过了上面这些机械检查，没有做
     编译验证（这台 Windows 上没有 macOS/Xcode，顶部标注的 BUILD SUCCEEDED 是加车模之前的
     那次构建）。首次编译如果报 SceneKit API 或 Float/SIMD3 类型推断的错，把报错原样贴过来，
     我在这份基线上改；源码树本身不需要你再手动加文件。

6) 还没做、你可能想要的
   - 车模没有在界面上显示署名行（现在只有 THIRD_PARTY_NOTICES.md 和代码注释）。要按
     3D Warehouse 的建议在设置页加一条可见署名，说一声我加。
   - 首页以外的位置（我的方屏 sheet、导航页）仍然只有方屏那台建模。
   - 模型是 318,815 面满精度、没减面。老机型（A11/A12）首帧解包大概 1~2 秒，如果嫌慢，
     可以用那份 nohdr GLB 重新导一版减面 USDZ，包体和显存都能降一大截。
