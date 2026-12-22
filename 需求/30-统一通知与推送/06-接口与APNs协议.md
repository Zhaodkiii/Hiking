# 06　接口契约与 APNs 协议

[总纲](README.md) · [接口台账](台账/接口清单.csv) · [脱敏联调样例](契约/交互样例.json) · [可见通知 JSON Schema](契约/apns.schema.json)

## 6.1 接口边界

目标契约，未宣称线上可用。U 前缀 `/api/v1/notifications/`，M 前缀 `/api/admin/v1/notification-center/`。重构时直接替换 URL 表、客户端 DTO、Swagger、权限种子及测试。每个操作有唯一 operationId，分别为 hk30_Uxx、hk30_Mxx。表中阶段是最早依赖阶段，阶段 1 的白名单通过受控配置，后续工作台未开放前不能开放全量操作。

|现有边界|目标动作|回归断言|
|---|---|---|
|账号设备登记、登录刷新、登出、撤销会话、销号|普通登记去掉推送字段。登录后 U01，退出先 U03，账号事务同时撤绑定。U04 仅用于无法在线执行的退出|游客注册不改变绑定。即使旧设备继续上报也不能复活旧会话|
|聊天收件箱、历史、发送、读水位、Ws|保留业务入口并扩展 membership_epoch、counter_rev、event_ref 和可见区间。即时消息域维护业务鉴权与历史分页|U17 复用同一发送和已读命令。通知不能绕过陌生人额度、队伍禁言或审核|
|计划、报名、同行、途中组队|所有源变更与通知事实同事务。删除多处直接分发。原计划已读与 U12 走同一领域服务|跨入口一致，源接口不再自己发系统横幅|
|backoffice.urls 旧 notifications/|删除 users、send、preview、templates 列表/详情、campaigns、logs 渠道/详情八条路由及对应旧客户端，不重定向|路由解析测试确保无别名、无遗留按钮可直接发|
|notification_center.urls|删除通用 send 与重复 logs 渠道列表，统一 records，详情保留 M08。整数路径 ID 改外部 UUID。模板、渠道等按表改写|全局找旧 API 调用为零。运营只能从审批完成的活动发起|
|后台短信、邮件及账号校验|保留验证码挑战、禁登通知与独立渠道回执，统一脱敏查询|验证码不能被运营活动、重试按钮或模板预览读出|

**请求规范**　TLS，JSON UTF-8。移动端使用现有登录会话并绑定安装上下文，管理端使用管理员会话、现有防伪校验和逐操作权限。禁止共享凭据。U04 仅核验单向撤销凭证并限流。当前用户、组织、操作者由服务端推导。请求可带 X-Request-ID，非法值替换为 UUID。访问日志禁记 body、原始目标 ID、认证头与敏感查询。

**响应规范**　成功包含 request_id、server_time、data，失败为 request_id、server_time、error，error 含 code、message、retryable，可选 field_errors、current_rev、retry_after_s。一般成功 200，创建 201，异步受理 202，304 无体。日期为 RFC3339 UTC，时区为 IANA 名称，区间左闭右开。版本、序列用非负 64 位十进制字符串传输，计数为非负整数。ID 取 UUID，ref 为不可预测不透明字符串。可选值缺省省略，禁止空字符串替代缺失和任意扩展 JSON。

**并发与分页**　变更操作携带 Idempotency-Key UUID。域键为主体、安装或组织、方法、规范路径、幂等键，另存请求摘要与脱敏结果至少 24 小时。同键同体复用结果，同键异体 409，进行中 202。长期防重依赖业务唯一约束。重放前复核访问权。If-Match 为带引号的资源版本，缺失 428，落后 412。正文 expected_rev 冲突 409。默认移动端 30、后台 50，取值 1–100，排序时间与 ID 双降序，增量按 seq 升序。游标签入主体、范围、排序、筛选摘要、快照与过期时间。

## 6.2 操作字典

