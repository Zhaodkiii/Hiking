# 04　iOS 模块、状态与本地优先交付

基于 [MapChat](../../../HikingApp/HikingAppClient/Features/MapChat) 现状。现有主干是 UIKit 列表和输入控件，SwiftUI 负责路由和已有内容视图。下表定义修改边界，新增名字为建议类型，不表示仓库已有实现。

## 1. 研发拆分

|任务|现有文件或模块|改造与可验证结果|前置|
|---|---|---|---|
|I01 时间线|Presentation/ChatSurfaceController.swift、HikingChatConversation.swift|保留 UICollectionView 单一滚动所有权。图组、通知、语音草稿、选择态按稳定键局部重配，支持滑动和多选互斥。退出看图按消息键与偏移恢复|F01/04/05/09/20|
|I02 编辑器|ChatTextEditor.swift、ChatComposer.swift|UITextView、UIInputView、UIKeyboardLayoutGuide 继续共用。新增展开编辑页、表情分类与搜索、定时菜单，地图输入适配同一草稿所有者|F02/03/18–20|
|I03 附件|ChatComposer、ChatAttachmentPreview，新增 ChatAttachmentCoordinator / ChatAlbumGrid|删除聊天系统选图与系统拍摄入口。自研双档容器、三列布局、相簿菜单、月份和权限状态|[视觉稿](01-附件视觉与交互基线.md)|
|I04 拍摄编辑|Features/SecondCamera 共享宿主与编辑桥|按 [02](02-相机编辑与图片交付.md) 实施，聊天内追加照片回原自研相册、用途参数、结果枚举、严格导出、同一会话移交，运行独立入口回归|I03|
|I05 媒体草稿|Application/ChatImageDraft.swift、ChatSendQueue.swift、Infrastructure/ChatMediaTransfer.swift|将单项 draft、record、bytes、mediaID 改为有序集合，发送前不申请上传。任务中每个媒体有独立凭据续期和进度，父任务唯一提交|I04、B02|
|I06 气泡与大图|ChatBubble、ChatPublishedImage、ChatThumbnailBatch|组件按内容类型渲染。单图与图组共用鉴权、批量缩略图、尺寸占位、折叠保护和撤权关闭。同一媒体的重复请求合并|I05|
|I07 契约|Domain/ChatModels、Infrastructure/ChatAPI、ChatSocket|更新请求、响应、事件和错误映射。使用一个有序 attachments 输出。缺权、过期、未知卡片各有不可操作占位，禁止推断权限|B01、B03|
|I08 存储|ChatDatabase、ChatSchema、ChatStore、ChatRuntime|改表、持久发件箱、去重、私有游标、版本墓碑、文件回收与冷热启动。回调接入前检查当前账号/会话代|B01|
|I09 位置|LocationSharingService、TrailTeamSession、Map/HikingLiveSharing、HikingChatMap、TeamPanel|大致位置、静态点、限时共享与集合点分离。管理 stop 优先级和版本。地图及录轨浮层使用相同选图完成语义|B04|
|I10 协作|TeamPanel、HikePlanning/Presentation/GroupDetail，新增集合、清单、通知卡与详情|领队发布、个人勾选、确认名单、提醒限频和变更重确认。计划详情与聊天共用实体，新版本不直接覆盖历史事实|B05|
|I11 资源|HikingRoutes、HikePlanning、Map/HikingLiveRouteCards、TeamRouteView|选公开资源、版本化卡片、已有详情导航与报名。详情返回保留选择、锚点及草稿|B06|
|I12 私有工具|ChatArchive、ChatContacts、ChatPrivacySettings，新增收藏、转发和定时列表|多选、来源权限复核、私有同步、任务终态、失效处理。头像或用户名按原路由直达个人主页|B07、B08|
|I13 质量|HikingAppTests/Features/MapChat/ChatStoreTests.swift、独立相机测试、真机 UI 测试|把连发、输入法、附件、组图、撤权、杀进程恢复写入自动化或标为真机必测。记录设备与测量口径|全部|

### I03 自研相册实现约束

