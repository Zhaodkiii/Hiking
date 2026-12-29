# Hiking iOS 应用内通知验收

范围为主 App 的短提示、可操作横幅、阻塞确认和字段错误，以及系统通知进入前台后的展示衔接。APNs、推送凭据、后台投递、桌面角标和持久化通知收件箱沿用原有业务协议。测试只使用隔离账号数据和模拟器，不投递真实通知。

## 执行结果

2026-12-29 在 iPhone 17 Pro 模拟器上以 iOS 27.2、Debug、串行 XCTest 执行。未使用真实业务账号或生产推送。

| 范围 | 通过 | 失败 | 跳过 |
| --- | ---: | ---: | ---: |
| 全量 HikingAppTests，批次 all04 | 614 | 5 | 14 |
| 最后一次通知专项，批次 focused05 | 87 | 0 | 0 |
| 按测试类和方法取最近一次结果 | 616 | 4 | 14 |

[逐项测试结果](tests.csv) 给出每个用例最后一次执行所在批次。全量运行时，S10 截图在收件箱投影加载完毕前读取了行程未读数。补充有时间上限的状态等待并保留原未读断言后，该用例复测通过。专项新增的字号上限用例比较两种字号设置下卡片高度，允许 1 pt 布局取整误差。合并行用于区分两次运行，并非最后一次重跑了所有测试。

本地化检查与 git diff --check 通过。扫描覆盖 13 个业务域及 App、Core、Foundation 共 631 个 Swift 文件，匹配到 134 处统一反馈调用。扫描结果只表示静态排查范围。

### 模拟器截图

| 场景 | 结果 |
| --- | --- |
| [验证码提交失败](screens/Auth-Sheet-Inline-Rejection.png) | 邮箱验证在弹层内清空旧码、就地报错，保留导航和首格焦点 |
| [最大辅助字号和深色模式](screens/Feedback-Capped-Banner.png) | 底层页面继续使用系统字号，悬浮提示限制在 XXL |
| [资料编辑和输入框](screens/Feedback-Sheet.png) | 横幅避开导航和当前输入框 |
| [全屏相册](screens/Feedback-FullScreen.png) | 成功提示位于下方，普通轻提示触摸穿透 |
| [消息列表](screens/HK30-S10.png) | 载入队伍、通知中心、同行邀请及行程通知后核对未读数 |
| [行程横幅](screens/HK30-S20.png) | 可点击的主体与关闭按钮相互独立 |

## 使用规则

| 场景 | 归属与行为 | 验收点 |
| --- | --- | --- |
| 邮箱、手机、二次验证、注销 | 一处可粘贴且支持系统自动填充的原生输入框，字段下方显示错误 | 错码清空并重新聚焦，断网保留输入，离开取消旧请求，中断静默，输入后移除旧错误 |
| 普通成功或信息 | AppFeedback.success / info，底部轻提示 | 避开键盘、输入栏和底栏，普通短文本触摸穿透，长文本可滚动 |
| 可恢复错误和警告 | AppFeedback.error / warning，导航栏下方显示，支持关闭和上滑 | 不夺取键盘，不依赖底层页面是否能看见，关闭不触发主动作 |
| 私聊、队伍、行程等前台通知 | NoticeHub.offer 进入同一投递队列，按事件去重、按房间合并 | 进入对应会话、撤回、开启录制或关闭横幅后清理。聊天点击只到列表，保持未读。其他详情仍需服务端核验 |
| 决策和高风险操作 | 当前页面的原生 alert、confirmationDialog，或顶层控制器的 UIAlertController | 保留输入、设置跳转、重试、撤销和破坏性确认，其他提示延后 |
| 持续状态 | ContentUnavailableView、ProgressView、行内校验、带重试的 NoticeStatus、带撤销操作的安全区工具条 | 不把离线、轨迹偏离、待同步、操作失败原因转换为一闪而过的消息 |

### 接入与生命周期

- SwiftUI 从 appFeedback 环境读取，UIKit 编辑器、相册、聊天输入栏通过其创建方显式传入。页面不再安装第二套悬浮宿主。预览和隔离视图默认无副作用。
- NotificationHostView 从挂载窗口确定 UIWindowScene。FeedbackWindow 不成为键盘焦点窗口，命中测试只放行卡片的可交互区域。原生弹窗始终由源窗口最上层控制器呈现。
- 同时只展示一条。优先级从高到低为确认、错误、警告、业务横幅、普通提示。短提示默认 2 秒，普通横幅 3.5 秒，前台业务横幅 4 秒且 10 秒后不得执行动作。手势、读屏和系统弹窗暂停普通倒计时，硬过期时间仍生效。
- 进入后台、登出、换号时清除短提示、闭包及去重状态。诊断记录仅留内存并去掉标题正文。系统通知待处理动作仍由独立的业务收件箱负责。

