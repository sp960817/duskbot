import { abilityAccessCtrl, bundleManager, common, Permissions } from '@kit.AbilityKit';
import { asset } from '@kit.AssetStoreKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { rcp } from '@kit.RemoteCommunicationKit';

const HOME = 'https://localhost';
const CAMERA: Permissions = 'ohos.permission.CAMERA';
const MIME: Record<string, string> = {
  'html': 'text/html', 'js': 'text/javascript', 'css': 'text/css', 'svg': 'image/svg+xml',
  'png': 'image/png', 'jpeg': 'image/jpeg', 'jpg': 'image/jpeg', 'webp': 'image/webp', 'ico': 'image/x-icon',
  'woff2': 'font/woff2', 'woff': 'font/woff', 'ttf': 'font/ttf', 'wasm': 'application/wasm',
  'json': 'application/json', 'txt': 'text/plain', 'mp3': 'audio/mpeg', 'wav': 'audio/wav', 'mp4': 'video/mp4'
};

interface WorkspaceRequest {
  authorization: string;
  method: string;
  body?: string;
  contentType?: string;
}
class NativeBridge {
  private context?: common.UIAbilityContext;
  private scanning: boolean = false;
  private validatedOrigins: Map<string, string> = new Map();
  private streams: Map<number, rcp.Session> = new Map();
  private event?: (id: number, type: string, payload: string) => void;
  private deliver?: (id: number, ok: boolean, payload: string) => void;
  attach(context: common.UIAbilityContext, deliver: (id: number, ok: boolean, payload: string) => void): void { this.context = context; this.deliver = deliver; }
  setEventSink(event: (id: number, type: string, payload: string) => void): void { this.event = event; }
  detach(): void {
    this.context = undefined;
    this.deliver = undefined;
    this.event = undefined;
    this.validatedOrigins.clear();
    this.streams.forEach((session: rcp.Session) => session.cancel());
  }

  diagnostic(phase: string, kind: string, detail: string): boolean {
    if (/^[a-zA-Z0-9-]{1,20}$/.test(phase) && /^[a-zA-Z0-9-]{1,20}$/.test(kind) && /^[a-zA-Z0-9-]{1,20}$/.test(detail)) {
      hilog.info(0x0000, 'DuskHarmony', 'Pair check %{public}s %{public}s %{public}s', phase, kind, detail);
    }
    return true;
  }

  request(id: number, method: string, key: string, value: string): boolean {
    hilog.info(0x0000, 'DuskHarmony', 'Bridge method %{public}s', method);
    if (!Number.isSafeInteger(id) || id < 1 || key.length > 2048 || value.length > 16000) return false;
    if (method === 'startEvents') {
      this.openEvents(id, key, value);
      return true;
    }
    if (method === 'stopEvents') {
      this.streams.get(id)?.cancel();
      return true;
    }
    this.dispatch(method, key, value).then(
      (answer: string) => { this.deliver?.(id, true, answer); },
      (err: BusinessError) => {
        const code = err.code ?? 0;
        if (method === 'scan' && code === 1000500002) {
          this.deliver?.(id, true, '');
          return;
        }
        hilog.warn(0x0000, 'DuskHarmony', 'Bridge %{public}s failed, code %{public}d', method, code);
        this.deliver?.(id, false, 'HarmonyOS request failed (' + code + ')');
      });
    return true;
  }

  private async dispatch(method: string, key: string, value: string): Promise<string> {
    switch (method) {
      case 'cameraPermission':
        return this.cameraPermission();
      case 'requestCamera':
        return this.requestCamera();
      case 'scan':
        hilog.info(0x0000, 'DuskHarmony', 'Opening native QR scanner');
        return this.scan();
      case 'workspaceFetch':
        return this.workspaceFetch(key, value);
      case 'getSession':
        return this.getSession(key, value);
      case 'pairPost':
        return this.postPairing(key, value);
      case 'readSecret':
        return this.readSecret(key);
      case 'writeSecret':
        await this.writeSecret(key, value);
        return '';
      case 'removeSecret':
        await this.removeSecret(key);
        return '';
      case 'openExternal':
        await this.openExternal(key);
        return '';
      default:
        throw new Error('Unknown native request');
    }
  }
  // Only DuskBot's two pairing endpoints use the OS HTTPS client, like the Android native transport.
  // Do not forward cookies, credentials, userinfo, query strings or arbitrary paths; never follow a redirect.
  private async postPairing(endpoint: string, body: string): Promise<string> {
    if (!/^https:\/\/(?:[a-zA-Z0-9.-]+|\[[a-fA-F0-9:]+\])(?::[0-9]{1,5})?\/api\/(?:mobile\/redeem|pair)$/.test(endpoint)) {
      throw new Error('Not a secure DuskBot pairing address');
    }
    const session = rcp.createSession({ requestConfiguration: {
      transfer: { autoRedirect: false, timeout: { connectMs: 5000, transferMs: 8000 } }
    } });
    try {
      const request = new rcp.Request(endpoint, 'POST', { 'Content-Type': 'application/json', 'Accept': 'application/json' }, body);
      const response = await session.fetch(request);
      if (response.statusCode < 200 || (response.statusCode >= 300 && response.statusCode < 400)) {
        throw new Error('Unexpected DuskBot pairing response');
      }
      const responseBody = response.toString() ?? '';
      if (responseBody.length > 65536) throw new Error('DuskBot pairing response too large');
      return JSON.stringify({ status: response.statusCode, body: responseBody });
    } finally {
      session.close();
    }
  }

