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

export function harmonyPlatform(bridge = (window as Window & { DuskHarmony?: HarmonyBridge }).DuskHarmony): MobilePlatform {
  if (!bridge) throw new Error("HarmonyOS bridge is not available.");
  const base = webPlatform();
  return {
    ...base,
    native: true,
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
