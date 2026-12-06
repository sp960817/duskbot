(() => {
  const diag = (phase, kind, detail) => {
    try { window.DuskHarmonyNative?.diagnostic(phase, kind, detail); } catch {}
  };
  function classify(value) {
    try {
      const u = new URL(value instanceof Request ? value.url : String(value), location.href);
      if (!/(?:pair|mobile|redeem|relay|health|session|environment)/i.test(u.pathname)) return null;
      const local = /^(?:localhost|127\.|10\.|192\.168\.|172\.(?:1[6-9]|2\d|3[01])\.|100\.)/i.test(u.hostname)
        || u.hostname.endsWith(".local");
      return (u.protocol === "http:" ? "http" : u.protocol === "https:" ? "https" : "other") + (local ? "-local" : "-remote");
    } catch { return null; }
  }
  const originalOnline = Object.getOwnPropertyDescriptor(Object.getPrototypeOf(navigator), "onLine")?.get;
  let nativeOnline = false;
  let nativeOnlineTimer;
  function markReachable() {
    clearTimeout(nativeOnlineTimer);
    nativeOnlineTimer = setTimeout(() => {
      nativeOnline = false;
      if (originalOnline?.call(navigator) === false) window.dispatchEvent(new Event("offline"));
    }, 45000);
    if (!nativeOnline && originalOnline?.call(navigator) === false) {
      nativeOnline = true;
      window.dispatchEvent(new Event("online"));
    } else {
      nativeOnline = true;
    }
  }
  if (originalOnline) {
    try {
      Object.defineProperty(navigator, "onLine", { configurable: true, get: () => nativeOnline || originalOnline.call(navigator) });
    } catch {}
  }
  window.addEventListener("offline", () => { nativeOnline = false; }, { capture: true });
  const trusted = new Map();
  const authProbes = new Map();
  const streams = new Map();
  const originalFetch = window.fetch.bind(window);
  Object.defineProperty(window, "__duskHarmonyStream", {
    value(id, type, payload) {
      streams.get(id)?.(type, payload);
    },
  });

  function eventResponse(url, auth, signal) {
    return new Promise((resolve, reject) => {
      if (signal?.aborted) return reject(signal.reason);
      const id = ++next;
      let controller;
      let opened = false;
      const early = [];
      const timer = setTimeout(() => stop(new Error("DuskBot event headers timed out")), 10000);
      const remove = () => {
        clearTimeout(timer);
        streams.delete(id);
        signal?.removeEventListener("abort", onAbort);
      };
      function stop(error) {
        remove();
        try { window.DuskHarmonyNative?.request(id, "stopEvents", "", ""); } catch {}
        if (!opened) reject(error);
        else if (error) controller.error(error);
      }
      const onAbort = () => stop(signal.reason);
      const bytes = (data) => Uint8Array.from(atob(data), (x) => x.charCodeAt(0));
      streams.set(id, (type, data) => {
        if (type === "status") {
          clearTimeout(timer);
          const status = Number(data);
          diag("workspace", "events", data);
          if (status !== 200) {
            resolve(new Response(null, { status }));
            stop(new Error("DuskBot event status " + status));
            return;
          }
          if (opened) return;
          const stream = new ReadableStream({
            start(c) { controller = c; early.forEach((x) => c.enqueue(bytes(x))); early.length = 0; },
            cancel() { stop(); },
          });
          opened = true;
          resolve(new Response(stream, { headers: { "Content-Type": "text/event-stream" } }));
        } else if (type === "data") {
          if (opened) { controller.enqueue(bytes(data)); markReachable(); }
          else if (early.length < 16) early.push(data);
          else stop(new Error("DuskBot sent events before headers"));
        } else {
          remove();
          if (!opened) reject(new Error(data || "DuskBot event link ended"));
          else if (type === "end") controller.close();
          else controller.error(new Error(data || "DuskBot event link failed"));
        }
      });
      signal?.addEventListener("abort", onAbort, { once: true });
      try {
        if (window.DuskHarmonyNative?.request(id, "startEvents", url, auth) !== true) {
          stop(new Error("DuskBot event bridge rejected the request"));
        }
      } catch (error) { stop(error); }
    });
  }
  window.fetch = async (input, init) => {
    let route = classify(input);
    try {
      const dest = new URL(input instanceof Request ? input.url : String(input), location.href);
      const nativePair = dest?.protocol === "https:" && dest.origin !== location.origin &&
        !dest.username && !dest.password && !dest.search && !dest.hash &&
        (dest.pathname === "/api/mobile/redeem" || dest.pathname === "/api/pair") &&
        init?.method === "POST" && typeof init.body === "string" &&
        new Headers(init.headers).get("Content-Type") === "application/json";
      const requestHeaders = new Headers(init?.headers ?? (input instanceof Request ? input.headers : undefined));
      const auth = requestHeaders.get("Authorization");
      const nativeSession = dest?.protocol === "https:" && dest.origin !== location.origin &&
        !dest.username && !dest.password && !dest.search && !dest.hash &&
        ["/api/auth/session", "/api/health", "/api/state"].includes(dest.pathname) &&
        (init?.method ?? "GET") === "GET" && /^Bearer [A-Za-z0-9._~-]{16,1024}$/.test(auth ?? "");
      if (dest?.pathname === "/api/auth/session") route = "auth-session";
      const signal = init?.signal ?? (input instanceof Request ? input.signal : undefined);
      if (nativeSession && dest.pathname === "/api/auth/session") {
        if (signal?.aborted) throw signal.reason;
        const verify = call("getSession", dest.href, auth).then((result) => {
          const { status, body } = JSON.parse(result);
          if (status === 200 && !signal?.aborted) { trusted.set(dest.origin, auth); markReachable(); }
          diag("workspace", "session", String(status));
          return new Response([204,205,304].includes(status) ? null : body, { status, headers: { "Content-Type": "application/json" } });
        });
        authProbes.set(dest.origin, verify);
        try { return await verify; }
        finally { if (authProbes.get(dest.origin) === verify) authProbes.delete(dest.origin); }
      }
      if (auth && authProbes.has(dest.origin) && trusted.get(dest.origin) !== auth) {
        await authProbes.get(dest.origin).catch(() => {});
      }
      const valid = auth && trusted.get(dest.origin) === auth && dest.protocol === "https:" &&
        !dest.username && !dest.password && !dest.hash && /^\/api\/[A-Za-z0-9_\/-]+$/.test(dest.pathname);
      const method = init?.method ?? (input instanceof Request ? input.method : "GET");
      if (valid && method === "GET" && dest.pathname === "/api/events") {
        diag("workspace", "events", "start");
        return await eventResponse(dest.href, auth, signal);
      }
      const contentType = requestHeaders.get("Content-Type")?.split(";")[0];
      const accept = requestHeaders.get("Accept");
      const body = init?.body ?? (valid && contentType === "application/json" && input instanceof Request && input.body ? await input.clone().text() : undefined);
      if (valid && /^(GET|HEAD|POST|PATCH|PUT|DELETE)$/.test(method) &&
          (!accept || accept === "*/*" || accept.includes("application/json")) &&
          (body == null || (contentType === "application/json" && typeof body === "string" && body.length < 14000))) {
        if (signal?.aborted) throw signal.reason;
        const payload = JSON.stringify({ authorization: auth, method, body, contentType });
        const { status, body: value } = JSON.parse(await call("workspaceFetch", dest.href, payload));
        if (status >= 200 && status < 300) markReachable();
        diag("workspace", dest.pathname === "/api/state" ? "state" : "api", String(status));
        return new Response(method === "HEAD" || [204, 205, 304].includes(status) ? null : value,
          { status, headers: { "Content-Type": "application/json" } });
      }
      if (dest?.pathname === "/api/events") route = "events";
      let response;
      if (nativePair || nativeSession) {
        const signal = init?.signal;
        if (signal?.aborted) throw signal.reason;
        let onAbort;
        try {
          const work = nativePair ? call("pairPost", dest.href, init.body) : call("getSession", dest.href, auth);
          const result = signal ? await Promise.race([work, new Promise((_, reject) => {
            onAbort = () => reject(signal.reason);
            signal.addEventListener("abort", onAbort, { once: true });
          })]) : await work;
          const { status, body } = JSON.parse(result);
          response = new Response([204, 205, 304].includes(status) ? null : body,
            { status, headers: { "Content-Type": "application/json" } });
        } finally {
          if (onAbort) signal.removeEventListener("abort", onAbort);
        }
      } else {
        response = await originalFetch(input, init);
      }
      if (route) diag("pair-route", route, String(response.status));
      return response;
    } catch (error) {
      if (route) diag("pair-route", route, /^(?:TypeError|AbortError|NotSupportedError|SecurityError|TimeoutError)$/.test(error?.name) ? error.name : "failed");
      throw error;
    }
  };
  window.addEventListener("DOMContentLoaded", () => {
    diag("webview", "network", navigator.onLine ? "online" : "offline");
    diag("webview", window.isSecureContext ? "secure" : "insecure", typeof AbortSignal.any === "function" ? "abort-any" : "no-abort-any");
    try {
      crypto.subtle.generateKey({ name: "X25519" }, false, ["deriveBits"]).then(
        () => diag("webview", "X25519", "native"),
        () => diag("webview", "X25519", "not-native"),
      );
    } catch { diag("webview", "X25519", "no-webcrypto"); }
  }, { once: true });
  const pending = new Map();
  let next = 0;
  Object.defineProperty(window, "__duskHarmonyResolve", {
    value(id, ok, value) {
      const request = pending.get(id);
      if (!request) return;
      pending.delete(id);
      clearTimeout(request.timer);
      if (ok) request.resolve(value);
      else request.reject(new Error(value));
    },
  });
  function call(method, key = "", value = "") {
    return new Promise((resolve, reject) => {
      const id = ++next;
      const timer = setTimeout(() => {
        pending.delete(id);
        reject(new Error("HarmonyOS bridge timed out"));
      }, method === "scan" || method === "requestCamera" ? 120_000 : 16_000);
      pending.set(id, { resolve, reject, timer });
      try {
        if (window.DuskHarmonyNative?.request(id, method, key, value) !== true) {
          throw new Error("HarmonyOS bridge did not accept the request");
        }
      } catch (error) {
        pending.delete(id);
        clearTimeout(timer);
        reject(error);
      }
    });
  }
  Object.defineProperty(window, "DuskHarmony", {
    value: Object.freeze({
      cameraPermission: () => call("cameraPermission"),
      requestCamera: () => call("requestCamera"),
      scan: () => call("scan"),
      readSecret: (key) => call("readSecret", key),
      writeSecret: (key, value) => call("writeSecret", key, value),
      removeSecret: (key) => call("removeSecret", key),
      openExternal: (url) => call("openExternal", url),
    }),
  });
})();