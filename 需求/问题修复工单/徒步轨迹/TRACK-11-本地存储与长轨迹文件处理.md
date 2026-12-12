# TRACK-11 本地存储与长轨迹文件处理

**首轮已接入，待现场验收 · P0 · 分项优先级见下文**

2026-12-12 · Hiking

[返回总索引](./00-轨迹问题与工单索引.md) · 原清单编号 25、26、27、29

## 问题说明

轨迹持续写入 SQLite，结束后再生成 JSON、压缩、冻结和上传。录制过程中可保存的数据量可能超过单文件同步上限。需要同时处理写锁等待、内存峰值、容量预警和删除残留。

## 复现与核查

在临时库回放 505 点样本和长轨迹，记录事务延时、进程峰值内存、临时目录占用、原始与压缩字节数、段数和校验结果。分别模拟写入、压缩和删除中断。

## 修复方向

先验证服务端上限并给出可恢复的本地结果，再改造写入和导出。正式数据由事务保护，临时文件校验完成再切换，后台清理按引用和任务状态执行。

### 25 · 录制主线程与 SQLite 写入耦合（P1）

**性能待测**。在临时测试库模拟写锁竞争，锁屏回调后批量投递定位并同时刷新历史列表。记录事务延时、主线程阻塞与下一批到达时间。SQLite 忙等待上限 2,000 毫秒并非实测卡顿时长。

1. 用串行写入执行器管理连接，批次按会话及序号提交，活动摘要、轨迹点和检查点原子推进。界面仅消费已确认结果。
2. 暂停、结束和切换活动前等待前序批次落盘。失败保留重试依据并显示最后安全时间，不能让失败批次推进已提交锚点。

### 26 · 长轨迹导出内存峰值（P1）

**性能待测**。用 505 点、1 万点和接近单文件上限的轨迹分别测量查询、编码、压缩、复制和摘要计算的内存与磁盘峰值。现有流程同时构建完整数组、JSON 和 gzip 输出。

1. 固定同一数据快照，按段有序读取，逐批编码并流式压缩至同卷临时文件。写入时累计字节和摘要，校验通过后原子移入任务目录。
2. 任务持久化后重试复用冻结字节，保持文件 ID、摘要与幂等键不变。处理取消、空间不足、压缩异常及中途退出，启动时只清理无有效引用的临时文件。

### 27 · 长活动容量与同步上限不匹配（P0）

**容量风险**。服务端解压后上限 32 MiB、200,000 点、4,096 段。分别构造高字段密度、单点多段及长时间连续采样，测试各维度边界。

1. 录制时跟踪点数、段数和估计解压大小，临近限制及时提醒。冻结文件时复核实际字节。超限仍能本地保存与导出，显示可操作原因，停止重复提交确定会失败的文件。
2. 优先支持生成分段副本。若要一条活动对应多文件，先扩展现有单个 track_file_id 协议，定义有序清单、每卷校验、整组提交、缺卷恢复及旧客户端兼容。

### 29 · 删除后物理文件清理失败（P1）

**清理风险**。分别模拟删除航点照片、相册、OSS 副本时文件被占用和进程退出。当前部分 removeItem 错误被忽略，核对已有启动清扫范围。

1. 在删除活动的同一事务登记待清理资源。关联账号、活动、资源类型和相对路径。删除前重新检查共享引用和冻结上传状态，保护仍需确认的任务。
2. 文件已不存在视为完成，临时失败保留原因与重试次数，重启继续清扫。区分数据库删除完成与磁盘待回收，提供清理结果。

## 验收标准

- [ ] **25 · P1** 并发读取和批量回调下无丢点、重排或重复累计。
- [ ] **25 · P1** 模拟锁超时及退出恢复，比对事务前后点数与最后检查点。
- [ ] **26 · P1** 新旧导出解压后逐点等价，记录各规模的峰值及耗时对比。
- [ ] **26 · P1** 中断后重试沿用已提交文件，部分写入不会进入上传队列。
- [ ] **27 · P0** 任一指标超限时本地数据完整，用户可知未同步原因。
- [ ] **27 · P0** 恰好到限且其他指标合规可提交，缺卷不得显示整条已同步。
- [ ] **29 · P1** 删除中断后重启最终回收无引用文件，重复处理无副作用。
- [ ] **29 · P1** 共享照片、其他账号、仍待确认的上传材料不会被错误清理。

## 代码与需求

- [HikingRecordingSession.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Application/HikingRecordingSession.swift)
- [HikingTrackStore.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingTrackStore.swift)
- [HikingTrackStore+OSS.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingTrackStore+OSS.swift)
- [HikingActivitySyncUploader.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Application/HikingActivitySyncUploader.swift)
- [HikingOSSFiles.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingOSSFiles.swift)
- [HikingCloudRestore.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingCloudRestore.swift)
- [HikingTrackStore+Waypoints.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingTrackStore+Waypoints.swift)
- [HikingActivityOutbox.swift](../../../HikingApp/HikingAppClient/Features/HikingRecording/Infrastructure/HikingActivityOutbox.swift)
- [content.py](../../../HikingServer/hiking_records/content.py)
- [07-iOS本地徒步记录落地设计.md](../../07-iOS本地徒步记录落地设计.md)
