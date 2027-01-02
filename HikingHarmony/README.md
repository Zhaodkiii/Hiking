# 在路上 · HikingHarmony

鸿蒙手机和平板原生工程，采用 Stage 模型、ArkTS 和 ArkUI。对照 `../HikingApp` 的 Swift 实现，使用现有 `../HikingServer` 的账号、REST 和 WebSocket 服务。版本 1.6.3，开发包名 `cn.zhaodk.DreamHua`，目标 API 20，最低 API 15。DevEco Studio 26.0.1.470 内置的 HarmonyOS SDK 已完成本地编译。本地模拟器签名调试包已在本机 HarmonyOS 6.0 手机模拟器上安装、登录并运行。尚未进行签名真机验收。

## 本地运行

在 Apple Silicon Mac 上进入本目录。已配置的公开工具链位于 `~/Library/Huawei/OpenHarmony/20` 和 `~/Library/Huawei/HikingTools`。在新环境可运行 `./tools/setup-open.sh` 安装公开 SDK、Node 20.19.5 和 hvigor 6.20.0。需 JDK 21，默认使用 Homebrew 的 openjdk@21，支持 JAVA_HOME。编译用的 Node 与测试用的系统 Node 分开。

在第一个终端运行以下命令。如果此端口已经由相同的测试进程占用，可直接复用。

```sh
./tools/local-server.sh
```

它使用 HikingServer 的 Python 虚拟环境、Django 测试配置和 Android 的场景生成器，在 `127.0.0.1:18291` 启动仅本机可访问的临时 SQLite 服务。内含武功山、聊天室、队伍和模拟徒步者。测试账号仅见 `../HikingAndroid/tools/demo_server.py` 的 fixtures 分支，退出服务后临时数据会被清理。此服务禁用真实短信、外部推送和真实 OSS 凭据。已有 18290 服务可独立保留。

在第二个终端运行下列检查。完整回归依赖系统 Node 23.6+、Python 3 和 Pillow、Xcode 命令行工具、JDK 21、Android 工程已下载的 Kotlin 2.1.21 Gradle 缓存。缺少 Kotlin 缓存时先在 HikingAndroid 运行 Gradle 测试。

```sh
curl -fsS http://127.0.0.1:18291/health/
./tools/check-all.sh
open build/parity/index.html
```

只编译可运行 `./tools/build-open.sh`。脚本在 `build/openharmony` 下生成公开 SDK 的构建副本，调整 runtimeOS、API 版本表示和设备类型。输出 `build/openharmony/entry/build/default/outputs/default/entry-default-unsigned.hap`，仅用于编译检查。编译日志位于 `build/compile.log`，包含过时 API 和签名配置等警告。

## 本机交互预览

