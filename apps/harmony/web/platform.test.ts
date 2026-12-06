import { describe, expect, it, vi } from "vitest";
import { createHarmonyBack, harmonyPlatform } from "./platform";
import type { CameraPermission } from "@/mobile/platform";

function mockBridge() {
  return {
    cameraPermission: vi.fn(async (): Promise<CameraPermission> => "prompt"),
    requestCamera: vi.fn(async (): Promise<CameraPermission> => "granted"),
    scan: vi.fn(async () => "duskbot://pair#example"),
    readSecret: vi.fn(async () => JSON.stringify("value")),
    writeSecret: vi.fn(async () => {}),
    removeSecret: vi.fn(async () => {}),
    openExternal: vi.fn(async () => {}),
  };
}

describe("HarmonyOS mobile platform", () => {
  it("routes QR scan and permission to the native bridge", async () => {
    const bridge = mockBridge();
    const camera = harmonyPlatform(bridge).camera!;
    expect(await camera.permission()).toBe("prompt");
    expect(await camera.request()).toBe("granted");
    const onCode = vi.fn();
    const session = await camera.start({ onCode });
    expect(session.fullScreen).toBe(true);
    expect(onCode).toHaveBeenCalledWith("duskbot://pair#example");
  });

  it("does not deliver a late scan result after leaving the scanner", async () => {
    const bridge = mockBridge();
    let resolve = (_: string) => {};
    bridge.scan.mockImplementation(() => new Promise((r) => { resolve = r; }));
    const onCode = vi.fn();
    const live = await harmonyPlatform(bridge).camera!.start({ onCode });
    await live.stop();
    resolve("late");
    await Promise.resolve();
    expect(onCode).not.toHaveBeenCalled();
  });

  it("keeps secrets in the native bridge rather than browser storage", async () => {
    const bridge = mockBridge();
    const { secrets } = harmonyPlatform(bridge);
    await secrets.set("token.demo", "value");
    expect(bridge.writeSecret).toHaveBeenCalledWith("token.demo", "value");
    expect(await secrets.get("token.demo")).toBe("value");
    bridge.readSecret.mockResolvedValue("null");
    expect(await secrets.get("token.demo")).toBeNull();
    await secrets.remove("token.demo");
    expect(bridge.removeSecret).toHaveBeenCalledWith("token.demo");
  });
});

describe("HarmonyOS system back", () => {
  it("handles the top layer first and consumes only one step", () => {
    const back = createHarmonyBack();
    const root = vi.fn(() => true);
    const sheet = vi.fn(() => true);
    const removeRoot = back.add(root);
    const removeSheet = back.add(sheet);
    expect(back.dispatch()).toBe(true);
    expect(sheet).toHaveBeenCalledOnce();
    expect(root).not.toHaveBeenCalled();
    removeSheet();
    expect(back.dispatch()).toBe(true);
    expect(root).toHaveBeenCalledOnce();
    removeRoot();
    expect(back.dispatch()).toBe(false);
  });

  it("skips an unhandled layer and allows default at the root", () => {
    const back = createHarmonyBack();
    const handler = vi.fn(() => false);
    back.add(handler);
    expect(back.dispatch()).toBe(false);
    expect(handler).toHaveBeenCalledOnce();
  });
});