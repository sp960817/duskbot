import { fileURLToPath } from "node:url";
import { defineConfig } from "vite";
import mobile from "../mobile/vite.config";

const here = (path: string) => fileURLToPath(new URL(path, import.meta.url));

export default defineConfig({
  ...mobile,
  root: here("."),
  build: {
    ...mobile.build,
    outDir: here("entry/src/main/resources/rawfile/mobile"),
    rollupOptions: {
      ...mobile.build?.rollupOptions,
      input: { index: here("index.html") },
    },
  },
});
