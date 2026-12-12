# TRACK-10 个人GPX导入导出与文件管理

**首轮已接入，待现场验收 · P0 · 分项优先级见下文**

2026-12-12 · Hiking

[返回总索引](./00-轨迹问题与工单索引.md) · 原清单编号 17、18、19、20、21、22、23

## 问题说明

个人轨迹目前可以通过发布入口解析 GPX，私密导入、管理、继续记录和标准导出还缺少完整流程。优先从历史详情离线导出，随后共用解析器实现私密导入、航点预览与续录。

## 复现与核查

以两步路样本验证 1,417 点的标准文件往返，以武功山样本验证 1,203 点和 47 个航点，再补多轨迹、多段、无时间、损坏及超限文件。使用离线设备检查是否出现意外发布请求。

## 修复方向

个人原件、标准化 WGS84 数据、显示副本、公开草稿分别管理。参考 DreamHua 与 Open GPX Tracker 的 GPXSession 和 GPXFileManager 分工，沿用 Hiking 的活动归属、文件保护和版本校验。

### 17 · 个人活动导出标准 GPX（P0）

**能力缺口**。分别选单段、九段、带航点、无定位但有时长的活动，从详情尝试保存到系统文件及分享。当前备份走 track.json.gz，缺少可供其他 App 读取的个人 GPX。

1. 复用两套参考项目按段组织数据的思路。按 stamp 顺序读取 WGS84，输出 UTF-8 GPX 1.1，每个非空段单独写 trkseg。保留单点段、有效高程、UTC 时间及选中的 wpt，缺测不补零，名称和说明做 XML 转义。
2. 导出前展示轨迹范围与航点选项。文件名去除路径字符，重名提供保留两份选项。流式写临时文件，解析校验后再交给系统保存或分享，完成或取消后回收临时副本。仅有用时的活动明确说明可导出内容。

### 18 · 个人导入与公开发布分开（P1）

**能力缺口**。从文件 App 打开两步路样本，检查能否离线查看、私密收藏并设为参考路线。当前选取入口位于发布流程。

1. 提取通用解析器，支持系统打开和 App 内选取同一入口。获得临时访问权后复制到隔离目录，完成读取即释放。预览名称、来源坐标系、段数、点数、时间和航点。
2. 提供仅查看、保存到个人轨迹、作为参考三种操作。预览取消清理临时文件，保存成功才登记索引。发布以独立操作创建草稿，沿用公开范围确认与服务端规则。

### 19 · 结构化解析时间、海拔与扩展字段（P1）

**解析范围已核实**。用包含多个 trk、trkseg、rte、wpt、缺失时间和扩展命名空间的文件对比原文和本地预览。目前模型保留原文和经纬度数组，后续统计拿不到完整样本。

1. 保留源文件与来源声明，另建轨迹、分段、点、航点的只读模型。按命名空间读取 name、desc、time、ele 及已知 speed 扩展，明确单位。缺测用空值，保留未知扩展的原文。
2. 兼容 GPX 1.0、1.1 与既有无命名空间文件，保持禁用外部实体。多轨迹按原顺序展示，混合路线与轨迹时提示选择。无时间的路径可作为参考，不能推算真实配速。

### 20 · 原始 GPX 预览遗漏航点（P1）

**已核实**。导入项目武功山 GPX，原文件一段、1,203 个轨迹点、47 个航点。当前本地原始预览传入空航点集合，服务端另行解析。

1. 复用同一份解析结果生成只读航点，保留顺序、名称和描述。对缺名航点使用稳定序号。将航点与轨迹应用相同坐标适配，点击可核对详情。
2. 区分原始航点和拟公开航点，切换公开选项或裁剪后更新公开数量。保留服务端最终预览，提示被排除的点，不静默改变原文件。

### 21 · 区分私密导入与发布限制（P1）

**限制已核实**。构造接近和跨过 2 MiB、12,000 个轨迹点、100 个公开航点的样本。每秒一个点时 12,000 点约为 3 小时 20 分钟的采样量。

