<template>
  <a-layout class="layout-root">
    <aside id="workspace-navigation" class="workspace-navigation" aria-label="主导航">
      <RouterLink class="brand" to="/dashboard" @click="mobileNav = false">
        <span class="brand-mark"><RiseOutlined /></span>
        <span><strong>Hiking</strong><small>运营后台</small></span>
      </RouterLink>
      <a-menu
        class="workspace-menu"
        mode="inline"
        :selected-keys="[String(route.meta.activeMenu || activeKey)]"
        :open-keys="openKeys"
        @openChange="onOpenChange"
        @click="onMenuClick"
      >
        <template v-for="item in menuItems" :key="item.key">
          <a-sub-menu v-if="item.children?.length" :key="item.key">
            <template #icon><component :is="icons[item.key] || SettingOutlined" /></template>
            <template #title>{{ item.label }}</template>
            <template v-for="child in item.children" :key="child.key">
              <a-sub-menu v-if="child.children?.length" :key="child.key">
                <template #title>{{ child.label }}</template>
                <a-menu-item v-for="grand in child.children" :key="grand.key">{{ grand.label }}</a-menu-item>
              </a-sub-menu>
              <a-menu-item v-else :key="child.key">{{ child.label }}</a-menu-item>
            </template>
          </a-sub-menu>
          <a-menu-item v-else :key="item.key"><template #icon><component :is="icons[item.key] || SettingOutlined" /></template>{{ item.label }}</a-menu-item>
        </template>
      </a-menu>
    </aside>
    <a-drawer v-model:open="mobileNav" class="mobile-navigation" title="Hiking 运营后台"
      placement="left" :width="280" root-class-name="workspace-mobile-drawer">
      <a-menu
        class="workspace-menu"
        mode="inline"
        :selected-keys="[String(route.meta.activeMenu || activeKey)]"
        :open-keys="openKeys"
        @openChange="onOpenChange"
        @click="onMenuClick"
      >
        <template v-for="item in menuItems" :key="item.key">
          <a-sub-menu v-if="item.children?.length" :key="item.key">
            <template #icon><component :is="icons[item.key] || SettingOutlined" /></template>
            <template #title>{{ item.label }}</template>
            <template v-for="child in item.children" :key="child.key">
              <a-sub-menu v-if="child.children?.length" :key="child.key">
                <template #title>{{ child.label }}</template>
                <a-menu-item v-for="grand in child.children" :key="grand.key">{{ grand.label }}</a-menu-item>
              </a-sub-menu>
              <a-menu-item v-else :key="child.key">{{ child.label }}</a-menu-item>
            </template>
          </a-sub-menu>
          <a-menu-item v-else :key="item.key"><template #icon><component :is="icons[item.key] || SettingOutlined" /></template>{{ item.label }}</a-menu-item>
        </template>
      </a-menu>
    </a-drawer>
    <a-layout class="workspace-main">
      <a-layout-header class="header-bar">
        <div class="header-location">
          <a-button class="nav-toggle" type="text" aria-label="打开导航" :aria-expanded="mobileNav" @click="mobileNav = true"><MenuOutlined /></a-button>
          <span>运营后台</span><span aria-hidden="true">/</span><strong>{{ route.meta.title }}</strong>
        </div>
        <a-dropdown :trigger="['click']">
          <a-button type="text" class="profile-button"><a-avatar :size="28">{{ auth.user?.username?.slice(0, 1).toUpperCase() }}</a-avatar><span>{{ auth.user?.username }}</span><DownOutlined /></a-button>
          <template #overlay><a-menu><a-menu-item key="logout" @click="logout">退出登录</a-menu-item></a-menu></template>
        </a-dropdown>
      </a-layout-header>
      <div class="tabs-wrap">
        <a-tabs
          hide-add
          type="editable-card"
          :active-key="activeKey"
          @change="onTabChange"
          @edit="onTabEdit"
        >
          <a-tab-pane
            v-for="tab in tabs"
            :key="tab.key"
            :tab="tab.title"
            :closable="tab.closable"
          />
        </a-tabs>
      </div>
      <a-layout-content class="content-area">
        <router-view v-slot="{ Component, route: currentRoute }">
          <keep-alive :max="20">
            <component
              :is="Component"
              v-if="Component"
              :key="tabCacheKey(currentRoute.fullPath)"
            />
          </keep-alive>
        </router-view>
      </a-layout-content>
    </a-layout>
  </a-layout>
