# Cx Media Player（iOS / iPadOS）

这是按 Android 改动版功能重写的原生 iOS 工程，使用 UIKit + AVFoundation，并通过 Swift Package 接入 MobileVLCKit（VLC 解码引擎，兼容 WebM/MKV/AVI 等格式）与 AMSMB2（SMB2/3 共享访问）；无 Storyboard。工程可以在 iPhone 和 iPad 上运行（`TARGETED_DEVICE_FAMILY = 1,2`，最低 iOS 14.0）。

> 说明：APK 无法直接转换成 IPA，本工程是功能对应的 iOS 原生实现，不是原 APK 的二进制转换。
>
> **v4.3.3（Build 39）**：本版本从 **v4.3 基线**派生，做「上下滑播放下一文件停顿感」专项优化，修复 v4.3.1 引入的「滑动后下一视频一瞬间闪黑」，并新增**播放当前视频时后台预缓冲下一条视频首段字节**。不包含 v4.4 的 9:16 竖版画框、也不包含 v4.5 的双指捏合缩小看原画幅功能。

## 已实现功能（与 Android 版对应）

- 首页位置分区：启动后先进入「我的媒体」首页，分四区展示位置入口：
  - **导入**：把本机照片与视频导入到已保存 WebDAV 账户的指定文件夹。可用系统相册选择器（PHPicker，无需相册权限）或文件 App 多选，逐级选目标目录后串行 PUT 上传，显示文件名与进度；同名文件自动改名避免覆盖，自签证书与 Basic 鉴权复用已验证的会话。导入流程中可在任意层级新建文件夹：导航栏 `folder.badge.plus` 或 `+` 菜单里的「新建文件夹」，用 `MKCOL` 创建（校验空名、`/`、反斜杠与同名冲突），创建成功后自动进入新文件夹，直接点 `+` 即可导入。相册选择器、文件 App 选择器与「浏览其他目录」的目录选择器统一由 `SystemPickerStyle` 全屏呈现，并把系统选择器内部字体缩到 ≤16/12pt、正方形小图标等比缩小、关闭动态字体放大；导入页关闭 `largeTitleDisplayMode`，表格行高 52、字体 16/12、SF Symbol 固定 21pt，不跟随系统文字大小被放大。
  - **WebDAV 账户**：直接列出已保存账户的名称与地址，点击即进入该账户根目录；右上角 + 可新增，左滑可编辑/删除。
  - **其他网盘**：SMB 共享、FTP 位置的名称与地址，点击进入目录浏览；SMB 未填共享名时先自动列出服务器上的共享。
  - **本机与系统目录**：App 文档目录，以及通过系统文件选择器打开 iCloud Drive / 我的 iPhone / 其他 App 文件夹；选择器全屏呈现，首页、网盘目录页、文件浏览页统一行高 52、字体 16/12、SF Symbol 21pt 并关闭继承的大标题，与软件风格一致。