|拟新增模块|职责与约束|
|---|---|
|ChatAlbumSession|由 ChatAttachmentCoordinator 持有，保存档位、相簿、分簿锚点、选择顺序、剩余名额与追加事务。只有一份有效队列，复用相机和编辑器时通过身份与版本传递结果|
|ChatAlbumSource|以 PHPhotoLibrary 判断访问范围，PHAssetCollection 获取可见相簿，PHAsset 分页式按需读取。相簿内按日期倒序，时间相同按稳定标识排序。仅用本地标识去重，严禁传给服务端|
|ChatAlbumGrid|UICollectionView 与定制布局。相机独立身份固定占第 1 列两行，前四项在右侧，其余每行三项。按可见区计算布局属性，拖档同步求宽高，不替换数据源或相机实例|
|缩略与变更处理|使用 PHCachingImageManager，按显示像素、版本和裁切模式复用，预热前后一屏。离屏取消请求，回调校验资源、版本和当前绑定格。低清结果不能覆盖已到达的高清结果。内存告警先清预热|
|相簿、权限与生命周期|面板活跃时注册 PHPhotoLibraryChangeObserver，退出注销。在前台重查授权，先遮挡失效照片，再合并差异。无法取得增量时重取当前相簿并按身份恢复锚点。禁止按旧下标直接替换|
|滚动与预览|网格大图、选中角标分开响应。返回优先定位原资源，消失时取相邻项。相机预览层独立于 cell 生命周期，滚动回收不重建会话。系统弹窗只承担隐私授权及用户主动的权限管理|

**服务端边界**　图库授权、分簿、选中、设备取图及追加事务均在设备端。不得新增远端相册索引或上传选择轨迹。iCloud 下载不属于 Hiking 媒体上传。用户明确发送后沿用 B02 的成片上传、顺序、权限、限额与幂等校验，不能依据客户端已选择就放行。

## 2. 输入与列表不变量

1. 一间会话一个编辑状态，包含 draftVersion、富文本中的纯文本与提及标识、按 UTF-16 表达的选区、replyID、mode、相簿状态与待发批次。选区转换要落在合法字符边界。取消附件不丢文字。草稿防抖建议 300 ms，切后台和离开立即提交，进程崩溃后不得串号。
2. 交互模式为 idle、typing、emoji、emojiSearch、expanded、attachments、recording、selecting。任何时刻只允许一个底部输入源。展开前保存选区，回写时比对版本。表情页用原 UITextView 更换 inputView，复用实际键盘高度，转屏重新测量。手势拖动期间不以定时器重设焦点。硬件键盘下输入栏贴安全区。
3. 输入法有 markedTextRange 时不发送、不按普通字符串截断，不用外部草稿覆盖。选词完成后再校验。退格按扩展字素删，删除结构化 @ 时同步移除对应对象。空白只保留编辑能力。普通文字与配文按统一换行归一化、去首尾空白后校验，最多 500 字素、8192 UTF-8 字节、8 行，@ 最多 10 个不同 ID。超限标记原因，不静默剪裁。
4. 发送意图生成独立 client_message_id，立即把本地回显与清理当前草稿版本放到同一轮 UI 更新。数据库提交成功才可联网。写失败撤销临时行并恢复原稿，若已有新输入则给“恢复上一条”而不覆盖。连点同一版只能入队一次，重新输入相同内容算第二条。服务端 ID 确认后继续使用 liveKey。文本、图片、引用的状态指示不得造成整列二次测高。
5. 内容放得下一屏时从顶部排，不强制向底边对齐。超出时仅在原本跟底或主动发送时保持最新可见，用户上翻期间新消息累积到返回按钮。图片比例、回复摘要及卡片在数据到达前确定占位。批量插入历史、展开相册和动态字号变化记录首个可见消息与相对偏移，删除锚点后回退最近仍可见邻居。
6. 返回边缘手势优先，其次横向图片预览、单条滑动回复、垂直列表。多选时禁触发回复。回复跨阈值一次反馈，回撤取消。长按发送弹菜单后抑制普通 touchUp。未授权时不提供定时选项。附件容器与键盘交接只允许一次布局事务，禁止异步多次 scrollToBottom。
7. 录音进入前展示用途。优先本机语音识别，未授权、无本机语言包、系统中断或不支持本机识别时退回文字。开始录音时暂停相机使用，拒绝静默上传语音。最长 60 秒建议值，松开先预览，转入当前选区再发送。取消、锁屏、中断即清未确认音频，恢复音频会话。识别失败可重录，绝不生成音频消息。