1. 保留现有发布校验，个人文件单独制定经设备压测的解析预算。读入前检查大小，解析时逐段计数并支持取消。超过可视点预算只简化预览，保留原件。
2. 分别报告文件大小、点数、航点数及格式错误。发布超限时允许裁剪、拆分副本或关闭公开航点，预估处理后的计数并再次确认。

### 22 · 个人 GPX 文件管理（P1）

**能力缺口**。从文件 App 导入同名不同内容、异名相同内容的两份轨迹，检查重命名、检索、重新分享和删除后的状态。

1. 建立文件索引，记录稳定 ID、用户可见名称、来源、大小、摘要、导入时间和关联活动。用内容摘要判断完全重复，用内部 ID 管理文件，重命名仅改显示名。
2. 文件列表提供预览、分享原件、导出标准副本和删除。删除前区分原件与派生活动，引用计数归零才回收。索引与文件提交失败时回滚并允许下次启动核对。

### 23 · 从已有轨迹继续录制（P2）

**能力缺口**。对比选择历史参考线与从已有文件继续记录。覆盖有时间、无时间、多个轨迹和末点距当前位置很远的样本。

1. 参考两套 GPXSession 的 continueFromGPXRoot。保留源活动只读，明确选择后创建派生副本，继承选定历史段和航点，来源标记为 imported。
2. 首个实时点另建新段，跨段距离、空档时长和海拔跳变排除。分列历史几何长度与本次运动统计。已有活动录制时阻止重复开启，放弃续录只清理新增副本。

## 验收标准

- [ ] **17 · P0** 505 点九段记录重新解析后段数及点序一致，跨段无连线。
- [ ] **17 · P0** 断网导出、中文名称、特殊字符、取消分享和目标空间不足均保留原记录。
- [ ] **18 · P1** 未登录且离线时可预览 1,417 点的样本，不生成发布请求。
- [ ] **18 · P1** 重复打开、取消和授权失效均无半成品，私密保存后重启可读。
- [ ] **19 · P1** 两步路样本保留 1,417 点及首末 UTC 时间，分段和坐标数可核对。
- [ ] **19 · P1** 缺测、非法坐标、混合命名空间与未知扩展有可追溯的解析结果。
- [ ] **20 · P1** 武功山原始预览可核对 47 个航点，关闭公开后公开预览为零。
- [ ] **20 · P1** 裁剪前后、重开草稿和无航点文件显示正确。
- [ ] **21 · P1** 每项上限分别测试上限减一、等于上限、上限加一，区分失败原因。
- [ ] **21 · P1** 大文件中途取消能释放文件访问权限，既有私密原件完整。
- [ ] **22 · P1** 同名不同内容可并存，相同内容提示复用，取消后无重复索引。
- [ ] **22 · P1** 切换账号隔离私密文件，删除一个引用不破坏其他活动。
- [ ] **23 · P2** 相隔一天续录不产生跨日移动时间和跨城连线。
- [ ] **23 · P2** 暂停、崩溃恢复和重新导出后历史段无重复，原件摘要不变。

## 代码与需求

- [HikingSavedActivityView.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Presentation/History/HikingSavedActivityView.swift)
- [HikingTrackStore.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingTrackStore.swift)
- [HikingTrackStore+OSS.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingTrackStore+OSS.swift)
- [HikingRoutePublicationFiles.swift](../../../HikingApp/HikingAppClient/Features/HikingRoutes/Infrastructure/HikingRoutePublicationFiles.swift)
- [HikingRoutePublicationView.swift](../../../HikingApp/HikingAppClient/Features/HikingRoutes/Presentation/Publication/HikingRoutePublicationView.swift)
- [HikingRoutePublication.swift](../../../HikingApp/HikingAppClient/Features/HikingRoutes/Domain/HikingRoutePublication.swift)
- [HikingSavedRouteMap.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Presentation/History/HikingSavedRouteMap.swift)
- [HikingHistoryView.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Presentation/History/HikingHistoryView.swift)
- [HikingRecordingSession.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Application/HikingRecordingSession.swift)
- [publication_geometry.py](../../../HikingServer/hiking_routes/publication_geometry.py)
- [05-徒步轨迹文件模型.md](../../05-徒步轨迹文件模型.md)
