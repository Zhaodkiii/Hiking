<template>
  <main class="notifications">
    <header class="head">
      <div>
        <div class="eyebrow">
          通知中心　 /　 {{ env === "sandbox" ? "开发环境" : "生产环境" }}
        </div>
        <h1>{{ route.meta.title }}</h1>
        <p>{{ helps[op] }}</p>
      </div>
      <a-space wrap>
        <a-select
          :value="env"
          aria-label="环境"
          @change="changeEnv"
          style="width: 126px"
        >
          <a-select-option value="sandbox">开发沙盒</a-select-option
          ><a-select-option value="production">生产环境</a-select-option>
        </a-select>
        <a-button :loading="loading" @click="load()">刷新</a-button>
        <a-button
          v-for="cmd in primary"
          :key="cmd.title"
          type="primary"
          @click="begin(cmd)"
          >{{ cmd.title }}</a-button
        >
      </a-space>
    </header>
    <a-alert
      v-if="env === 'production'"
      type="warning"
      show-icon
      message="生产环境 · 操作会影响实际用户。修改前需在 10 分钟内重新登录。"
    />
    <a-alert v-if="failure" type="error" :message="failure" show-icon
      ><template #action
        ><a-button size="small" @click="load()">重试</a-button></template
      ></a-alert
    >
    <a-card
      v-if="op === 'M01' && result.provider"
      title="Apple Push Notification service"
      :bordered="false"
    >
      <template #extra
        ><a-tag :color="result.external_enabled ? 'green' : 'orange'">{{
          result.external_enabled ? "允许外发" : "外发总闸已关"
        }}</a-tag></template
      >
      <div class="checks">
        <div v-for="(name, key) in checks" :key="key">
          <span>{{ name }}</span
          ><a-tag :color="result.checks?.[key] ? 'green' : 'red'">{{
            result.checks?.[key] ? "通过" : "请检查配置"
          }}</a-tag>
        </div>
      </div>
      <p>
        主应用　{{ result.topic || "未配置" }}　 ·　 最近一次供应商接受　{{
          display(result.last_accepted)
        }}
      </p>
      <p v-if="result.last_probe">
        最近测试　<a-button
          type="link"
          @click="inspect({ probe_id: result.last_probe })"
          >{{ result.last_probe }}</a-button
        >
      </p>
      <p v-if="section === 'probes'">
        仅显示当前环境中已授权且白名单未过期的安装。选择单台设备并核对工单，单次测试有效
        2 分钟。
      </p>
    </a-card>
    <div class="metrics" v-if="metrics.length">
      <div v-for="item in metrics" :key="item[0]" class="metric">
        <span>{{ item[0] }}</span
        ><strong>{{ item[1] }}</strong>
      </div>
    </div>
    <a-card
      v-if="op === 'M33'"
      :bordered="false"
      title="业务完成 · 最后一次有效打开"
    >
      <p>
        按申请或邀请与接收人去重。以服务端审批或接受记录为准，观察期最长 7
        天且不超过业务有效期。缺少打开证据时不推算转化。
      </p>
      <div v-for="item in result.attribution" :key="item.kind" class="metric">
        <b>{{ item.kind === "approval" ? "处理审批" : "接受同行邀请" }}</b
        >　打开 {{ item.opened }}　完成 {{ item.completed }}　观察中
        {{ item.pending }}　完成率
        {{ item.rate == null ? "—" : (item.rate * 100).toFixed(1) + "%" }}
      </div>
      <small v-if="!result.attribution?.length"
        >没有符合条件的归因样本，或独立账号不足 20 人。</small
      >
    </a-card>
    <a-card :bordered="false" :body-style="{ padding: 0 }">
      <div class="toolbar">
        <a-space wrap>
          <a-input
            v-if="filterKey"
            v-model:value="query"
            :placeholder="filterHint"
            allow-clear
            @press-enter="resetPage"
            style="width: 260px"
          />
          <a-input
            v-if="['M05', 'M07', 'M15', 'M26', 'M30'].includes(op)"
            v-model:value="status"
            placeholder="状态代码，如 failed"
            allow-clear
            @press-enter="resetPage"
            style="width: 175px"
          />
          <a-select
            v-if="['M05', 'M07', 'M11', 'M33', 'M34'].includes(op)"
            v-model:value="days"
            aria-label="统计时间"
            style="width: 142px"
          >
            <a-select-option v-for="n in [1, 7, 14, 31]" :key="n" :value="n">{{
              n === 1 ? "最近 24 小时" : "最近 " + n + " 天"
            }}</a-select-option>
          </a-select>
          <a-select
            v-if="op === 'M33'"
            v-model:value="dimension"
            aria-label="分组维度"
            style="width: 128px"
          >
            <a-select-option value="scene">按场景</a-select-option>
            <a-select-option value="status">按投递状态</a-select-option>
            <a-select-option value="environment">按环境</a-select-option>
          </a-select>
          <a-button v-if="op !== 'M01'" @click="resetPage">查询</a-button>
          <a-button v-if="can('M03') && section === 'probes'" @click="lookup"
            >查测试单</a-button
          >
          <a-button v-if="can('M36') && ['audit', 'analytics'].includes(section)" @click="lookup"
            >按编号下载</a-button
          >
        </a-space>
        <small
          >本地时间 {{ updated || "尚未同步" }}
          {{ pollFailures >= 3 ? "· 自动刷新已暂停" : "" }}</small
        >
      </div>
      <a-table
        :loading="loading"
        :data-source="rows"
        :columns="columns"
        :scroll="{ x: 'max-content' }"
        :pagination="false"
        :row-key="rowKey"
        size="middle"
      >
        <template #bodyCell="{ column, record }">
          <template v-if="column.key === 'inspect'"
            ><a-button type="link" size="small" @click="inspect(record)">{{
              op === "M07" || op === "M05" ? "查看链路" : "查看详情"
            }}</a-button></template
          >
          <a-tag
            v-else-if="column.key === 'status' || column.key === 'gate_enabled'"
            :color="tone(record[column.key])"
            >{{ display(record[column.key]) }}</a-tag
          >
          <div
            v-else-if="column.key === 'reason' && reasons[record.reason]"
            class="reason"
          >
            {{ reasons[record.reason] }}
            <a-typography-text
              :copyable="{ text: record.reason }"
              class="reason-code"
              >{{ record.reason }}</a-typography-text
            >
          </div>
          <span v-else>{{
            display(
              record[column.key] ??
                record.document?.[column.key] ??
                record.target?.[column.key],
            )
          }}</span>
        </template>
        <template #emptyText><a-empty :description="emptyText" /></template>
      </a-table>
      <div class="toolbar" v-if="result.pagination">
        <span>共 {{ result.pagination.total }} 条</span
        ><a-pagination
          v-model:current="page"
          :page-size="50"
          :total="result.pagination.total"
          :show-size-changer="false"
          @change="load()"
        />
      </div>
    </a-card>
    <a-drawer
      v-model:open="drawer"
      :title="
        String(route.meta.title) + ' · ' + (env === 'sandbox' ? '沙盒' : '生产')
      "
      width="min(100vw, 620px)"
      @close="close"
      destroy-on-close
    >
      <a-alert
        v-if="detailError"
        :message="detailError"
        type="error"
        show-icon
      />
      <a-spin :spinning="detailLoading">
        <a-space v-if="current.id || current.trace_id" class="detail-id">
          <a-typography-text copyable>{{
            current.id || current.trace_id
          }}</a-typography-text>
        </a-space>
        <div v-if="current.redacted_preview" class="preview">
          <small>通知预览 · 仅供核对文案</small>
          <h3>{{ current.redacted_preview.title }}</h3>
          <p>{{ current.redacted_preview.body }}</p>
        </div>
        <a-space wrap class="actions">
          <a-button
            v-for="cmd in buttons"
            :key="cmd.title"
            :danger="cmd.danger"
            @click="begin(cmd)"
            >{{ cmd.title }}</a-button
          >
        </a-space>
        <a-timeline v-if="current.timeline?.length">
          <a-timeline-item v-for="(entry, i) in current.timeline" :key="i">
            <span class="detail-value">{{ display(entry) }}</span>
            <a-button
              v-if="entry.id && can('M08')"
              type="link"
              @click="fetchDetail('M08', { id: entry.id })"
              >查看投递</a-button
            >
          </a-timeline-item>
        </a-timeline>
        <dl>
          <template v-for="[key, value] of detailRows" :key="key">
            <dt>{{ label[key] || key }}</dt>
            <dd class="detail-value">{{ display(value) }}</dd>
          </template>
        </dl>
        <div v-if="current.versions?.length">
          <h3>策略版本</h3>
          <a-button
            v-for="v in current.versions"
            :key="v.id"
            type="link"
            @click="current = v"
            >{{ display(v.status) }} · {{ v.id.slice(0, 8) }}</a-button
          >
        </div>
      </a-spin>
    </a-drawer>
    <a-modal
      :open="!!command"
      :title="command?.title"
      :ok-text="command?.danger ? '确认执行' : '确认'"
      cancel-text="取消"
      :confirm-loading="sending"
      :mask-closable="false"
      :ok-button-props="{ danger: !!command?.danger }"
      @cancel="cancel"
      @ok="execute"
    >
      <a-alert
        v-if="command?.danger"
        show-icon
        type="warning"
        :message="
          (env === 'sandbox' ? '沙盒' : '生产') +
          ' · 已由供应商接受的通知无法撤回。请核对对象、范围和当前状态。'
        "
      />
      <p v-if="subject">对象　{{ subject }}</p>
      <a-form layout="vertical" class="command-form">
        <div v-if="command?.op === 'M16' || command?.op === 'M17'">
          <p>插入到正文 · 按收件人时区显示事件发生时间，长度按替换后计算。</p>
          <a-space wrap
            ><a-button
              size="small"
              v-for="(caption, tag) in {
                brand: '品牌',
                category: '事件类别',
                date: '日期',
                time: '时间',
              }"
              :key="tag"
              @click="form.body = (form.body || '') + '{' + tag + '}'"
              >{{ caption }}</a-button
            ></a-space
          >
        </div>
        <a-form-item
          v-for="[key, name, , options] in command?.fields"
          :key="key"
          :label="name"
        >
          <a-select
            v-if="options"
            v-model:value="form[key]"
            :options="
              options.map(([value, caption]) => ({ value, label: caption }))
            "
          />
          <a-textarea
            v-else-if="['reason', 'comment', 'body'].includes(key)"
            v-model:value="form[key]"
            :rows="3"
            :maxlength="key === 'body' ? 240 : 200"
            show-count
          />
          <a-input
            v-else
            v-model:value="form[key]"
            :type="
              ['schedule', 'until'].includes(key) ? 'datetime-local' : 'text'
            "
            :maxlength="key === 'title' ? 96 : 120"
          />
        </a-form-item>
        <a-form-item
          v-if="confirmCode"
          :label="'请输入 ' + confirmCode + ' 确认'"
          ><a-input v-model:value="confirmation"
        /></a-form-item>
      </a-form>
      <a-alert
        v-if="actionError"
        type="error"
        show-icon
        :message="actionError"
      />
    </a-modal>
  </main>
