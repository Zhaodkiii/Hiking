# iOS 模拟器截图

在根目录运行 `bash tools/capture/simulator.sh`。需要 Xcode、可用的 iOS 模拟器运行时和带 Pillow 的 Python 3。默认新建或复用专用 Hiking Capture 设备，运行结束会关闭该设备。初次创建可用 CAPTURE_DEVICE_TYPE 和 CAPTURE_RUNTIME 指定已安装的类型与运行时。

- [模拟配置](../../data/fixtures/simulator.json) 固定应用版本、语言、浅色外观下的时间和启动参数。业务示例来自 [PlazaDemo.swift](../../HikingApp/HikingAppClient/Features/Plaza/PlazaDemo.swift) 的 Debug 数据，日期按运行日变化。
- 每次写入 captures/ios/generated/版本/时间戳，包含配置、Git HEAD、工作区构建号和设备标识。脚本连续两次检查画面中部有效像素后才接受截图。超时应保留现场排查，不将失败批次用于发布。
- 人工检查角色、队伍与地点是否渲染完成，核对两种语言、测试名称和断行。原始截图不做文案叠加，不直接进入商店目录。公开发布前另行确认隐私、地图授权及真实版本功能。
