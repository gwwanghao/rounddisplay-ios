ESP-Mosaico 480×480 方屏改造 IPA 源码 —— 已修复可编译版标注
========================================================

【来源与标注】
- 基于用户提供的原始压缩包：
  ESP-Mosaico方屏改造_IPA侧源码_480x480_黑壳橙键白字_20261228.zip
  解压并修复后重新打包（原始压缩包未做任何修改）。
- 编译验证共五次，都过了：
  1) 本机 macOS + Xcode 14.2（Swift 5.7，iOS 16.2 SDK）：当时那份树 BUILD SUCCEEDED，
     出包 ESP-Mosaico-480x480-方屏改造-SquareMini.ipa（约 42 MB），
     包内 Payload/rounddisplay.app，SHA-256 1cc6b594bd548afc341122853f4d94266b0a6f1cd9ae22599637debbe4a6aca9。
     注意那次是「改名/车模之前」的树，而且 Xcode 14.2 编译器版本低于 5.9，凡是包在
     #if compiler(>=5.9) 里的行根本没参与编译 —— 下面 DeviceStage 两条就是这么漏过去的。
  2) 2026-12-30 云端 GitHub Actions 全量编译（本轮交付的这 206 文件树）：BUILD SUCCEEDED。
     run 52691121669 / 标签 ios-build/carswitch-1230l / 提交 4e6b25bb28b1，
     构建机 macos-26-intel（Xcode 26.6，iPhoneOS 26.5 SDK），Release、真机 arm64 单切片、无签名。
     出包 carswitch-1230l.ipa，53.96 MB（56,582,725 字节），
     SHA-256 a7ea8cc1009de42fb13f36921be68708b50f75056225b129ab0d28da5814d0b8，
     包内 Payload/squaredisplay.app（可执行 squaredisplay 8.4MB）+ PlugIns/SquareMiniWidgets.appex，
     Versailles_C5X_silver.usdz 31.5MB 已在 .app 内，CFBundleIdentifier = org.example.squaremini，
     版本 0.4.6 (138)，MinimumOSVersion 16.0，URL scheme squaremini。已放桌面「最终源码」。
   3) 2026-12-30 下午 carswitch-1230m（首页 UI 五项，见文末同名章节）：BUILD SUCCEEDED。
      run 52696255690 / 提交 81e200caf40c / macos-26-intel（Xcode 26.6，iPhoneOS 26.5 SDK），
      Release、真机 arm64 单切片、无签名。出包 carswitch-1230m.ipa，53.97 MB（56,592,367 字节），
      SHA-256 4c500dd180252f3519616f6fd9607312875e49f02244f6ab7410e3f8440fc943，
      主 App org.example.squaremini / 小方屏 / 0.4.6(138) / minOS 16.0 / scheme squaremini，
      组件 org.example.squaremini.widgets，usdz 在位，cputype 0x100000c（arm64）+ MH_EXECUTE。
      与 1230l 对比：Assets.car 1,449,160→1,448,968、主二进制 8,812,832→8,820,856、
      组件二进制 254,376→271,112，三处都变，排除了缓存复用旧包。
   4) 2026-12-30 傍晚 carswitch-1230n（第二轮三处微调，见文末章节）：BUILD SUCCEEDED。
      run 52700037444 / 提交 3bd93208aede / 同一台 macos-26-intel，同样 arm64 无签名。
      出包 carswitch-1230n.ipa，53.97 MB（56,593,014 字节），
      SHA-256 16837c3c76a24b57ff4824957c6e49d7f1b6e393d61ed412dc045c3127015087，
      bundle / 版本 / minOS / scheme 与上一包一致。与 1230m 对比：主二进制
      8,820,856→8,821,224、组件二进制 271,112→269,608（本轮动的两个 swift 都在里面），
      usdz 33,012,817 字节逐字节未变（本轮没碰资源）；Assets.car 大小相同但哈希不同，
      那是 actool 输出的不确定性，不是图标又改了 —— 图标本轮没动。
   5) 2026-12-30 晚 carswitch-1230o（第三轮四件事，见文末章节）：BUILD SUCCEEDED。
      run 52706640984 / 远端头 2f9780fab5af / 同一台 macos-26-intel，同样 arm64 无签名。
      出包 carswitch-1230o.ipa，53.97 MB（56,596,130 字节），
      SHA-256 832675eec696a674ef61036e3f44c40c30067f68598308768d977df27182e8ba，
      bundle / 版本 / minOS / scheme 与上一包一致。与 1230n 对比：主二进制
      8,821,224→8,825,032、组件二进制 269,608→282,504（小组件六键和进度条重写都在包里），
      usdz 33,012,817 字节逐字节未变（本轮只改运行时取色，没动模型文件）；Assets.car
      大小仍是 1,448,968、哈希不同，还是 actool 的不确定性。组件二进制里查得到
      squaremini://gateway / device / demo 和「演示 设备 网关」三个标题，而 1230n 的
      组件二进制里查不到 gateway/device —— 六个入口确实进了包，不是复用旧产物。
   6) 2026-12-30 晚 carswitch-1230p（四轮四件事，见文末章节）：BUILD SUCCEEDED。
      run 52714557443 / 远端头 a7992a5c2c80 / 同一台 macos-26-intel，同样 arm64 无签名。
      出包 56,595,142 字节，SHA-256 bce708b2e3fc387bb3e2357c26f02c4fc822ce0316d46956bc332e6ab36cd72b，
      交付名 squaredisplay-0.4.6-1230四轮-车道上移与进度条方向.ipa。与 1230o 对比：主二进制
      8,825,032→8,827,064（圆点删除 + progress_dir 一整套都在里面），组件二进制仍是 282,504
      （四轮没动小组件），usdz 仍是 33,012,817（四轮只改运行时打光，没动模型文件）。
   7) 2026-12-30 深夜 carswitch-1230r（五轮最终版，见文末章节）：BUILD SUCCEEDED。
      run 52726649885 / 远端头 2bbc77cb76b1 / 同一台 macos-26-intel，同样 arm64 无签名。
      （第一次 attempt 排队满 15 分钟没排到机器、build job 被 GitHub 取消，rerun-failed-jobs
      之后 attempt 2 一次跑通，Build IPA 步骤约 6 分钟。）
      出包 56,595,179 字节，SHA-256 8d480c7bb929e7a2a21c202c01776f4406760dc2a3d42a6c41bd1f1ce563fa56，
      交付名 squaredisplay-0.4.6-1230五轮-进度条锚点与墨彩改名.ipa。
      与 1230p 对比：主二进制 8,827,064→8,827,224；组件二进制仍是 282,504 但 CRC 变了 —— 五轮在组件里
      只有「MotoNav → 墨彩」这一处展示文案，两个词等长，所以体积不动、内容动；
      Assets.car 仍是 1,448,968、CRC 也变了（重编译的非确定性，五轮没动任何图片资源）；
      usdz 33,012,817→33,012,837，多的 20 字节全在 default.usda 里 Object_34 那一行矩阵（前牌加长）。
      本轮更早还有一次 carswitch-1230q（run 52723331706，提交 1cbf462fbeca，56,595,182 字节，
      SHA-256 12a8b40381d0965c2fc8c83fe4dc718e521873c236f701cc550391e4d6621371）：与 1230r
      逐条目比过 CRC，除主二进制之外全部相同（组件 / Assets.car / usdz / Info.plist 都一样），
      差别就是「墨彩主题的车道 y」那一处 —— 那处上移推上去之后逐像素复查发现会与测速牌打架
      （详见文末第五轮第 4 条），已撤回，所以 1230r 才是最终版，1230q 只在桌面留作预览
      （文件名带「预览」）。
   8) 2026-12-31 凌晨 ios-build/carswitch-1230u（六轮两项 + 七轮六项 + 游标锚点修正，见文末两节）：BUILD SUCCEEDED。
      run 52861837746 / attempt 1 / 远端头 06cb8ad575be / 同一台 macos-26-intel，同样 arm64 无签名，
      日志里 31 个步骤全绿。前一个标签 carswitch-1230t（run 52860132064 / 远端头 71ab3a04c1dc）也是
      BUILD SUCCEEDED，六轮两项与七轮前五项都在里面，只有当前位置游标的落点算错
      （取成折线起点，见文末第七轮第 2 条），所以本标签是它的替代版，两版只差这一个文件。
      出包 56,606,427 字节，SHA-256 1b47239b4d76c935118b568ab619f11d532c516733817de61889815d5af53f90，
      交付名 squaredisplay-0.4.6-1230七轮-墨彩单条进度与游标与图标缩20.ipa。
      与 1230r 逐条目比过：主二进制 8,827,224 → 8,826,064（六轮七轮八处 UI 改动都在里面）；组件二进制
      282,504 → 282,504（六轮七轮没动小组件一行代码，差异是重编译噪声）；Assets.car 1,448,968 → 1,467,400
      （本轮换了 AppIcon 三张 1024 图，car 必然变）；usdz 仍是 33,012,837 且 CRC 不变（车模改的是
      SceneKit 运行时取色，不是模型文件）。
      排队说明：六轮那个标签 carswitch-1230s 的 attempt 1 在 15 分钟上限内没排到 mac 机器，
      build job 被 GitHub 取消且零步骤，没有出过包；所以六轮改动没有独立 IPA，与七轮一起
      并入本标签构建。本轮同样先排了一次队（attempt 1 才跑通）。
      出包之后分支头又走了一个纯注释提交 f38c6a186947：把注释里一个臆造出来的固件符号名换成真实位置
      （moto_nav_ui.cpp update_route_geometry() :3839 那段 count < 2 → nav_marker 置 HIDDEN），删掉所有 // 行
      后与构建用那份逐字节一致，不动二进制，所以 ios-build/carswitch-1230u 仍是这份源码的产物、无需重编。
      再往后还有一个只动固件的提交 2bdb75700961：navigation_layout() case 0 内部按 theme 给墨彩
      （nav_style 20）单开一条车道尺寸分支（lane_height 34 → 38、lane_gap 57 → 55，墨黑不变），
      用来把设备端和手机端预览对齐。shared/nav_ui 不参与 iOS 编译，所以 1230u 的二进制依旧
      是这份源码的产物，同样不必重编。
- 构建脚本自检通过：二进制内不含「暗夜象牙」字符串。

【为兼容 Xcode 14.2 仅修改了以下 3 个源文件（不改功能与视觉样式）】
1. platforms/ios/App/Design/DeviceStage.swift（3D 展示模型，共修复 18 个编译错误）
   - addSlab(...) 调用处 10 处参数顺序修正：把无标签参数 material 放在 offset: 标签参数之前，
     符合函数签名 (z plateZ: Float, _ material: SCNMaterial, offset: SIMD2<Float> = ...)。
   - material.writesToDepth、text.isFlattened 当时按「iOS 17 才加入 SDK」的理解加了
     #if compiler(>=5.9) 保护。这个判断是错的：这两个成员在 SceneKit 里只有 macOS 有，
     iOS SDK 上一直不存在，条件编译对 Xcode 14.2 只是「恰好跳过」。12-30 云端 Xcode 26.6
     把这两行放进来编，立刻报错，现已连行带 #if 一并删掉（同处还有 renderer.size = CGSize(...)，
     iOS 上 ImageRenderer.size 也不存在，一并删）。功能不受影响：透明边框的绘制顺序仍由
     既有的 transparencyMode = .dualLayer 保证，面板贴图尺寸由 nativeFace 的
     .frame(480×480) 配 renderer.scale = 1 决定，光栅尺寸和删之前一样。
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
     —— 12-30 实测印证：carswitch-1230l.ipa 53.96 MB。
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

5) 本轮校验（机械校验 + 12-30 云端真编译）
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
   - 边界说明（已更新）：CarStage.swift 与 HomeScreen 的改动当时只过了上面这些机械检查，
     本机没有 macOS/Xcode。这批代码后来在 12-30 的云端构建里真编过了，共暴露并修掉 11 条
     编译错误（见下一节【12-30 云端构建】），最终 BUILD SUCCEEDED 出包。所以这份树不是
     「只做了静态检查」，是完整编过并落过包的。

6) 还没做、你可能想要的
   - 车模没有在界面上显示署名行（现在只有 THIRD_PARTY_NOTICES.md 和代码注释）。要按
     3D Warehouse 的建议在设置页加一条可见署名，说一声我加。
   - 首页以外的位置（我的方屏 sheet、导航页）仍然只有方屏那台建模。
   - 模型是 318,815 面满精度、没减面。老机型（A11/A12）首帧解包大概 1~2 秒，如果嫌慢，
     可以用那份 nohdr GLB 重新导一版减面 USDZ，包体和显存都能降一大截。

