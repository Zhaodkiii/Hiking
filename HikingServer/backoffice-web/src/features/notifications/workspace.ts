import type { Op, Row } from "../../api/modules/notifications";

export const label: Record<string, string> = {
  id: "对象编号",
  scene: "业务场景",
  name: "名称",
  alias: "别名",
  permission: "授权状态",
  endpoint_ref: "端点引用",
  enabled: "可投",
  active: "活跃",
  status: "状态",
  state: "状态",
  action: "动作",
  reason: "原因",
  attempts: "尝试次数",
  accepted_at: "供应商接受",
  channel: "渠道",
  environment: "环境",
  build: "构建号",
  document: "冻结内容",
  scope: "作用范围",
  kind: "类型",
  version: "版本",
  digest: "内容摘要",
  created_at: "创建时间",
  updated_at: "更新时间",
  expires_at: "截止时间",
  scheduled_at: "计划开始",
  last_seen: "最近活跃",
  actor: "操作人",
  creator: "创建人",
  reviewer: "复核人",
  request_id: "请求编号",
  target: "对象",
  ticket: "工单号",
  result: "结果",
  revision: "修订",
  trace_id: "追踪号",
  observations: "用户观测",
  observation: "真机核验",
  observed: "设备观察到",
  timeline: "时间线",
  decision: "决策",
  test_case: "测试项",
  proof_ref: "证据编号",
  topic: "主题",
  route_kind: "目的地",
  variables: "变量",
  title: "标题",
  body: "正文",
  locale: "语言",
  group: "合并依据",
  ttl: "有效秒数",
  policy: "默认策略",
  code: "事件",
  gate_enabled: "闸门",
  gate_rev: "闸门版本",
  batches: "已处理批次",
  remaining: "剩余账号",
  processed: "已处理",
  excluded: "排除",
  requests: "请求数",
  accounts: "账号",
  total: "总计",
  accepted: "已接受",
  unknown: "未知",
  label: "分组",
  count: "数量",
  next_cursor: "下一页",
  registered: "登记设备",
  authorized: "已授权",
  reachable: "可投设备",
  subscribed: "已订阅",
  until: "到期时间",
  review_id: "审批编号",
  approval_ref: "批准编号",
  target_id: "目标编号",
  report: "报表",
  comment: "审批意见",
  download_ref: "下载引用",
  export_id: "导出编号",
  probe_id: "测试编号",
  generation: "令牌代次",
  status_code: "回执码",
  number: "序号",
  duration_ms: "耗时 ms",
  schedule: "开始时间",
  snapshot_id: "快照编号",
  snapshot_digest: "受众摘要",
  size: "受众数量",
  budget: "预算",
  content: "内容",
  template_rev: "模板版本编号",
  redacted_preview: "脱敏预览",
  byte_size: "样例载荷字节数",
  unresolved: "缺失变量",
  fallback: "使用安全回退",
  created: "已建立",
  state_name: "状态",
  changes: "变更",
  published_rev: "发布版本",
  effective_at: "生效时间",
  versions: "版本历史",
  draft_id: "草稿编号",
  rule: "规则",
  totals: "分发结果",
  scene_name: "事件名称",
  filters: "条件",
  estimate_id: "估算编号",
  eligible: "可投人数",
  candidate: "候选人数",
  excluded_by_reason: "按原因排除",
  filter_hash: "条件摘要",
  snapshot: "快照",
  before: "操作前摘要",
  after: "操作后摘要",
  provider_status: "供应商状态",
};
export const words: Record<string, string> = {
  scheduled: "定时中",
  running: "运行中",
  completed: "已结束",
  pending: "待复核",
  approved: "已批准",
  rejected: "已驳回",
  consumed: "已使用",
  published: "已发布",
  draft: "草稿",
  failed: "失败",
  expired: "已过期",
  suppressed: "已抑制",
  waiting: "等待中",
  retry_wait: "等待重试",
  accepted: "已接受",
  delivered: "已送达",
  unknown: "未知",
  campaign: "运营活动",
  route: "路线推荐",
  template: "模板",
  scene: "策略",
  release: "解除抑制",
  restore: "恢复渠道",
  export: "导出",
  rollback: "版本回退",
  paused: "已暂停",
  terminated: "已终止",
  active: "生效中",
  released: "已解除",
  authorized: "已授权",
  denied: "已拒绝",
  unregistered: "未登记",
  production: "生产",
  sandbox: "沙盒",
  cancelled: "已取消",
  sending: "发送中",
  leased: "调度中",
  apns: "APNs",
  sms: "短信",
  email: "邮件",
};
export const reasons: Record<string, string> = {
  already_read: "用户已读",
  already_handled: "用户已处理",
  quiet_hours: "处于免打扰时段",
  no_endpoint: "暂无可用设备",
  channel_disabled: "环境外发总闸关闭",
  permission: "系统权限不允许",
  account_disabled: "账号关闭推送",
  topic_disabled: "此类提醒已关闭",
  room_muted: "会话静音",
  rate_limit: "达到频次限制",
  binding_changed: "登录设备已变更",
  binding_revoked: "设备已退出",
  access_revoked: "访问权已撤销",
  membership_changed: "成员身份已改变",
  inactive_notice: "通知已失效",
  message_unavailable: "消息已不可用",
  gate_closed: "渠道暂停",
  manual_suppression: "人工抑制",
  scene_closed: "场景暂停",
  token_unavailable: "设备登记不可用",
  worker_lost: "等待回执时进程中断",
  plan_closed: "行程已关闭",
  invitation_expired: "邀请已过期",
  outside_hours: "超出可发送时段",
  consent_required: "尚未获得订阅同意",
  expired: "超过有效时间",
  superseded: "已被新版本取代",
  schedule_changed: "行程计划已变更",
  announcement_removed: "公告已撤销",
  campaign_terminated: "活动已终止",
  campaign_budget: "已达活动预算",
  inactive_campaign: "活动未生效",
  in_app_only: "仅站内",
  ResponseUnknown: "供应商响应未知",
  BadDeviceToken: "设备令牌无效",
  Unregistered: "设备已取消登记",
  TooManyRequests: "请求频率过高",
  NotWritten: "请求尚未写入",
  DeviceTokenNotForTopic: "令牌与应用不匹配",
  CredentialUnavailable: "签名凭据不可用",
  claimed: "前台已接管",
  room_read: "会话已读",
  already_decided: "审批已结束",
  invalid_timezone: "时区无效",
  invitation_blocked: "邀请已被限制",
  profile_hidden: "用户资料不可见",
  plan_unavailable: "行程不可访问",
  route_changed: "路线已更新",
  relationship_changed: "关系已变更",
  folder_changed: "会话已移动",
  recovered: "任务已恢复",
  transfer_cancelled: "转让已取消",
};
export const fields: Record<string, string[]> = {
  M01: ["alias", "build", "last_seen", "expires_at"],
  M05: ["scene", "created_at", "trace_id", "expires_at"],
  M07: [
    "channel",
    "scene",
    "alias",
    "status",
    "reason",
    "attempts",
    "created_at",
  ],
  M11: ["status", "reason", "count"],
  M12: ["code", "scene", "name", "policy", "ttl", "gate_enabled"],
  M15: ["scene", "title", "locale", "status", "created_at"],
  M23: ["alias", "channel", "reason", "status", "until"],
  M26: ["kind", "creator", "status", "reason", "expires_at"],
  M27: ["alias", "permission", "enabled", "state", "build", "last_seen"],
  M30: ["name", "status", "schedule", "batches", "remaining", "excluded"],
  M33: ["label", "accounts", "total", "accepted", "unknown"],
  M34: ["actor", "action", "target", "result", "created_at"],
};
export const helps: Record<string, string> = {
  M01: "配置就绪、Apple 接受、真机观察分开核验。探测只面向限时白名单内的沙盒设备。",
  M05: "按追踪号定位事件，检查每台设备的决策、尝试次数与观察记录。",
  M07: "只展示脱敏诊断信息。响应不明时不能手动重复发送。",
  M11: "当前时间段的发送队列与异常。未知回执独立列示，接受率按协议请求计算。",
  M12: "策略只能收紧。紧急停发不会删除站内记录，已经提交的提醒可能仍会显示。",
  M15: "仅支持受控变量，锁屏隐私优先。送审后内容冻结，修改需创建新版本。",
  M23: "仅可解除人工创建的限制，用户退订、拉黑与系统拒绝均不可覆盖。",
  M26: "编辑者和发起人不能复核本人变更。批准限时生效，只能用于原版本和范围。",
  M27: "按明确同意的主题估算人群，冻结后只允许缩减。点击端点查看状态或添加人工抑制。",
  M30: "创建、审阅、定时、分批执行。每批都会重新核验同意和有效期。终止后无法重新启动。",
  M33: "按已尝试请求和用户观测分别统计。不足 20 个账号的分组与相邻分组合并，无法合并时隐藏，未满 24 小时的数据不计入打开统计。",
  M34: "按管理员别名或请求编号查找记录。导出需要独立复核，单次下载引用 5 分钟有效。",
};
export function display(v: unknown): string {
  if (v === undefined || v === null || v === "") return "—";
  if (typeof v === "boolean") return v ? "是" : "否";
  if (Array.isArray(v)) return v.length ? v.map(display).join("、") : "—";
  if (typeof v === "object")
    return Object.entries(v)
      .map(([k, x]): string => (label[k] || k) + "　" + display(x))
      .join("\n");
  const s = String(v);
  if (reasons[s]) return reasons[s] + " · " + s;
  return /^\d{4}-\d\d-\d\dT/.test(s)
    ? new Date(s).toLocaleString("zh-CN", { hour12: false })
    : words[s] || s;
}

