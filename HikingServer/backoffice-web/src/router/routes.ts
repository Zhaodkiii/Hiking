import type { RouteRecordRaw } from 'vue-router';

export const constantRoutes: RouteRecordRaw[] = [
  {
    path: '/login',
    name: 'Login',
    component: () => import('../views/LoginView.vue'),
    meta: { public: true },
  },
  {
    path: '/',
    component: () => import('../layouts/AdminLayout.vue'),
    children: [
      { path: '', redirect: '/dashboard' },
      { path: '/map-chat', name: 'MapChat', component: () => import('../views/MapChatView.vue'), meta: { title: '即时通讯' } },
      { path: '/dashboard', name: 'Dashboard', component: () => import('../views/DashboardView.vue'), meta: { title: '仪表盘', keepAlive: true } },
      { path: '/tasks', name: 'Tasks', component: () => import('../views/TasksDashboardView.vue'), meta: { title: '异步任务看板' } },
      { path: '/tasks/manager', name: 'TasksManager', component: () => import('../views/TasksManagerView.vue'), meta: { title: '异步任务管理' } },
      { path: '/users', name: 'Users', component: () => import('../views/UsersView.vue'), meta: { title: '用户管理' } },
      { path: '/users/devices', name: 'Devices', component: () => import('../views/DevicesView.vue'), meta: { title: '设备管理' } },
      { path: '/users/deactivations', name: 'Deactivations', component: () => import('../views/DeactivationsView.vue'), meta: { title: '注销管理' } },
      { path: '/users/blacklist', name: 'Blacklist', component: () => import('../views/BlacklistView.vue'), meta: { title: '黑名单管理' } },
      { path: '/notifications/overview', name: 'NotificationOverview', component: () => import('../views/NotificationOverviewView.vue'), meta: { title: '通知中心总览' } },
      { path: '/notifications/users', name: 'NotificationUsers', component: () => import('../views/NotificationUsersView.vue'), meta: { title: '通知用户列表' } },
      { path: '/notifications/templates', name: 'NotificationTemplates', component: () => import('../views/NotificationTemplatesView.vue'), meta: { title: '通知模板' } },
      { path: '/notifications/campaigns', name: 'NotificationCampaigns', component: () => import('../views/NotificationCampaignsView.vue'), meta: { title: '发送活动' } },
      { path: '/notifications/records/all', name: 'NotificationAllRecords', component: () => import('../views/NotificationAllRecordsView.vue'), meta: { title: '全渠道记录', channel: 'all' } },
      { path: '/notifications/apns', name: 'NotificationAPNs', component: () => import('../views/NotificationAPNsView.vue'), meta: { title: 'APNs发送记录', channel: 'apns' } },
      { path: '/notifications/sms', name: 'NotificationSMS', component: () => import('../views/NotificationSMSView.vue'), meta: { title: '短信发送记录', channel: 'sms' } },
      { path: '/notifications/email', name: 'NotificationEmail', component: () => import('../views/NotificationEmailView.vue'), meta: { title: '邮箱发送记录', channel: 'email' } },
      { path: '/notifications/suppressions', name: 'NotificationSuppressions', component: () => import('../views/NotificationSuppressionsView.vue'), meta: { title: '异常与抑制' } },
      { path: '/notifications/analytics', name: 'NotificationAnalytics', component: () => import('../views/NotificationAnalyticsView.vue'), meta: { title: '统计分析' } },
      { path: '/notifications/channel-settings', name: 'NotificationChannelSettings', component: () => import('../views/NotificationChannelSettingsView.vue'), meta: { title: '渠道设置' } },
      { path: '/rbac', name: 'RBAC', component: () => import('../views/RBACView.vue'), meta: { title: '权限管理' } },
      {
        path: '/audit',
        component: () => import('../views/AuditView.vue'),
        children: [
          { path: '', redirect: '/audit/admin' },
          { path: 'admin', name: 'OperatorAudit', component: () => import('../views/audit/OperatorAuditView.vue'), meta: { title: '操作员日志', keepAlive: true } },
          { path: 'system', name: 'SystemLog', component: () => import('../views/audit/SystemLogView.vue'), meta: { title: '系统日志', keepAlive: true } },
        ],
      },
    ],
  },
];