【12-30 云端构建（GitHub Actions）实测记录】
- 触发方式：推分支 app/mosaico-480-1228 后打 ios-build/* 标签，流水线 .github/workflows/ios-build.yml
  的 pick-runner 从 builder.json 的 ios.runner 读构建机，build 任务 90 分钟超时，出无签名包。
- 构建机为什么换：12-28 起 macos-latest / macos-15 / macos-15-arm64 排队 14 分钟以上都拿不到机器，
  run 在 15 分钟整被 GitHub 判超时取消（报 "not acquired by Runner of type hosted"）。用一次性矩阵
  探池实测：macos-15-intel 与 macos-26-intel 5~7 秒起 Job，macos-26-large 等 *-large 在免费计划
  直接失败。所以 builder.json 的 ios.runner 定成 macos-26-intel（macOS 26.7.3 / x86_64）。
  坑：流水线里 setup-xcode 写的是 xcode-version: latest-stable，在 macos-15-intel 上会解析到
  Xcode 26.3 + iPhoneOS 26.2 SDK（不是那台机器自带的 16.4）；macos-26-intel 上是 Xcode 26.6 + 26.5 SDK。
- 一共跑了 6 轮标签才绿（carswitch-1230 → 1230l）。每轮真实错误都修在源码里，没有靠改流水线绕过：
  1) GlimpseWidget.swift:105 —— themeTile 这个自定义 `-> some View` 函数里顶层 if/else 两个分支
     类型不同（Button(intent:) vs Link）。body 有隐式 @ViewBuilder，自定义函数没有，补 @ViewBuilder。
  2) CarStage.swift 6 条：SCNCamera 在 iOS SDK 没有 wantsColorCorrection/colorCorrection（删这 3 行，
     色温本来由程序化 cubemap 决定）；camera.zNear/zFar 是 Double 而 distance 是 Float（显式
     Double(distance)）；Int 没有 rounded()（改成先对浮点取整再转 Int）。
  3) 11 条基线错误，全在 12-25/12-28 圆屏→方屏移植时重写的三个文件里：
     - DeviceStage.swift 3 条：见上文对 writesToDepth / isFlattened / renderer.size 的更正。
     - MotoMarkGeometry.swift 6 条：routeCenterline/dotsCenterline 的 path 被以 inout 传给
       addQuarter/addDot，声明 let 改 var；ringCenterline/routeOutline 只调非 inout 方法，保持 let。
     - SettingsSheet.swift 2 条：settingsVehicleSummary 这个自由函数读 AppModel 的 main-actor
       属性 obd.status / vehicleProfile，函数标 @MainActor（两个调用点都在 View 里，本就是 main actor）。
- 一个必须承认的判断失误：这 11 条我最初归因成「Xcode 版本差」，理由是 12-16/12-18 两轮成功构建
  0 error。这个是错的——换成同为 Xcode 26.6 的 macos-26-intel 后 11 条一条不少地复现，再把 12-18
  的绿版本（6633d75e）和当前树逐文件 diff，才看清这三个文件在移植中被重写过（DeviceStage 606 行差异、
  MotoMarkGeometry 162 行、SettingsSheet 1423 行），而重写那段时间构建机一台都没抢到，代码从未进过
  编译器；12-18 的 DeviceStage 在那个位置只有 renderer.scale = 1，没有这三行。也就是说错误是代码的，
  不是工具链的，只是被排队问题压到了现在才暴露。
- 交付一致性：构建树与这份交付树逐文件对齐（远端 206 个 blob / 本地 206 / 失配 0）。唯一的差异是
  行尾——仓库没有 .gitattributes，git 存的是 LF、工作区签出是 CRLF，代码内容一致。

【12-30 下午 首页 UI 五项调整（carswitch-1230m）】
用户提了五点，全部改在这个交付树里，没有动别的文件；改动文件 5 个：
platforms/ios/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png、
platforms/ios/App/Screens/HomeScreen.swift、platforms/ios/App/Design/CarStage.swift、
platforms/ios/App/Design/DeviceStage.swift、platforms/ios/Widgets/GlimpseWidget.swift。
推送后远端树仍是 206 个 blob，与本地逐 blob 对齐、失配 0。
远端分支的提交链是：81e200caf40c（这五项，触发 carswitch-1230m 构建）→ 081c8fba09e4
（只改 README，不打 ios-build 标签，免得白烧 macOS 分钟数）→ abf2d3202c26（又是只改
README）→ 3bd93208aede（第二轮三处微调，触发 carswitch-1230n）。所以本包的说明比
1230m 那个构建提交新，代码文件则与 3bd93208aede 逐 blob 相同。

1. 软件图标换黑底白标
   - 做法：把 AppIcon.png 整份替换成包内已有的 AppIcon-Dark.png 内容（34,540 字节，同一张
     黑底白标图），Contents.json 一个字没改 —— 三套外观（普通/暗色/着色）本来就指向三个文件，
     只换普通外观那一份的像素。
   - 实测（脚本解 PNG 后取像素，不靠肉眼）：1024×1024、color type 3 通道 RGB，四角全为
     #000000，正中心 #FFFFFF（白色标志），AppIcon.png 与 AppIcon-Dark.png 的 SHA-256 相同
     （58687b3b…）。产物侧 Assets.car 尺寸与哈希都变了，证明编进去了。

2. 方屏/车模切换按钮并入「方屏已连接」那一行
   - 原来 hero 是「建模区 + 浮层开关」的结构，现改成 hero 只剩 VStack(spacing: 4)：建模区
     .frame(height: heroHeight)，下面一行 HStack(spacing: 10){ deviceStatusPill; Spacer(minLength: 8);
     HomeStageSwitch(showsCar: $showsCarStage) }。状态胶囊占左、切换开关占右，同一行并排。
   - 建模区本身不再压任何浮层，所以 hero 在搜索态的收起逻辑（.frame(height: isSearching ? 0 : nil)
     + .clipped()）照旧，SceneKit 那台不会被重建；UserDefaults 键 squaredisplay.HomeStageCar 不变。

3. 车模：变大一点、位置靠下一点、不再越转越亮、银色重写
   - 变亮的原因：SCNCamera.wantsHDR 之前是 true，HDR 自动曝光会追着高光跑 —— 车转到反光多的
     角度就一路加亮，看着像被太阳晒爆。改成 wantsHDR = false，曝光全程恒定（方屏那台一直是
     false，所以它没这个现象）；同时平行光 key.intensity 380 → 300、
     lightingEnvironment.intensity 0.9 → 0.62。这是「越转越亮」的根因修复，不是压亮度掩盖。
   - 太空银取色：官方色卡 RGB 没检索到可靠数值（搜索结果全是媒体图，取样又被现场光照污染 ——
     门板阴影处取到 #716F6C，车身反光区取到偏天的 #99A8BB，都不是漆本身）。所以按 USDZ 里
     车漆材质自己的明度区间定了一个中性偏冷的浅银灰 sRGB #B8BDC2（184/189/194），并明确这是
     推断值而非官方数值；如果你手上有官方色卡数值，改 retintBodyPaint 里那一个 UIColor 即可。
   - 实现：mount() 里挂上转台前调 retintBodyPaint(model)，按着色器签名筛材质（metalness >= 0.9、
     roughness <= 0.20、三通道均值 0.40~0.85、最大最小差 <= 0.06）只重涂车身漆；轮胎（近黑）、
     玻璃、红色尾灯、蓝色饰件、带贴图的材质都不会命中。金属度与粗糙度保留导出值，反射仍由
     程序化摄影棚 cubemap 提供。为什么按数值而不是名字筛：这个包是 Three.js USDZExporter 导的，
     网格名是通用的，材质只有 /Materials 里的 def Material "Material_N"，没有语义名。
   - 大小与位置：机位系数 1.12 → 1.06（画幅里大一点但不裁车尾），新增 lift = distance * halfV * 0.20，
     相机 look(at:) 的目标点抬高 lift，整台车因此在画面里下移、落到接地阴影上方；接地阴影宽度
     0.34 → 0.38 跟着车变大。

4. 方屏 3D 也加自动旋转
   - DeviceStageController 之前只有 idle 时的浮动动画，没有自转。现加 spinTimer/lastSpin/dragging
     三个字段和 startSpinIfNeeded()/stopSpin()/spinTick()：30Hz 主 runloop Timer 每帧
     turntable.eulerAngles.y -= delta * 0.13（比车模的 0.16 慢一档，方屏正面有字，转太快读不清）。
   - 和手势/开关的关系：applyPending() 建完场景后调 startSpinIfNeeded()；setIdleMotion(false) 会
     stopSpin()，所以「三维展示」关掉时不会偷偷转；handlePan .began 里 dragging = true + stopSpin()，
     松手后延时 1.2 秒再 startSpinIfNeeded()，避免刚拖完立刻自己转起来。dismantleUIView 里补
     coordinator.stopSpin() 防定时器泄漏。
   - 为什么用 Timer 而不是 SCNAction/repeats 动画：两台建模都是 isPlaying = false +
     rendersContinuously = false 的按需渲染，只有关键帧驱动的持续动画才画得动，但那样会一直占 GPU；
     改 node transform 本身就会触发重绘，所以用主 runloop 定时器驱动，静止时完全不画。
   - SCNTransaction.completionBlock 是 nonisolated，在里面重启 main-actor 状态在严格并发下报错，
     所以延时恢复用 Task { try? await Task.sleep(...) }（继承 MainActor 隔离）。

5. 小组件布局上下空白
   - GlimpseWidget 的中号组件原来是「外层 .scaleEffect(0.85) + 固定高度」，缩放后上下必然留白。
     去掉 scaleEffect，controlTile/themeTile 的参数从 height: CGFloat 改成 stacked: Bool：
     中号两个 tile 横向并排（HStack(spacing: 8) + .padding(6)，stacked: true 走竖排内容），
     小号纵向两个（VStack(spacing: 6)，stacked: false 走横排内容）。
   - tileLabel 按 stacked 分两种排法：竖排是图标 21pt + 文字 12pt、间距 7；横排是图标 17pt 放进
     .frame(width: 22) + 文字 13pt + Spacer(minLength: 0) + .padding(.leading, 10)。两种都在外面
     .frame(maxWidth: .infinity, maxHeight: .infinity)，圆角填充/描边不变 —— 让内容撑满 tile，
     而不是靠缩放假装撑满。themeTile 的 @ViewBuilder 和 iOS 17 分支结构原样保留。

仍需你在设备上判定的（构建只能证明编得过，证明不了好看）：车模下移的量够不够、#B8BDC2 这个银
和你的实车是否对得上、方屏自转 0.13 rad/s 是快是慢、小组件在小号尺寸下文字有没有挤。

【12-30 傍晚 第二轮 UI 微调（carswitch-1230n）】
真机看过 1230m 之后又提了三条，只动 3 个文件，远端树仍是 206 blob、与本地逐 blob 失配 0。

1. 车模再大一点、颜色太深看不清细节 —— platforms/ios/App/Design/CarStage.swift
   - 大小：机位系数 1.06 → 0.94（画面里大约 13%）。同时把视点抬高量 lift 从
     distance*tan(fov/2)*0.20 收到 *0.16：放大之后下沿本来会被画幅裁掉，收一点才留得住
     车底；接地阴影跟着车放大（宽 0.38 → 0.42、下移 0.42 → 0.44）。
   - 太深：车漆重写值 sRGB #B8BDC2 → #CCD2D7。上一档是我按 USDZ 自身明度区间推的，
     关掉 HDR 自动曝光之后没有原来的「加亮」补偿，就显得发灰偏深，钣金转折和型线读不出。
     仍然没有官方色卡数值可依据，这一版同样是推断值，改的只有 retintBodyPaint 里那一个 UIColor。
   - 补光：lightingEnvironment.intensity 0.62 → 0.85、平行光 key.intensity 300 → 400。
     这两项和「越转越亮」无关 —— 那个根因是 SCNCamera.wantsHDR 的自动曝光，1230m 已经关掉，
     现在抬的是固定强度，画面不会随角度累积变亮。材质 metalness/roughness 一律没动。
2. 状态胶囊与建模切换按钮 —— platforms/ios/App/Screens/HomeScreen.swift
   原来是 HStack(spacing: 10){ 胶囊; Spacer(minLength: 8); 开关 }，一个贴左一个贴右，看着像
   各管各的。现在是 HStack(spacing: 14){ Spacer(minLength: 0); 胶囊; 开关; Spacer(minLength: 0) }，
   两个控件作为一整组水平居中、中间固定 14pt。hero 高度、搜索态收起、UserDefaults 键都没动。
3. 小组件内容高度降 20% —— platforms/ios/Widgets/GlimpseWidget.swift
   新增 band：GeometryReader 量到整块高度后 .frame(height: geo.size.height * 0.8)，再
   .frame(maxWidth: .infinity, maxHeight: .infinity) 垂直居中；body 的三条分支从 tiles 换成
   band。白底板仍走 containerBackground / background 铺满整块，所以缩的是内容带，上下露出来的是
   白底而不是系统底色；小号和中号同一比例，tile 内部字号与圆角没动。

设备侧仍需你判定：车模这个大小和 #CCD2D7 这个银对不对、暗部细节够不够、hero 两个控件居中之后的
间距顺不顺眼、小组件 80% 内容带是不是你想要的留白比例。

【12-30 晚 第三轮 UI 改动（carswitch-1230o）】
真机看过 1230n 之后的四件事（含两条补充），动了 9 个文件，推送后远端树仍是 206 个 blob、
逐 blob 与本地失配 0。先说结论：进度条要的这些旋钮在 ThemeStyle(0x25) 里本来就都有，
这一轮没有扩协议字段。

1. 小组件改 3×2 六个常用入口 —— platforms/ios/Widgets/GlimpseWidget.swift、App/ContentView.swift
   中号从两个 tile 变成两行三列：导航 / 展示项 / 主题 / 演示 / 设备 / 网关。后三个是新链接
   squaremini://demo|device|gateway，ContentView 补了 case "gateway" -> sheet = .gateway
   （demo、device 上一轮就有）。竖排 tile 字号收到 18/11、图标与文字间距 6，外层 .padding(6)，
   六格才不挤；小号仍是三行三格，band 80% 内容带原样保留；组件 description 文案同步改了。

2. 车模还是暗、太空银给了准确色值 —— platforms/ios/App/Design/CarStage.swift
   这次你直接给了 #B4B3B6，就不再自己推了：retintBodyPaint 的 UIColor 换成 180/179/182，
   注释改成「按用户给定的色值」。补光再抬一档：lightingEnvironment.intensity 0.85 → 1.0、
   平行光 key.intensity 400 → 560。这两项跟「越转越亮」无关 —— 那个根因是 SCNCamera.wantsHDR
   的自动曝光，1230m 已经关掉，现在加的是固定强度，不会随视角累积；metalness/roughness 没动。
   尺寸按「小一点点」收：机位系数 0.94 → 1.00，画面里小约 6%，上一档整车贴到了画幅边。

3. 方屏导航的进度弧改成一条直的进度条 —— App/Design/RoundFace.swift、MotoNavFaceCanvas.swift、
   SettingsSheet.swift、DeviceStage.swift、shared/nav_ui/include/moto_nav_ui.h、
   shared/nav_ui/src/moto_nav_ui.cpp
   - iOS 侧把原来那段圆弧抽成一个共享视图 FaceProgressBar：一条圆头胶囊，轨道色铺满整条、
     进度色从左往右覆盖、头部再叠一个圆点。位置（默认/上/下/左/右）、距屏幕边缘、条身粗细、
     条身颜色、端点大小与颜色、边框粗细与颜色全部读 face.arc 那套参数，0/nil 表示跟随主题默认。
     方屏界面和 MotoNav 预览都调它，所以「演示导航同步调整」是自动成立的 —— 同一个渲染器，
     不存在改一处漏一处。MotoNav 里的语义是「已走=绿、剩余=灰」，跟原来那个环是反的，理由写在注释里。
   - MotoNavFaceCanvas 删掉了两条行程 strokeArc 和 K.ringTripW，倒计时环、轨道环、超速环保留（贴屏缘那圈超速红环六轮已删、墨彩第二条直条七轮已删，见文末两节）；
     默认距边给到 22，避免右侧竖条压到 r229 的倒计时环。DeviceStage 的 3D 面板贴图也传 arc，
     设置页改的东西在模型屏幕上同样生效。
   - 设置页：这组控件原来包在 theme != 20 里，现在两套主题都能调；文案从「进度弧」统一成「进度条」，
     行序按 位置 → 距边 → 粗细 → 颜色 → 端点大小 → 端点颜色 → 边框粗细 → 边框颜色 排。
   - 固件侧：moto_nav_ui.cpp 里 ~180 行的 SDF 画弧 canvas_progress_arc() 换成 canvas_progress_bar()，
     几何与 iOS 一一对应（kEndInset 24 / 默认距边 17 / 默认粗细 10 / 轨道比条身粗 1.4 倍，
     颜色走 moto_hud_tone 做 565 校正），两处调用点跟着改名；moto_nav_ui.h 里 progress_arc
     注释改成「进度条条身色」，另外 7 个字段追加在结构体末尾，位置初始化不会被破坏。
   - 两条必须说清的前提：① shared/nav_ui 不参与 IPA 编译（platforms/ios/project.yml 只编
     ble_protocol / coordinates / nav_core / nav_app），所以手机上的进度条是 Swift 手工镜像
     固件几何；② 固件里 BLE→moto_theme_style_t 的桥接和 nav_theme_motonav.cpp 都不在这份源码里，
     设备侧那个环改不了，cpp 这半边要等你自己出固件才生效 —— 本 IPA 只证明 iOS 侧编得过。

4. 墨黑主题车道块加宽、限速块同步加长 —— platforms/ios/App/Design/RoundFace.swift
   FaceMetrics.ink 的 laneSpacing 48 → 60，车道高亮格 cellWidth 从 min(58, …) 提到 min(70, …)，
   格宽仍跟着间距走（比节距宽 10pt），相邻车道点亮时会连成一整块；整行以 x=240 对称排布。
   底部限速卡 cardWidth 240 → 300、进度条 192 → 252，文字组整体 offset 右移半个增量（30）
   保持原来的左右留白，外框和描边按新宽度重画。只改 ink 这一套度量，另一套主题的 46 间距没动。

设备侧还要你判定：#B4B3B6 这个银和实车对不对、现在这个亮度和大小够不够、六个键的 3×2 在小号
下会不会挤、进度条默认位置和距边顺不顺眼（这些都留了可调旋钮，不用重新出包）、车道块加宽之后
跟车速数字会不会贴太近。


【12-30 晚 第四轮 UI 改动（carswitch-1230p）】

1. 进度条去掉端点圆点 —— RoundFace.swift / MotoNavFaceCanvas.swift / SettingsSheet.swift
   ArcStyle 不再带 dotPx / dotHex 两个字段，画条时那枚「实心段头部圆点」连同一个
   canvas_capsule 调用一起删；设置页删掉「端点圆点大小 / 端点圆点颜色」两行。
   协议字段 arc_dot_px / arc_dot_color 原样保留、恒发 0，包结构不动，旧固件解同一帧不受影响。

2. 进度条新增「填充方向」 —— 三端一起加
   ThemeStyle(0x25) 尾部追加 1 字节 progress_dir（0 = 由少变满，1 = 由满变少），
   validate 限 0/1、writer 追加、reader 在 require_end() 之前按 remaining() >= 1 可选读，
   旧手机包缺这个字节就走默认 0。设置页加分段选择器，UserDefaults 键 progressDir。
   由满变少时整条打底、实心段表示剩余里程；不过那一版把实心段钉在了条带的另一端
   （竖条挂顶边、横条挂右端），退的是靠近填充端那头的边 —— 方向不对，五轮已修正，
   见下一节第 1 条。

3. 墨黑主题车道信息块上移 12 —— RoundFace.swift FaceMetrics.ink 的 laneY 88 → 76。

4. MotoNav 主题同步 —— MotoNavFaceCanvas.swift
   进度条共用 FaceProgressBar，所以第 1、2 条自动跟过去；车道块上移（103→90、带测速牌
   117→100）、单格上限 36 → 46、总宽 210 → 260；限速牌半径 27/25/19 → 31/29/23、数字 22 → 26。

5. 车模删掉那盏定向光 —— CarStage.swift
   用户说的「太阳光」是 SCNLight 的 .directional key，整盏删掉，改成环境光 320 lm +
   环境贴图强度 1.0 → 1.45；同时把立方体贴图的基础天光从 0.012 抬到 0.09（原值折成
   8bit 只有 7/255，车身下半身死黑）。HDR 自动曝光仍关闭，不会复现「越转越亮」。


【12-30 深夜 第五轮 UI 改动（carswitch-1230q → 1230r）】

1. 「由满变少」改成从上面开始减少 —— RoundFace.swift FaceProgressBar.body
   四轮那版 dir=1 时实心段是钉在条带的「另一端」：竖条 y = band.minY（挂顶边、往下退），
   横条 x = band.minX + band.width * p（挂右端、往左退）—— 所以竖条看起来是从底下开始空，
   和用户要的相反。五轮改成两档都从填充端那头起画、往增长方向收：keep = (dir == 1 ? 1 - p : p)，
   竖条矩形 y = band.maxY - band.height * keep、横条 x = band.minX 起算宽 band.width * keep。
   效果：竖条永远贴底、横条永远贴左，由满变少退的是自由端（竖条顶边 / 横条右端），
   正是「从上面开始减少」。墨黑、墨彩共用这个视图，一起生效。

2. 车模银色再压暗 —— CarStage.swift retintBodyPaint
   认色打出的太空银从 #B4B3B6 换成 #9C9B9E（156/155/158），识别阈值不动
   （metal ≥ 0.9、rough ≤ 0.20、0.40 < bright < 0.85、max-min ≤ 0.06），所以还是只命中车漆。

3. MotoNav 主题进度条由圆弧改直条 —— MotoNavFaceCanvas.swift
   行程条直接复用 FaceProgressBar（和墨黑同一条），原来的 r229 倒计时环删掉，换成
   countBar：同一条 FaceProgressBar，position 取行程条的对边（行程条贴左它贴右，永不同边），
   不吃手机端给的条身/边框颜色，近路口 100 m 内橙 #FF7D18、否则黄 #F6C618，底轨 #292829。
   K 表里的 ringMid / ringTrackW / ringProgFarW / ringProgNearW 四个常量连同那两段画环代码
   一起删掉；只有超速时那圈红环保留（那不是进度指示）。

4. 墨黑主题车道信息继续上移 12 —— RoundFace.swift laneY 76 → 64（固件端见固件包说明）。
   本轮一度让墨彩也跟着上移（K.laneY 90 → 78、K.laneYWithCam 100 → 88，对应 f25 的
   87/97 → 75/85），推上去之后逐像素复查发现不行，已撤回四轮定稿：
     · 手机端：测速牌圆心 camY 62、外环 r31 → 底边 93，而 ZStack 里 laneStrip 排在
       limitDisc 之后（条压牌），88 起算的车道底板会盖掉红环下缘 5 px；无牌档 78 又只
       比 48 号 heavy 车速字的墨迹底（约 74）留 4 px。
     · 设备端（f25 圆屏）：层序正好相反 —— 测速牌是 g_hud.root 上后建的对象，压在承载
       车道的画布 g_hud.art 之上（牌压条），85 起算会让黑牌吃掉车道箭头上缘 6 px。
     两端表现不一致，而用户这轮只要求墨黑上移，所以墨彩在手机端和 f25 固件里都回到
     90/100 与 87/97，f25 那边本轮只落注释。

5. MotoNav 主题的显示名改成「墨彩」 —— 5 个文件的展示文案
   RoundFace.swift 的 Theme.title、SettingsSheet.swift（主题卡片标题、case 20、
   「墨彩地图配色」及说明行）、AppModel.swift、ActiveNavigationScreen.swift、
   GlimpseWidget.swift 各一处。协议枚举名 MotoNav、nav_style = 20 这个数值、UserDefaults
   里的历史键一律没动，所以老设置不会掉。

6. 车模前面牌加长 —— platforms/ios/App/Models/Versailles_C5X_silver.usdz
   前后牌共用同一份 Geometry_27（都是 0.346 m 见方的片），前牌显短是因为它下面那块
   ~0.606 m 的黑色进气口，所以只改 Object_34 的变换矩阵：世界尺寸 0.3462×0.1242 →
   0.4400×0.1400（与后牌 Object_35 的量级一致），中心点保持不动。网格、贴图、其余
   Xform 一行没改；仍然是 ZIP_STORED、default.usda 在首位、30 个条目顺序不变，
   整包只大 20 字节。用自写的 z-buffer 光栅器渲了正/背两视图核对过比例。

【12-30 深夜 第六轮 UI 改动（carswitch-1230s，实际并入 1230t 构建）】

1. 墨黑主题车道信息再上移 12 —— RoundFace.swift FaceMetrics.ink 的 laneY 64 → 52
   沿用四、五轮同一档步长（88 → 76 → 64 → 52）。底板是 laneY±20，所以顶边 44 → 32。
   上方核查过没有可撞的元素：墨黑 palette 的 bezel 是 nil，车速区上面只剩 1px 外圈
   （canvas inset 1.5）和路线带，屏缘余量 32 px。固件端同档同步，见固件包说明第六轮第 1 条
   （480 方屏分支 moto_nav_ui.cpp navigation_layout() case 0 的 lane_base_y 96 → 84，
   手机端 laneY 与设备端 lane_base_y 四轮以来一直是恒定差 32）。

2. 墨彩主题删掉贴屏缘那圈超速红圈 —— MotoNavFaceCanvas.swift
   用户问「演示导航画面里那个大圆圈是什么」：那是 ringLayer —— 圆心 cx 240、半径 237.5、
   线宽 5 的整圈 0xFF0000，出现条件是 overSpeed（有限速牌且车速 > 限速）。演示导航默认
   车速 60、限速 50，所以整程常亮；把设置页那个演示车速滑条拉到 ≤50 就看不到。
   本轮按用户要求整圈删除：ringLayer 这个 view、body 里对它的引用、以及只有它一处调用的
   strokeArc 助手（连同 path.addArc）一起删掉，本视图已无任何圆弧图元 —— 行程与倒计时
   都是直条（五轮定的 FaceProgressBar）。
   保留没删的是测速牌那三块圆片（黑底 r31 / 红环 r29 / 白面 r23）和超速时那圈红环描边
   （limitDisc 内部，那不是进度指示），以及车速变红本身。
   固件端本轮无对应改动：480 方屏分支的导航页本来就不画整圈（超速只切车速文字颜色
   0xE03131），带整圈边缘环的是 466 圆屏那一代 f25 的 draw_edge_ring，属原版设计，没动。

本轮明确没动的东西：墨彩主题的车道 y（K.laneY 90 / K.laneYWithCam 100，四轮定稿）、
f25 圆屏分支任何数值、协议字段（0x25 仍是四轮那版带 progress_dir 尾巴的定长帧）。

构建说明：本标签 attempt 1 排队 15 分钟未获得 macos-26-intel，build job 被 GitHub 取消且
零步骤（这是 hosted runner 排队上限那一类，不是代码问题），未产出 IPA。六轮两项与七轮六项
一起并入 carswitch-1230t 构建，所以六轮没有独立交付包，桌面 最终源码/ 里那份 1230t 就是
包含六轮改动的版本。


【12-31 凌晨 第七轮 UI 改动（carswitch-1230t → 1230u）】

用户一次提了六项，其中两项是排查出来的缺陷，都落在手机端；六项做完出包之后，又按
「差异对齐」的要求补了固件端一处墨彩车道尺寸分支（见第 3 条），除此之外固件源码没动。

1. 墨彩导航页只剩一条进度条 —— MotoNavFaceCanvas.swift 删掉 countBar
   排查结论：第二轮给墨彩加过一条贴左边缘 6 px 的第二条直条 countBar（当时按「行程条在右、
   倒计时条在左」设计，style.position = arc.position == 3 ? 4 : 3 故意取对侧），而墨黑主题
   从始至终只有一条，所以墨彩看起来「左右各一条」。本轮整块删除 countBar 及其状态
   countOn / countShown，墨彩与墨黑一致，只留行程条 FaceProgressBar。
   设备端本来就只有一条贴边直条（默认 position 0 走右侧），所以这条是把手机端往固件靠。

2. 墨彩导航页补上当前位置游标 —— MotoNavFaceCanvas.swift 新增 positionMarker
   排查结论：mapLayer 只画路线折线，从来没画过游标；设备端一直有 ——
   moto_nav_ui.cpp create_navigation_page() :7769 创建 nav_marker（px(26)×px(29)、pivot 13/14.5、中心跟
   kClassicRiderX/Y 233,308 走），:899 draw_vehicle_marker() 画深灰套白两层三角。本轮按同样语义补：深灰 #333333 三角套纯白三角（尺寸照固件
   layout 0 档的 half 10 / tip +4 / tail 5，外框各 +2），三角固定朝上、不额外转角度
   —— 地图折线本身已经按 heading 旋过，「上」就是车头方向；route 不足 2 点时整层
   EmptyView。1230t 那版把落点取在了 ride.route[0]，见下面「落点修正」。
   图层顺序改成 mapLayer → positionMarker → progressBar → hudLayer（游标在进度条下面，
   不会被条子盖住路线，也不会盖住 HUD 文字）。
   落点修正（1230u）：1230t 那版取的是 ride.route[0]，这是错的 —— nav_core.cpp 里
   kBehindRiderM = 55 让 route_view 折线从骑手后方 55 m 起算，按 pixelsPerMeter =
   0.44·480/360 ≈ 0.587 px/m 折算，游标会偏低约 32 px。真正的骑手位置是 route_view_origin，
   它被 RoundFace.projectedRoute 投到 vehicle(theme) = (240, 316)（本主题
   usesStreetLayout 为 false），墨黑那侧的 positionDart 一直就画在 (240, 316)。
   1230u 改成同一个锚点常量 K.riderY = 316，其余不变。

3. 墨彩车道信息块加高加宽 —— MotoNavFaceCanvas.swift laneH 30 → 38、laneMaxW 260 → 300
   单格上限公式 min(46·laneH/32, laneMaxW/格数) 不用改就随 laneH 自动抬到 54.6，箭头字号
   laneH·0.62 一起变大，三格四格都跟着加宽加高。
   设备端在 1230u 出包之后按「差异对齐」补了同一档（提交 2bdb75700961，只动固件、不改 IPA）：
   navigation_layout() case 0 原本是直接 return {372,146, 84,57,34, …} —— 按 NavLayoutSpec
   字段顺序 372/146 是 compass_x/compass_y（指南针板位置，不是车道宽度），车道那三个数是
   lane_base_y 84 / lane_gap 57 / lane_height 34。nav_style 20（墨彩）& 3 = 0 落进 case 0、
   >> 2 = 5 才是 theme，所以在 case 0 内部按 theme 再分一次，墨黑继续走原值：
       if((nav_style_effective >> 2) == 5) { spec.lane_height = 38; spec.lane_gap = 55; }
   lane_height 只进 draw_design_lane() 的 58×110 等比缩放、lane_gap 只进 draw_lane_panel()
   的中心排布（>3 格时它自己覆盖成 30），底边 lane_base_y 84 两档共用，所以墨黑不受任何影响、
   墨彩也只是箭头往上多长 4 px（顶边 50 → 46，那块是空的，车道画层本来就铺满 480×480）。
   仍然对不齐的两处属结构差异：设备端 draw_lane_panel 不画底板（手机端多一层 72% 黑底圆角板，
   所以 laneMaxW 300 没有设备端对应值）；竖向锚点也不同（手机端 laneY 是底板顶边，设备端
   lane_base_y 是箭头底边）。细节写在固件包说明第九节第 3 条。

4. 车模车身银色压暗偏灰 —— CarStage.swift 取色改 138/138/139（#8A8A8B）
   上一版是 #9C9B9E，本轮亮度 -18 并往中性灰偏（R≈G≈B，去掉之前那点蓝调）。

5. 车模镀铬件与轮毂恢复原本的亮银 —— CarStage.swift 识别窗口收到 bright 0.72~0.85
   这是第 4 条的回归修正：上一版亮度门是 0.40 < bright < 0.85，实测模型里 4 个金属材质都
   被命中 —— Material_29（0.761/0.776/0.791，Object_18 2.158×1.169×4.843 = 车身外壳）、
   Material_22（0.672/0.687/0.701，Object_9 轮组）、Material_37（0.680 灰，Object_28
   2.145×0.124×0.086 = 横向镀铬条）、Material_25（0.474/0.497/0.527，Object_12 侧裙骨架）。
   后三个亮度都在 0.72 以下，落回新窗口之外，于是它们保留 USDZ 原始 diffuseColor 的亮银，
   只有车身外壳被换成 #8A8A8B。metal ≥ 0.9 与 rough ≤ 0.20 两道门保持不变。

6. App 图标的 logo 缩小 20% —— AppIcon.appiconset 三张 1024 PNG 重画
   现状是三张同一个文件（纯黑底 + 白标，标章取自桌面品牌源，alpha 外接框 900×900 满幅）。
   本轮把标章按自身外接框中心缩到 80%（720×720，中心仍是 (512,512)，墨量比实测 0.642 ≈
   理论 0.64），底色与构图不动，浅色/深色/着色三档仍共用一张。启动图 LaunchLogo.imageset
   那 6 张（96/192/288 亮暗两版）本轮没碰。

7. 顺带修一处仓库与交付包不一致 —— shared/nav_ui 两份源码同步
   app/mosaico-480-1228 分支里的 moto_nav_ui.cpp / moto_nav_ui.h 一直是四轮之前的旧快照，
   与已交付的固件整包不一致。本轮同步成定稿（cpp 487,777 B / h 21,062 B，含六轮
   lane_base_y 96 → 84）。SquareMini.xcodeproj/project.pbxproj 对 nav_ui 的引用数是 0，
   所以这次同步不参与 iOS 编译，只是让仓库不再和包说两套话。

本轮明确没动的东西：协议字段（0x25 仍是四轮那版带 progress_dir 尾巴的定长帧）、f25 圆屏
分支任何数值、墨黑的 laneY 与车道尺寸（手机端仍是六轮的 52，设备端仍是 34 / 57）、导航页其它
图元坐标、USDZ 模型文件本身、启动图。所以七轮 IPA 与四轮、五轮、六轮任意一版固件都能配用，
不存在「必须同时升级固件」的约束；那一处固件端车道分支只改导航页箭头的绘制尺寸，不进 iOS
编译、不动任何 BLE 字段，刷不刷都不影响收发。


【12-31 上午 第八~十轮 结构性重做（提交 18337dc3d779 → 385317f71018 / simfix-1231a 出包）】
这三轮合一次推：22 个文件、+4108 / −1097 行，新增 4 个 Swift 文件，包内文件数因此从 206 → 210
（仓库树 blob 数同步到 210，推送脚本每次逐路径复核）。

1. 新增 platforms/ios/App/Design/SquarePanelCanvases.swift（现 134,169 B / 2,778 行）
   480×480 原生栅格的方屏画布集：车速、音乐歌词、车辆姿态、等待导航连接、设置、消息通知、天气
   七屏，逐项对照桌面那几套设计稿。几何常量全部从设计稿 CSS 换算（顶栏高 54、列表左右 16 宽 448、
   卡片圆角 18 描边 1px 白 8%、竖向渐变 #11171D→#0D1217 92%、行高 56、图标砖 36×36 圆角 12
   左距 14、分隔线左起 62 白 6%、开关 46×26、弹层卡 360×156 圆角 26、大横条 312×44）。
   SquarePanelFace 各案由 SquarePanelNative 出 1:1 快照给外壳贴屏 —— ImageRenderer 在
   GeometryReader 宿主里量不到尺寸，缩放量算成 0 会画出一张空图（和 RoundFaceView 同一个坑）。

2. 新增 platforms/ios/App/Design/MosaicoShell.swift（43,954 B / 952 行）
   照 ESP-Mosaico_3D/成品整机_模型/mosaico_build.html 那套乐鑫官方常量用 SceneKit 程序化重建整机
   （机身 44.9×44.9、圆角 7.1、倒角 0.9，含玻璃、丝印、Type-C 端子、侧按键、背板），对照
   成品整机_图片 的 8 角度渲染图逐面核过；黑壳 #101114 / 白壳 #F2F0EC 两套配色，键名
   squaredisplay.ShellColor。首页 hero、我的方屏、固件模拟共用 MosaicoShellStage 这一份几何，
   DeviceStage 从 760 行瘦到 43 行，只负责喂屏。

3. 车辆姿态页（协议 0x30 AttitudeInfo）
   shared/ble_protocol 新增消息类型：flags（bit0 page_enabled / bit1 has_fix / bit2 has_motion）、
   roll ±60.0°、pitch ±20.0°、vsi ±30.0 m/min（0.1 单位）、int16 海拔，包尾追加 accuracy_m u8
   （0xFF = 未知）。iOS 取不到在轨卫星数，用水平定位精度代替设计稿那颗「GPS 14」。新增
   App/Adapters/Location/DeviceAttitudeSource.swift（CoreMotion 姿态源，84 行），AppModel 以 5Hz
   推帧并按 attitudeSyncedReady/attitudeSyncedEnabled 去重；首页设置新增「车辆姿态」开关（page id 11，
   和车辆信息一样走追加页，不占那 4 个 3bit 槽位）；Info.plist 与 project.yml 同步加
   NSMotionUsageDescription。旧固件对未知类型静默丢弃，所以不需要能力位协商。
   要说清楚：f25 那一代固件工程里没有 0x30 的解码、也没有姿态页（shared/protocol/
   ble-navigation-v1.md 里查不到这一型），设备端要真收这帧得另做，本包只交付手机端。

4. 新增 platforms/ios/App/Screens/DisplaySimulatorView.swift（40,507 B / 899 行）—— App 内「固件模拟」
   不连方屏也能在手机上验页面逻辑：外壳是官方整机建模、屏内是固件同源画布，八页预制数据全部可调
   （车速/转速/挡位/驾驶模式/冷却液/电压/环境温度、曲名歌手与歌词相位、姿态五元组与定位精度、
   设置九项与弹层、通知条数与横幅时长、天气档位与四组温度、等待页文案），左右划屏切页与拖动旋转
   外壳互不冲突（分段控件选归属），动效与自动换页可关。

5. 按八轮需求去掉自定义系统图标：CustomAssetSettingsView 删掉入口图标组六槽位的编辑区（−210 行），
   CustomAssetStore 同步收紧校验。

6. 四个新文件已在 SquareMini.xcodeproj/project.pbxproj 的 PBXBuildFile、PBXFileReference、对应组
   children、app target 的 Sources 阶段四处登记（CI 用的是提交进仓库的 .xcodeproj，不会跑 xcodegen
   重新生成，漏登记就是编译不到）。

7. 构建记录：标签 ios-build/simset-1231a（提交 18337dc3d779 / run 52893255244）编译失败，88 条
   Swift 错误；按日志逐条修（提交 385317f71018 / 标签 ios-build/simfix-1231a / run 52895953887）
   成功出包 simfix-1231a.ipa（56,811,286 B）。修的都是写法本身，没有靠改流水线绕过：
   99 处 Gradient.Stop 的 offset: → location:；13 处 GraphicsContext.Shading.linearGradient 的
   start:/end: → startPoint:/endPoint:（真签名 linearGradient(_:startPoint:endPoint:options:)）；
   UIGraphicsImageRendererContext 没有 fillEllipse，噪声点阵改走 cgContext；Path 闭包只有
   (inout Path) -> ()，山丘多边形改成按稿内 518.4×86.4 直接建 Path 并沿 x=0 撑包围盒；
   .animation(minimumInterval:paused:) 的 paused: 要 iOS 17 而部署目标是 16.0，红区呼吸改 alarm
   分支（不呼吸就不起 TimelineView）、两层遮罩抽成 rim(phase:)；sky / edgeFade 两处
   type-check in reasonable time 把 stops 提成带类型局部量；Text(...).shadow(...) + Text("M")
   不合法（+ 只接受 Text），投影移到拼接之后；cg.rotate(by: -Float.pi / 2) Float → CGFloat；
   MosaicoShellStage 的 panelID 从 AnyHashable(面板) 改画面变更时自增的版本号（RoundFace /
   SquarePanelFace 只有 Equatable，内嵌 CGPoint 与数组不适合装箱）。

【12-31 中午 第十一~十二轮 三页重做 + 外壳减厚（提交 3a530e3f8b24 → 028feb029520 / r12-1231b）】
7 个文件、+1568 / −315 行，另加一处 Picker 写法修复（+24 / −24）。

1. 天气页按 Desktop\乐鑫-天气页面设计 重做（十一轮，两端都做）
   手机端 SquareWeatherFace / SquareWeatherCanvas：大卡 + 四日列表 + 逐时弹层按稿面重画，
   168° 底渐变与两层径向光晕同稿。固件端 f25 shared/nav_ui/src/weather_page.cpp
   27,199 → 34,127 B、weather_page.h 2,605 → 3,089 B：wx_sun / wx_cloud / wx_raindrops /
   wx_snowflakes / wx_bolt 那批 24 网格自绘图标加 icon_draw_cb，卡片与文字走 make_card /
   make_glow / make_icon_tile / make_label 一套构件。shared/nav_ui/CMakeLists.txt 加一行
   ../nav_classic/assets/moto_font_num_92.c（设计稿指定的 92px 大温度档）。
   四日与逐时只在手机端：WeatherService 新增 RoundWeatherDaily / RoundWeatherHourly 只给手机
   排版用，BLE 0x26 没有多日与逐时字段，不会下发到方屏。

2. 设置页按 Desktop\乐鑫-设置页面设计 重做（十轮，两端都做）
   固件 create_settings_page 定成九项三组（显示与提示：亮度显示 / 消息弹窗停留 / 主题选择 /
   开机画面；导航与地图：高德导航投屏 / 导航建筑显影 / 极简地图；系统：车辆信息 / 重启）。
   手机端 SquareSettingsFace / SquareSettingsCanvas 对齐：列表顶 58、标签块 18、组间 10、
   行高 56、卡片 448 r18；九项总高 578 > 可视 408，所以列表改 ScrollView 纵向滚动；三个布尔项
   走行尾开关；亮度与消息弹窗停留走「点行弹大横条」（360×156、滑杆 312×44，区间各 5~100% 与
   1~30 秒，文案 %d%% 与 %d 秒）；九个图标砖按固件 settings_icon_draw 的 24 网格坐标逐条重画；
   顶栏右上改真实连接态而不是稿面那个假版本号。模拟侧同步删掉固件里没有的蓝牙/定位/卫星数/
   单位制控件，弹层横条按各自区间折算，顶栏时钟跟其他页共用模拟时钟。

3. 消息通知页与弹窗按 Desktop\乐鑫-消息通知设计 重做（十二轮-6，两端都做）
   横幅态与下拉汇总列表态：卡片 448×84、94 一格、第四张只露上半截暗示还能往下拉，横幅底部细条
   是剩余停留时长（固件默认 5 秒），圆下两角在 iOS 16 上手写 Path（UnevenRoundedRectangle 要
   iOS 17）。固件端 create_notification_page / notice_page_refresh / notice_update_bar 一族
   是 moto_nav_ui.cpp 本轮 +1343 / −381 行的主要来源。真机上图标砖是手机推过来的应用图标，
   模拟里没有那条管线，用系统符号顶位。

4. 车模重新提亮（十二轮-1）：CarStage.swift 环境光 110 → 155，亮度加在灯上而不是抬材质，
   顶棚主柔光箱与两侧竖条灯回抬，车身下半身不再糊成死黑（八轮那次压到 0.45 之后又暗过头）。

5. 首页方屏整机建模减厚度（十二轮-3）：MosaicoShell.swift 正面厚 10.6 mm，正面三层与背板跟随。

6. 固件模拟挪到一级菜单第 5 项（十二轮-2）：入口从「我的方屏」里出来，SettingsSheet.swift 顶层
   一行；屏内只展示设备正视图、不跟随旋转（MosaicoShellStage 加 frontOnly），并且把重画触发
   改成「画面真变了才画」+ 心跳 250ms，屏不再一顿一顿。

7. 「导航」改「导航设置」，取消后面显示的 km/h（十二轮-4）。

8. 模拟页导航接入演示画面与屏内主题切换（十二轮-5）：RoundFace.current 支持 themeOverride，
   只影响这一页的画布，不改 model.displayTheme，也就不会顺手把主题下发到真机。

9. 构建记录：标签 ios-build/r12-1231a（提交 3a530e3f8b24 / run 52912955079）失败，48 条 error
   全在 App/Screens/DisplaySimulatorView.swift，根因是同一处写法 —— `Picker("标题") { … }
   selection: Binding(…)`。Swift 的带标签后置闭包只能接闭包型参数，Picker 的 selection 是初始化
   参数，所以 544 / 559 / 774 / 839 / 862 五处报「consecutive statements on a line must be
   separated by ';'」+「expected expression」，整个文件根本没进类型检查。改成
   `Picker("标题", selection: Binding(…)) { … }`（提交 028feb029520 / 标签 ios-build/r12-1231b），
   行为一字不变：selection 仍是自定义 Binding，演示导航仍在 set 里补 startDemoNavigation，
   .pickerStyle/.font/.accessibilityIdentifier 修饰链原样跟在闭包后面。
   同类写法已经钉进推送前的静态检查（连同 Gradient.Stop 的 offset:、linearGradient 的 start:、
   paused:、UnevenRoundedRectangle、Path 双参闭包这几条本轮踩过的坑），以后每轮推送前全树扫。

本轮明确没动的东西：协议字段（0x30 是八轮加的，十一~十二轮没有新增帧，0x25 仍是四轮那版带
progress_dir 尾巴的定长帧）、f25 圆屏导航页数值与墨黑/墨彩车道尺寸、480 那代 nav_ui 的页面
（480方屏分支本轮只同步 ble_protocol 两个文件；它的 create_settings_page 仍是旧行集、也没有
weather_page.cpp —— 十/十一/十二轮的页面重做落在 f25 那一代，要不要同步过去等你说）、BSP
（画布仍按 466 栅格换算，未迁 480）、UserDefaults 键、传输侧帧长。

【12-31 下午 十二轮 构建结果与交付清单】

- run 52914429532（iOS Build / ios-build/r12-1231b）= success，pick-runtime 与 build 两个 job
  都 completed/success；同标签的 Tweak Build run 52914429563 也 completed。九分多钟出包。
- 出包 r12-1231b.ipa：56,932,600 B，SHA-256 d3e878ccf1181fe287536309e0e6a2f0（前 24 位）。
  与 simfix-1231a.ipa 逐条目比过：主二进制 9,774,248 → 10,336,896（+562,648，八~十二轮
  的方屏画布、整机外壳、固件模拟页、三页重做都在里面）；小组件二进制仍是 282,504、
  Assets.car 仍是 1,467,400、Versailles_C5X_silver.usdz 仍是 33,012,837（本轮没换图标、
  没改模型文件，车模提亮改的是 SceneKit 运行时取色）；sqlite 三张底图 38,883,328 /
  19,451,904 / 2,887,680 一字节没动。
- 交付到 C:\Users\dev0admin\Desktop\最终源码：
    r12-1231b.ipa
    ESP-Mosaico-IPA源码_20261231十二轮标注版_方屏七屏与整机外壳与固件模拟.zip
        210 个条目、约 59 MB（自哈希与精确字节数不写在这里：写进包里的文本一变，这两个数就同时失效）
        210 个条目，与七轮包逐条目 CRC 比过：新增 4 个文件、改动 20 个，其余逐字节一致，
        没有丢条目、没有越界改动。
    ESP-Mosaico-固件源码合集_20261231十二轮_设置天气通知三页重做.zip
        153,074,690 B / sha256 3ea18aa6de70a927f38f532a43c57e6d5776d911b77805b0a618e40ea0160dec
        4,325 个条目（480方屏分支 56 + MotoNav圆屏分支 4,267 + 两份说明文本），与七轮包
        逐条目比过：只有 6 个源码文件 + 2 份说明变化，其余 4,317 个条目逐字节一致。
  被取代的七轮两个整包、simfix-1231a.ipa、1230七轮那枚 ipa 已移到「旧版归档」。
- 本 README（含八~十二轮记录）已推回 app/mosaico-480-1228，第一个纯文档提交是
  d2dec48e620f（tree 548c1f8f7551），后面补交付清单又推了一次；两次都是 210 blob
  逐路径复核一致、都没打 ios-build 标签，所以没有触发多余构建。已交付的 r12-1231b.ipa
  对应的仍是提交 028feb029520 的源码树（README 是文本，不参与编译）。

【12-31 下午 十三轮 黑底白标图标 + #50 按 480×480 补齐】

需求原话：「1、icon-D.png 2.50要全部按照480*480做，缺失的需要补充上，注意硬件已经更换为
esp-massicao」，随后追加「还是先做50，固件模拟端先不动」。所以本轮手机端只换图标，
十四轮那五条（固件模拟卡顿、取消页内设置项、去掉一级菜单的演示导航入口、设置页看不到
设置项、车模还暗）一条都没动，仍排在待办里。

一、手机端唯一改动：App 图标换成 icon-D

  platforms/ios/App/Assets.xcassets/AppIcon.appiconset/ 下三张图（AppIcon.png、
  AppIcon-Dark.png、AppIcon-Tinted.png）换成同一份 29,341 B 的 SHA-256 47c93fe6…：
  1024×1024、bit depth 8、color type 2（truecolor，无 alpha 通道）、没有 tRNS 块 ——
  App Store 图标不允许透明通道，Dark 与 Tinted 也给不透明黑底，免得系统在深色模式
  下自动反色。图形是摩托车把上装一只 480×480 方屏，跟实际硬件形态一致。
  Contents.json 没改（本来就是单尺寸 1024 那一套）。

二、固件端：#50 欠的四件事全按 480 栅格补齐（只落在 480方屏分支）

  1) 画布 466→480 原生：moto_nav_ui.h:14-15 的 MOTO_UI_CANVAS_WIDTH/HEIGHT 改 480；
     moto_nav_ui.cpp:437-463 新增 kRefCanvasSide=466 与 nd()/np()/nps() 三个折算函数，
     把仍以 466 画的参考稿按 480/466 等比落到面板（音乐页圆心 233→240、外环 464→478、
     弧 434→447）；px() 那套 360 设计空间照旧；本轮新写的两页直接写 480 面板像素。
     传输侧没动：kThemeBackgroundSide 仍是 466，位图进画布前重采样。
  2) 0x30 AttitudeInfo 解码接到 nav_ui：新增 moto_nav_ui_set_attitude() 与
     moto_nav_ui_set_attitude_page_enabled()，nav_ui 内再钳一次侧倾±60/俯仰±20/
     升降速率±30.0，accuracy 0xFF 当未知；设备侧只差 phone_nav_bridge.cpp 里一行调用。
  3) 车辆姿态页 create_attitude_page()（MOTO_UI_PAGE_ATTITUDE=9、COUNT=10）：地平仪盘、
     俯仰梯、侧倾刻度弧与指针、升降速率竖表、海拔、GNSS 信号条、时钟；flags bit0 翻转
     时重排轮播点条，被关掉时退回导航页；手机约 5Hz 推帧，设备端不跑自走动画。
  4) 等待导航连接页 create_waiting_scene()（PhoneOffline 态）：日落整屏自绘 —— 天空/
     海面每 4 行一条色带、9 点归一化折线山脊每 6 列一条、太阳三层同心圆、14 条日光倒影、
     小船、线性遮罩，加三个 3.6s 呼吸环；标题「等待导航连接」六个标签逐字起伏（−7px +
     透明度 0.92~1.00）。背景静态层只在切页画一次；呼吸环那层直径 416，S3 软件渲染下
     整层重绘接近全屏刷新，所以压到 4Hz（Ui::wait_ring_ms 做 250ms 节流）。
     顺带修一处潜在漏字：nav_lifecycle_subtitle 原来用 moto_font_nav_16（只收约 100 个
     常用汉字），改成 ensure_nav_cjk_font() 挂 cjk_16 兜底。
  设计稿里的整层 −0.08 亮度折进取色，背景高斯模糊、椭圆暗角、标题彩色 shadow、逐字 3%
  缩放四处按帧预算省略，理由写在源码注释里。字体全用已烘好的 cjk_16/20/24（各 7,411
  个字位，覆盖本轮全部字符串含 ° ±）与 montserrat，没有新增点阵资源。
  协议文档补 §5 总表里 0x2E/0x2F/0x30 三行 + 新的 6.18 AttitudeInfo 一节（中英两版）。

三、构建与核查

  - 推送：提交 02dfe98…（图标）+ ae3cfa5…（固件四文件）→ 服务端 b601b033da01 →
    4f83325eb8b3，标签 ios-build/r13-1231；GitHub 服务端 210 个 blob 逐路径复核一致，
    没有新增或删除文件。
  - run 52928083271（iOS Build / ios-build/r13-1231）= success，pick-runtime 与 build
    两个 job 都 completed/success；同标签的 Tweak Build run 52928083257 也起了。
  - 出包 56,892,261 B / SHA-256 e121aff6f48feaf201a3159df5ed009c75fee4832d350fdfdc71d7fb257f38d8，
    交付名 squaredisplay-0.4.6-1231十三轮-黑底白标图标.ipa。
  - 与十二轮那枚 r12-1231b.ipa 逐条目比过（24 条目、无增无减）：只有 3 条不同 ——
    Assets.car 1,467,400 → 1,434,232、AppIcon60x60@2x.png 3,447 → 2,569、
    AppIcon76x76@2x~ipad.png 4,220 → 3,172。主二进制 squaredisplay 仍是 10,336,896 B
    且 CRC 完全一致，小组件 282,504、usdz 33,012,837、三张 sqlite 底图也都一字节没动
    —— 这就从二进制层面证明了「本轮手机端只换图标」。
  - 成品图标像素核对（包内 CgBI PNG 解码）：120×120 近黑通道占比 0.883、亮像素 7.23%；
    152×152 近黑 0.889、亮像素 7.57%。十二轮那版同位置近黑只有 0.822，说明换图确实生效。
  - 构建跑完后自查发现呼吸环那层没节流，补了纯固件提交 fcf7697df6c0（只动
    shared/nav_ui/src/moto_nav_ui.cpp）。shared/ 不参与 iOS 编译（platforms/ios 下一个
    .cpp 都没有，App 内固件模拟页是 Swift 照 nav_ui 重画的），所以没有为它重跑构建，
    上面那枚 IPA 与源码树在这点上不矛盾。源码树以 fcf7697df6c0 为准。

四、交付清单（桌面「最终源码」）

    squaredisplay-0.4.6-1231十三轮-黑底白标图标.ipa   56,892,261 B
    ESP-Mosaico-IPA源码_20261231十三轮标注版_黑底白标图标与480画布姿态页等待页.zip
        210 个条目；与十二轮包逐条目 CRC 比过：只有 8 条不同（3 张 AppIcon、
        4 个 shared 文件、本 README），其余 202 条逐字节一致，没有新增/丢失条目。
        包自身的字节数与哈希不写在这里：写进包里的文本一变这两个数就同时失效。
    ESP-Mosaico-固件源码合集_20261231十三轮_480画布与姿态页等待页.zip
        153,101,997 B / sha256 264cdf4c03ca6580f12a01f9492700c03fb8cdc3d3eb3f4e711c72ebade6a3d8
        4,325 个条目（480方屏分支 56 + MotoNav圆屏分支 4,267 + 两份说明文本），与十二轮包
        逐条目比过：只有 4 个源码文件（全在 480方屏分支）+ 2 份说明变化，其余 4,319 条一致。
    被取代的十二轮两个整包与 r12-1231b.ipa 移到「旧版归档」。

五、作废上一轮的两处说法

  上一节「本轮明确没动的东西」里这两条到十三轮已经过期，按本轮实情更正：
    1)「480方屏分支本轮只同步 ble_protocol 两个文件」—— 十三轮 480方屏分支改了 4 个文件
      （nav_ui 的 .h/.cpp 与 protocol 的中英文档），ble_protocol 反而是八轮那版没再动。
    2)「BSP（画布仍按 466 栅格换算，未迁 480）」—— 画布那半句作废：480方屏分支的 nav_ui
      已经迁到 480×480 原生；BSP/面板驱动/触摸坐标 0..466 这半句仍然成立（没授权、没动）。

六、还等你定的两件事

  1) 480方屏分支要不要移植圆屏那一代的天气页与车辆信息页（0x2F ObdInfo）。现状是双向不对称：
     设置页/天气页/通知页的重做只在 MotoNav圆屏分支（480 分支的 create_settings_page 仍是
     旧行集、nav_ui/src 里没有 weather_page.cpp）；本轮的姿态页与等待页只在 480方屏分支。
     按「不擅自加东西」处理，本轮没动。
  2) 十四轮那五条（固件模拟卡顿与自动播放、去掉页内设置项、去掉一级菜单的演示导航入口、
     设置页看不到设置项、车模再提亮）——你说了「固件模拟端先不动」，全部排队待命。


【12-31 晚 第十四轮 固件模拟 60Hz 自演 + 设置页看得见 + 车模再提亮】

需求原话：「ipa端需要修改：1.固件模拟里的各种动画都很卡顿，固件模拟取消下面的设置项目，让上面
的模拟内容自己动你去预设好；固件模拟里面的导航上的内容也一样你也直接用演示导航的画面，把外面
单独的演示导航去掉；每个页面预设的内容要流畅丝滑，设置页面现在看不到设置项2.车模的画面还是很
按」，做到一半追加「固件模拟里面的刷新率改60」。本轮只动 IPA 端：shared/ 一个字节没改，固件端
不需要打补丁，也不需要重新出固件整包（十三轮那份仍然有效）。

一、固件模拟页整页重写（platforms/ios/App/Screens/DisplaySimulatorView.swift，899 → 598 行）

  1) 屏下面那一摞控件整块删掉。原来八组 Simulator*Rows（Slider / Picker / TextField /
     Toggle / Form，共约 380 行）全去掉，改成每页自带脚本自演；只留页签与左右划屏
     ——不点页签就没法单独看某一页，那不算「设置项」。文末提示语跟着改成
     「左右划屏或点页签换页 · 屏内每页按预置脚本自己演，数值改不动了」。
  2) 卡顿的根因不是渲染慢，是心跳 250ms：旧写法每帧 phase += 0.25，等于 4Hz 跳档，
     看什么都是一卡一卡。本轮三处一起抬到 60Hz：
       · 心跳 250ms → 16.667ms（Task.sleep 16_667_000ns）；
       · 屏内快照最小间隔 paintInterval 120ms → 15ms；
       · SceneKit 正视图档 preferredFramesPerSecond 20 → 60（MosaicoShell.makeUIView）。
     相位改成「现在 − 进页面那一刻」（sim.epoch），不是每帧累加，所以掉帧、切后台回来
     都对齐当前时刻，不会累积错位。间隔为什么写 0.015 而不是 1/60：心跳本身有抖动，
     卡着等长会让偶发提前到的那一拍被节流掉、下一拍空一档，看上去反倒更抖，留 1.7ms 余量。
     静止的页（等待页、歌词不动的那段）face 值不变，onChange(of: face) 不触发，一帧都不
     重画，所以 60Hz 不是固定开销。代价也讲清楚：屏内快照是主线程上 ImageRenderer 对
     480×480 的单趟渲染，60Hz 全开时 CPU 明显高于 30Hz；真机上若觉得发热或掉帧，回退点
     就是心跳周期与 paintInterval 这两个数。
  3) 每页的预置脚本全部闭式（sin / 取模 / smoothstep），不做增量累加，同一时刻永远同一帧：
       · 车速：62 + 44·sin(2πt/41) + 10·sin(2πt/9.3)，城市到郊区 41s 一圈；挡位按
         22/46/78/116/160/240 km/h 分六档，转速 = 1500 + 5300·挡内进度 ±180 抖动
         （换挡那一下回落是真台阶，不是刷新不及时）；水温 96s 从 78℃ 暖到 90℃，
         电压 13.5±0.6V（23s），气温 23±2℃（120s）。
       · 音乐：只喂相位，画布内那套 2600/600/3200/600ms 的槽位表照旧。
       · 姿态：侧倾 ±13°（5.2s）叠 ±4°（1.7s）才像连续压弯；俯仰 2.4°（8.6s）+1.1°（2.3s）；
         海拔 42±4m（52s），导数 29 m/min 正好落在协议给 vsi 的 ±30 里；定位精度
         3~5.5m（11s），固定有定位。
       · 设置：18s 一轮 —— 0.4~6.0s 从顶滚到底，7.5~11.5s 滚回顶，12~17s 演一次点行弹
         大横条并拖它（偶数轮亮度 42→86%，奇数轮弹窗停留 3→12 秒）。
       · 通知：15.5s 一轮 —— 前 7.5s 是「到达瞬间」横幅（停留条从 1 倒到 0，对得上固件
         默认 5s），后 8s 看下拉汇总，两态各看一遍不用手切。
       · 天气：24s 一轮 —— 12~19s 展开逐时弹层，「当前」那格每 1.5s 往后走一格（共 8 格），
         天气码每 12s 换一档（0/1/2/4/3/5/6 七种手绘图标轮完）；手机取到实况时优先用
         实况那批（就是 0x26 会下发给方屏的数据）。

二、导航页改成演「演示导航」那一屏，且这一页绝不替用户起会话

  不能直接调 model.startDemoNavigation()：ContentView 的 navigationPath 是从会话状态派生的
  （isNavigationActive 且未最小化 ⇒ 栈顶强制 [.activeNavigation]），在模拟页里起会话会把栈顶
  换成骑行页，这一屏当场被打断 —— 这就是你看到「一按演示导航就跳走」的机制。
  改法分两路：手机正在导航 ⇒ 10Hz 镜像 RoundFace.current(for:)（NavCore 快照本身约 4Hz 才变
  一次，而 current(for:) 每份都要把整条路线重新投影，60Hz 每帧算纯属浪费）；没在导航 ⇒ 按固件
  演示导航同一套字段自演 36s 一轮：四个路口（文一西路左转 / 天目山路直行 / 紫金港路右转 /
  文一西路直行，9s 一个，300m 往下读）、五车道加推荐道（LaneTurn 原值 1/3/5，推荐下标 0/2/4，
  口径与 applyDemoGuidance 一致）、限速 60、剩余里程 6.4km 与时间线性收、航向 12°/s、离路口
  160m 内亮红绿灯（14s 一轮 = 8s 红灯读秒 + 6s 绿灯，与 BLE 推给方屏的相位公式同一条）、
  18s 后压一段区间限速卡（60 限速、均速 52→63、进度条走满）。固定路线与底图借的是画布里
  给主题缩略图留的 demoState（0…3），不碰 NavCore、不碰定位、不发 BLE。

三、设置页面看不到设置项（platforms/ios/App/Design/SquarePanelCanvases.swift）

  根因写在画布注释里：那九项原来是整屏喂给 ImageRenderer 做一次离屏快照的视图树里唯一的
  ScrollView，这种单趟渲染没有第二趟布局，内容根本画不出来 —— 所以「看不到设置项」。
  改法：SquareSettingsFace 新增 listScroll（已经滚掉的像素），画布改成 448×408 的视口 +
  .clipped() + .offset(y: −listScroll)。列表真实高 598、视口 408、可滚 190（scrollLimit），
  滚动量由上面的脚本给。实时预览（SquarePanelView）与快照走同一条路径，两边看到的一致。

四、取消一级菜单里的演示导航入口（platforms/ios/App/Screens/SettingsSheet.swift）

  一级菜单从 6 行回到 5 行：方屏显示 / 导航设置 / 车辆与联动 / 系统服务 / 固件模拟。按钮连同
  因此没人用的 settingsEntryButton 助手一起删（settingsEntryButtonWithAccessory 还在用，留着）。
  要真起一次演示导航：首页小组件那颗「演示」（squaremini://demo，见 ContentView.swift:70）。
  platforms/ios/UITests 里三处用例（testRideLight / testRideDark / 两条演示导航用例）改由
  DEBUG 启动参数 --moto-demo-on-launch 起会话，testPublicHomePreview 去掉那条入口断言；
  全仓已 grep 过，没有 demo-navigation-button 残留。

五、车模画面还是很暗（platforms/ios/App/Design/CarStage.swift 的 studioRadiance）

  这次把上限算给你看：车身 metalness=1，只反射环境图；官方银取色 #B7BBC0（均值 0.72）、
  环境图是 8bit（≤1.0）、lightingEnvironment.intensity 你定在 0.45 ⇒ 线性 0.324 ≈
  sRGB 165，而这还只是正好镜到灯的那一块；侧面反射的是天空基底（编码 26~45 → sRGB 50~80），
  对照你给的实拍照片 p50=174，差的就是这一截。
  0.45（八轮你指定）与灯光强度 fill.intensity=155（八轮实测再高就把玻璃与轮胎洗白）都没动，
  只抬环境图的中段：基底 0.048/0.050/0.056 → 0.130/0.134/0.146，竖向渐变 0.145/0.155/0.190 →
  0.620/0.660/0.740，顶棚起亮 0.57 → 0.48 且增益 2.05/2.08/2.15 → 2.40/2.44/2.50，地平冷色带
  0.12 → 0.15，两侧竖条灯 σ 0.14 → 0.17 且增益 1.85 → 2.60（加宽不加压不下的峰值）。
  还要更接近照片只有两条路，都需要你点头：① 把 0.45 往 1.0 提（八轮就是因为它刺眼才压下来的）；
  ② 换 float/HDR 环境图（能突破 8bit 天花板，代价是体积与首次加载时间）。

六、构建与核查

  - 推送：一个提交改 7 个文件，远端头 f22613d52ba7 → 92c66ef72979，标签 ios-build/r14-1231。
    服务端 210 个 blob 逐路径复核一致：没有新增、没有删除；shared/ 不在改动集合里。
  - run 52934393252（iOS Build / ios-build/r14-1231）状态与出包结果见下一节实测记录。
  - 与十三轮那枚 squaredisplay-0.4.6-1231十三轮-黑底白标图标.ipa 的逐条目比对结果见下一节。

七、交付清单（桌面「最终源码」）

  - squaredisplay-0.4.6-1231十四轮-固件模拟60Hz自演.ipa：56,825,950 B（54.19 MB），
    SHA-256 88dfee956ccbd2810f9db1e71141718b8772bc1917f727aeb36c28571ca561b6。
    run 52934393252（iOS Build / ios-build/r14-1231）= completed/success，head_sha 就是
    推上去的 92c66ef72979；pick-runner 16:50:00 起、build 16:50:15 起、16:58:34 出包，
    全程 8.7 分钟，两个 job 的 steps 无一失败。同标签触发的 Tweak Build run 52934393236
    排队约 15 分钟后被 cancelled，整条 run 判 failure、没有 artifact。那条跑的是
    tweak-build.yml，产物是越狱侧的通知桥 squaremini-notify-bridge-deb，与 IPA 无关；
    本轮提交（只动 platforms/ios）没碰 tweak/，所以那枚 deb 仍以十三轮 run 52928083257
    的 67,510 B 为准。
  - 与十三轮那枚 squaredisplay-0.4.6-1231十三轮-黑底白标图标.ipa 逐条目比过：文件条目两边
    都是 19 个（含目录 24 项），集合完全相同、无增无减，只有 3 条内容不同 ——
      squaredisplay 主二进制 10,336,896 → 9,988,176（-348,720）；
      Assets.car 1,434,232 B 尺寸没变但 CRC 变了；
      PlugIns/SquareMiniWidgets.appex/Metadata.appintents/version.json 52 B 同理。
    主二进制缩掉这 34 万字节是本轮该有的方向：模拟器页源码 40,507 → 26,628 B，重写的同时
    把 ScrollView / Form / Picker / Slider / TextField / Stepper 那些会生成大量特化元数据的
    视图树整个删了。Assets.car 与 version.json 这两条属于工具链重编的非确定性产物 ——
    本轮没有动过任何图标资源（三张 AppIcon PNG 在源码包里 CRC 未变），小组件二进制
    SquareMiniWidgets 282,504、车模 Versailles_C5X_silver.usdz 33,012,837、三张底图
    shaanxi-v1 38,883,328 / xian-sat-v1 19,451,904 / xian-water-v1 2,887,680 全逐字节一致。
  - 本轮改动确实进了包：从 IPA 主二进制里能搜到「左右划屏或点页签换页」这串十四轮新加的
    提示文案，而十三轮那枚搜不到；两枚都能搜到 DisplaySimulatorState / MosaicoShellStage /
    SquareAttitudeFace，说明只是同一批类型换了实现而不是整块丢失。
  - ESP-Mosaico-IPA源码_20261231十四轮标注版_固件模拟60Hz自演与设置页可见.zip：210 个条目，
    与十三轮包逐条目 CRC 比过 —— 只有本轮动过的 8 条不同（DisplaySimulatorView.swift、
    SquarePanelCanvases.swift、MosaicoShell.swift、SettingsSheet.swift、CarStage.swift、
    DesignSnapshotTests.swift、SquareMiniUITests.swift、本 README），其余 202 条逐字节一致，
    条目集合无增减。包自身的字节数与哈希不写在这里：写进包里的文本一变这两个数就同时失效。
  - 固件交付包按你的要求改了范围：「后面一直都是方屏」，所以从这轮起包里只放
    480 方屏分支，MotoNav 圆屏分支整个拿掉。新包
    ESP-Mosaico-固件源码_20261231十四轮_只含480方屏分支.zip —— 57 个条目
    （480方屏分支 56 个源码文件 + 固件侧改动说明.txt），46,396,547 B /
    SHA-256 fcd9627b277f5339c778f9762095ac1731c871aeba8a79d43ccf5ebdad494281。
    与十三轮那份合集对比：4,325 个文件条目 → 57 个，删掉的是 MotoNav圆屏分支的
    4,267 个文件加《MotoNav圆屏分支-改动清单.txt》那份附件；保留的 56 个方屏文件
    与十三轮包内同名条目按 CRC 逐条比过、全部一致，说明本轮固件代码确实零改动，
    变的只有交付范围。圆屏源码没有销毁，本机核实到三处副本：改动后的工作副本
    work/ex/fw/f25（4,267 个文件）、未改基线的解包副本 work/f25_base/f25（同样 4,267 个
    文件，内容就是当初那份 motogps-f25-src-20261225.zip）、旧版归档里的十二轮与十三轮
    整包（各含完整 MotoNav圆屏分支/）；那份圆屏改动清单的正文也仍留在
    work/g76_f25_diff12.txt，要时可再生成。
    说明文本同步重写（442 行）：抬头改成「480 方屏固件源码 —— 十四轮同步版（只含方屏
    分支）」，第一节由「包里两个分支」改为「包里有什么」，并明确标注第二~十二节里
    凡以圆屏分支为主语的小节现在只是历史记录，本包内没有对应文件。
  - 零改动这条证了两遍，不靠记忆：base8/shared 与推送镜像 remote-repo/shared 逐文件
    0 差异；新包内 56 个文件与十三轮固件包同名条目 CRC 全同（含 nav_ui.cpp 559,060 B
    的姿态页 + 等待页 + 250ms 呼吸环节流、nav_ui.h 的 480 画布宏）。
  - 归档：被取代的三件移到「旧版归档」—— squaredisplay-0.4.6-1231十三轮-黑底白标图标.ipa、
    ESP-Mosaico-IPA源码_20261231十三轮标注版_黑底白标图标与480画布姿态页等待页.zip、
    ESP-Mosaico-固件源码合集_20261231十三轮_480画布与姿态页等待页.zip（这份是要留档的
    圆屏全量）。「最终源码」目录里现在只剩十四轮三件：IPA、IPA 源码包、方屏固件包
    （外加与本轮无关的 SquareMini-deb源码-20261230.zip）。
  - 本 README（含八~十四轮记录）随后以纯文档提交推回 app/mosaico-480-1228，不打 ios-build
    标签，因此不会再触发一次构建；上面那枚 IPA 对应的源码树仍是提交 92c66ef72979。

八、还等你定的三件事

  1) 圆屏已经移出交付包，那这笔账就更得摆到台面上：480方屏分支要不要移植圆屏那一代
     重做过的设置页（十轮）、天气页（十一轮）、消息通知页（十二轮），以及车辆信息页
     （0x2F ObdInfo）—— 那三页当时只落在 MotoNav 圆屏分支，方屏这边一个都没有；
     方屏独有的是 480 画布、0x30 解码、车辆姿态页、等待导航连接页。本轮仍未动
     （按「不擅自加东西」处理），你点头我再按方屏栅格重画。
  2) 车模要不要走第五节那两条更亮的路线（提 0.45，或换 float/HDR 环境图）。
  3) 60Hz 是按你的要求做的，但它把屏内快照推到主线程 60 次/秒的上限；真机上如果觉得发热、
     掉帧或影响导航页流畅度，说一声，我按 45Hz 或 30Hz 出一版给你对比。


【12-31 深夜 第十五轮 车模金属与玻璃提亮 + 设备模拟改名 + 导航页会动 + 画面再大 20%】

需求原话：「1.车模的亮度还是没有提升 轮毂、银色镀铬这是现在还是发暗，玻璃这是也是不够真实
玻璃的透亮感。这次你调整完参数后截图给我确认，看是否还需要继续调整；2.固件模拟改成设备模拟、
里面的导航画面现在不会动 要会动路径也要会动，页面按钮排骨改为下拉滚动形式，取消左右切换的
按钮；3.设备的整体模拟画面再放大20%（包括设备本身）；以上修改完打包ipa 更新固件源码」。

本轮 12 个文件全在 platforms/ios，shared/ 一个字节没动（固件连续第二轮零改动）。逐文件的
十四轮 → 十五轮字节数（行数按 wc -l 口径）：
  App/Design/CarStage.swift              28,945 → 34,041 B（528 → 599 行）
  App/Screens/DisplaySimulatorView.swift 26,628 → 34,981 B（597 → 728 行）
  App/Design/RoundFace.swift             84,501 → 85,855 B（1810 → 1824 行）
  App/Design/MotoNavFaceCanvas.swift     23,486 → 24,091 B（451 → 457 行）
  其余 8 个文件（MosaicoShell / DeviceStage / SquarePanelCanvases / DeviceScreens /
  HomeScreen / SettingsSheet / WeatherService / SquareMiniUITests）字节数一个没变 ——
  「固件模拟」→「设备模拟」是等长的两字替换，改的是内容不是长度。
源码树仍是 210 个文件，无增无删。

一、车模还是暗：这次绕开 0.45 那道天花板（App/Design/CarStage.swift）

  先把「加不上去」这件事算清楚，因为它不是参数不够大：车身 metalness=1，只反射环境图；
  环境图是 8bit（线性峰值被 255 卡死在 1.0）× 你钉住的 lightingEnvironment.intensity 0.45
  × 银色 albedo #B7BBC0（均值 0.72），三层乘完侧面只到 sRGB 50~80，正对顶棚灯那块才 165。
  对照实拍照片受光面 p50=174，缺的是整段乘法上限，不是某个系数。你钉的两个值
  （0.45 与灯光强度 fill.intensity=155）本轮一个没动，改走三条不碰它们的路：

  1) 新增 applyReflectionChannel：给金属单开一条按材质的反射通道。SceneKit 里这个属性叫
     `SCNMaterial.reflective`（不是 reflection，r15-1231 那次就是栽在这个名字上，见第六节）。
     它与 scene.lightingEnvironment 是两条独立乘法、自带 reflective.intensity，因此不受
     0.45 约束：车身漆与镀铬条 2.6、玻璃 0.72、其余金属 1.8。判据按 metalness/roughness/
     diffuse 亮度与色度分档，三档窗口互不相交，未命中一律显式清空 contents，全写绝对值，
     所以缓存 clone 再进来结果不变（幂等）。
     关键取舍：介质材质（黑饰条、内饰、塑料）一律不给这条通道，继续吃 0.45 那条路 ——
     给它们加反射就是你先前否掉的「蒙白雾」。改完黑饰条 p50 30 → 37、内饰 20 → 27，仍然压得住。
  2) retintBodyPaint 由一档 0.72~0.85 改成 0.44 起三档（0.44~0.62 侧裙蒙皮、0.62~0.72
     轮毂与镀铬条、0.72~0.80 车顶外壳）。轮毂发暗的真因是 Material_25 那片 bright=0.500
     的侧裙蒙皮四轮以来一直落在窗口外，从没被改过；本轮它进来了。轮胎（metalness≥0.85 且
     bright<0.02）另转哑光 #2C2E32 / metalness 0.2 / roughness 0.62，免得和轮毂一个亮度。
  3) studioRadiance 天空基底 0.130/0.134/0.146 → 0.400/0.410/0.430，竖向渐变 0.620/0.660/
     0.740 → 0.320/0.350/0.400（基底抬、渐变补回落差，顶棚总峰值不变），地平冷色带增益
     0.15 → 0.10。侧面反射到的本来就是这样一片天，抬基底比抬灯有效。
  4) polishGlass：transparency 0.38 → 0.32，roughness 0.02 保持 —— 玻璃的「透亮」是
     对比度问题，不是亮度问题，压深本体 + 让 0.72 那一路给出高光边。

  离线解析式复算（同一套 studioRadiance/encode + PBR 近似着色，不是 SceneKit 实拍，
  绝对值有偏差、趋势与量级按照片校准），分区 p50 十四轮 → 十五轮：
      车身漆  74 → 198      轮毂    19 → 142      镀铬条  22 → 148
      侧裙骨架 32 → 159     玻璃    42 → 57       轮胎     0 → 48
      黑饰条  30 → 37       内饰    20 → 27
  参照照片量级：受光面 p5/p25/p50 = 135/152/174、高光 254；挡风 p50 44、侧窗 39；
  车顶黑件 p50 74。轮毂/镀铬从「和轮胎一个亮度」抬进银色金属件该有的区间，玻璃仍比
  车身暗一档（57 vs 198），这才像玻璃而不是镜子。
  预览图（桌面「最终源码」，两个机位各一组左右对照）：车模亮度对比_十四轮vs十五轮_1231.png。
  还要更接近照片只剩两条路，都需要你点头：① 把 0.45 往 1.0 提（八轮就是因为它刺眼才压下来的）；
  ② 换 float/HDR 环境图（能突破 8bit 天花板，代价是体积与首次加载时间）。

二、「固件模拟」改名「设备模拟」

  这一屏演的是设备那一页的画面，与手机端 OTA 那个「固件」概念无关，旧名容易让人以为在
  刷固件。改的是三处可见文案：一级菜单入口行（SettingsSheet 的 settingsEntryRow）、
  页面 navigationTitle、3D 舞台的 stageLabel；其余 8 个文件是同名词的注释与测试注释。
  全仓复核：platforms/ 下只剩 DisplaySimulatorView.swift 注释里 1 处历史提法（讲十四轮
  为什么把心跳提到 60Hz 的那句），其余全部改净。设备端 LVGL 没有对应字样，固件不用跟改。

三、导航页：底图要动、路径也要动

  「不会动」有两层原因，都在十四轮那版里：
    1) 演示走的是 demoState >= 0 那条分支 —— 路径被强制成 4 张固定街区缩略图（9s 才换
       一张），底图 mapUnderlay 又固定用 staticMap 那张死图，所以整屏 9 秒才跳一次。
    2) 就算按协议口径让车动，pixelsPerMeter = 0.5867、演示速度 33.3 m/s，一帧才挪
       0.13px，肉眼等于不动。
  本轮改法（只改演示口径，协议与固件一个字节没动）：
    · demoState 回到 -1，路径由 DisplaySimulatorState 自己投一条合成走廊 demoCorridor：
      5 段 × 300m、转向 -90°/0°/+90°/0°（左→直→右→直），一段 9s，正好与屏上「300m
      后右转」那串倒计时同拍；demoSpeedMPS = 300/9 = 33.33 m/s。
    · RoundFace.Ride 新增 mapScrollPx（滚动像素），demoPxPerMeter 取 1.1（演示专用增益，
      不写回协议）。墨黑主题的 staticMap 从写死的六行街区改成按 70px 周期取模滚动
      （上下各多画一行，滚起来不露空白），POI 按 8×70=560px 环绕；主干道下标跟着改。
    · 墨彩主题（MotoNavFaceCanvas）那 4 条写死的示意路网同样接上 mapScrollPx，横向
      周期取原来的间距 155px，上下各多画一条；纵向两条与行进方向平行，按地图常识不滚。
    · 路径折线按 sigma 分段生成，锚点固定在 RoundFace.vehicle(theme) = (240, 316)，
      所以车标不动、路网与路径一起往下走 —— 这就是「画面会动、路径也会动」。

四、页面切换改下拉滚动，左右箭头按钮删掉

  原来屏下是一排横向胶囊（ScrollView(.horizontal) + SimulatorPageChip）外加一行
  「‹ 3 / 8 ›」箭头。现在换成一颗 36pt 的下拉触发条（图标 + 页名 + n / 8 + 会转的
  chevron.down），点开是 168pt 高、可滚、自动定位到当前页的列表（ScrollViewReader +
  proxy.scrollTo(anchor: .center)，行高 34，勾选标记在当前页）。列表挂在
  pageTrigger 的 overlay 上，不参与布局，所以展开列表时 3D 画面一点不缩。
  左右两颗箭头按钮连同 SimulatorPageChip 一起删掉；左右划屏手势保留（横向位移 >44pt
  且明显比纵向长才算，列表里纵向拖动不会误触发）。无障碍标识 sim-page-menu 与
  sim-page-<n> 都留着，UITests 不用改选择器。

五、整体模拟画面再放大 20%（含设备本身）

  十四轮这块高度不是写死的：整框 .frame(height: 372)，减上下留白 14、VStack 间距 8，
  剩下的才给 3D；按代码常量算页签带 ≈34（胶囊）+ 7 + ≈34（箭头行）≈ 75，3D 实得约 275pt
  （源码注释里按 62pt 估算是 288，那一档偏小，这里按常量重算）。本轮把 3D 高度写死
  stageHeight = 346，整框 346 + 8 + 36 + 14 = 404。
  为什么抬高度就等于放大设备：MosaicoShellStage 的相机是竖向视场 projectionDirection =
  .vertical、fieldOfView = 20°、机位 (0,0,158)，"多少点画一个单位"只由这块视图的高度决定，
  所以设备本体跟着一起大 —— 建模尺寸、机位、bodySide=44.9 一个没动。
  346 / 275 ≈ +26%，满足「再放大 20%」；写死而不是给比例，是为了让第四节那个下拉列表
  展开时画面不缩。

六、构建与核查

  - 第一次推送：一个提交改 12 个文件，远端头 92c66ef72979 → 713b6ff4f18c，标签
    ios-build/r15-1231。服务端 210 个 blob 逐路径复核一致，shared/ 不在改动集合里。
  - run 52945993310（iOS Build / ios-build/r15-1231）= failure，唯一的编译错误：
      App/Design/CarStage.swift:394:26: error: value of type 'SCNMaterial'
      has no member 'reflection'
    SceneKit 这条按材质的反射通道属性名是 `SCNMaterial.reflective`（reflection 是旧名，
    SDK 里没有）。7 处 `material.reflection.*` 全部改名，三档增益 2.6/0.72/1.8 与判据
    一个没动；改名本身等长，CarStage.swift 34,027 → 34,041 B 那 +14 B 全在注释里把属性名
    写全成带前缀的 `SCNMaterial.reflective`。
  - 重推：提交 713b6ff4f18c → b24033b4a97f，标签 ios-build/r15-1231b，run 52947511123 = success。
    服务端仍是 210 个 blob 逐路径一致，无增无删。
  - 标签口径提醒：上面写的 ios-build/r15-1231 与 ios-build/r15-1231b 现在在远端 refs/tags
    里查不到 —— 从五轮起推送脚本的做法就是「标签一触发 workflow 立刻 DELETE 掉那个 ref」
    （g26_push5b.py 里那行 call('DELETE', '/git/refs/tags/' + TAG)），本轮沿用。刚用
    GraphQL 数过：全仓 refs/tags 只剩 4 枚（build-1215-verified、ios-build/carswitch-1230、
    ios-build/carswitch-1230s、ios-build/mosaico480-1228）。所以复核构建的现存指针是
    run 号 + 提交号（Actions 列表里 head_branch 仍显示那串标签名），八~十四轮章节写的
    标签名同理，是当时的触发标识而不是现在还存在的 ref。
  - 同标签那条 Tweak Build（run 52947511192）现场读回来是 job 结论 cancelled、artifacts
    0 个，与八~十四轮一样 —— 它跑的是 tweak-build.yml，跟 IPA 无关。
  - 七轮以来这个仓库的老毛病又犯了一次，说明一下：同标签触发的 Tweak Build 那条跑的是
    tweak-build.yml，产物是越狱侧通知桥 deb，与 IPA 无关；本轮没碰 tweak/，那枚 deb
    仍以十三轮 run 52928083257 的 67,510 B 为准（十四轮与本轮那三条同标签 Tweak run
    52934393236 / 52945993289 / 52947511192 现场读回来都是 job 结论 cancelled、
    artifacts 0 个，没有出过新的 deb）。

七、交付清单（桌面「最终源码」）

  - squaredisplay-0.4.6-1231十五轮-设备模拟与车模金属玻璃提亮.ipa：56,839,113 B（54.21 MB），SHA-256 4b5d6ccb46aaca823525f840881bb0018b3be33297dbb6d861d3ed50eca073df。
    与十四轮那枚 squaredisplay-0.4.6-1231十四轮-固件模拟60Hz自演.ipa（56,825,950 B）逐条目比过：
    文件条目两边都是 19 个，集合完全相同（仅新 0 / 仅旧 0），
    内容有差异的 3 条：
      Assets.car                                                 1,434,232 → 1,434,232 (+0)
      PlugIns/SquareMiniWidgets.appex/Metadata.appintents/version.json 52 → 52 (+0)
      squaredisplay                                              9,988,176 → 10,065,152 (+76976)
    车模 Versailles_C5X_silver.usdz、三张底图 shaanxi-v1 / xian-sat-v1 / xian-water-v1、
    小组件 SquareMiniWidgets、sqnav.sqlite、三张 AppIcon PNG 全部逐字节一致 ——
    本轮没动任何资源。
  - 本轮改动确实进了包（主二进制 9,988,176 → 10,065,152 B，+76,976）：十四轮那句
    「左右划屏或点页签换页」命中数 1 → 0，本轮新写的「下拉选页或左右划屏换页」从 0
    次变 1 次，这一进一出就是第四节那次文案替换；新符号 demoCorridor
    （0 → 4）、applyReflectionChannel（0 → 3）、
    reflective（0 → 2）也都搜得到。
    一个必须说清的口径：页面标题那类字面量（navigationTitle 和 settingsEntryRow 的标题串）
    在这份二进制里 UTF-8 与 UTF-16LE 两种编码都搜不到 —— 十四轮的「固件模拟」同样是 0 次，
    十五轮的「设备模拟」也是 0 次，所以改名这一项的进包证据只能落在源码树与提交上
    （提交 b24033b4a97f 里 SettingsSheet.swift 的那行入口文案），不能拿二进制的 0 命中当反证。
  - ESP-Mosaico-IPA源码_20261231十五轮标注版_设备模拟与车模金属玻璃提亮.zip：210 个条目，
    与十四轮包逐条目 CRC 比过 —— 只有本轮动过的 13 条不同（12 个 iOS 源码 + 本 README），
    其余 197 条逐字节一致，条目集合无增减。包自身的字节数与哈希不写在这里：写进包里的
    文本一变这两个数就同时失效。
  - ESP-Mosaico-固件源码_20261231十五轮_只含480方屏分支.zip：57 个条目（480方屏分支 56 个
    源码文件 + 固件侧改动说明.txt）。与十四轮那份比：56 个源码文件 CRC 全部一致，只有
    说明文本换了抬头与链路（补上 r15-1231 失败与 ios-build/r15-1231b 成功这两行）。固件连续两轮零改动
    这条证了两遍：base8/shared 与推送镜像 remote-repo/shared 逐文件 0 差异。
  - 归档：被取代的三件移到「旧版归档」—— 十四轮 IPA、十四轮 IPA 源码包、十四轮方屏固件包。
    「最终源码」目录里现在只剩十五轮三件（外加与本轮无关的 SquareMini-deb源码-20261230.zip
    和那张车模对比图）。
  - 本 README（含八~十五轮记录）随后以纯文档提交推回 app/mosaico-480-1228，不打 ios-build
    标签，因此不会再触发一次构建；上面那枚 IPA 对应的源码树仍是提交 b24033b4a97f。

八、还等你定的三件事

  1) 480方屏分支要不要移植圆屏那一代重做过的设置页（十轮）、天气页（十一轮）、消息通知页
     （十二轮）以及车辆信息页（0x2F ObdInfo）—— 那几页当时只落在 MotoNav 圆屏分支，方屏
     这边一个都没有；方屏独有的是 480 画布、0x30 解码、车辆姿态页、等待导航连接页。
     本轮仍未动（按「不擅自加东西」处理），你点头我再按方屏栅格重画。
  2) 车模要不要走第一节末尾那两条更亮的路线（提 0.45，或换 float/HDR 环境图）。
     装了这枚 IPA 之后你先看真机：如果轮毂/镀铬还嫌暗，那基本可以断定 reflective 这条路
     在 PBR 材质上给不了足够的量，下一步就该换 HDR 环境图，而不是继续调这几个数。
  3) 设备模拟那 60Hz 是按你的要求做的，它把屏内快照推到主线程 60 次/秒的上限；真机上如果
     觉得发热、掉帧或影响导航页流畅度，说一声，我按 45Hz 或 30Hz 出一版给你对比。
