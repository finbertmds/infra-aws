import { defineConfig } from "vite";

// Same contract as CloudFront: /api, /mcp and /.well-known go to the API.
const api = process.env.API_ORIGIN || "http://localhost:8000";
export default defineConfig({
  server: {
    port: 5173,
    proxy: { "/api": api, "/mcp": api, "/.well-known": api },
  },
  build: { outDir: "dist", assetsDir: "assets", sourcemap: false },
});
