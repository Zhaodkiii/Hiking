# 在路上 · OnTrail

在 Xcode 打开 [HikingApp.xcodeproj](HikingApp/HikingApp.xcodeproj)，选择 HikingApp 和 iPhone 模拟器。保留同级 data 和参考资料目录。后端环境和本地启动见 [服务端说明](HikingServer/README.md)，Web 管理端位于 HikingServer/backoffice-web。

| 工作 | 入口 |
| --- | --- |
| Android 开发 | [原生工程、构建与验证](HikingAndroid/README.md) |
| iOS 开发 | [客户端结构与依赖](HikingApp/项目目录结构.md) |
| 服务与日志 | [接口与联调](HikingServer/apps/map_chat/README.md) · [日志管理](HikingServer/LOGGING.md) |
| 产品与设计 | [产品需求](docs/product/Hiking产品需求规格说明书.html) · [原型](design/prototypes) · [图标探索](design/brand/explorations) |
| 测试和路线 | [模拟器脚本](tools/capture) · [测试输入](data/fixtures) · [线路资料](data/routes) |
| 实测证据 | [旧版原图](captures/ios/legacy) · [回归记录](captures/regression) |
| 商店投放 | [1.6.3 双语草稿素材](marketing/app-store/releases/1.6.3) · [历版 V1–V6](marketing/archive) |
| 宣传动画 | [V7 样片与制作方法](marketing/animation/v7/README.md) |
| 迁移复查 | [新旧路径](docs/development/moves.json) · [依赖清单](docs/development/dependencies.json) |

## 在根目录运行

```sh
python3 tools/maintenance/inventory.py "$(date +%Y%m%d-%H%M%S)"
python3 tools/maintenance/verify.py
bash tools/capture/simulator.sh
bash marketing/animation/render.sh v7
```

每行可单独执行。清单需要 Python 3.11+，逐项登记路径、类型、字节数、SHA-256 和当前跟踪状态。包含被忽略的本地文件，跳过 Git 内部对象和审计输出，不跟随符号链接。清单和迁移时保存的原文在 .local/audit，仅在本机保管。未暂存时 Git 会把搬迁显示为旧路径删除与新路径未跟踪，核验通过后再一并审阅。

## 素材保留

1.6.3 在本地封存简中和英文各 8 张 V4 截图与 1 条 V5 视频。manifest.json 记录来源和摘要。新增版本单独建目录，勿覆盖旧文件。档案不代表商店实时状态。V5、V6 的过程文件和历史输出保留在本机，Git 忽略大部分中间文件。迁机时务必连同 marketing/archive、参考资料和 .local/audit 一起备份，不能只用 git clone 恢复。参考资料包含独立仓库，保持原位置。

开发日志不入库。重复的 Celery Beat 派发提示默认每种每分钟记录一次，设置 LOG_BEAT_DISPATCH_INTERVAL=0 可关闭限频。已有日志不会被迁移脚本清理。
