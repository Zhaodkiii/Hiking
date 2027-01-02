# 在路上 · Android

Android Studio 打开本目录。客户端使用 Kotlin、Jetpack Compose、CameraX、SQLite、WorkManager、OkHttp 和 OpenGL ES。与 [iOS 客户端](../HikingApp) 共用 [HikingServer](../HikingServer) 和账号作用域。Android 功能与界面仍有差异，详见[对照表](PARITY.md)。

## 构建

本机验证使用 JDK 21、Android SDK 36、Build Tools 35.0.0，字节码目标 Java 17，最低 Android 8.0。使用仓库自带的 Gradle Wrapper。Android Studio 会生成本机的 local.properties，也可设置 ANDROID_HOME。

```sh
./gradlew :app:assembleDebug :app:testDebugUnitTest :app:lintDebug
./gradlew :app:assemblePreview :app:assembleRelease
adb install -r app/build/outputs/apk/preview/app-preview.apk
```

| 变体 | 包名 | 后台与用途 |
| --- | --- | --- |
| debug | cn.zhaodk.DreamHua.dev | 默认直连 https://diary-dev.dreamwhale.top/hiking/api/v1/ ，与 iOS debug 一致。可用 hikingDebugUrl 覆盖 |
| debug 加 -PhikingLocalDatabase=true | cn.zhaodk.DreamHua.local | 在路上 · 本地，默认访问 http://127.0.0.1:18286/api/v1/ ，与演示包分开存储会话和录制数据 |
| preview | cn.zhaodk.DreamHua | https://hiking.dreamwhale.top/api/v1/ ，使用机器的调试证书签名，关闭调试，供安装体验 |
| release | cn.zhaodk.DreamHua | 同正式地址，默认产物未签名，需正式签名后分发 |

预览版会对正式后台执行用户发起的操作。签名不同的同包名应用无法直接互相覆盖，切换证书前应先备份本机活动。调试版不会自动切换到生产。网络配置仅允许调试版访问回环地址和模拟器宿主地址的明文 HTTP。上传授权、接口密钥和私有证书均由 Django 端管理。

## 真机直连开发后台

默认调试版直接通过 HTTPS 访问开发后台，聊天使用同一主机和 `/hiking` 前缀的 WSS。无需在电脑上启动服务或转发端口。若手机已安装 `cn.zhaodk.DreamHua.local`，以下命令保留原包名和签名配置，覆盖安装为“在路上 · 开发”。会话按 API 地址隔离，切换后台后需重新登录。

```sh
./gradlew -PhikingLocalDatabase=true -PhikingDebugUrl=https://diary-dev.dreamwhale.top/hiking :app:assembleDebug
adb -d install -r app/build/outputs/apk/debug/app-debug.apk
```

## 使用本机 Django 数据

先确认本机 Django 绑定 127.0.0.1，已完成数据库迁移，并为本地测试隔离短信、推送、邮件和对象存储写入。客户端只访问 Django，不直接连接 MySQL。使用一台已启动的模拟器执行以下命令。

```sh
adb -e reverse tcp:18286 tcp:18286
./gradlew -PhikingLocalDatabase=true :app:installDebug
adb -e shell am start -n cn.zhaodk.DreamHua.local/cn.zhaodk.hiking.MainActivity
```

## 隔离联调

下列命令在 HikingAndroid 目录内运行。第一步使用现有 Django 虚拟环境、临时 SQLite、内存频道和演示地点。测试进程仅绑定本机，停服后临时数据库会被删除。`--fixtures` 为设备回归测试启用两个测试身份，短信服务、外部推送和真实 OSS 密钥均关闭。无需连接生产库。演示线路仅供界面联调。

```sh
../HikingServer/.venv/bin/python tools/demo_server.py --fixtures
```