</template>
<script setup lang="ts">
import { ref, computed, watch, onUnmounted, shallowRef } from "vue";
import { useRoute } from "vue-router";
import { message } from "ant-design-vue";
import { useAuthStore } from "../stores/auth";
import {
  type Op,
  type Row,
  request,
  endpoints,
} from "../api/modules/notifications";
import {
  fields,
  reasons,
  actions,
  display,
  label,
  helps,
  type Command,
} from "../features/notifications/workspace";
const route = useRoute(),
  auth = useAuthStore();
const section = computed(() => String(route.meta.section)),
  op = computed(() => route.meta.operation as Op);
const can = (name: Op) =>
  auth.hasPermission("notification." + endpoints[name][2]) &&
  auth.hasPermission("notification." + env.value);
const env = ref("sandbox"),
  query = ref(""),
  status = ref(""),
  days = ref(1),
  dimension = ref("scene"),
  page = ref(1),
  updated = ref(""),
  failure = ref(""),
  detailError = ref(""),
  pollFailures = ref(0);
const result = ref<Row>({}),
  current = ref<Row>({}),
  drawer = ref(false),
  loading = ref(false),
  detailLoading = ref(false);
const command = shallowRef<Command>(),
  form = ref<Row>({}),
  sending = ref(false),
  actionError = ref(""),
  confirmation = ref("");
