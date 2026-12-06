#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$(dirname "$(dirname "$(realpath "$0")")")")"
export NODE_OPTIONS="${NODE_OPTIONS:---max-old-space-size=6200}"
exec pnpm exec vite build --config apps/harmony/vite.config.ts --target chrome114