- 本地文件浏览：读取 App 的 Documents 目录，支持子目录、图片/视频/其他文件识别与排序。
- 导入文件：右上角 `+` 调用系统文件选择器，可一次导入多张图片/多个视频（自动重名处理）；同时在 Info.plist 开启了 `UIFileSharingEnabled` 和 `LSSupportsOpeningDocumentsInPlace`，可通过“文件”App 或电脑直接放入 Documents。
- WebDAV 浏览：右上角 `WebDAV` 输入地址/用户名/密码（自动记住），PROPFIND 列表、子目录浏览。
- WebDAV 上传：`WebDAVClient.upload` 用 `URLSession.uploadTask(fromFile:)` 流式 PUT（4K 大视频不占内存），带鉴权、自签证书放行与进度回调。
- WebDAV 文件管理：长按任意文件/文件夹弹出菜单（重命名、创建副本、新建文件夹、详细信息、删除），删除前有二次确认；底层复用统一 DAV 会话实现 `DELETE` / `MOVE` / `COPY` / `MKCOL`，`Destination` 为完整绝对 URL、`Overwrite: F` 防止误覆盖。工具栏 `folder.badge.plus` 可直接新建文件夹；本机 Documents 目录同样支持长按删除/重命名/新建文件夹（用 FileManager）。删除或改名后会清除 4K 缩略图缓存并刷新列表。
- 缩略图预览：图片用 `CGImageSource` 降采样；普通视频用 `AVAssetImageGenerator` 抽首帧；**4K WebM/VP9/AV1/MKV/AVI 等 AVFoundation 无法解码的格式**由 `VLCThumbnailGenerator` 借本地回环代理起一次静音短播放、用 libVLC 抓首帧快照，降采样后落磁盘缓存（Caches/VLCVideoThumbnails），串行/低并发 + 8 秒硬超时，不拖慢列表滚动。长按菜单的预览会放大显示已生成的缩略图。
- SMB / FTP 浏览：SMB 通过 AMSMB2 列共享与目录，FTP 通过内置轻量客户端（控制连接 + PASV 数据连接）列目录；两者都把 `smb://` / `ftp://` 直连地址交给 VLC 边下边播，图片按需下载到缓存后显示缩略图与播放。
- 4K 起播优化：VLC 专属格式（WebM 等）由本地回环 HTTP 代理取流，Basic 鉴权与自签证书交给已验证的 URLSession 处理，Range 精确转发；只在代理与直连双双失败时才退回整段下载缓存，避免 4K 大文件被误判降级。代理复用同一 URLSession 连接池、并发 delegate 队列、连接预热与有限并发发送（6 块），既不限速转发也不无限堆积缓冲；本地地址用纯 ASCII 固定路径，避免中文文件名导致静默退回直连。
- 起播等待：VLC `file-caching` 300ms、`network-caching` 按设备分级（代理模式 600/900ms，直连 1200/1400ms），看门狗 10 秒（直连重试 6 秒），2.5 秒切阶段提示；原生路径 `preferredForwardBufferDuration` 3 秒、Range 分块 2MB，避免起播前攒几十 MB 数据。
- 4K 播放丝滑：`clock-jitter=0` / `clock-synchro=0` / `drop-late-frames` / `skip-frames` 减少解码—显示排队抖动，VLC 进度回报节流到 0.2 秒避免主线程被 UI 更新拖慢；代理会话标记 `networkServiceType = .video`，连接预热任务补齐 Basic 鉴权与自签证书放行（此前预热任务握手必失败），连接池并发按设备分级（8–12）。
- iPhone Air 适配：`Info.plist` 开启 `CADisableMinimumFrameDurationOnPhone` 解锁 ProMotion 120Hz；`DeviceProfile` 按屏幕原生分辨率（2736×1260）、最大刷新率、内存与核心数、发热状态分级，动态调节缩略图并发、内存缓存上限、代理连接数、VLC 网络缓存与动画时长；播放页继续使用 `safeAreaLayoutGuide` 适配灵动岛与 6.5 英寸屏。
- 进度条拖动：拖动中只即时刷新时间文本，松手才提交一次 seek，并在 seek 后短暂忽略解码器回报的旧进度，避免 4K 网络流被连续 seek 请求堵死或滑块回跳。
- 双指缩放：图片与视频（含 VLC 解码的 4K）均支持双指开合缩放、放大后双指/单指移动画面与惯性，菜单显示 2 秒规则不变。
- 播放菜单：独立的透明点击层接收单击，加载提示层不拦截触摸；单击必定显示菜单并自动隐藏（2 秒），VLC 缓冲状态抖动不干预菜单计时。
- 图片 + 视频混合列表：点击任意图片或视频进入全屏播放器，列表按当前目录顺序播放，图片与视频可相互滑动切换。
- 抖音式上下滑：
  - 上滑下一条、下滑上一条，拖动时画面跟随手指移动；
  - 松手按位移/速度判定切换，带回弹和进出场动画；
  - 单视图实现，避免多播放器实例卡顿。