|接口|阶段|方法|路径|操作与权限|输入（? 可选）|响应数据|关键失败或幂等规则|
|---|---|---|---|---|---|---|---|
|U01|1|PUT|endpoints/current/|当前登录安装 bind|installation_id, token_hex, environment, topic, registration_rev, permission, capabilities, client_build|endpoint_id, binding_rev, token_generation, lease_until, revoke_handle|旧安装代 409，非本包 422，令牌仅此接口可写|
|U02|1|PATCH|endpoints/current/permission/|本机 report|permission, capabilities, observed_at, registration_rev|state, observed_rev, refresh_required|无令牌亦可，旧回调忽略|
|U03|1|DELETE|endpoints/current/|本机会话 unbind|If-Match 绑定版本|revoked_at|重复返回相同撤销结果|
|U04|1|POST|endpoints/revoke/|仅离线解绑专用单向凭据|revoke_handle, binding_rev|accepted|仅能撤销该代，未知统一 202，不可查账号|
|U05|1|GET|diagnostics/|本人查看设备状态|无|permission, endpoint_state, last_seen, readiness, next_step|无密钥或完整 token，短时限流|
|U06|2|POST|claims/|本机前台接管|events[1..50], foreground_epoch, presentation|accepted_refs, stale_refs|仅本人的本安装，不能改已读|
|U07|4|GET|counters/|本人全量计数|If-None-Match?|counter_rev, chat_main, requests, service_unread, pending, verified_at|未变 304，过期不强清零|
|U08|4|POST|resolve/|需验权的业务目标或手动定位|route_ref, intent, installation_id|target, anchor?, latest_rev, fallback, expires_at|普通聊天点按不依赖 U08；无权与不存在统一不可用|
|U09|4|POST|events/|本机最小可观测事件|items[1..100] 含 event_id, ref, kind, at|accepted_count, rejected_count|event_id 去重，不可写 accepted 或服务端已读|
|U10|5|POST|sync/|本人通知增量|mode, cursor?, page_size?, group?, unread_only?|items, tombstones, next_cursor, snapshot, has_more, counters, server_time|游标过期 410，范围变更重建|
|U11|5|GET|items/{id}/|本人服务详情|id|notice, current_state, allowed_actions, route_ref?|过期 410，失权 404，读取本身不改读状态|
|U12|5|POST|read/|本人单项或快照已读|ids? 或 snapshot+filter_hash, upper_seq|updated, skipped, counters|并发新通知不受影响|
|U13|5|POST|items/{id}/visibility/|本人移出或撤销|hidden, revision, undo_ref?|revision, undo_ref?, undo_until?|撤销窗口 5 秒，不删业务对象|
|U14|5|GET|preferences/|本人读偏好|scope?, scope_id?|revision, values, effective, explanation, timezone|只返回有权对象|
|U15|5|PATCH|preferences/|本人改主题及静音时段|If-Match, changes, timezone?|revision, values, effective, applied_at|不允许借此打开营销或伪造系统授权|
|U16|5|PUT|rooms/{id}/policy/|本人单会话|mode, expected_rev, membership_epoch?|mode, effective, revision, counters|私聊仅提及 422，已退队 404|
|U17|6|POST|actions/|当前安装快捷动作|action_ref, action, client_message_id?, text?|operation_id, result, receipt_ref?, counters?|不能指定任意 room、作者或读水位|
|U18|6|GET|actions/{id}/|本人查询动作|id|result, receipt_ref?, reason?, retryable|先查回执后重试，不返回正文|
|U19|6|GET|devices/|本人查看会话设备|cursor?|items[device_ref,alias,last_seen,enabled,is_current]|不返回设备标识原值|
|U20|6|DELETE|devices/{id}/|本人停止该设备推送|If-Match, id|state, revoked_at|仅停通知，踢出统一走账号会话管理|
|U21|7|PUT|consents/{topic}/|本人显式同意或撤回|granted, copy_rev, source, expected_rev|consent_rev, effective_at, granted|过期同意文案 409，撤回优先|
|U22|3|GET|reminders/|本人受权行程计划|cursor?, horizon_days?|items[plan_ref,time_rev,meet_at,zone,slots,state], removed, next_cursor|撤销给墓碑，不下发坐标|
|M01|1|GET|channel-settings/|channel.read|environment|provider, env, topic, checks, last_probe, state|缺凭据仅报原因|
|M02|1|POST|probes/|probe.create|endpoint_ref, environment, ticket, nonce|probe_id, trace_id, expires_at|白名单且仅沙盒，超额 429|
|M03|1|GET|probes/{id}/|probe.read|id|state, attempts, accepted_at?, observation?|未观察显示未知|
|M04|1|POST|probes/{id}/observation/|probe.attest|observed, build, test_case, proof_ref|result, auditor, at|只加人工证据，不改 provider 状态|
|M05|2|GET|notification-intents/|trace.read|scene?, status?, trace_id?, from, to, cursor?|items, next_cursor|时间范围最多 31 天|
|M06|2|GET|notification-intents/{id}/|trace.read|id|timeline, decision, redacted_targets, attempts|非授权组织统一 404|
|M07|2|GET|notifications/records/{channel}/|delivery.read|cursor?, status?, env, from, to|items, next_cursor, summary|跨环境访问 403|
|M08|2|GET|notifications/logs/detail/{id}/|delivery.read|id|reason, status_code, attempts, trace_id|禁止原始载荷|
|M09|2|POST|deliveries/{id}/retry/|delivery.retry|ticket, expected_rev, reason|job_id, state|已接受、过期或撤权 409|
|M10|2|POST|gates/{scope}/|gate.write|env, enabled, reason, expected_rev, review_ref?|state, revision, effective_at|恢复生产需复核，禁止全环境通配|
|M11|5|GET|overview/|overview.read|env, from, to, scene?|counts, lag, acceptance, health|未知分母显示空|
|M12|5|GET|notification-scenes/|scene.read|domain?, enabled?, cursor?|items, next_cursor|冻结场景标注|
|M13|5|GET|notification-scenes/{key}/|scene.read|key|rule, versions, template_refs, dependencies|无数据给未配置|
|M14|5|PATCH|notification-scenes/{key}/|scene.edit|If-Match, policy, ticket|draft_id, diff, risk|不能更改事件来源|
|M15|5|GET|notifications/templates/|template.read|scene?, locale?, status?, cursor?|items, next_cursor|不可读其他业务|
|M16|5|POST|notifications/templates/|template.edit|scene, channel, locale, title, body, route_kind, variables|draft_id, revision, byte_size|变量越界或载荷过长 422|
|M17|5|PATCH|notifications/templates/{id}/|template.edit|If-Match, fields|revision, diff, warnings|仅草稿可直接编辑|
|M18|5|POST|notifications/preview/|template.preview|draft_id, fixture, locale, privacy|redacted_preview, byte_size, unresolved, fallback|只许合成数据，不外发|
|M19|5|POST|reviews/|review.submit|target_type, target_id, version, digest, reason|review_id, status, expires_at|冻结被审版本|
|M20|5|POST|reviews/{id}/decision/|review.decide|decision, digest, comment|status, approval_ref?, actor|禁止自审或跨版本复核|
|M21|5|POST|versions/{id}/publish/|version.publish|approval_ref, digest, rollout, previous_rev|published_rev, effective_at|不匹配 409|
|M22|5|POST|versions/{id}/rollback/|version.rollback|source_version, approval_ref, reason|new_version, previous_rev|生成新版本，禁止覆盖历史|
|M23|5|GET|notifications/suppressions/|suppression.read|scope?, reason?, cursor?|items, next_cursor|备注与接收者脱敏|
|M24|5|POST|notifications/suppressions/|suppression.add|target_ref, channel, reason, until, ticket|suppression_id, effective_at|限制范围及期限|
|M25|5|POST|notifications/suppressions/{id}/release/|suppression.release|reason, approval_ref, revision|state, effective_at|不得解除退订或系统拒绝|
|M26|5|GET|reviews/|review.read|status?, mine?, cursor?|items, next_cursor|按数据域隔离|
|M27|7|GET|notifications/users/|audience.read|query?, enabled?, channel?, cursor?|masked_items, capability_counts|授权数与可投数分列|
|M28|7|POST|audiences/estimate/|audience.estimate|filters, topic, env, schedule|candidate, excluded_by_reason, eligible, estimate_id|禁止任意 SQL 和精确位置条件|
|M29|7|POST|audiences/snapshots/|audience.freeze|estimate_id, filter_hash, topic|snapshot_id, count, digest, expires_at|过期必须重算|
|M30|7|GET|notifications/campaigns/|campaign.read|status?, creator?, cursor?|items, next_cursor|数据域裁剪|
|M31|7|POST|notifications/campaigns/|campaign.create|name, snapshot_id, template_rev, schedule, budget, env|draft_id, digest, risk|零可投人群不可提交|
|M32|7|POST|campaigns/{id}/commands/|campaign.execute|action, expected_rev, approval_ref?, reason|status, batches, remaining|暂停、继续、终止均校验状态与权限|
|M33|7|GET|analytics/|analytics.read|from, to, env, scene?, dimension?, timezone|series, denominators, freshness|小样本合并，未知单列|
|M34|7|GET|audit/|audit.read|actor?, object?, request_id?, from, to, cursor?|items, next_cursor|审计不可修改|
|M35|7|POST|exports/|export.create|report, filters, columns, approval_ref, ticket|export_id, expires_at|脱敏列白名单，需复核|
|M36|7|GET|exports/{id}/|export.read|id|state, expires_at, download_ref?|仅发起人，过期 410|
|M37|7|POST|notifications/sms-records/{id}/query-send-details/|sms.query|id, ticket|masked_provider_status, observed_at|查询不会重发短信|
|M38|7|GET|campaigns/{id}/|campaign.read|id|snapshot_digest, review, batches, totals, status|已终止仍可审计|

