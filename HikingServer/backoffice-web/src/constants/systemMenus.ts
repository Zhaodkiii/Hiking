export const systemMenus = [
  { code: 'menu:dashboard', name: '仪表盘', path: '/dashboard', children: [] },
  {
    code: 'menu:tasks',
    name: '异步任务',
    path: '/tasks',
    children: [
      { code: 'menu:tasks:dashboard', name: '异步任务看板', path: '/tasks', children: [] },
      { code: 'menu:tasks:manager', name: '异步任务管理', path: '/tasks/manager', children: [] },
    ],
  },
  {
    code: 'menu:users',
    name: '用户管理',
    path: '/users',
    children: [
      { code: 'menu:users:list', name: '用户管理', path: '/users', children: [] },
      { code: 'menu:users:devices', name: '设备管理', path: '/users/devices', children: [] },
      { code: 'menu:users:deactivations', name: '注销管理', path: '/users/deactivations', children: [] },
      { code: 'menu:users:blacklist', name: '黑名单管理', path: '/users/blacklist', children: [] },
    ],
  },
  {
    code: 'menu:notifications',
    name: '通知中心',
    path: '/notifications',
    children: [
      { code: 'menu:notifications:probes', name: '沙盒探测', path: '/notifications/probes', children: [] },
      { code: 'menu:notifications:trace', name: '投递链路', path: '/notifications/trace', children: [] },
      { code: 'menu:notifications:gates', name: '渠道开关', path: '/notifications/gates', children: [] },
      { code: 'menu:notifications:scenes', name: '场景目录', path: '/notifications/scenes', children: [] },
      { code: 'menu:notifications:reviews', name: '审批与发布', path: '/notifications/reviews', children: [] },
      { code: 'menu:notifications:audit', name: '审计与导出', path: '/notifications/audit', children: [] },
      { code: 'menu:notifications:overview', name: '总览', path: '/notifications/overview', children: [] },
      { code: 'menu:notifications:users', name: '通知用户列表', path: '/notifications/users', children: [] },
      { code: 'menu:notifications:templates', name: '通知模板', path: '/notifications/templates', children: [] },
      { code: 'menu:notifications:campaigns', name: '发送活动', path: '/notifications/campaigns', children: [] },
      {
        code: 'menu:notifications:records',
        name: '发送记录',
        path: '/notifications/records',
        children: [
          { code: 'menu:notifications:records:all', name: '全渠道记录', path: '/notifications/records/all', children: [] },
          { code: 'menu:notifications:records:apns', name: 'APNs 发送记录', path: '/notifications/apns', children: [] },
          { code: 'menu:notifications:records:sms', name: '短信发送记录', path: '/notifications/sms', children: [] },
          { code: 'menu:notifications:records:email', name: '邮箱发送记录', path: '/notifications/email', children: [] },
        ],
      },
      { code: 'menu:notifications:suppressions', name: '异常与抑制', path: '/notifications/suppressions', children: [] },
      { code: 'menu:notifications:analytics', name: '统计分析', path: '/notifications/analytics', children: [] },
      { code: 'menu:notifications:channel_settings', name: '渠道设置', path: '/notifications/channel-settings', children: [] },
    ],
  },
  { code: 'menu:rbac', name: '权限管理', path: '/rbac', children: [] },
  {
    code: 'menu:audit',
    name: '审计日志',
    path: '/audit',
    children: [
      { code: 'menu:audit:operator', name: '操作员日志', path: '/audit/admin', children: [] },
      { code: 'menu:audit:system', name: '系统日志', path: '/audit/system', children: [] },
    ],
  },
];