- 图片交互：双指缩放（1x–3x，缩放时禁用翻页手势，缩放退出后恢复）。
- 亮度/音量：屏幕上半区左右滑动调亮度，下半区左右滑动调音量（不再与上下翻页冲突）。
- 视频播放：`.mp4/.mov/.m4v` 等由 AVPlayer 硬解；WebDAV 上的 4K WebM/VP9/AV1、MKV、AVI、HEVC 10-bit 等由 VLC 解码引擎边下边播（libVLC 直接发 Range 请求，Basic 鉴权写入 URL、允许自签证书）；原生解码失败会自动切 VLC，VLC 直连失败再退回完整下载缓存。右下角可切换 `1x / 1.5x / 2x`。
- 图片覆盖层：全屏显示并自带左上角返回按钮；右上角为幻灯片按钮。
- 幻灯片播放：
  - 2s / 3s / 4s / 5s / 10s / 15s 间隔；
  - 循环播放、随机播放；
  - 只遍历图片项，混合目录中会自动跳过视频；
  - 图片切换效果（设置页「切换效果」可选）：左右滑动（默认）、渐变淡入、黑场淡出、缩放淡入、翻转、上下推入、滑屏渐变（双画面）；
  - 幻灯片左右滑双 view 渐变：播放页在 `imageView` 之上叠加 `nextImageView`，按手指位移实时设置第二画面 `alpha`（0→1）与轻微横向滑入，旧画面轻微变暗；松手达阈值补完渐变后直接提交，未达阈值一起回弹。选择「滑屏渐变（双画面）」自动切换时同样走两个 view 交叉淡入。
  - **抖音式上下刷（照片 + 视频）**：普通模式上下滑是整屏分页吸附，不是淡入淡出。`nextImageView` 固定在当前画面下方/上方整整一屏处（`dualFadePaging`），整个 `stageView` 随手指 1:1 位移，两个画面无缝推入推出；松手按 `height * 0.12` 位移或 600 速度阈值以 0.20s 吸附到下一整屏，未达标回弹，首/末条用 0.3 橡胶阻尼。进入素材即后台预取前后两条画面（`neighborCovers`），图片预解码原图，视频用 `TransitionCoverLoader` 取首帧封面（预取缓存 → `VLCThumbnailGenerator` 磁盘缓存 → ResourceLoader 抽帧 → VLC 快照兜底）。提交视频时封面在 `showItem` 起播前就盖上，`showLoadingOverlay` 在封面展示期间不显示转圈；只有 `AVPlayerLayer.isReadyForDisplay` 或 VLC `hasVideoOut` 这两个真正出帧信号才会撤掉封面（15 秒仍未出帧才恢复缓冲提示），实现「封面直接变画面」；滑动方向确定时还会用 `LocalStreamProxy.prefetch` 预连接下一条视频的 DNS/TLS/首个 Range 并提前启动本地回环监听（不切换代理目标、不断开当前播放）；进入素材时也对前后相邻视频做同样预热。封面始终拿不到时回退原有位移动画。
  - **v4.3.1 上下滑起播停顿专项优化**：① 预热任务从「收到响应头就 cancel」改为正常读完 2 字节结束，TLS/TCP 连接真正回到共享池供首个 Range 复用，`prepare` 命中预热时跳过重复握手；② 提交分页瞬间暂停旧解码与拉流，吸附动画 0.26s → 0.20s；③ `showItem` 先取消旧 `AVAssetResourceLoader` 的挂起 Range 再释放播放器，避免与下一素材抢连接池；④ 首帧若早于 0.15s 出画，改为延迟重试淡出封面（此前会丢信号导致封面定住十几秒），封面淡出 0.3s → 0.18s；⑤ VLC 首帧检测轮询 0.25s → 0.15s（进度文本仍按 0.2s 节流）。
  - **v4.3.3 下一条视频首段字节预缓冲（不是整段下载）**：当前素材已出帧后延时 1.2 秒，用独立的低优先级后台会话（`networkServiceType = .background`、单连接、串行）预取下一条视频的 `bytes=0~8/12MB`（容器头 + 前几帧），头部取完再补 `末尾 1MB`（非 faststart 的 MP4 把 moov 放文件尾）。数据按远端 offset 稀疏写入 `Caches/StreamPrefetch`，`StreamPrefetchCache` 用已覆盖区间索引 + LRU（最多 4 条、32/64MB 上限），鉴权头一起参与缓存 key。`WebDAVResourceLoader` 的 2MB 块请求与 `LocalStreamProxy` 的 Range 转发都先查缓存：完整命中就本地回填（AVFoundation 的内容信息探测也直接由缓存应答，零 RTT），未命中照旧走网络；代理路径命中时直接构造 206 响应回给 libVLC。手指确定方向时 `promote` 把在途预取提优先级并补启动；切换素材/离开页面取消无关预取，目标素材的预取结果保留。门控：当前仍在缓冲、幻灯片播放中或延时尚未到，一律不启动，避免与 4K 正在播放的拉流抢带宽。
  - **v4.3.2 闪黑修复**：v4.3.1 把「首帧早于 0.15s 就丢弃淡出信号」改成「延迟重试」后，`showItem` 起手的清理信号也被重放，导致封面在 0.16s 无条件淡出、露出黑色播放器容器，而 4K WebDAV 首帧通常要 0.3–2s。现改为：① `hideLoadingOverlay(fadeCover:)` 区分清理与出帧，起手清理、下载完成、`AVPlayerItem.readyToPlay`、VLC `onReady` 一律不淡出封面；② 新增 `AVPlayerLayer.isReadyForDisplay` KVO 与 VLC `onFirstFrame`（以 `hasVideoOut` 为唯一判据，`.playing` 状态与 `currentSeconds > 0` 不再算首帧）作为撤封面的唯一入口；③ 出帧后封面淡出 0.18s → 0.12s，底层已有画面，不留渐隐到黑底的变暗区间；④ VLC 看门狗触发时若已有视频输出则按就绪处理，避免收紧判据后慢速 4K 被误判失败降级下载。
  - 设置保存在 `UserDefaults`，key 与 Android 原版一致（`slideshow_interval` / `slideshow_repeat` / `slideshow_shuffle`），切换效果为 `slideshow_transition`。