const checks = {
  key_file: "私钥文件与权限",
  issuer: "团队及密钥标识",
  topic: "主包匹配",
  signature: "本地签名",
};
const filterKey = computed(
  () =>
    (
      ({
        M27: "query",
        M34: "request_id",
        M05: "trace_id",
        M07: "trace_id",
        M12: "domain",
        M15: "scene",
        M11: "scene",
        M33: "scene",
      }) as Row
    )[op.value],
);
const filterHint = computed(
  () =>
    (
      ({
        query: "精确端点编号",
        request_id: "请求编号",
        trace_id: "追踪号",
        domain: "业务域，如 im",
        scene: "场景键，如 im.direct",
      }) as Row
    )[filterKey.value],
);
const primary = computed(() =>
  failure.value || !updated.value
    ? []
    : actions(section.value, {}, env.value).filter((a) =>
        can(a.op) && (a.op !== "M19" || can("M35")),
      ),
);
const buttons = computed(() =>
  actions(section.value, current.value, env.value).filter(
    (a) => can(a.op) && !primary.value.some((b) => b.title === a.title),
  ),
);
const rows = computed<Row[]>(() =>
  section.value === "gates" && result.value.gate
    ? [result.value.gate, ...result.value.items]
    : result.value.items || [],
);
const metrics = computed(() => {
  const d = result.value;
  if (d.capability_counts)
    return Object.entries(d.capability_counts).map(([k, v]) => [
      label[k] || k,
      String(v),
    ]);
  if (!d.denominators) return [];
  const values = [
    ["供应商请求", d.denominators.total],
    ["供应商接受", d.denominators.success],
    [
      "接受率",
      d.acceptance == null ? "—" : (d.acceptance * 100).toFixed(1) + "%",
    ],
    ["结果未知", d.counts?.unknown || 0],
    ["最长排队", d.lag + " 秒"],
  ];
  if (op.value === "M33")
    values.push(
      ["满 24 小时", d.matured],
      ["打开", d.opened],
      ["前台展示", d.presented],
    );
  return values;
});
const columns = computed(() => [
  ...(fields[op.value] || []).map((key) => ({
    key,
    title: label[key] || key,
    width: key === "name" ? 310 : key === "reason" ? 215 : 150,
  })),
  { title: "操作", key: "inspect", fixed: "right" as const, width: 110 },
]);
const rowKey = (r: Row) =>
  r.id || r.scene || r.endpoint_ref || r.label || r.status + ":" + r.reason;