服务启动后可在本机访问 [健康检查](http://127.0.0.1:18290/health/)。仅此脚本的 `--fixtures` 模式接受测试号 `13800000000` 和 `13800000001`，区号选 +86，验证码为 `135790`。临时库初始化武功山 3 条示意线路、6 支队伍、6 位同行用户和聊天会话。使用短事务、WAL 及 IMMEDIATE 写事务减少双端同时操作的锁冲突。关闭服务后测试数据会清除，下次启动需要重新登录。请勿把测试模式开到公网。

在 `--fixtures` 后增加 `--scene` 会在临时库的武功山地点启动模拟行人和两支队伍。模拟器使用真实的位置租约、附近队伍和审批接口，跳过头像文件与活动文件上传。这个模式不会连接本机 MySQL，也不代表真实的边界核验结果。

在第二个终端选择一台空白 Android 模拟器。设备测试会在本地测试库内创建测试会话、消息和活动。使用正式 URL 或已有登录会话会跳过联网用例。

```sh
adb reverse tcp:18290 tcp:18290
./gradlew :app:assembleDebug :app:assembleDebugAndroidTest :app:testDebugUnitTest -PhikingDebugUrl=http://127.0.0.1:18290
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb install -r app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
adb shell am instrument -r -w -e fixtures true cn.zhaodk.DreamHua.dev.test/androidx.test.runner.AndroidJUnitRunner
adb shell am start -n cn.zhaodk.DreamHua.dev/cn.zhaodk.hiking.MainActivity
```

已有本地服务可将端口同时改为 18286，不带 /api/v1/ 后缀。设备测试固定在 18290 的隔离测试服务。应用的实时地址随服务端挂载前缀生成，每次连接申请新票据。账号作用域沿用 cn.zhaodk.DreamHua，调试与正式 APK 的私有存储分开。账号切换时不会自动合并未登录的本机活动。

## 可选登录与资源

手机号、邮箱和设备登录使用现有接口。Google 登录需要为 Android 包名及签名配置客户端，Gradle 属性 hikingGoogleWebClientId 传入公开的 Web 客户端 ID。服务端设置 GOOGLE_ANDROID_WEB_CLIENT_ID 和逗号分隔的 GOOGLE_ANDROID_CLIENT_IDS，分别用于校验受众和 Android 调用方。未配置时隐藏 Google 按钮。此次服务器变更保留 iOS 默认校验路径，无数据库迁移。未部署到线上。

`tools/pack_plaza.py` 从 iOS 的 TrailPlaza.meshdata 生成 Android 的 trail.mesh。已包含转换产物，普通构建无需执行转换。资源来自同仓库的图标、晨光、草地、勋章、角色网格和回放音效。

## 地图来源与授权

从首页右上角的“图层 → 在线地图”、现场地图或徒步记录的“地图图层”切换。首次选择高德时展示独立的第三方 SDK 说明，接受后才加载高德。切回原生地图会撤回本机高德授权。原生地图保留现有 osmdroid 手势与 OSM、OpenTopoMap、NASA GIBS 数据。高德使用官方 Android 3D 地图 SDK 11.3.300，支持标准、卫星和混合显示。离线 MBTiles 仍走原有本地渲染路径。

Gradle 按构建变体从 `~/.config/hiking/maps.properties` 读取独立的 Android 平台 Key。每行采用 `属性名=值`。只有本地调试包时只需首行。更改后重新构建安装。请限制配置文件读取权限，勿将其提交到仓库。

| 构建 | 属性名 | 高德控制台对应包名 |
| --- | --- | --- |
| debug 加 `-PhikingLocalDatabase=true` | `AMAP_ANDROID_KEY` | `cn.zhaodk.DreamHua.local` |
| debug 默认演示环境 | `AMAP_ANDROID_DEV_KEY` | `cn.zhaodk.DreamHua.dev` |
| preview | `AMAP_ANDROID_PREVIEW_KEY` | `cn.zhaodk.DreamHua` 调试证书 |
| release | `AMAP_ANDROID_RELEASE_KEY` | `cn.zhaodk.DreamHua` 正式证书 |

Key 会编入安装包的 Manifest。必须在高德平台绑定包名及实际签名 SHA-1，发布签名与本地调试证书分别核对。没有对应 Key 或不支持的 CPU 架构会保留原生地图。分发前核对[官方 Android 配置](https://lbs.amap.com/api/android-sdk/guide/create-project/android-studio-create-project)和[隐私合规要求](https://lbs.amap.com/api/compliance-center/check-and-reference/sdkhgsy)，在对外隐私政策同步第三方使用范围。

高德模式由 SDK 处理手势、相机、原生 Marker、Polyline 和 Polygon。现有样式渲染为标记图标，坐标交由高德管理。定位、轨迹计算和数据同步沿用现有逻辑。Django、GPX 和本地数据仍以 WGS84 存储。在高德显示时使用 SDK 的 GPS 坐标转换，回传点选位置时反向迭代。切换时根据 SDK 投影校准缩放，保留视口。平移时保留同一账号、同一筛选下的标记到新视口结果返回，列表和分页仍按请求范围隔离。

模拟器回归使用本地测试构建和 NativeGesturesTest 的 mapCapture 开关。先切到高德首页，再执行手势测试。屏幕录制可用 [跨端平移误差检测](../HikingHarmony/tools/check-pan.py) 复核，具体参数见 [地图回归说明](../HikingHarmony/README.md#地图手势回归)。

## 推送与联调证据

选填的 Android FCM 消息通道与 iOS 复用设备绑定、通知偏好及投递队列。应用使用 [Firebase Android SDK](https://firebase.google.com/docs/cloud-messaging/android/get-started)，同时设置 Gradle 属性 `hikingFirebaseAppId`、`hikingFirebaseProject`、`hikingFirebaseApiKey`、`hikingFirebaseSender` 后才初始化。调试环境固定为 sandbox，正式渠道可用 `hikingPushEnvironment` 指定环境。用户还须允许系统通知并主动登记。服务端使用 [FCM HTTP v1](https://firebase.google.com/docs/cloud-messaging/send/v1-api)、`FCM_PROJECT_ID` 和服务端应用默认凭据。沿用现有推送环境、外发开关和投递限制。实测使用模拟响应，未向外部设备推送。

`tools/pack_acting.py --check` 对照 Swift 核验 7 组角色动作的 84 个姿态参数。使用同尺寸双端截图运行 `python3 tools/parity_report.py`，可在本地 [界面对照页](build/parity/index.html) 切换并排、透明度叠加及部分改前版本。截图和录像只在开发机器上，构建清理后需重新采集。安卓端 [形象操作录像](build/parity/wardrobe.mp4) 记录旋转、换装和装备动作。

## 代码入口

[导航与启动](app/src/main/java/cn/zhaodk/hiking/MainActivity.kt) · [网络与会话](app/src/main/java/cn/zhaodk/hiking/core/Api.kt) · [地图与线路](app/src/main/java/cn/zhaodk/hiking/explore) · [录制与相机](app/src/main/java/cn/zhaodk/hiking/recording) · [消息与同行](app/src/main/java/cn/zhaodk/hiking/social) · [设备用例](app/src/androidTest/java/cn/zhaodk/hiking/DeviceTest.kt)