  private async getSession(endpoint: string, auth: string): Promise<string> {
    if (!/^https:\/\/(?:[a-zA-Z0-9.-]+|\[[a-fA-F0-9:]+\])(?::[0-9]{1,5})?\/api\/(?:auth\/session|health|state)$/.test(endpoint) ||
        !/^Bearer [A-Za-z0-9._~-]{16,1024}$/.test(auth)) throw new Error('Invalid DuskBot session request');
    const session = rcp.createSession({ requestConfiguration: {
      transfer: { autoRedirect: false, timeout: { connectMs: 4000, transferMs: 8000 } }
    } });
    try {
      const request = new rcp.Request(endpoint, 'GET', { 'Authorization': auth, 'Accept': 'application/json' });
      const response = await session.fetch(request);
      if (response.statusCode >= 300 && response.statusCode < 400) throw new Error('Unexpected redirect');
      if (response.statusCode === 200 && endpoint.endsWith('/api/auth/session')) {
        this.validatedOrigins.set(this.workspaceOrigin(endpoint), auth);
      }
      const body = response.toString() ?? '';
      if (body.length > 1000000) throw new Error('DuskBot session response too large');
      return JSON.stringify({ status: response.statusCode, body });
    } finally {
      session.close();
    }
  }

  private workspaceOrigin(endpoint: string): string {
    const chunks = /^(https:\/\/(?:[a-zA-Z0-9.-]+|\[[a-fA-F0-9:]+\])(?::[0-9]{1,5})?)\/api\/[a-zA-Z0-9_\/-]+(?:\?[^#\r\n]*)?$/.exec(endpoint);
    if (!chunks || endpoint.includes('\\')) throw new Error('Invalid DuskBot HTTPS address');
    return chunks[1];
  }

  private checkWorkspace(endpoint: string, auth: string): void {
    if (!/^Bearer [A-Za-z0-9._~-]{16,1024}$/.test(auth) || this.validatedOrigins.get(this.workspaceOrigin(endpoint)) !== auth) {
      throw new Error('DuskBot session has not been validated for this workspace');
    }
  }

  private async workspaceFetch(endpoint: string, payload: string): Promise<string> {
    const q = JSON.parse(payload) as WorkspaceRequest;
    this.checkWorkspace(endpoint, q.authorization);
    if (!['GET','HEAD','POST','PUT','PATCH','DELETE'].includes(q.method)) throw new Error('Unsupported API method');
    const headers: rcp.RequestHeaders = { 'Authorization': q.authorization, 'Accept': 'application/json' };
    if (q.contentType === 'application/json') headers['Content-Type'] = q.contentType;
    const session = rcp.createSession({ requestConfiguration: {
      transfer: { autoRedirect: false, timeout: { connectMs: 5000, transferMs: 12000 } }
    } });
    try {
      const response = await session.fetch(new rcp.Request(endpoint, q.method as rcp.HttpMethod, headers, q.body));
      if (response.statusCode < 200 || (response.statusCode >= 300 && response.statusCode < 400)) {
        throw new Error('Unexpected workspace response');
      }
      const body = response.toString() ?? '';
      if (body.length > 2000000) throw new Error('DuskBot response too large');
      return JSON.stringify({ status: response.statusCode, body });
    } finally {
      session.close();
    }
  }

  private openEvents(id: number, endpoint: string, auth: string): void {
    try {
      this.checkWorkspace(endpoint, auth);
      if (!/\/api\/events(?:\?|$)/.test(endpoint) || this.streams.size >= 4 || this.streams.has(id)) throw new Error('Invalid event stream');
      const events: rcp.HttpEventsHandler = {
        onStatusCodeReceive: (status: number) => {
          if (status >= 200) this.event?.(id, 'status', String(status));
        }
      };
      const session = rcp.createSession({ requestConfiguration: {
        tracing: { httpEventsHandler: events },
        transfer: { autoRedirect: false, timeout: { connectMs: 5000, transferMs: 3600000 } }
      } });
      this.streams.set(id, session);
      const request = new rcp.Request(endpoint, 'GET', { 'Authorization': auth, 'Accept': 'text/event-stream', 'Cache-Control': 'no-cache' });
      const encode = new util.Base64Helper();
      request.destination = (chunk: ArrayBuffer): void => {
        if (this.streams.has(id)) this.event?.(id, 'data', encode.encodeToStringSync(new Uint8Array(chunk)));
      };
      session.fetch(request).then(() => {
        this.event?.(id, 'end', '');
      }).catch((err: BusinessError) => {
        this.event?.(id, 'error', 'DuskBot event connection ended (' + (err.code ?? 0) + ')');
      }).finally(() => {
        this.streams.delete(id);
        session.close();
      });
    } catch (_) {
      this.event?.(id, 'error', 'Could not start DuskBot events');
    }
  }
  async cameraPermission(): Promise<string> {
    const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
    return abilityAccessCtrl.createAtManager().checkAccessTokenSync(info.appInfo.accessTokenId, CAMERA) ===
      abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED ? 'granted' : 'prompt';
  }

  async requestCamera(): Promise<string> {
    if (!this.context) { hilog.warn(0x0000, 'DuskHarmony', 'No UIAbilityContext'); return 'denied'; }
    const result = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(this.context, [CAMERA]);
    hilog.info(0x0000, 'DuskHarmony', 'Camera permission result %{public}d', result.authResults[0]);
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
  private backPending: boolean = false;

  aboutToAppear(): void {
    this.bridge.attach(this.getUIContext().getHostContext() as common.UIAbilityContext,
      (id: number, ok: boolean, payload: string) => { this.deliver(id, ok, payload); });
    this.bridge.setEventSink((id: number, type: string, payload: string) => {
      this.callPage('window.__duskHarmonyStream?.(' + id + ',' + JSON.stringify(type) + ',' + JSON.stringify(payload) + ')');
    });
  }

  private deliver(id: number, ok: boolean, payload: string): void {
    this.callPage('window.__duskHarmonyResolve?.(' + id + ',' + ok + ',' + JSON.stringify(payload) + ')');
  }

  private callPage(script: string): void {
    try {
      const url = this.controller.getUrl();
      if (!(url === HOME + '/index.html' || url.startsWith(HOME + '/index.html#') ||
          url.startsWith(HOME + '/index.html?'))) return;
      this.controller.runJavaScript(script)
        .catch(() => {});
    } catch (_) {}
  }
  aboutToDisappear(): void {
    this.bridge.detach();
    try { this.controller.deleteJavaScriptRegister('DuskHarmonyNative'); } catch (_) {}
  }

  onBackPress(): boolean {
    if (this.backPending) return true;
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.backPending = true;
    try {
      const url = this.controller.getUrl();
      if (!(url === HOME + '/index.html' || url.startsWith(HOME + '/index.html#') ||
          url.startsWith(HOME + '/index.html?'))) {
        this.backPending = false;
        return false;
      }
      this.controller.runJavaScript('window.__duskHarmonyBack?.()').then((result: string) => {
        hilog.info(0x0000, 'DuskHarmony', 'System back handled: %{public}s', result === 'true' ? 'yes' : 'no');
        if (result === 'false') return ctx.moveAbilityToBackground();
        return Promise.resolve();
      }).catch(() => {}).finally(() => { this.backPending = false; });
      return true;
    } catch (_) {
      this.backPending = false;
      return false;
    }
  }
  private response(url: string): WebResourceResponse {
    if (!url.startsWith(HOME + '/')) return null!;
    const response = new WebResourceResponse();
    const path = url.substring(HOME.length + 1).split(/[?#]/)[0] || 'index.html';
    const safe = path.split('/').every((part: string): boolean =>
      part !== '.' && part !== '..' && /^[0-9A-Za-z_.-]+$/.test(part));
    if (safe && (path === 'index.html' || path === 'ark-bridge.js' || (path.startsWith('assets/') || path.startsWith('licenses/')))) {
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
          this.controller.registerJavaScriptProxy(this.bridge, 'DuskHarmonyNative', ['request', 'diagnostic'], [],
            '{"javascriptProxyPermission":{"urlPermissionList":[{"scheme":"https","host":"localhost","port":"","path":""}]}}');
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