const tone = (s: string | boolean) =>
  s === true ||
  ["published", "approved", "accepted", "completed"].includes(String(s))
    ? "green"
    : s === false || ["rejected", "failed", "terminated"].includes(String(s))
      ? "red"
      : "blue";
const detailRows = computed(() =>
  Object.entries(current.value).filter(
    ([k]) => !["timeline", "versions", "redacted_preview", "id"].includes(k),
  ),
);
const emptyText = computed(() =>
  failure.value
    ? "查询未成功，请重试"
    : op.value === "M01"
      ? "暂无符合条件的白名单设备，请先完成登记"
      : op.value === "M33"
        ? "暂无足够的合规样本"
        : "当前范围没有记录",
);
let listReq: AbortController | undefined,
  detailReq: AbortController | undefined,
  epoch = 0;
async function load(background = false) {
  listReq?.abort();
  const controller = new AbortController();
  listReq = controller;
  loading.value = !background;
  try {
    const args: Row = { page: page.value, page_size: 50 };
    if (filterKey.value && query.value)
      args[filterKey.value] = query.value.trim();
    if (status.value) args.status = status.value.trim();
    if (op.value === "M33") args.dimension = dimension.value;
    if (["M05", "M07", "M11", "M33", "M34"].includes(op.value)) {
      const end = Date.now();
      args.to = new Date(end).toISOString();
      args.from = new Date(end - days.value * 86400000).toISOString();
    }
    const data = await request(
      op.value,
      env.value,
      args,
      { channel: section.value.split("/").pop() },
      undefined,
      controller.signal,
    );
    if (!controller.signal.aborted) {
      result.value = data;
      updated.value = new Date().toLocaleTimeString();
      failure.value = "";
      pollFailures.value = 0;
    }
  } catch (e) {
    if (!controller.signal.aborted) {
      failure.value = (e as Error).message;
      pollFailures.value++;
      if (!background || failure.value.includes("权限")) {
        result.value = {};
        close();
      }
    }
  } finally {
    if (!controller.signal.aborted) loading.value = false;
  }
}
function resetPage() {
  page.value = 1;
  load();
}
function close() {
  detailReq?.abort();
  current.value = {};
  drawer.value = false;
  detailError.value = "";
  detailLoading.value = false;
}
function reset() {
  epoch++;
  close();
  command.value = undefined;
  form.value = {};
  result.value = {};
  failure.value = "";
  updated.value = "";
  pollFailures.value = 0;
  days.value = 1;
  dimension.value = "scene";
  query.value = "";
  status.value = "";
  resetPage();
}
function changeEnv(v: string) {
  if (
    sending.value ||
    (command.value && !window.confirm("放弃未保存的修改并切换环境？"))
  )
    return;
  env.value = v;
  reset();
}
async function fetchDetail(name: Op, path: Row, base: Row = {}) {
  detailReq?.abort();
  const ctrl = new AbortController();
  detailReq = ctrl;
  detailLoading.value = true;
  detailError.value = "";
  drawer.value = true;
  try {
    const row = await request(
      name,
      env.value,
      {},
      path,
      undefined,
      ctrl.signal,
    );
    if (!ctrl.signal.aborted)
      current.value = {
        ...base,
        ...row,
        ...(name === "M03" ? { probe: true } : {}),
      };
  } catch (e) {
    if (!ctrl.signal.aborted) {
      detailError.value = (e as Error).message;
      current.value = {};
    }
  } finally {
    if (!ctrl.signal.aborted) detailLoading.value = false;
  }
}
function inspect(row: Row) {
  close();
  current.value = row;
  drawer.value = true;
  if (row.probe_id && can("M03")) fetchDetail("M03", { id: row.probe_id });
  else if (op.value === "M05" && can("M06"))
    fetchDetail("M06", { id: row.id }, row);
  else if (op.value === "M07" && can("M08"))
    fetchDetail("M08", { id: row.id }, row);
  else if (section.value === "scenes" && can("M13"))
    fetchDetail("M13", { key: row.scene }, row);
  else if (op.value === "M30" && can("M38"))
    fetchDetail("M38", { id: row.id }, row);
}
function lookup() {
  const id = window.prompt("输入编号")?.trim();
  if (id)
    inspect(section.value === "probes" ? { probe_id: id } : { export_id: id });
}
const subject = computed(
  () =>
    current.value.id ||
    current.value.scene ||
    current.value.endpoint_ref ||
    current.value.probe_id ||
    "",
);
const confirmCode = computed(() =>
  command.value?.danger && env.value === "production"
    ? String(subject.value || "production").slice(0, 8)
    : "",
);
let key = crypto.randomUUID(),
  fingerprint = "";
