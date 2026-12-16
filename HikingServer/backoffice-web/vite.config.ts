import { defineConfig } from 'vite'
import vue from '@vitejs/plugin-vue'

// https://vite.dev/config/
export default defineConfig({
  plugins: [vue()],
  server: {
    port: Number(process.env.HIKING_ADMIN_PORT || 6018),
    strictPort: true,
    proxy: {
      '/api': { target: process.env.HIKING_ADMIN_API || 'http://127.0.0.1:18286', changeOrigin: true },
    },
  },
})