- WebDAV 远程图片/视频直接流式加载（带 Basic Auth 头），无需先下载到本地。

## 与 Android 版的差异 / iOS 限制

- iOS 不允许像 Android 那样扫描整机存储，只能访问 App 沙盒（Documents）和用户通过文件选择器/“文件”App 授权的文件。
- 未实现压缩包解压、双栏管理；WebDAV 与本机 Documents 已支持删除/重命名/复制/新建文件夹，SMB / FTP 仍为只读（列目录与播放，不含写操作）。
- 未实现“外挂字幕”等原播放器已有但本次未涉及的功能。

## 在 Mac 上编译

1. 用 Xcode 15 或更高版本打开 `CxMediaPlayer.xcodeproj`；首次打开需联网解析 Swift Package（MobileVLCKit xcframework 约 215MB、AMSMB2 源码包）。
2. 选中 `CxMediaPlayer` target → Signing & Capabilities，选择你的 Team 并修改 Bundle Identifier（默认 `com.alphainventor.cxmediaplayer`）。
3. 连接 iPhone/iPad 运行，或选择 Archive 导出 IPA/TestFlight。

命令行编译（模拟器验证）：

```bash
xcodebuild -project CxMediaPlayer.xcodeproj \
  -scheme CxMediaPlayer \
  -configuration Debug \
  -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  build
```

## 生成未签名 IPA（无需开发者账号）

```bash
xcodebuild -project CxMediaPlayer.xcodeproj \
  -scheme CxMediaPlayer \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -archivePath build/CxMediaPlayer.xcarchive \
  archive \
  CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM=""

mkdir -p build/Payload
cp -R build/CxMediaPlayer.xcarchive/Products/Applications/CxMediaPlayer.app build/Payload/
cd build && zip -qr CxMediaPlayer-unsigned.ipa Payload
```

未签名 IPA 可用 AltStore / Sideloadly / TrollStore（视 iOS 版本）等工具自签安装；上架或 TestFlight 需要 Apple 开发者账号签名。

也可以直接把工程推到 GitHub，使用 `.github/workflows/build-ipa.yml` 在 macOS runner 上自动构建并下载 `CxMediaPlayer-unsigned-ipa-v<版本>-b<构建号>` 工件。

## 交付文件命名规则（以后每次迭代保持）

版本号由 `CxMediaPlayer.xcodeproj/project.pbxproj` 中的 `MARKETING_VERSION` 决定，CI 会自动读取并写入产物名：

| 产物 | 命名 |
|---|---|
| 未签名 IPA | `CxMediaPlayer-unsigned-v<版本>.ipa`（如 `CxMediaPlayer-unsigned-v3.0.ipa`） |
| 完整 Xcode 工程 | `CxMediaPlayer-iOS-v<版本>.zip`（如 `CxMediaPlayer-iOS-v3.0.zip`） |
| GitHub Actions 工件 | `CxMediaPlayer-unsigned-ipa-v<版本>-b<构建号>-<runner>`（多 macOS runner 矩阵并行，任一成功即可取件） |