function begin(cmd: Command) {
  command.value = cmd;
  form.value = Object.fromEntries(cmd.fields.map(([k, , v]) => [k, v ?? ""]));
  confirmation.value = "";
  actionError.value = "";
  fingerprint = "";
}
function cancel() {
  if (!sending.value) {
    command.value = undefined;
    form.value = {};
  }
}
async function execute() {
  const cmd = command.value;
  if (!cmd || sending.value) return;
  if (confirmCode.value && confirmation.value !== confirmCode.value) {
    actionError.value = "请核对确认码";
    return;
  }
  const at = epoch;
  sending.value = true;
  actionError.value = "";
  try {
    const fp = JSON.stringify(form.value);
    if (fp !== fingerprint) {
      key = crypto.randomUUID();
      fingerprint = fp;
    }
    const data = cmd.body(form.value);
    if (cmd.op === "M02") data.nonce = key;
    const path = cmd.op === "M22" ? { id: form.value.active } : cmd.path;
    const r = await request(
      cmd.op,
      env.value,
      data,
      path,
      cmd.version,
      undefined,
      key,
    );
    if (at !== epoch) return;
    if (cmd.op === "M36") {
      const file = await request(
        "M36",
        env.value,
        {},
        path,
        undefined,
        undefined,
        undefined,
        r.download_ref,
      );
      if (at !== epoch) return;
      const a = document.createElement("a");
      a.href = URL.createObjectURL(
        new Blob(["\ufeff", file.csv], { type: "text/csv" }),
      );
      a.download = "Hiking-" + path.id + ".csv";
      a.click();
      setTimeout(() => URL.revokeObjectURL(a.href), 3000);
    } else {
      current.value = {
        ...r,
        ...(cmd.op === "M28" ? { topic: data.topic } : {}),
        ...(cmd.op === "M03" ? { probe: true } : {}),
      };
      drawer.value = true;
    }
    message.success(cmd.title + " · 已完成");
    command.value = undefined;
    form.value = {};
    load();
  } catch (e) {
    if (at === epoch) actionError.value = (e as Error).message;
  } finally {
    sending.value = false;
  }
}
watch(section, reset, { immediate: true });
let tick = 0;
const timer = window.setInterval(() => {
  tick++;
  if (
    document.hidden ||
    command.value ||
    sending.value ||
    loading.value ||
    pollFailures.value >= 3
  )
    return;
  if (
    section.value === "probes" &&
    drawer.value &&
    can("M03") &&
    !detailLoading.value &&
    (current.value.probe || current.value.probe_id) &&
    !current.value.observation &&
    !current.value.expired
  ) {
    fetchDetail("M03", { id: current.value.probe_id || current.value.id });
    return;
  }
  if (section.value === "campaigns" || tick % 12 === 0) load(true);
}, 5000);
onUnmounted(() => {
  epoch++;
  clearInterval(timer);
  listReq?.abort();
  detailReq?.abort();
});
</script>
<style scoped>
.notifications {
  display: grid;
  gap: 18px;
  min-width: 0;
  grid-template-columns: minmax(0, 1fr);
  color: #182f33;
}
.head,
.toolbar {
  display: flex;
  align-items: center;
  gap: 12px;
  justify-content: space-between;
  flex-wrap: wrap;
}
.head > div:first-child {
  flex: 1;
  min-width: 250px;
}
.eyebrow {
  font-size: 12px;
  color: #326d68;
  font-weight: 600;
  letter-spacing: 0.08em;
}
.head h1 {
  font-size: 26px;
  margin: 4px 0;
}
.head p,
.notifications p,
small {
  margin: 4px 0;
  color: #5c6c77;
}
.toolbar {
  padding: 18px;
}
.metrics,
.checks {
  display: grid;
  grid-template-columns: repeat(auto-fit, minmax(145px, 1fr));
  gap: 14px;
}
.metric {
  background: #fff;
  border: 1px solid #e4ebea;
  border-radius: 14px;
  padding: 16px 18px;
}
.metric span,
.checks span {
  color: #527067;
  font-size: 13px;
}
.metric strong {
  display: block;
  font-size: 24px;
  line-height: 1.8;
  font-variant-numeric: tabular-nums;
}
.checks div {
  display: grid;
  gap: 8px;
  justify-items: start;
  margin-bottom: 10px;
}
.detail-id,
.actions {
  margin: 0 0 18px;
}
.detail-value {
  white-space: pre-line;
  overflow-wrap: anywhere;
  line-height: 1.8;
}
dl {
  display: grid;
  grid-template-columns: 130px 1fr;
  font-size: 14px;
}
dd,
dt {
  margin: 0;
  padding: 10px 0;
  border-bottom: 1px solid #eef1f3;
}
dt {
  color: #687985;
}
.preview {
  background: #f1f5f6;
  border-radius: 16px;
  padding: 16px;
  margin: 12px 0;
}
.preview h3 {
  margin: 8px 0 4px;
}
.preview p {
  margin: 0;
}
.command-form {
  margin-top: 18px;
}
.notifications :deep(.ant-table-cell) {
  overflow-wrap: anywhere;
  max-width: 340px;
}
.reason {
  display: grid;
  gap: 3px;
}
.reason-code {
  font:
    12px ui-monospace,
    monospace;
  color: #526474;
}
.notifications :deep(.ant-btn-link) {
  color: #105e53;
}
.notifications :deep(.ant-tag-green) {
  color: #166230;
  background: #ecf8ef;
  border-color: #a5d9b4;
}
.notifications :deep(.ant-tag-blue) {
  color: #184f8d;
  background: #edf4fe;
  border-color: #abc9f0;
}
.notifications :deep(.ant-tag-red) {
  color: #952e32;
  background: #fff0f0;
  border-color: #ecbdc1;
}
.notifications :deep(.ant-input::placeholder) {
  color: #697680;
}
</style>