</template>

<script setup lang="ts">
import { AppstoreOutlined, CalendarOutlined, CompassOutlined, DashboardOutlined, DownOutlined, FlagOutlined, MenuOutlined, MessageOutlined, RiseOutlined, SettingOutlined, SyncOutlined, TeamOutlined } from '@ant-design/icons-vue';
import { computed, provide, reactive, ref, watch } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { systemMenus } from '../constants/systemMenus';
import { useAuthStore } from '../stores/auth';
import { updateTabTitleKey } from '../composables/useAdminTabs';

interface TabItem {
  key: string;
  href: string;
  title: string;
  closable: boolean;
}

const mobileNav = ref(false);
const route = useRoute();
const router = useRouter();
const auth = useAuthStore();

const activeKey = computed(() => route.path);
const openKeys = ref<string[]>([]);
const tabs = reactive<TabItem[]>([{ key: '/dashboard', href: '/dashboard', title: '工作台', closable: false }]);
const routeCacheVersion = reactive<Record<string, number>>({});
const notificationRecordPaths = new Set([
  '/notifications/records/all',
  '/notifications/apns',
  '/notifications/sms',
  '/notifications/email',
]);

function tabCacheKey(path: string) {
  return `${path}::${routeCacheVersion[path] ?? 0}`;
}

function updateTabTitle(path: string, title: string) {
  const tab = tabs.find((item) => item.key === path);
  if (tab) {
    tab.title = title;
  }
}

provide(updateTabTitleKey, updateTabTitle);

const icons: Record<string, typeof SettingOutlined> = {
  '/dashboard': DashboardOutlined, '/destinations': CompassOutlined, '/routes': RiseOutlined,
  '/outings': CalendarOutlined, '/map-chat': MessageOutlined, '/hiking-cases': FlagOutlined,
  '/hiking-activities': SyncOutlined, '/users': TeamOutlined, '/notifications': AppstoreOutlined,
};

const hikingEntries = [
  { path: '/community/members', name: '用户运营', permissions: ['community:view'] },
  { path: '/dashboard', name: '工作台', permissions: ['menu:dashboard'] },
  { path: '/destinations', name: '目的地管理', permissions: ['hiking:destinations:view'] },
  { path: '/routes', name: '线路管理', permissions: ['hiking:destinations:view'] },
  { path: '/outings', name: '同行管理', permissions: ['hiking:outings:view'] },
  { path: '/hiking-activities', name: '徒步活动管理', permissions: ['hiking:activities:view'] },
  { path: '/hiking-cases', name: '举报与申诉', permissions: ['hiking:plans:moderate', 'map_chat.moderate'] },
  { path: '/map-chat', name: '地图互动', permissions: ['map_chat.manage', 'map_chat.moderate', 'map_chat.audit'] },
];

const menus = computed(() => {
  const business = hikingEntries.filter((entry) => entry.permissions.some((code) => auth.hasPermission(code)))
    .map((entry) => ({ ...entry, children: [] }));
  if (auth.user?.is_superuser) business.push({ path:'/cache-events', name:'公开资源刷新', permissions:[], children:[] });
  const retired = new Set(['/dashboard', '/map-chat', '/conversations']);
  const existing = (auth.user?.is_superuser ? systemMenus : auth.menus).filter((item) => !retired.has(item.path));
  const system = existing.filter((item) => ['/tasks', '/audit', '/rbac'].includes(item.path));
  return [...business, ...existing.filter((item) => !system.includes(item)), ...(system.length ?
    [{ path: '/system', name: '系统管理', children: system }] : [])];
});

const notificationOrder = ['overview','channel-settings','probes','trace','records','gates','scenes','templates','reviews','suppressions','users','campaigns','analytics','audit'].map(s=>'/notifications/'+s)
const menuItems = computed(() =>
  menus.value.map((item) => ({
    key: item.path,
    label: item.name,
    children: [...(item.children || [])].sort((a,b)=>item.path==='/notifications'?notificationOrder.indexOf(a.path)-notificationOrder.indexOf(b.path):0).map((child) => ({
      key: child.path,
      label: child.name,
      children: (child.children || []).map((grand) => ({ key: grand.path, label: grand.name })),
    })),
  })),
);

