import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { asset } from '@kit.AssetStoreKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { webview } from '@kit.ArkWeb';

const HOME = 'https://localhost';
const CAMERA: Permissions = 'ohos.permission.CAMERA';
const MIME: Record<string, string> = {
  'html': 'text/html', 'js': 'text/javascript', 'css': 'text/css', 'svg': 'image/svg+xml',
  'png': 'image/png', 'jpeg': 'image/jpeg', 'jpg': 'image/jpeg', 'webp': 'image/webp', 'ico': 'image/x-icon',
  'woff2': 'font/woff2', 'woff': 'font/woff', 'ttf': 'font/ttf', 'wasm': 'application/wasm',
  'json': 'application/json', 'txt': 'text/plain', 'mp3': 'audio/mpeg', 'wav': 'audio/wav', 'mp4': 'video/mp4'
};

class NativeBridge {
  private context?: common.UIAbilityContext;
  private scanning: boolean = false;
  attach(context: common.UIAbilityContext): void { this.context = context; }
  detach(): void { this.context = undefined; }

  async cameraPermission(): Promise<string> {
    const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
    return abilityAccessCtrl.createAtManager().checkAccessTokenSync(info.appInfo.accessTokenId, CAMERA) ===
      abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED ? 'granted' : 'prompt';
  }

  async requestCamera(): Promise<string> {
    if (!this.context) return 'denied';
    const result = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(this.context, [CAMERA]);
    return result.authResults[0] === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED ? 'granted' : 'denied';
  }

  async scan(): Promise<string> {
    if (!this.context || this.scanning) return '';
    this.scanning = true;
    try {
      const options: scanBarcode.ScanOptions = {
        scanTypes: [scanCore.ScanType.QR_CODE], enableMultiMode: false, enableAlbum: false
      };
      const result = await scanBarcode.startScanForResult(this.context, options);
      return result.originalValue ?? '';
    } finally {
      this.scanning = false;
    }
  }

  private alias(key: string): asset.AssetMap {
    const bytes = new util.TextEncoder().encodeInto('dusk.harmony.' + key);
    if (bytes.length > 256 || key.length === 0) throw new Error('Invalid secret key');
    const map: asset.AssetMap = new Map();
    map.set(asset.Tag.ALIAS, bytes);
    return map;
  }

  async readSecret(key: string): Promise<string> {
    const map = this.alias(key);
    map.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    try {
      const items = await asset.query(map);
      const value = items[0]?.get(asset.Tag.SECRET) as Uint8Array | undefined;
      return value ? JSON.stringify(new util.TextDecoder('utf-8').decodeToString(value)) : 'null';
    } catch (err) {
      if ((err as BusinessError).code === 24000002) return 'null';
      throw new Error("HarmonyOS asset operation failed: " + (err as BusinessError).code);
    }
  }

  async writeSecret(key: string, value: string): Promise<void> {
    const map = this.alias(key);
    map.set(asset.Tag.SECRET, new util.TextEncoder().encodeInto(value));
    map.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE);
    await asset.add(map);
  }

  async removeSecret(key: string): Promise<void> {
    try {
      await asset.remove(this.alias(key));
    } catch (err) {
      if ((err as BusinessError).code !== 24000002) throw new Error("HarmonyOS asset operation failed: " + (err as BusinessError).code);
    }
  }

  async openExternal(url: string): Promise<void> {
    if (!this.context || !/^https?:\/\//i.test(url)) return;
    await this.context.startAbility({ action: 'ohos.want.action.viewData', uri: url });
  }
}

@Entry
@Component
struct Index {
  private controller: webview.WebviewController = new webview.WebviewController();
  private bridge: NativeBridge = new NativeBridge();

  aboutToAppear(): void { this.bridge.attach(this.getUIContext().getHostContext() as common.UIAbilityContext); }
  aboutToDisappear(): void {
    this.bridge.detach();
    try { this.controller.deleteJavaScriptRegister('DuskHarmony'); } catch (_) {}
  }

  private response(url: string): WebResourceResponse {
    if (!url.startsWith(HOME + '/')) return null!;
    const response = new WebResourceResponse();
    const path = url.substring(HOME.length + 1).split(/[?#]/)[0] || 'index.html';
    const safe = path.split('/').every((part: string): boolean =>
      part !== '.' && part !== '..' && /^[0-9A-Za-z_.-]+$/.test(part));
    if (safe && (path === 'index.html' || (path.startsWith('assets/') || path.startsWith('licenses/')))) {
      const type = MIME[path.split('.').pop() || ''];
      response.setResponseEncoding('utf-8');
      response.setResponseMimeType(type || 'application/octet-stream');
      response.setResponseHeader([
        { headerKey: 'X-Content-Type-Options', headerValue: 'nosniff' },
        { headerKey: 'Content-Security-Policy', headerValue: "frame-ancestors 'none'; object-src 'none'; base-uri 'none'" }
      ]);
      response.setResponseData($rawfile('mobile/' + path));
      response.setResponseCode(200);
      response.setReasonMessage('OK');
    } else {
      response.setResponseData('Not found');
      response.setResponseMimeType('text/plain');
      response.setResponseCode(404);
      response.setReasonMessage('Not Found');
    }
    return response;
  }

  build() {
    Column() {
      Web({ src: HOME + '/index.html', controller: this.controller })
        .width('100%')
        .height('100%')
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .fileAccess(false)
        .mixedMode(MixedMode.None)
        .onControllerAttached(() => {
          this.controller.registerJavaScriptProxy(this.bridge, 'DuskHarmony', [], [
            'cameraPermission', 'requestCamera', 'scan', 'readSecret', 'writeSecret', 'removeSecret', 'openExternal'
          ], '{"javascriptProxyPermission":{"urlPermissionList":[{"scheme":"https","host":"localhost","port":"443","path":"index.html"}]}}');
        })
        .onInterceptRequest((event) => event ? this.response(event.request.getRequestUrl()) : null!)
        .onLoadIntercept((event) => {
          if (!event) return true;
          const url = event.data.getRequestUrl();
          return url !== HOME + '/index.html' && !url.startsWith(HOME + '/index.html#') &&
            !url.startsWith(HOME + '/index.html?');
        })
    }
    .width('100%')
    .height('100%')
  }
}