## 6.3 字段、状态与错误

|对象|字段约束和命令语义|
|---|---|
|安装|installation_id 为安装 UUID，与已有认证设备映射。服务端按部署环境校验 topic 和 environment（sandbox / production），不能由客户端自由选择供应商。token_hex 必须为偶数长度的合法十六进制，限制请求体 16 KiB，不硬编码 token 长度。未获 token 只调 U02，以安装会话保留观察，不凭空建端点|
|授权|permission 取 notDetermined、denied、authorized、provisional、ephemeral、unknown，capabilities 分 alert、sound、badge、lock_screen、notification_center，各为 enabled、disabled 或 unsupported。缺失能力按关闭处理。临时授权服从实际系统呈现能力，不能升级成有声|
|认领|events 为 event_ref 数组，presentation 为 visible、banner、inbox。foreground_epoch 和服务器活跃安装匹配且 App 已接管才接受。晚到仅供诊断。认领与读命令分开|
|导航|普通聊天默认点按仅在本机打开当前账号消息列表，不发起会话解析或已读。用户手动选择后仍可请求锚点。U08 的 intent 固定 open 或 inspect，target 为 chat、requests、plan、approval、invite、trail、profile、route、service、settings 之一及受权公开 ID。anchor 仅含 message_ref、publish_seq 或 notice_id。fallback 只允许 inbox、center、plans、home。禁止外部 URL、任意类名或拼接路径|
|观测|kind 限 foreground_presented、opened、dismissed、route_ok、route_failed、action_started。dismissed 仅有系统回调时记录。单次最大 100 条，时间偏差超过 24h 标 late，统计依据服务端接收时间去重。不可提交设备未实际观测的事件|
|同步|mode 为 bootstrap、older、delta。group 限 all、trip、system、social、operation。items 包含 id、group、scene、title、summary、sort_at、revision、read、route_ref，已删除或撤权仅发 id 与 revision。snapshot 绑定 upper_seq、filter_hash。增量合入按更高 revision 胜出，同版本墓碑胜出|
|读与隐藏|U12 的单项 ids 1–100 或快照二选一，服务端复核上界。隐藏使该行退出 N，撤销恢复原已读状态并复核访问权，超窗 410。未处理 P 保留独立入口。请求区与聊天不受 U12 影响|
|偏好|changes 只认 push_enabled、badge_enabled、sound、preview（generic / type）、quiet（enabled、start、end、zone）、topics、in_app_banner。时刻 HH:mm。设备开关与账号主题分 scope，禁止跨域批量写。房间为 inherit、all、mentions、mute。营销单独 U21，撤销与开启冲突时优先撤销|
|动作|action 为 reply 或 read，前者需 client_message_id 与 text，后者禁止正文。有效期取通知到期与 15 分钟较早者。受理后 operation_id 在持久结果产生前可查询。若首个响应丢失，复用相同幂等键查询式重放，禁止更换发送 ID|
|提醒|horizon_days 默认 30，范围 1–90。slots 仅 local_2h 可由本机安排。server_24h 仅展示，removed 按 plan_ref 与 time_rev 清旧档，state 非 confirmed 不创建本地计划|