type Option = [string, string];
export type Field = [
  key: string,
  caption: string,
  initial?: any,
  options?: Option[],
];
export type Command = {
  op: Op;
  title: string;
  fields: Field[];
  body: (d: Row) => Row;
  path: Row;
  version?: string;
  danger?: boolean;
};
export function actions(section: string, r: Row, env: string): Command[] {
  const out: Command[] = [];
  const reason: Field = ["reason", "申请原因（至少 10 字）"],
    ticket: Field = ["ticket", "工单号"],
    ref: Field = ["approval_ref", "批准编号"];
  const add = (
    op: Op,
    title: string,
    fields: Field[],
    body: (d: Row) => Row = (d) => d,
    path: Row = { id: r.id },
    version?: string,
    danger = false,
  ) => out.push({ op, title, fields, body, path, version, danger });
  const content: Field[] = [
    ["title", "标题（最多 32 字）", r.document?.title],
    ["body", "正文（最多 90 字）", r.document?.body],
  ];
  const draft: Field[] = [
    ["scene", "场景键", r.document?.scene || "operation.campaign"],
    [
      "locale",
      "语言",
      r.document?.locale || "zh-Hans",
      [
        ["zh-Hans", "简体中文"],
        ["zh-Hant", "繁体中文"],
        ["en", "英语"],
      ],
    ],
    ...content,
  ];
  if (section === "templates" && !r.id)
    add("M16", "新建模板", draft, (d) => ({ ...d, channel: "apns" }));
  if (section === "analytics" && !r.id)
    add(
      "M19",
      "申请聚合报表",
      [
        ["days", "按场景汇总全部通知（测试探测除外）", "1", [
          ["1", "最近 24 小时"],
          ["7", "最近 7 天"],
          ["14", "最近 14 天"],
          ["31", "最近 31 天"],
        ]],
        ticket,
        reason,
      ],
      (d) => ({
        target_type: "export",
        report: "analytics",
        filters: { days: Number(d.days) },
        ticket: d.ticket,
        reason: d.reason,
      }),
    );
  if (section === "audit" && !r.id)
    add(
      "M19",
      "申请脱敏导出",
      [
        [
          "report",
          "报表",
          "audit",
          [
            ["audit", "审计记录"],
            ["deliveries", "投递诊断"],
            ["analytics", "按场景聚合的效果报表（小样本合并）"],
          ],
        ],
        ticket,
        reason,
      ],
      (d) => ({ ...d, target_type: "export", filters: {} }),
    );
  if (section === "users" && !r.id)
    add(
      "M28",
      "估算受众",
      [
        [
          "topic",
          "订阅主题",
          "campaign",
          [
            ["campaign", "活动"],
            ["route", "路线推荐"],
            ["announcement", "全员服务公告（独立权限）"],
          ],
        ],
        ["schedule", "开始时间（15 分钟至 24 小时后）"],
        ["language", "语言代码（可选）"],
        ["build", "构建号（可选）"],
        [
          "active_days",
          "活跃区间",
          "",
          [
            ["", "不限"],
            ["7", "7 天"],
            ["30", "30 天"],
            ["90", "90 天"],
          ],
        ],
      ],
      (d) => ({
        topic: d.topic,
        schedule: new Date(d.schedule).toISOString(),
        filters: {
          language: d.language,
          build: d.build,
          active_days: d.active_days,
        },
      }),
    );
  if (section === "campaigns" && !r.id)
    add(
      "M31",
      "新建活动",
      [
        ["name", "活动名称"],
        ["route_id", "仅路线推荐填写已发布路线 UUID"],
        ["snapshot_id", "冻结快照编号"],
        ["template_rev", "对应主题已发布模板编号"],
        ["schedule", "与受众快照一致的开始时间"],
        ["accounts", "账号上限"],
        ["requests", "请求上限"],
      ],
      (d) => ({
        name: d.name,
        route_id: d.route_id,
        snapshot_id: d.snapshot_id,
        template_rev: d.template_rev,
        schedule: new Date(d.schedule).toISOString(),
        budget: { accounts: Number(d.accounts), requests: Number(d.requests) },
      }),
    );
  if (r.estimate_id)
    add("M29", "冻结受众", [], () => ({
      estimate_id: r.estimate_id,
      filter_hash: r.filter_hash,
      topic: r.topic,
    }));
  if (r.snapshot_id && !r.id)
    add(
      "M31",
      "据此创建活动",
      [
        ["name", "活动名称"],
        ["route_id", "仅路线推荐填写已发布路线 UUID"],
        ["template_rev", "对应主题已发布模板编号"],
        ["accounts", "账号上限", r.count],
        ["requests", "请求上限", r.count],
      ],
      (d) => ({
        name: d.name,
        route_id: d.route_id,
        template_rev: d.template_rev,
        snapshot_id: r.snapshot_id,
        schedule: r.schedule,
        budget: { accounts: Number(d.accounts), requests: Number(d.requests) },
      }),
    );
  if (r.endpoint_ref && env === "sandbox" && section === "probes")
    add(
      "M02",
      "发送单机探测",
      [ticket],
      (d) => ({
        ...d,
        endpoint_ref: r.endpoint_ref,
        nonce: crypto.randomUUID(),
      }),
      {},
      undefined,
      true,
    );
  if (r.probe_id || r.probe) {
    const path = { id: r.probe_id || r.id };
    add("M03", "查询探测", [], () => ({}), path);
    if (!r.observation)
      add(
        "M04",
        "登记观察结果",
        [
          [
            "observed",
            "设备实际显示",
            "yes",
            [
              ["yes", "已观察到"],
              ["no", "未观察到"],
            ],
          ],
          ["build", "机型与构建"],
          ["test_case", "测试项"],
          ["proof_ref", "证据编号"],
        ],
        (d) => ({ ...d, observed: d.observed === "yes" }),
        path,
      );
  }
  if (r.scene && section === "gates") {
    if (!r.gate_enabled && env === "production")
      add("M19", "申请恢复", [reason], (d) => ({
        ...d,
        target_type: "restore",
        target_id: r.scene,
      }));
    add(
      "M10",
      r.gate_enabled ? "关闭渠道" : "恢复渠道",
      !r.gate_enabled && env === "production" ? [reason, ref] : [reason],
      (d) => ({ ...d, expected_rev: r.gate_rev, enabled: !r.gate_enabled }),
      { scope: r.scene },
      undefined,
      true,
    );
  }
  if (
    r.scene &&
    section === "scenes" &&
    r.enabled &&
    r.scene !== "device.probe"
  )
    add(
      "M14",
      "策略草稿",
      [
        ticket,
        ["ttl", "有效秒数上限", r.ttl],
        [
          "enabled",
          "允许外发",
          "true",
          [
            ["true", "按现有规则"],
            ["false", "仅站内"],
          ],
        ],
      ],
      (d) => ({
        ticket: d.ticket,
        policy: { ttl: Number(d.ttl), enabled: d.enabled === "true" },
      }),
      { key: r.scene },
      r.revision,
    );
  if (r.kind === "template") {
    add(
      "M18",
      "脱敏预览",
      [
        [
          "fixture",
          "合成样例",
          "synthetic",
          [
            ["synthetic", "标准样例"],
            ["max", "最长文案"],
            ["missing", "缺失变量回退"],
          ],
        ],
        [
          "privacy",
          "隐私级别",
          "generic",
          [
            ["generic", "隐藏详情"],
            ["type", "展示类型"],
          ],
        ],
      ],
      (d) => ({
        ...d,
        draft_id: r.id,

        locale: r.document.locale,
      }),
    );
    if (r.status === "draft")
      add(
        "M17",
        "编辑草稿",
        content,
        (d) => ({ fields: d }),
        { id: r.id },
        r.revision,
      );
    else add("M16", "复制为新版本", draft, (d) => ({ ...d, channel: "apns" }));
  }
  if (r.id && r.status === "draft" && r.kind)
    add("M19", "提交复核", [reason], (d) => ({
      ...d,
      target_type: r.kind,
      target_id: r.id,
      digest: r.digest,
      version: r.revision,
    }));
  if (r.review_id && r.status === "pending")
    for (const choice of ["approve", "reject"])
      add(
        "M20",
        choice === "approve" ? "批准" : "驳回",
        [["comment", "复核意见（至少 5 字）"]],
        (d) => ({ ...d, decision: choice, digest: r.digest }),
      );
  if (r.approval_ref) {
    const x = r.target,
      a = r.approval_ref;
    if (["template", "scene"].includes(x.kind))
      add(
        "M21",
        "发布版本",
        [
          [
            "rollout",
            "灰度比例",
            "5",
            [
              ["5", "5%"],
              ["25", "25%"],
              ["100", "100%"],
            ],
          ],
          ["previous_rev", "当前生效版本序号", r.active_rev || 1],
        ],
        (d) => ({ ...d, approval_ref: a, digest: x.digest }),
        { id: x.id },
        undefined,
        true,
      );
    if (x.kind === "campaign")
      add(
        "M32",
        "启动定时计划",
        [reason],
        (d) => ({
          ...d,
          action: "start",
          approval_ref: a,
          expected_rev: x.revision,
        }),
        { id: x.id },
        undefined,
        true,
      );
    if (x.kind === "release")
      add(
        "M25",
        "解除人工抑制",
        [reason],
        (d) => ({ ...d, approval_ref: a, revision: x.document.revision }),
        { id: x.scope },
        undefined,
        true,
      );
    if (x.kind === "restore")
      add(
        "M10",
        "恢复投递",
        [reason],
        (d) => ({
          ...d,
          approval_ref: a,
          expected_rev: x.document.revision,
          enabled: true,
        }),
        { scope: x.scope },
        undefined,
        true,
      );
    if (x.kind === "export")
      add("M35", "生成导出", [], () => ({ approval_ref: a }));
    if (x.kind === "rollback")
      add(
        "M22",
        "发布回退版本",
        [["active", "当前生效对象编号"], reason],
        (d) => ({
          approval_ref: a,
          reason: d.reason,
          source_version: x.document.source,
        }),
        {},
        undefined,
        true,
      );
  }
  if (r.export_id)
    add("M36", "下载脱敏文件", [], () => ({}), { id: r.export_id });
  if (r.id && section === "users" && r.permission)
    add(
      "M24",
      "新增抑制",
      [ticket, reason, ["until", "解除时间（30 天以内）"]],
      (d) => ({
        ...d,
        until: new Date(d.until).toISOString(),
        target_ref: r.id,
        channel: "apns",
      }),
    );
  if (r.id && section === "suppressions" && r.status === "active")
    add("M19", "申请解除", [reason], (d) => ({
      ...d,
      target_type: "release",
      target_id: r.id,
    }));
  if (r.status === "published" && ["template", "scene"].includes(r.kind))
    add("M19", "申请回退到此版本", [reason], (d) => ({
      ...d,
      target_type: "rollback",
      target_id: r.id,
    }));
  if (
    r.kind === "campaign" &&
    ["running", "scheduled", "paused"].includes(r.status)
  ) {
    for (const command of [
      r.status === "paused" ? "resume" : "pause",
      "terminate",
    ])
      add(
        "M32",
        command === "resume" ? "继续" : command === "pause" ? "暂停" : "终止",
        [reason],
        (d) => ({ ...d, action: command, expected_rev: r.revision }),
        { id: r.id },
        undefined,
        true,
      );
  }
  if (r.channel === "apns" && r.status === "failed")
    add(
      "M09",
      "申请单笔重试",
      [ticket, reason],
      (d) => ({ ...d, expected_rev: r.revision }),
      { id: r.id },
      undefined,
      true,
    );
  if (r.channel === "sms") add("M37", "查询供应商回执", [ticket]);
  return out;
}