## 静态审计

[文件级扫描清单](inventory.csv) 中每格为相对 HikingAppClient 的源文件匹配行号，空白代表该规则未匹配。关键词和叠层是人工复核候选，可能涉及导航、进度、地图或图像渲染。清单覆盖源文件，不能等同于逐屏点测。可在 Hiking 根目录运行以下命令。

```sh
python3 HikingApp/scripts/check_feedback.py --csv docs/testing/ios-notifications/inventory.csv
python3 HikingApp/scripts/check_localization.py
```

| 业务域 | 重点排查 |
| --- | --- |
| Auth、AccountManagement | 手机、邮箱、Apple 授权、绑定、二次验证、注销、登录成功跨账号切换 |
| HikingHome、DestinationManagement、Settings | 地图与地点提示去重，定位和估算城市权限、管理操作及清理确认 |
| HikePlanning、HikingRoutes | 从计划开始记录、选用线路、收藏与导入、危险操作 |
| HikingRecording | 录制抽屉、照片批量保存、评价、GPX 失败、地图偏离、跟线确认 |
| MapChat | 会话、隐私、队伍、地点、地图共享、输入法未完成选词、UIKit 相册及嵌入控制器 |
| Notifications | 收件箱、通知设置、推送失效、点击、静音、队列撤回、动作截止和阅读状态 |
| Plaza、Profile、SecondCamera | 广场、个人主页、举报、拍摄、相册、编辑器和保存回调 |

## 通知字号和辅助功能

- 浮动横幅、轻提示和核验进度统一以 SwiftUI 的 `DynamicTypeSize.xxLarge`（XXL）为上限。正常字号和小字号按系统设置排版。应用内没有增加额外的字号开关。
- 上限仅作用于悬浮组件。页面正文、验证码表单、原生系统弹框、通知中心列表继续采用各自的系统排版。iOS 锁屏和系统通知中心由系统渲染。
- 同一屏幕分别设置 XXL 和最大辅助字号，验证组件高度一致，页面仍保留最大辅助字号。超出可用高度的长内容允许滚动，关闭按钮独立，不触发打开操作。
- 自动化测试读取原生输入框焦点，窗口截图不包含系统键盘。语音播报、触觉和真机锁屏效果仍需在设备上确认。

## 回归方法

在已安装对应运行时的 Xcode 环境，先选择可用的隔离模拟器。以下命令在 Hiking 根目录运行。测试包使用文件系统同步组，新增的测试文件会自动参与编译。

```sh
xcodebuild -project HikingApp/HikingApp.xcodeproj -scheme HikingApp \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -parallel-testing-enabled NO -only-testing:HikingAppTests test
```

通知专项包含 FeedbackSurfaceTests、OTPFeedbackTests、NotificationDeliveryTests 和以 HK30 开头的七个测试类。使用同一模拟器串行运行，防止多个宿主抢占键盘和测试窗口。

## 全量回归中与通知无关的四项待处理问题

| 用例 | 观察结果 |
| --- | --- |
| HikingAdminTabTests.testPlaceManagementTab | 用例要求“地点管理”独立标签，现有管理入口位于“我的”，实际底栏有四项。未更改管理权限或页面导航。 |
| HikingHomeGroupTests.testMixedPlacesAndIndependentRoutes | 短途筛选下地点模式多返回无线路地点 place-q。未修改首页分组规则。 |
| HikingRecordingSessionTests.testLocalKMZActiveReplacement | 用例硬编码的下载目录中没有“十万大山-无名双峰.kmz”，无法验证这条路线的 52 个标记和 50 张照片。 |
| RouteRelatedSmokeTests.testPublishedRoutePlanningLayout | 线路详情计划分区的高度增量约 126.33 pt，断言要求至少 238 pt。未调整该分区布局或放宽断言。 |

另有 14 项测试需要隔离服务、独立账号、真实上传环境或定位前置条件，执行时由测试自行跳过。详细结果以清单中的用例方法为准。