|状态与错误码|客户端行为|服务端保障|
|---|---|---|
|400 MALFORMED、422 FIELD_INVALID|标注字段，保留可编辑内容|非法动作、越界、未知键不入库|
|401 SESSION_EXPIRED|可刷新时同会话单次刷新；明确失效或被撤销才清退并回登录，断网、超时不清退|不泄露目标存在性|
|403 SCOPE_FORBIDDEN、404 TARGET_UNAVAILABLE|权限页或安全列表，不再展示旧内容|外部目标不区分删除与无权|
|409 GENERATION_STALE / REV_CONFLICT / KEY_REUSED|重取状态，展示冲突并显式重试，旧代终止|无覆盖写|
|410 CURSOR_EXPIRED / ACTION_EXPIRED|前者重建快照，后者转详情重新确认|旧动作不自动执行|
|412 VERSION_MISMATCH、428 PRECONDITION_REQUIRED|取新版本，展示差异|无盲写|
|429 RATE_LIMITED|遵守 Retry-After，倒计时防连点|注册每安装 10 次/分，撤销每来源 30 次/分，动作同时受聊天限流|
|503 CHANNEL_UNAVAILABLE、504 UPSTREAM_TIMEOUT|显示待同步或未知，先查询再重试|保留业务事实，外部失败不回滚业务|

