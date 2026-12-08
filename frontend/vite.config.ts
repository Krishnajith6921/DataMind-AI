import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

// The dev server forwards every /api request to the FastAPI service,
// so the browser only ever talks to one address (no CORS needed).
export default defineConfig({
  plugins: [react()],
  server: {
    host: '127.0.0.1',   // IPv4 explicitly: on Windows "localhost" can mean IPv6 (::1) only
    port: 5173,
    proxy: { '/api': 'http://127.0.0.1:8000' },
  },
})