每次升版本需同时更新 `MARKETING_VERSION` 与 `CURRENT_PROJECT_VERSION`，交付文件与 CI 工件名会随之带上新版本号，不再使用无版本号的固定文件名。

## 目录结构

```
CxMediaPlayer-iOS/
├─ CxMediaPlayer.xcodeproj/
├─ CxMediaPlayer/
│  ├─ AppDelegate.swift                   // 启动进入首页
│  ├─ HomeViewController.swift             // 首页：导入 / WebDAV 账户 / 其他网盘 / 本机与系统目录
│  ├─ WebDAVImportViewController.swift    // 选账户 → 选目录 → PHPicker 多选照片视频 → 带进度上传
│  ├─ NetworkLocation.swift                // SMB/FTP 位置模型、持久化与图片缓存解析
│  ├─ NetworkLocationEditorViewController.swift // 添加/编辑 SMB/FTP 位置表单
│  ├─ SMBClient.swift                      // AMSMB2 封装：列共享、列目录、下载到缓存
│  ├─ FTPClient.swift                      // 轻量 FTP 客户端：PASV 列目录与下载
│  ├─ RemoteBrowserViewController.swift   // SMB/FTP 目录浏览与媒体播放入口
│  ├─ MediaModels.swift                  // 媒体模型、类型判定、图片降采样加载
│  ├─ DeviceProfile.swift                // 设备能力画像：iPhone Air / ProMotion 120Hz / A19 Pro 分级参数
│  ├─ VLCThumbnailGenerator.swift        // 4K WebM/VP9/AV1 首帧快照 + 磁盘缓存 + 超时保护
│  ├─ WebDAVClient.swift                 // WebDAV PROPFIND / PUT / DELETE / MOVE / COPY / MKCOL / Basic Auth / XML 解析
│  ├─ FileBrowserViewController.swift    // 本地与 WebDAV 文件列表、网格/列表/紧凑视图
│  ├─ FileViewOptionsViewController.swift // 排列与排序设置
│  ├─ WebDAVConnectViewController.swift  // WebDAV 连接表单（主机/端口/协议/账号）
│  ├─ WebDAVAccountsViewController.swift // 已保存的 WebDAV 账户
│  ├─ WebDAVResourceLoader.swift         // AVAssetResourceLoader 边下边播（鉴权/分块 Range/自签证书/UTI，支持 4K 大文件）
│  ├─ VLCPlaybackBackend.swift            // VLC 解码后端（WebM/MKV/AVI/4K，WebDAV Range 边下边播、进度/倍速/音量/填充）
│  ├─ LocalStreamProxy.swift               // 本地回环 HTTP 代理：用 URLSession 转发 Range/鉴权/自签证书，VLC 只连 127.0.0.1
│  ├─ VideoLoader.swift                  // 远程视频下载缓存与进度回调（直连失败时兜底）
│  ├─ MediaPlayerViewController.swift    // 播放页：顶部返回/标题/更多（直达幻灯片设置）、底部进度+两排功能键，自动隐藏、双指缩放/放大拖动、亮度音量显示条、三态循环、幻灯片、上下/左右滑双 view 渐变（照片+视频）
│  ├─ StreamPrefetchCache.swift          // 下一条视频首段字节预缓冲：区间索引、稀疏磁盘写、LRU 限额（不整段缓存）
  ├─ StreamPrefetcher.swift             // 低优先级串行预取头部 8/12MB + 尾部 1MB，自签证书/Basic 鉴权、方向确定时提优先级
  ├─ TransitionCoverLoader.swift         // 滑屏第二画面封面：图片解码、视频首帧（磁盘缓存快路径 → ResourceLoader 抽帧 → VLC 快照兜底）
│  ├─ SystemPickerStyle.swift             // 系统文件/相册选择器统一全屏呈现 + 字体与图标缩小
│  ├─ SlideshowOptionsViewController.swift  // 幻灯片设置（间隔/循环/随机/切换效果/停止）
│  ├─ SlideshowTransition.swift               // 切换效果枚举与持久化
│  └─ Info.plist
├─ .github/workflows/build-ipa.yml
└─ README.md
```
