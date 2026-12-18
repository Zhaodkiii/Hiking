<template>
  <a-modal open title="管理员设置" :width="520" :closable="!saving" :mask-closable="false"
    :keyboard="!saving" :confirm-loading="saving" :ok-button-props="{ disabled: !valid }"
    :ok-text="revoking ? '确认取消管理员' : '保存设置'" :cancel-button-props="{ disabled: saving }"
    @cancel="emit('close')" @ok="save">
    <div class="identity">
      <div><strong>{{ user.display_name || user.username }}</strong>
        <div class="hint">ID {{ user.id }} · {{ user.username }}</div>
      </div>
      <a-switch v-if="data" v-model:checked="enabled" :disabled="saving || (!user.is_active && !enabled)"
        checked-children="管理员" un-checked-children="普通用户" aria-label="管理员身份"/>
    </div>
    <a-alert v-if="error" type="error" show-icon :message="error" />
    <a-skeleton v-if="!data && !error" active />
    <template v-if="data">
      <a-form v-if="enabled" layout="vertical" :disabled="saving">
        <a-form-item label="管理角色" required>
          <a-checkbox-group v-model:value="roles">
            <div v-for="role in data.roles" :key="role.code" class="role">
              <a-checkbox :value="role.code">{{ role.name }}</a-checkbox>
            </div>
          </a-checkbox-group>
          <div v-if="!data.roles.length" class="hint">暂无可分配角色，请先配置角色权限。</div>
        </a-form-item>
        <a-form-item label="地点与线路管理范围" required>
          <a-radio-group v-model:value="scope">
            <a-radio value="all">全部地区</a-radio>
            <a-radio value="selected">指定地区</a-radio>
          </a-radio-group>
          <a-select v-if="scope === 'selected'" v-model:value="regions" mode="multiple"
            placeholder="搜索地区名称或代码，可多选" option-filter-prop="label" style="margin-top:12px"
            :options="data.regions.map(r => ({ value:r.code, label:r.name === r.code ? r.code : r.name+' · '+r.code }))" />
          <div class="hint">{{ scope === 'all' ? '包含今后新增的地区。' : '按地区代码精确匹配，选择省份不会自动包含下级城市。' }}</div>
        </a-form-item>
        <a-alert type="info" show-icon message="拥有地点查看权限后，App 回到前台会显示「地点管理」。"/>
      </a-form>
      <a-alert v-else-if="revoking" type="warning" show-icon message="保存后将移除全部管理角色和地区授权，保留普通用户账号和数据。"/>
      <p v-else class="hint">{{ user.is_active ? '打开右侧开关，选择角色和管理地区。' : '该账号已禁用，请先启用账号。' }}</p>
    </template>
  </a-modal>
</template>
<script setup lang="ts">
import { computed, onMounted, ref } from 'vue';
import { message } from 'ant-design-vue';
import type { AdminUser } from '../types';
import { getAccess, setAccess, type AccessState } from '../api/modules/users';

const props = defineProps<{ user: AdminUser }>();
const emit = defineEmits(['close', 'saved']);
const data = ref<Awaited<ReturnType<typeof getAccess>>>();
const saving = ref(false);
const enabled = ref(false);
const roles = ref<string[]>([]);
const regions = ref<string[]>([]);
const scope = ref<'all' | 'selected'>('selected');
const error = ref('');
const revoking = computed(() => data.value?.current.is_staff && !enabled.value);
const valid = computed(() => data.value && !saving.value && (revoking.value ||
  (enabled.value && props.user.is_active && roles.value.length && (scope.value === 'all' || regions.value.length))));
onMounted(async () => {
  try {
    data.value = await getAccess(props.user.id);
    const current = data.value.current;
    enabled.value = current.is_staff;
    roles.value = [...current.role_codes];
    regions.value = [...current.region_codes];
    scope.value = current.scope === 'all' ? 'all' : 'selected';
  } catch (e) { error.value = (e as Error).message || '加载失败，请重新打开设置'; }
});
async function save() {
  if (!valid.value || !data.value) return;
  saving.value = true;
  error.value = '';
  const next: AccessState = {
    is_staff: enabled.value, role_codes: enabled.value ? roles.value : [],
    scope: enabled.value ? scope.value : 'none',
    region_codes: enabled.value && scope.value === 'selected' ? regions.value : [],
  };
  try {
    const result = await setAccess(props.user.id, next, data.value.current);
    message.success(result.actions.includes('view') ? '已保存，地点管理入口已授权' : '管理员设置已保存');
    emit('saved');
  } catch (e) { error.value = (e as Error).message || '保存失败，请重试'; }
  finally { saving.value = false; }
}
</script>
<style scoped>
.identity {display:flex;align-items:center;justify-content:space-between;gap:12px;background:#f1f6f4;padding:16px;border-radius:12px;margin:16px 0}
.identity strong {overflow-wrap:anywhere}
.hint {font-size:13px;color:#586860;margin-top:6px;overflow-wrap:anywhere}
.role {padding:4px 0}
</style>