在本地测试服务已就绪的前提下，使用系统 Node 运行 `node tools/capture.mjs --interactive`，然后访问 [ArkUI 预览](http://127.0.0.1:18292/)。脚本在 `build/interactive` 中编译独立副本，自动登录本地测试账号。浏览器显示本机 OpenHarmony Previewer 实时输出的 JPEG，点击与拖动经本地套接字发给原生组件。预览服务只监听本机，允许单指操作。多个标签共享同一实例，按 Ctrl+C 停止。

交互预览与批量截图共用测试会话替换逻辑。预览环境不包含商业 SDK 的语音识别，也不能用于验收系统软键盘、后台定位、相机、推送、签名和凭据持久化。请勿输入个人信息。

## 华为工具链与真机

如已安装到 `/Applications/DevEco-Studio.app`，直接运行以下构建命令。安装在其他位置时将 `DEVECO_HOME` 指向应用内的 Contents。环境脚本只影响当前终端，建议与运行回归的终端分开。

```sh
./tools/build-harmony.sh
source tools/deveco-env.sh
"$HIKING_EMULATOR" -list
hdc list targets
```

调试包输出到 `entry/build/default/outputs/default/entry-default-unsigned.hap`。当前没有随项目分发签名配置。首次启动需阅读并确认开发工具和模拟器许可，在 Device Manager 下载安装匹配的手机镜像后创建并启动设备。如果命令行报告地区不可用，改用 IDE 查看官方提供的选项。

### 本机手机模拟器

当前设备为 `Hiking_API20`，使用 HarmonyOS 6.0.0.48 (SP1) ARM 手机镜像。设备未运行时，在已加载 `tools/deveco-env.sh` 的终端执行以下命令。该进程在运行期间需要保留。

```sh
"$HIKING_EMULATOR" -start Hiking_API20 -imageRoot "$HOME/Library/Huawei/Sdk"
```

等待手机进入桌面。在另一个终端进入本目录，核对桥接端口与已连接设备。端口可能随启动顺序变化。使用这台设备的端口替换下方示例，避免影响同时运行的其他模拟器。只需在端口尚未转发时运行 `rport`。先确保本地 Django 测试服务可用。

```sh
source tools/deveco-env.sh
grep 'listen bridge socket port' "$HOME/.Huawei/Emulator/deployed/Hiking_API20/Log/qemu.log" | tail -1
hdc list targets -v
export HIKING_HDC_TARGET=127.0.0.1:5557
hdc -t "$HIKING_HDC_TARGET" fport ls
hdc -t "$HIKING_HDC_TARGET" rport tcp:18291 tcp:18291
python3 tools/sign-simulator.py
hdc -t "$HIKING_HDC_TARGET" install -r entry/build/default/outputs/default/entry-local-simulator.hap
hdc -t "$HIKING_HDC_TARGET" shell aa start -a EntryAbility -b cn.zhaodk.DreamHua
```

在模拟器中用本地测试账号“山岚”登录，停在有底部导航的一级页面。下列测试只用于该测试数据，检查个人页、设置、存储、通知、收件箱、队伍、首页和记录页。它不会确认成行、发送消息或开始记录。请在另一个使用系统 Node 的终端执行完整回归。

```sh
./tools/test-emulator.sh
python3 tools/parity.py
python3 tools/check-frames.py
open build/parity/index.html
```

手机回归通过后脚本会核对设备名称和端口并关闭 Hiking_API20。失败时保留现场，排查结束后执行 `"$HIKING_EMULATOR" -stop Hiking_API20` 并以 `hdc list targets -v` 核实目标已离线。复用原设备，保留安装状态和测试数据。不要关停其他工程的设备。仅在构建和预览均结束后清理构建副本。

### 地图来源与本地 Key

首页右上角图层菜单、记录页的图层面板和设置中的定位与隐私页均可更换地图来源。默认沿用 ArkUI 自绘瓦片地图（OpenStreetMap 与 NASA GIBS），没有接入华为 Map Kit。选择高德并单独同意后加载官方 HarmonyOS NEXT 3D SDK。切回原生地图撤回该选项。无凭据、签名不匹配或地图初始化失败时保留原生底图。Django、轨迹记录和导出的经纬度保持 WGS84，只有地图显示时转换。

本机配置文件 `~/.config/hiking/maps.properties` 仅允许所有者读写。两端的 Key 分别使用 `AMAP_HARMONY_KEY` 和 `AMAP_ANDROID_KEY`，鸿蒙还需要匹配的 `AMAP_HARMONY_APP_ID`。构建前先通过 `./tools/build-harmony.sh` 生成 HAP。脚本仅注入本端的两个字段，并在退出时移除临时资源。桌面预览不包含高德 SDK 或 Key。请勿分发测试包或提交凭据。

新环境可先在没有本地 Key 时构建、签名、安装，在目标设备上读取 `hdc -t "$HIKING_HDC_TARGET" shell bm dump -n cn.zhaodk.DreamHua` 的 appId，据此申请独立的 [HarmonyOS NEXT Key](https://lbs.amap.com/api/harmonyosnext-map3d-sdk/guide/get-key)，重新构建、签名并覆盖安装。本机签名脚本仅为指定模拟器和调试包生成 30 天描述文件，使用 SDK 示例 CA 与独立本机密钥。保留 `~/.config/hiking/harmony-simulator/` 以维持签名。正式签名和授权需要单独配置。

### 签名与真机

1. 在[下载中心](https://developer.huawei.com/consumer/cn/download/)登录，获取 Apple Silicon 版 DevEco Studio，参阅[官方安装说明](https://developer.huawei.com/consumer/en/doc/HarmonyOS-Guides/ide-software-install/)。安装匹配的 HarmonyOS SDK，打开本目录的根工程。
2. 在项目的签名设置中使用具有相应包名权限的开发者账号完成调试签名。不要将证书、私钥、账号凭据写入源码。当前开发包名沿用 Django 允许的应用标识，正式上架前需核对华为项目绑定。
3. 连接可调试设备或启动模拟器，选择一个目标，执行下列命令，把设备回环端口转发到 Mac。选择 entry 运行。

```sh
hdc list targets -v
hdc -t "${HIKING_HDC_TARGET:?请先选择真机序列号}" rport tcp:18291 tcp:18291
```

4. 用同一临时测试账号核对登录、退出、强制关闭后恢复、聊天、通知、相机和定位授权。地图与签名媒体下载依赖各自的数据源。发布前还要将 `entry/src/main/ets/core/Api.ets` 中的开发地址替换为部署环境 HTTPS 地址，验证登录、WebSocket 和证书配置。不要将开发服务暴露到公网。

## 代码导航

| 目录 | 主要职责 |
| --- | --- |
| pages、core | 页面栈、底栏、未读数、协议封装、凭据存储、令牌刷新和上传授权 |
| auth | 隐私确认、手机和邮箱验证码、设备账号、身份管理 |
| explore | 地图、搜索、地点详情、路线、收藏、下载、现场位置共享 |
| recording | WGS84 轨迹、定位过滤、海拔、导航、历史、GPX、回放、备份、发布 |
| social | 收件箱、私聊、队伍、计划、位置聊天室、图片、通知与隐私设置 |
| profile | 用户资料、头像、年度统计、勋章、徒步形象和设置 |

主源码位于 `entry/src/main/ets`。在 `tools/pack-model.py` 中将 iOS 共用的 TrailPlaza.meshdata 转换为 glTF，`tools/render-thumbnails.py` 用 Blender 生成预览图。API 20 真机优先使用原生 3D 场景，手机模拟器使用 N-API 和 C++ 按相同网格及关节数据绘制。桌面预览保留静态缩略图。使用 `node tools/check-renderer.mjs` 在本机验证渲染帧和异常输入。

鸿蒙网络层用 JSON POST 和显式的 `X-Hiking-Method` 头表达 PATCH。Django 的 `common/middleware/mobile_patch.py` 只处理通知偏好、计划、聊天室个人设置、联系人设置四类既有路径，再交由原本的认证、权限和幂等逻辑处理。iOS 和 Android 仍可直接发 PATCH。

## 截图与回归

已登录本机临时测试账号「山岚」且应用在前台首页时，可以在指定鸿蒙手机模拟器上运行以下命令。先启动 `tools/local-server.sh`，完成 18291 反向转发并设置 `HIKING_HDC_TARGET`。场景检查使用冷启动的默认地图位置及模拟行人，结束时保留应用供手动复核。

```sh
source tools/deveco-env.sh
HIKING_EXTENDED=1 HIKING_SCENE=1 python3 tools/check-device.py
python3 tools/parity.py
python3 tools/check-frames.py
```

`tools/interaction-report.py` 仅用于重新索引本机已采集的交互截图，需要保留 `build/parity/interactions` 中的手动操作截图及安卓体验包对照图。它不会启动设备、自动填补缺图或上传文件。安卓体验包可在 HikingAndroid 目录按 `tools/ux.gradle` 首行命令构建，与现有应用并存。

- `node tools/capture.mjs` 从工程副本生成预览器专用版本，批量渲染 41 个状态。记录中收起面板的画面采用固定计时、空轨迹，仅用于布局核对。可指定部分页面，如 `node tools/capture.mjs member-profile edit recent`。本地测试账号登录和收件箱请求会访问 Django，页面切换和验证码输入框状态由测试脚本调度。预览版用内存凭据和宿主 UUID，正式源码使用 Asset Store 和系统 UUID。
- `python3 tools/parity.py` 将已有 iOS、Android 模拟器截图和本次鸿蒙截图配对，支持并排查看、叠加和左右键切页。不会修改其他端的基准图。
- 将各设备手动切到指定页面后，运行 `python3 tools/parity.py --capture-current member-profile --platform all` 可采集三台设备当前画面。也可单独选择 ios、android 或 harmony。优先显示新采集的 PNG，缺失时使用已有基准或预览器 JPEG。可用相同方式采集 `record-active` 的 iOS 或 Android 运行画面。来源和时间见界面标注。
- `python3 tools/check-frames.py` 检测缺页、空白、重复帧，写出 `build/parity/differences.json`。按 201 × 437 统一尺寸得到的 RGB 平均绝对误差用于排序排查。动态数据、系统栏、动画时刻与字体都影响结果，不能据此推断功能一致。
- `python3 tools/check-three.py` 提取三端原有爬升下降累积代码，同步比较 506 个采样点。其余测试分别见 `tools/check-{local,explore,social,track,member,composer,storage}.mjs` 和 `tools/check-all.sh`。

验收范围和未完成项见 [PARITY.md](PARITY.md)。

完整回归通过后自动移除 `build/qa`、`build/openharmony` 两个构建副本，截图和报告保留。设置 `HIKING_KEEP_STAGING=1` 可暂留副本供排查。测试并采集专项截图后，可用 `python3 tools/map-report.py` 核验本地图片并刷新地图与角色核对页。

### 地图手势回归

高德模式下，地点、聚合气泡、队伍和用户头像由原生 Marker 定位，路线由 Polyline 绘制。图标来自同一份 ArkUI 组件，位图生成与地图位置更新分开。选中队员的动态 3D 角色继续由 ArkUI 绘制。切换为原生地图后恢复原有瓦片和手势。地图来源的授权、定位与共享开关、Django 坐标格式不变。

测试时仅使用本机 Hiking_API20、模拟数据和测试 Key。启动设备、配置 HDC 并进入高德首页，确认显示武功山「2 处」。以下工具只在 1280 × 2832 的目标模拟器上注入手势，安装在单独测试环境中。每条命令前检查地图状态，录制路径不能重复。需要复现相同起点时，先冷启动应用。

```sh
python3 -m venv build/map-qa
build/map-qa/bin/python -m pip install hmdriver2==1.4.4 opencv-python-headless
build/map-qa/bin/python tools/map-gesture.py pan --record build/sample.mp4
build/map-qa/bin/python tools/check-pan.py build/sample.mp4 602 1211 182 88 --json build/sample.json
```

手势另支持 return、zoom、unzoom、rotate 和 reset-angle。平移检测的四个整数分别为首帧标记左上角的 x、y 和宽、高，换录屏时应重新选择唯一图标，避开阴影、相邻地名和重叠控件。检测通过 SIFT 特征估计底图平移，再对照标记的模板匹配位移。仅在底图有足够特征并且标记预期位置在画面内时评判，默认超过 6 个录屏像素或标记消失判为失败。旋转和缩放不适用此平移模型，另行核对录像和操作结果。采样频率不等于实际渲染帧率。

本次实测的报告在 [地图平移与手势](build/parity/native/index.html)。生成报告所需的录屏、截图和 JSON 仅保留在本机 build 目录，运行 `python3 tools/pan-report.py` 可根据已有资料重建该页。手势测试结束后按上面的模拟器收尾步骤关闭本次使用的设备。
