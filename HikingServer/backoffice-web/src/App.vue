<template>
  <a-config-provider :theme="theme" :locale="zhCN">
    <router-view />
  </a-config-provider>
</template>

<script setup lang="ts">
import zhCN from 'ant-design-vue/es/locale/zh_CN';
const theme = {
  token: {
    colorPrimary: '#16694f', colorLink: '#176149', colorText: '#1d3029',
    colorBgLayout: '#f5f7f3', borderRadius: 9, controlHeight: 38,
    fontFamily: 'Inter, system-ui, PingFang SC, Microsoft YaHei, sans-serif',
  },
  components: {
    Menu: { itemBorderRadius: 8, itemSelectedBg: '#e3efe7', itemSelectedColor: '#155943', itemHeight: 42 },
    Table: { headerBg: '#f5f7f4' },
  },
};
</script>
