import { defineConfig } from "vite";

// Tauri expects a fixed port in development and plain files in dist/ for release builds.
export default defineConfig({
  clearScreen: false,
  publicDir: "public",
  // The symbol catalog and preview sprite come from the repository's Vendor/Symbols.
  server: { port: 1420, strictPort: true, fs: { allow: ["..", "../.."] }, watch: { ignored: ["**/src-tauri/**", "**/core/**"] } },
  build: { target: "es2022", outDir: "dist", emptyOutDir: true, chunkSizeWarningLimit: 3000 },
});