## 6.4 实时补差

复用已登录实时通道。事件只携带 event_ref、kind、scope、change_rev、counter_rev、binding_rev。kind 取 notice.changed、notice.removed、counter.changed、policy.changed、endpoint.revoked。消息内容由源域接口取得。先校验会话和代，失配丢弃，再比较版本，跳号走 U10 或原聊天增量。退出撤销帧立即清理，不能因上一次同步未完而忽略。连接恢复先校准水位。客户端只有完成去重、判断可展示且持有当前前台身份才调 U06。Ws 不在线不影响外发候选。

## 6.5 APNs 的外发契约

遵循 [Apple 请求字段](https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns)、[认证刷新](https://developer.apple.com/documentation/usernotifications/establishing-a-token-based-connection-to-apns) 和 [错误处理](https://developer.apple.com/documentation/usernotifications/handling-notification-responses-from-apns)。本文数值中更严格的上限为项目约束。

|对象|必填值及约束|
|---|---|
|连接|HTTP/2 TLS 443。开发 api.sandbox.push.apple.com，分发 api.push.apple.com。按团队、密钥范围、环境建连接池。POST /3/device/{token} 只允许在发送进程内拼接，不入日志。连接退休停止分配新任务|
|authorization|Bearer 形式，使用维护中的签名库 ES256，kid、iss、iat 从密钥配置和可信时钟读取。同一范围复用，45–50 分钟单飞更新，20 分钟内避免重复刷新，60 分钟过期。时间漂移先停通道排查|
|apns-topic / apns-push-type|仅主包 cn.zhaodk.DreamHua / alert。普通提醒不启用 VoIP、Live Activity、critical、time-sensitive、mutable-content 或后台保活|
|apns-id / apns-expiration|每次请求唯一 UUID，记录返回 ID 与 attempt 关联。过期头用 UTC Unix 秒，严格执行 E 表的有效期。探测不存储可设 0。过期先拒发，客户端打开时再次验证|
|apns-priority|及时交互提醒用 10，非时效摘要用 5。没有声音权限时省略 sound，不用空字符串。没有准确计数或未启用桌面角标时省略 badge，明确清零才发 0|
|apns-collapse-id|仅同接收者、同安装代、同语义更新使用，编码后不超过 64 字节。不同邀请、审批及不同房间绝不混用。它不能保证撤回已显示的条目|
|aps|alert.title 1–32 字素，body 1–90 字素，thread-id 取账号代与业务分组的不透明引用。thread-id 用于视觉分组。category 根据动作权限取 HK_OPEN、HK_CHAT、HK_READ。默认 HK_OPEN。HK_CHAT、HK_READ 卡片默认点按只到消息列表，只有明确选择“回复”或“标为已读”才执行相应快捷动作|
|自定义键|按 schema 白名单，v 为协议标识，event_ref、route_ref、binding_rev、expires_at 必需。按需携带 counter_rev 和 action_ref。UTF-8 紧凑序列化后总大小 ≤4096 字节。禁止聊天原文、真实姓名、号码、经纬度、GPS、外链、令牌和登录材料。运营文字只取发布版本的安全静态文案|

**合并窗口**　阶段 2–5 先做事实去重、限频和 thread-id 分组，阶段 6 再开放动态聚合。第一条私聊即时，后续 15 秒同房未读仅刷新摘要，窗口末至多再发一次无声汇总。队伍普通 30 秒、已订阅地点 120 秒、互动 10 分钟，首条起固定窗口，到期只发一次。明确提及先校验偏好，若提前发出则从待汇总剔除该事实。同一房间普通提醒每人每分钟最多 3 次，超额只更新站内。独立邀请、取消和待审核不并入聊天。若剩余 TTL 不足一个窗口则缩短至到期前 1 秒，已过期不发。每次出窗重新取未读和授权，计数归零取消。锁屏隐藏详情时不带数量。聊天汇总点按仅打开消息列表，手动进入会话后可定位首个未读或最新可见目标。

|回执|投递分支|重试与运维|
|---|---|---|
|200|accepted，记时间及请求号|禁止自动补发。没有用户端观察证据时仍为未知|
|400 BadDeviceToken / DeviceTokenNotForTopic|隔离匹配端点代|排查 token 格式、环境与 topic，等设备重新注册。不得试投另一个环境|
|410 Unregistered|解析 Apple 毫秒时间戳|仅相同 token_generation、绑定未替换且最后登记不晚于失效时间时停用该端点。时间缺失或矛盾则隔离复核，晚到旧代仅留审计|
|400 载荷错误、413 PayloadTooLarge|永久失败，冻结问题模板版本|不重试该包。修复后新包须重新通过发布和时效判断|
|403 ExpiredProviderToken|检查时钟与凭证缓存|仅可在认证已修复且符合刷新限制后重试一次。InvalidProviderToken、Forbidden、TopicDisallowed 按原因停相应范围并告警|
|429 TooManyRequests|按端点限速|30、90、270 秒加抖动，遵守更长的服务端等待要求。TooManyProviderTokenUpdates 暂停轮换查单飞|
|5xx|服务暂不可用|首轮至少等 15 分钟，再 30、60 分钟退避。下一次超过截止立即终止。短生命周期事件依赖站内补差|
|明确未写出与回执丢失|前者 2、10、30 秒退避，后者 unknown|无法证明未提交时不盲重发。连接关闭按实际流状态判断。保留站内事实，人工也不能重放未知结果|

所有自动重试合计最多三次。永久失败、未知和被取代任务不得由死信批量重放。错误聚合粒度为环境、topic、原因和版本。各端观测不回写供应商结论。
