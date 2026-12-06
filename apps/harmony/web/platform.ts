import { t } from "@/lib/i18n";
import { webPlatform, type CameraPermission, type MobilePlatform } from "@/mobile/platform";

interface HarmonyBridge {
  cameraPermission(): Promise<CameraPermission>;
  requestCamera(): Promise<CameraPermission>;
  scan(): Promise<string>;
  readSecret(key: string): Promise<string>;
  writeSecret(key: string, value: string): Promise<void>;
  removeSecret(key: string): Promise<void>;
  openExternal(url: string): Promise<void>;
}

export function createHarmonyBack() {
  const handlers: Array<() => boolean> = [];
  return {
    add(handler: () => boolean) {
      handlers.push(handler);
      return () => {
        const index = handlers.lastIndexOf(handler);
        if (index !== -1) handlers.splice(index, 1);
      };
    },
    dispatch() {
      for (const handler of [...handlers].reverse()) {
        if (handler()) return true;
      }
      return false;
    },
  };
}

function clickVisibleBackControl(): boolean {
  const labels = new Set([t("mobile.sheet.back"), t("common.back"), t("connectApps.back"), "Back", "返回"]);
  const controls = document.querySelectorAll<HTMLButtonElement>(
    "button.mobile-press[aria-label], button[data-panel-back], button[data-connect-ai-back], button.ca-icon-button[aria-label], button[data-computer-exit]",
  );
  for (const button of [...controls].reverse()) {
    if (button.disabled || button.closest('[inert], [aria-hidden="true"]')) continue;
    if (!button.matches("[data-panel-back], [data-connect-ai-back], [data-computer-exit]") &&
      !labels.has(button.getAttribute("aria-label") ?? "")) continue;
    const rect = button.getBoundingClientRect();
    if (!rect.width || !rect.height) continue;
    const visible = document.elementFromPoint(rect.left + rect.width / 2, rect.top + rect.height / 2);
    if (!visible || !button.contains(visible)) continue;
    button.click();
    return true;
  }
  return false;
}

export function harmonyPlatform(bridge = (window as Window & { DuskHarmony?: HarmonyBridge }).DuskHarmony): MobilePlatform {
  if (!bridge) throw new Error("HarmonyOS bridge is not available.");
  const base = webPlatform();
  const back = createHarmonyBack();
  if (typeof window !== "undefined") {
    (window as Window & { __duskHarmonyBack?: () => boolean }).__duskHarmonyBack = () => back.dispatch() || clickVisibleBackControl();
  }
  return {
    ...base,
    native: true,
    onBack: back.add,
    haptic() {},
    deviceName: () => "HarmonyOS",
    secrets: {
      async get(key) { return JSON.parse(await bridge.readSecret(key)) as string | null; },
      async set(key, value) { await bridge.writeSecret(key, value); },
      async remove(key) { await bridge.removeSecret(key); },
    },
    camera: {
      permission: () => bridge.cameraPermission(),
      request: () => bridge.requestCamera(),
      async start({ onCode, onAction }) {
        let stopped = false;
        void bridge.scan().then(
          (text) => { if (!stopped) { if (text) onCode(text); else onAction?.("close"); } },
          () => { if (!stopped) onAction?.("close"); },
        );
        return { fullScreen: true, stop: async () => { stopped = true; } };
      },
    },
    async openExternal(url) { await bridge.openExternal(url); },
  };
}
