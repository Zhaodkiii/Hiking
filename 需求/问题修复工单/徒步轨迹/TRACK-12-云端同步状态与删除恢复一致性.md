# TRACK-12 云端同步状态与删除恢复一致性

**首轮已接入，待现场验收 · P0 · 分项优先级见下文**

2026-12-12 · Hiking

[返回总索引](./00-轨迹问题与工单索引.md) · 原清单编号 28、33、34、35、36

## 问题说明

本地保存、加入同步、上传回执、跨设备恢复及删除分别有独立状态。列表缺少可见状态，删除范围不清，断网重试和异常文件可能导致用户看到的结果与服务端不一致。

## 复现与核查

使用隔离测试账号和两台设备或两个临时仓库。对照本地版本、已确认版本、服务端版本、删除标记、冻结任务、恢复游标和附件摘要。对比前台、离线、切换账号与重启。

## 修复方向

先明确删除范围及任务优先级，再补充同步状态和单项恢复。以账号及活动为隔离单位，任务幂等重放，遇到未知结果先核对服务端，失败项可追溯。

### 28 · 云端恢复改变时间和段编号（P1）

**恢复逻辑已核实**。恢复包含重复时刻、空时间及非连续段 ID 的合法样本。当前按数组下标编号，缺少时间使用开始时刻，重复时间用 nextUp 调整以满足主键。

1. 保存源段 ID、段内序号、原始可空时间，内部排序键独立处理。迁移时更新读取、导出、海拔图和速度计算，旧库保留兼容读取。
2. 无法证明原始时刻的历史记录保留质量标记。禁止把排序辅助时间用于速度或移动时长。恢复事务失败时保留旧版本和文件引用。

### 33 · 历史列表看不到单条备份状态（P1）

**界面缺口**。同一账号准备仅本机、排队、传输、完成、失败、冲突六种记录。开启自动同步前后对照列表与详情，验证 includeExisting 为 false 的历史记录行为。

1. 按当前账号批量读取状态。无绑定显示仅本机，已绑定但关闭同步时显示暂停。区分等待与传输，传输中必须有该活动的活动任务，服务端回执确认后才标已同步。
2. 详情保留单条加入与明确授权，失败显示原因和重试，冲突进入核对。离线、恢复联网、版本提交和切换账号时刷新，读取异常显示暂时无法查询。

### 34 · 本地删除与云端删除范围不清（P0）

**已核实**。用测试账号分别在未绑定、已绑定且同步开启、同步关闭和离线状态打开删除弹窗。核对当前确认文字及 hike_sync_deleted 对 owner_id 的判断。

1. 删除前读取最新归属和同步状态。仅本地活动列出会删除的资料；联动删除明确提示账号、云端和其他设备的影响，离线时说明联网后执行。
2. 若增加仅移除本机副本，使用独立操作和本机隐藏标记，避免普通删除触发云端任务或下次拉取自动回填。确认时重新核对账号与版本，变化则中止并刷新。

### 35 · 冻结上传与删除任务先后冲突（P0）

**时序待复现**。分别在冻结 job.json 后未发出、上传文件后未提交、服务端提交后回执丢失三个时点断网，再执行删除并恢复联网，记录请求顺序。

1. 每次发送前核对当前账号、删除标记及冻结版本。确认从未发送时撤销旧上传，删除意图优先。已发出且结果未知时通过原幂等键和版本核实提交状态。
2. 已提交则按确认的服务端版本发删除，存在其他设备更新时转冲突。确认终态才回收冻结材料。操作日志记录版本及结果，避免记录位置和照片。

### 36 · 单条恢复异常阻塞整页或静默跳过（P1）

**错误路径待验证**。准备 A、B、C 三条活动，令 B 分别出现摘要错误、临时断网、附件 404 和活动已删除。检查首次全量与增量拉取是否能处理 C，并记录游标。

1. 单条可隔离的失败持久化到按账号、活动和版本区分的重试表，继续其他项。鉴权失效、取消、账号切换或本地数据库不可写时停止本轮。
2. 仅在页内所有结果均成功或已可靠登记后提交游标。404 先核实删除事件与最新版本，未知缺件保留待核对。失败记录展示原因、次数和单条重试，成功后原子清除。

## 验收标准

- [ ] **28 · P1** 相同时刻不丢点，无时间点仍为未知，不产生极端速度。
- [ ] **28 · P1** 重复恢复后段 ID 和引用稳定，导出顺序与源文件一致。
- [ ] **33 · P1** 六种状态与详情一致，其他活动正在传输时本条不会误报。
- [ ] **33 · P1** 开启同步不自动上传旧私密活动，单条加入成功后列表立即更新。
- [ ] **34 · P0** 取消和切换账号均不触发删除；本机清理不产生远端删除任务。
- [ ] **34 · P0** 离线联动删除在联网后仅执行一次，另一设备按回执更新。
- [ ] **35 · P0** 未发送活动离线删除后无新增内容上传，已提交活动不重复建档。
- [ ] **35 · P0** 回执丢失、连续重启和换号后任务可收敛，不能使用另一账号提交。
- [ ] **36 · P1** B 异常时 A、C 均可恢复，补齐后只重试 B，无重复照片。
- [ ] **36 · P1** 游标提交前后重启都不会漏项，旧版重试不会复活已删除记录。

## 代码与需求

- [HikingTrackStore+SyncRestore.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingTrackStore+SyncRestore.swift)
- [HikingTrackStore+OSS.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingTrackStore+OSS.swift)
- [HikingHistoryView.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Presentation/History/HikingHistoryView.swift)
- [HikingActivityFileBackup.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Presentation/History/HikingActivityFileBackup.swift)
- [HikingActivityCloudSync.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Application/HikingActivityCloudSync.swift)
- [HikingActivityOutbox.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingActivityOutbox.swift)
- [HikingActivitySyncUploader.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Application/HikingActivitySyncUploader.swift)
- [HikingCloudRestore.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingCloudRestore.swift)
- [content.py](../../../HikingServer/hiking_records/content.py)
- [15-徒步活动离线同步与异常恢复.md](../../15-徒步活动离线同步与异常恢复.md)
