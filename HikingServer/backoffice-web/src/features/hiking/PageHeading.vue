<template>
  <header class="page-heading">
    <div>
      <h1>{{ title }}</h1>
      <p v-if="description">{{ description }}</p>
    </div>
    <div v-if="$slots.actions" class="page-actions"><slot name="actions" /></div>
  </header>
</template>

<script setup lang="ts">
defineProps<{ title: string; description?: string }>();
</script>

<style scoped>
.page-heading { display: flex; flex-wrap: wrap; justify-content: space-between; align-items: flex-end; gap: 14px 24px; margin-bottom: 22px; }
h1 { font-size: clamp(24px, 3vw, 36px); font-weight: 720; letter-spacing: -.04em; line-height: 1.25; margin: 0; }
p { margin: 6px 0 0; color: var(--hiking-muted); line-height: 1.6; }
.page-actions { display: flex; flex-wrap: wrap; gap: 8px; }
</style>
