# DuskBot for HarmonyOS (API 26.0.0)

Unofficial, noncommercial port targeting HarmonyOS. Base: DuskBot v0.2.43 release
merge `4070f7aaa9749a9ee8aafe12abec7d765c16145e`. It includes the upstream
fix for issue #511. This is a separate phone client: the DuskBot server is
unchanged. It requires neither Android nor 卓易通.

The Stage-model launcher, camera QR experience (Scan Kit), and secrets
(Asset Store Kit) use HarmonyOS APIs. The DuskBot mobile UI is bundled
locally and rendered by ArkWeb, not fetched from a remote site. It is not
a whole-screen ArkUI rewrite. The local origin is HTTPS and is intercepted
by the app; no listening port or local server is opened. External top-level
navigation is kept out of that Web instance. This port intentionally leaves
mixed content disabled: begin with a trusted HTTPS server address or a DuskBot
pairing code that offers the encrypted relay. Plain HTTP LAN access, HarmonyOS
push, OS link callbacks for account sign-in, and platform-specific voice and
file features are not promised in this preview.

## Build and install

1. In the DuskBot repo root, use the Node version declared in the root
   `package.json` and run `pnpm install --frozen-lockfile`.
2. Run `apps/harmony/build-web.sh` from any directory. The outputs are
   written into the HAP module's raw resources.
3. Open `apps/harmony` as a project in DevEco Studio with the HarmonyOS
   **26.0.0** SDK. Or use the official 26.0.0 Command Line Tools to build:
   `cd apps/harmony && ohpm install --all && hvigorw --mode module -p product=default -p module=entry@default -p buildMode=debug assembleHap --no-daemon`.
   An unsigned build can verify packaging, but is not a phone installer.
4. Enable developer mode and USB debugging on a HarmonyOS API 26 device.
   Connect it to DevEco Studio and enable automatic signing in Project
   Structure → Signing Configs using your own Huawei Developer account.
   Run the project on the phone, or install the signed HAP with `hdc install`.
   Do not commit material from the generated signing configuration.

## Device smoke test

On a clean install, scan a fresh code from the desktop or NAS, send a message,
reload the app and verify it reconnects without a new code. Test cancellation
and camera denial, the manual pairing-code path, and operation over relay and
trusted HTTPS separately. Installing the HAP does not replace the Android APK,
and each app maintains its own pairing. No physical Huawei device is assumed
available when compiling the port.

Required Notice: Copyright 2026 dusk bot. Commercial use requires a separate license: https://dusk.bot/license

See the repo's LICENSE and the packaged `licenses/` directory for terms and
third-party notices.