## 3. SQLite 与文件生命周期

现有 `ChatSchema.swift` 的 user_version 为 13。目标新建单套表，建议下一可用 schema 版本，禁止在用户有其他未提交改动时直接删除数据库。开发与测试隔离建库，不做旧接口读写适配。下列为逻辑增量，敏感字段沿用项目密封列及文件保护。

|表或文件|唯一性与关键列|写入/清理|
|---|---|---|
|thread、room_access、checkpoint、history_span、reading_anchor|room，权限版本、有效期、scanned_seq、连续区间、锚点和偏移|房间或可见代改变先封锁旧投影。保留仅对当前用户安全的读进度|
|message、tombstone、message_asset|消息稳定键，(room,server_id) 与 (room,client_id) 各自唯一，(message_key,ordinal) 唯一。asset 保存媒体 ID、尺寸、摘要、版本|事务内更新消息及全部子项。墓碑高于同版本内容。撤回置空正文和子项，取消下载|
|draft、attachment_draft、draft_item|一房一稿、draftID、revision，itemID、ordinal、editRevision、localFileID、quality、origin|替换单路径 image_draft。选择过程中只存受保护引用，确认编辑原子替换成片。退出未发附件按策略过期|
|outbox、transfer|消息任务一主多子，唯一 (jobID,itemID)，维护 localOrder、attempt、nextAt、generation、serverMediaID、上传状态|用快照冻结内容和顺序。父任务未终止禁止回收关联文件。单图重试不更换父 ID|
|media_cache、file_gc|媒体、变体、版本、使用时间、授权截止、文件大小。文件按引用计数延后删除|写临时文件后原子移动，事务提交后回收旧文件。启动扫孤儿。不缓存签名 URL 和上传令牌|
|card_state、card_personal|cardID、contentVersion、progressRevision、本人修订、可见截止|公共摘要和本人进度分离。成员名单按需读取，不落离线明细。不缓存精确集合坐标与实时点|
|saved_ref、hidden_ref、scheduled_job、personal_checkpoint|按账号隔离的源引用、隐藏墓碑、任务版本/时间、私有 cursor|账户增量与房间补差分开。私有游标与对应投影原子提交，退登清内存与文件访问权|

**本地恢复顺序**

- 热返回优先内存，冷进入先读合法本地窗口、草稿、发件箱、锚点与折叠标记。授权过期只绘制骨架或不可见占位。账号增量沿用 inbox/sync，房间历史缺口走 events 或 context。相同房间、同权限代、同窗口且无变化，历史重拉、媒体重复下载、整窗重建均为 0。
- 三类进度独立。已读水位只由可见且前台的真实消息推进。房间扫描进度只由连续事件页 scanned_through 或有效快照推进。账号 token 只在完整批次落盘后推进。新私有工具使用独立不透明游标。HTTP 回执、推送和最大 publish_seq 不得越过缺口。
- HTTP 成功与 WS 倒序时先按 room+client_id，再按 server_id 合并。撤回与新投影比较版本。收到 resync_required、游标过期或序号洞时暂停该范围，补齐后继续。不能因为一条消息变化重拉整个相册或 100 个会话。
- 上传后崩溃，优先校验本地文件摘要和媒体状态，再续签、补传或查回执。未明确发送的草稿禁止恢复成自动任务。磁盘不足释放可重建项，绝不清掉仍被草稿或发件箱引用的文件。离线精确点不能排队重放，必须重新预览确认。
- 隐私先于缓存命中。退出队伍、拉黑、媒体过期、定位撤回时立即关预览、清高精度投影和已失效缓存。切账号取消旧代任务并拒绝迟到结果。相册资产 ID、原始图片、语音、经纬度、消息内容和签名凭证不得写入分析、崩溃附注、公开文件或系统搜索。
- 当前草稿、历史和缓存清理基线继续执行 [18K 存储](../18K-消息与对话改版/10-端侧存储与缓存设计.md) 与 [补差协议](../18K-消息与对话改版/11-增量同步与去重协议.md)。