function resolveOpenKeys(path: string) {
  if (path.startsWith('/notifications/')) {
    return notificationRecordPaths.has(path) ? ['/notifications', '/notifications/records'] : ['/notifications'];
  }
  if (path === '/tasks' || path.startsWith('/tasks/')) {
    return ['/system', '/tasks'];
  }
  if (path.startsWith('/users/')) {
    return ['/users'];
  }
  if (path.startsWith('/audit/')) {
    return ['/system', '/audit'];
  }
  return [];
}

watch(
  () => route.fullPath,
  (href) => {
    const path = route.path;
    if (path === '/login' || path === '/') {
      return;
    }
    const existing = tabs.find((tab) => tab.key === path);
    if (existing) existing.href = href;
    else {
      tabs.push({
        key: path,
        href,
        title: String(route.meta.title || path),
        closable: path !== '/dashboard',
      });
    }
    openKeys.value = resolveOpenKeys(path);
  },
  { immediate: true },
);

function onMenuClick(info: { key: string }) {
  mobileNav.value = false;
  router.push(info.key);
}

function onTabChange(key: string) {
  router.push(tabs.find((tab) => tab.key === key)?.href || key);
}

function onTabEdit(targetKey: string | MouseEvent | KeyboardEvent, action: 'add' | 'remove') {
  if (action !== 'remove') {
    return;
  }
  const key = String(targetKey);
  const index = tabs.findIndex((tab) => tab.key === key);
  if (index < 0 || !tabs[index].closable) {
    return;
  }
  const [closed] = tabs.splice(index, 1);
  if (closed) routeCacheVersion[closed.href] = (routeCacheVersion[closed.href] ?? 0) + 1;

  if (route.path === key) {
    const fallback = tabs[index - 1] || tabs[index] || tabs[0];
    router.push(fallback?.href || '/dashboard');
  }
}

function onOpenChange(keys: string[]) {
  openKeys.value = keys;
}

function logout() {
  auth.logout();
  router.replace('/login');
}
</script>

<style scoped>
.layout-root { display: flex; flex-direction: row; min-height: 100dvh; background: var(--hiking-canvas); }
.workspace-navigation { width: 232px; flex: 0 0 232px; height: 100dvh; position: sticky; top: 0; overflow: auto; background: var(--hiking-paper); border-inline-end: 1px solid var(--hiking-line); }
.brand { display: flex; align-items: center; gap: 12px; padding: 23px 21px; color: var(--hiking-ink); }
.brand strong, .brand small { display: block; }
.brand strong { font-size: 21px; letter-spacing: -.06em; line-height: 1.15; }
.brand small { color: var(--hiking-muted); margin-top: 4px; font-size: 11px; }
.brand-mark { display: grid; place-items: center; background: #133d32; color: #e4f7bd; width: 39px; height: 39px; border-radius: 12px; font-size: 23px; }
.workspace-menu { padding: 0 9px; border-inline-end: 0 !important; }
.workspace-main { min-width: 0; background: transparent; }
.header-bar { height: 64px; padding-inline: clamp(14px, 3vw, 36px); line-height: normal; background: var(--hiking-paper); border-bottom: 1px solid var(--hiking-line); display: flex; align-items: center; justify-content: space-between; gap: 8px; }
.header-location, .profile-button { display: flex; align-items: center; gap: 10px; }
.header-location { color: var(--hiking-muted); }
.header-location strong { color: var(--hiking-ink); }
.profile-button .ant-avatar { background: #e4eee7; color: #155943; }
.tabs-wrap { background: var(--hiking-paper); padding: 3px clamp(14px, 3vw, 36px) 0; }
.tabs-wrap :deep(.ant-tabs-nav) { margin-bottom: 0; }
.content-area { min-width: 0; margin: 0 auto; padding: clamp(16px, 3vw, 36px); width: 100%; max-width: 1660px; }
.nav-toggle { display: none; }
@media (max-width: 991px) {
  .workspace-navigation { display: none; }
  .nav-toggle { display: inline-flex; align-items: center; justify-content: center; width: 42px; height: 42px; }
}
@media (max-width: 480px) {
  .profile-button > span:not(.ant-avatar):not(.anticon), .header-location > span { display: none; }
}
</style>

<style scoped>
.workspace-menu :deep(.ant-menu-item.ant-menu-item-selected) {
  background:#dcece7;
  color:#104d40;
  font-weight:600;
}
</style>
