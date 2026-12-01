"use strict";
// Only the standalone preview installs this adapter. Production always uses the
// authenticated local manager and never creates example devices or applications.
const preview = window.LanletPreview;
const $ = (id) => document.getElementById(id);
const esc = (value) =>
  String(value ?? "").replace(
    /[&<>"']/g,
    (c) =>
      ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[
        c
      ],
  );
let token = "";
function consumeToken() {
  const fragment = location.hash.slice(1);
  if (/^[A-Za-z0-9_-]{40,100}={0,2}$/.test(fragment)) {
    token = fragment;
    sessionStorage.setItem("lanlet-token", token);
    history.replaceState(null, "", location.pathname);
    return true;
  }
  return false;
}
if (!preview) {
  token = sessionStorage.getItem("lanlet-token") || "";
  consumeToken();
  window.addEventListener("hashchange", () => {
    if (consumeToken()) act(() => load(true), { refresh: false });
  });
}
const icons = {
  home: "M3 10 12 3l9 7v10a1 1 0 0 1-1 1h-5v-7H9v7H4a1 1 0 0 1-1-1Z",
  discover: "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18Zm4 5-2.5 5.5L8 16l2.5-5.5Z",
  device: "M4 4h16v12H4ZM8 21h8m-4-5v5",
  settings:
    "M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8ZM9 3h6l1 3 3 1 2 5-2 5-3 1-1 3H9l-1-3-3-1-2-5 2-5 3-1Z",
  plus: "M12 5v14M5 12h14",
  add: "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18Zm0 4v10m-5-5h10",
  link: "M10 13a5 5 0 0 0 7 0l3-3a5 5 0 0 0-7-7l-2 2m3 6a5 5 0 0 0-7 0l-3 3a5 5 0 0 0 7 7l2-2",
  star: "m12 3 2.8 5.7 6.2.9-4.5 4.4 1.1 6.2-5.6-3-5.6 3 1.1-6.2L3 9.6l6.2-.9Z",
  more: "M5 12h.01M12 12h.01M19 12h.01",
  chevron: "m9 5 7 7-7 7",
  play: "m8 4 12 8-12 8Z",
  palette: "M12 3a9 9 0 1 0 0 18h2a2 2 0 0 0 0-4h-1a2 2 0 0 1 0-4h4a4 4 0 0 0 4-4c0-3-5-6-9-6ZM7 8h.01M12 6h.01M17 8h.01M6 13h.01",
  info: "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18Zm0 7v6m0-9h.01",
  arrow: "M5 12h14m-6-6 6 6-6 6",
  search: "M10 3a7 7 0 1 0 0 14 7 7 0 0 0 0-14Zm5 12 6 6",
  wifi: "M3 8a14 14 0 0 1 18 0M6 12a9 9 0 0 1 12 0m-9 4a4 4 0 0 1 6 0m-3 4h.01",
  clock: "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18Zm0 4v5l3 2",
  power: "M12 3v8m-5-5a8 8 0 1 0 10 0",
  refresh: "M20 10a8 8 0 1 0-2 8M20 4v6h-6",
  upload: "M12 16V3m-5 5 5-5 5 5M4 15v6h16v-6",
  download: "M12 3v13m-5-5 5 5 5-5M4 19v2h16v-2",
  edit: "M4 20h4L19 9l-4-4L4 16Zm9-13 4 4",
  trash: "M4 7h16M9 7V4h6v3m-9 0 1 14h10l1-14M10 11v6m4-6v6",
  check: "M5 12l4 4L19 6",
  lock: "M6 10h12v11H6Zm3 0V6a3 3 0 0 1 6 0v4",
  globe:
    "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18Zm0 0c-5 5-5 13 0 18 5-5 5-13 0-18M3 12h18",
};
const icon = (name) =>
  `<svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="${icons[name] || icons.device}"/></svg>`;
const strings = {
  home: ["首页", "Home"],
  discover: ["发现", "Discover"],
  device: ["本机", "This device"],
  settings: ["设置", "Settings"],
  favorites: ["常用功能", "Your favorites"],
  recent: ["最近访问", "Recently opened"],
  add: ["添加常用", "Add favorite"],
  edit: ["整理常用", "Organize"],
  done: ["完成", "Done"],
  local: ["本机", "This device"],
  nearby: ["附近设备", "Nearby devices"],
  all: ["全部功能", "All apps"],
  search: ["搜索功能或设备", "Search apps or devices"],
  available: ["可以打开", "Ready to open"],
  unknown: ["待确认", "Not checked"],
  unreachable: ["暂不可达", "Unreachable"],
  closed: ["访问已关闭", "Access closed"],
  password: ["需要密码", "Password protected"],
  launch: ["打开", "Open"],
  cancel: ["取消", "Cancel"],
  save: ["保存", "Save"],
  remove: ["移除", "Remove"],
  rename: ["修改本地名称", "Local names"],
  reset: ["恢复原名", "Reset names"],
  pin: ["置顶", "Move to first"],
  up: ["向前移", "Move earlier"],
  down: ["向后移", "Move later"],
  addAddress: ["输入地址", "Enter address"],
  refresh: ["刷新", "Refresh"],
  install: ["安装功能包", "Install app"],
  export: ["导出包文件", "Export package"],
  uninstall: ["卸载功能包", "Uninstall app"],
  share: ["提供网络访问", "Offer on network"],
  public: ["公开访问", "Public"],
  protect: ["密码访问", "Password"],
  private: ["关闭访问", "Closed"],
  appearance: ["外观与语言", "Appearance & language"],
  theme: ["外观", "Theme"],
  language: ["语言", "Language"],
  light: ["浅色", "Light"],
  dark: ["深色", "Dark"],
  system: ["跟随系统", "System"],
  identity: ["设备身份", "Device identity"],
  nodeName: ["设备名称", "Device name"],
  community: ["社区", "Community"],
  communityDesc: [
    "可选的社区链接，不影响离线使用。",
    "An optional link. Offline use stays independent.",
  ],
  host: ["局域网服务", "Network service"],
  running: ["网络分享已开启", "Network sharing is on"],
  stopped: ["仅在本机使用", "Available on this device"],
  start: ["开启局域网", "Start network"],
  stop: ["停止局域网", "Stop network"],
  emptyFav: ["把好用的功能放在这里", "Keep your good finds here"],
  emptyFavDesc: [
    "从本机或附近设备中选择，下一次打开更轻松。",
    "Add apps from this device or nearby, for an easier next visit.",
  ],
  emptyRecent: ["还没有最近访问", "No recent visits yet"],
  emptyRecentDesc: [
    "打开功能后，它会出现在这里。",
    "Open an app and find it here next time.",
  ],
  noApps: ["暂时没有找到功能", "No apps found yet"],
  noAppsDesc: [
    "确认设备处于同一网络，也可以直接输入地址。",
    "Check that devices share a network, or enter an address.",
  ],
  saved: ["已保存", "Saved"],
  added: ["已添加到常用", "Added to favorites"],
  removed: ["已从常用移除", "Removed from favorites"],
  functionName: ["功能本地名称", "Local app name"],
  sourceName: ["来源本地名称", "Local device name"],
  aliasNote: [
    "只改变你看到的名字，不会修改原设备或功能。",
    "Only changes what you see. Original names stay with their owners.",
  ],
  offlineNote: [
    "本机功能随时可用。附近功能的状态会在打开时重新确认。",
    "Local apps stay close. Nearby connections are checked again when opened.",
  ],
  preview: ["交互预览", "Interactive preview"],
  installNote: [
    "选择 .lanlet 或 .zip 包文件。",
    "Choose a .lanlet or .zip package.",
  ],
};
let state,
  prefs = {
    favorites: [],
    recent: [],
    aliases: { nodes: {}, packs: {} },
    theme: "system",
    language: "zh",
  },
  route = "home",
  filter = "all",
  query = "",
  busy = false,
  acting = false;
let startupStatus = null, startupBusy = false, startupError = null;
let startupRequest = 0;
let homeSearch = false, showAllRecent = false;
const expandedNodes = new Set();
let initializedNodes = false, suppressClickUntil = 0;
const t = (key) =>
  (strings[key] || [key, key])[prefs.language === "en" ? 1 : 0];
const tr = (zh, en) => (prefs.language === "en" ? en : zh);
const identity = (entry) => entry.key || `${entry.nodeId}:${entry.packId}`;
let persistedPrefs = null;
function readPersonal(personal) {
  const entry = (k) => ({ ...personal.entries[k], key: k });
  const value = {
    favorites: (personal.favorites || []).map(entry),
    recent: (personal.recents || []).map((r) => ({
      ...entry(r.key),
      lastOpened: r.launchedAt,
    })),
    aliases: {
      nodes: personal.nodeAliases || {},
      packs: personal.packAliases || {},
    },
    theme: personal.preferences?.theme || "system",
    language: personal.preferences?.language || "zh",
  };
  persistedPrefs = structuredClone(value);
  return value;
}
function friendly(message) {
  const value = String(message);
  if (/credential|vault|secret-tool|DPAPI/i.test(value))
    return tr(
      "系统密码库暂不可用。请输入密码，本次访问不会永久保存。",
      "The system password store is unavailable. Enter a password for this session.",
    );
  if (/identity changed|certificate|Handshake/i.test(value))
    return tr(
      "设备身份无法确认。请与设备主人核对，已保存的密码不会发往其他设备。",
      "The device identity could not be verified. Check with its owner; saved passwords are not sent to another device.",
    );
  if (
    /SocketException|Connection refused|Failed to fetch|TimeoutException|timed out/i.test(
      value,
    )
  )
    return tr(
      "暂时无法连接。请确认对方设备在线并已开启共享。",
      "Unable to connect. Check that the device is online and sharing.",
    );
  if (/xdg-open|Could not open a local browser/i.test(value))
    return tr(
      "无法启动系统浏览器。请检查默认浏览器设置后重试。",
      "The system browser could not start. Check the default browser settings and retry.",
    );
  if (/startup could not be enabled|startup enabled but/i.test(value))
    return tr(
      "系统没有确认登录启动已开启，请检查系统启动项后重试。",
      "The system did not confirm sign-in startup was enabled. Check system startup settings and retry.",
    );
  if (/startup could not be disabled|startup disabled but/i.test(value))
    return tr(
      "系统没有确认登录启动项已移除，请重试或检查系统启动项。",
      "The system did not confirm the sign-in entry was removed. Retry or check system startup settings.",
    );
  if (/startup|autostart/i.test(value))
    return tr(
      "无法读取系统的登录启动设置，请稍后重试。",
      "The system sign-in startup setting could not be read. Try again.",
    );
  if (
    /closed|unavailable|availability or access changed|Pack not found/i.test(
      value,
    )
  )
    return tr(
      "这个功能暂不可用，请刷新后重试。",
      "This app is unavailable. Refresh and try again.",
    );
  if (/no (usable )?LAN address/i.test(value))
    return tr("暂时没有可分享的局域网地址。请连接局域网后重试。", "No shareable LAN address is available. Connect to a local network and retry.");
  if (/sharing disabled|not published/i.test(value))
    return tr("请开启网络共享，并在此功能的访问权限中允许访问。", "Turn on network sharing and allow access in this app’s permissions.");
  if (/password/i.test(value))
    return tr(
      "密码设置未完成，请使用至少 4 位密码。",
      "The password could not be set. Use at least 4 characters.",
    );
  if (/HTTPS/i.test(value))
    return tr(
      "社区地址需要使用 HTTPS，且不能包含账号密码。",
      "Use an HTTPS community address without embedded credentials.",
    );
  if (/Unsupported personal|personal desktop/i.test(value))
    return tr(
      "个人设置暂时无法读取，原数据已保留。",
      "Personal settings could not be read; existing data was preserved.",
    );
  return tr(
    "操作未完成，请刷新后重试。",
    "The action could not be completed. Refresh and try again.",
  );
}
async function api(path, body, raw = false) {
  if (preview) return preview.api(path, body, raw);
  const response = await fetch("/api/" + path, {
    method: body === undefined ? "GET" : "POST",
    headers: {
      Authorization: "Bearer " + token,
      ...(raw ? {} : { "Content-Type": "application/json" }),
    },
    body: body === undefined ? undefined : raw ? body : JSON.stringify(body),
  });
  if (!response.ok) {
    let message = await response.text(), code;
    try {
      const result = JSON.parse(message);
      message = result.error || message;
      code = result.code;
    } catch (_) {}
    const error = Error(
      response.status === 401
        ? tr(
            "请从托盘或命令行重新打开邻站。",
            "Reopen Lanlet from the tray or command line.",
          )
        : friendly(message),
    );
    error.code = code;
    throw error;
  }
  if (
    path.startsWith("export") ||
    (path === "node/export" &&
      response.headers.get("Content-Type")?.includes("application/zip"))
  )
    return response.blob();
  const text = await response.text();
  return text ? JSON.parse(text) : {};
}
function notify(message, error = false) {
  $("notice").textContent = message;
  $("notice").classList.toggle("error", error);
  $("notice").hidden = false;
  clearTimeout(notify.timer);
  notify.timer = setTimeout(
    () => ($("notice").hidden = true),
    error ? 9000 : 3500,
  );
}
let actionQueue = Promise.resolve();
function act(work, { refresh = true } = {}) {
  const task = actionQueue.then(async () => {
    acting = true;
    try {
      await work();
      if (refresh) await load();
    } catch (e) {
      notify(e.message, true);
    } finally {
      acting = false;
    }
  });
  actionQueue = task;
  return task;
}
function glyph() {
  return '<span class="glyph" aria-hidden="true"><svg viewBox="0 0 64 64"><rect width="64" height="64" rx="12" fill="#4b5967"/><rect x="18" y="18" width="28" height="28" fill="#fff"/></svg></span>';
}
// Only the authenticated manager supplies local raster artwork. Remote catalog
// URLs are never fetched here; their stable illustrated fallback stays local.
const packArtwork = new Map();
function artwork(entry) {
  const id = entry.id || entry.packId;
  const key = identity(entry);
  const saved = entry.local ? packArtwork.get(key) : null;
  const attrs = ` data-pack-icon="${esc(key)}" data-pack-id="${esc(id)}"`;
  if (saved?.url) return `<span class="glyph pack-artwork"${attrs} aria-hidden="true"><img src="${esc(saved.url)}" alt="" width="64" height="64"></span>`;
  return glyph(id).replace('class="glyph"', `class="glyph pack-artwork"${attrs}`);
}
function refreshArtworkElements() {
  document.querySelectorAll('[data-pack-icon]').forEach((element) => {
    const saved = packArtwork.get(element.dataset.packIcon);
    if (saved?.url) {
      let img = element.querySelector('img');
      if (img?.getAttribute('src') !== saved.url) element.innerHTML = `<img src="${esc(saved.url)}" alt="" width="64" height="64">`;
      img = element.firstElementChild;
      img.onerror = () => {
        if (packArtwork.get(element.dataset.packIcon) !== saved) return;
        URL.revokeObjectURL(saved.url);
        saved.url = null;
        refreshArtworkElements();
      };
    } else if (element.querySelector('img')) {
      const fallback = document.createElement('template');
      fallback.innerHTML = glyph(element.dataset.packId);
      element.replaceChildren(...fallback.content.firstElementChild.childNodes);
    }
  });
}
async function syncPackArtwork() {
  const wanted = new Map(entries().filter((entry) => entry.local &&
    entry.iconUrl === '/api/icon?id=' + encodeURIComponent(entry.packId) &&
    /^[a-f0-9]{64}$/.test(entry.iconRevision || '')).map((entry) => [identity(entry), entry]));
  for (const [key, saved] of packArtwork) {
    if (wanted.get(key)?.iconRevision === saved.revision) continue;
    saved.abort.abort();
    if (saved.url) URL.revokeObjectURL(saved.url);
    packArtwork.delete(key);
  }
  refreshArtworkElements();
  await Promise.all([...wanted].map(async ([key, entry]) => {
    if (packArtwork.has(key)) return;
    const saved = { revision: entry.iconRevision, url: null, abort: new AbortController() };
    packArtwork.set(key, saved);
    try {
      const response = await fetch('/api/icon?id=' + encodeURIComponent(entry.packId), {
        headers: { Authorization: 'Bearer ' + token }, redirect: 'error',
        cache: 'no-store', credentials: 'same-origin', signal: saved.abort.signal,
      });
      if (!response.ok || response.headers.get('Content-Type')?.split(';')[0] !== 'image/png' ||
          Number(response.headers.get('Content-Length')) > 1048576 || !response.body) return;
      const reader = response.body.getReader(), chunks = [];
      let total = 0;
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        total += value.byteLength;
        if (total > 1048576) { await reader.cancel(); return; }
        chunks.push(value);
      }
      if (packArtwork.get(key) !== saved || !total) return;
      saved.url = URL.createObjectURL(new Blob(chunks, { type: 'image/png' }));
      refreshArtworkElements();
    } catch (_) { /* Missing, invalid or unavailable artwork uses the local glyph. */ }
  }));
}
window.addEventListener('beforeunload', () => {
  for (const saved of packArtwork.values()) {
    saved.abort.abort();
    if (saved.url) URL.revokeObjectURL(saved.url);
  }
  packArtwork.clear();
});

function localId() {
  return preview ? state?.nodeId || "local" : "local";
}
function entries() {
  if (!state) return [];
  const all = (state.packs || []).map((p) => ({
    ...p,
    packId: p.id,
    nodeId: localId(),
    nodeName: state.nodeName || t("local"),
    local: true,
    status:
      p.status === "offline"
        ? "unreachable"
        : p.status || (p.url ? "available" : "unknown"),
  }));
  for (const n of state.knownNodes || []) {
    if (n.legacy) continue;
    for (const p of n.packs || [])
      all.push({
        ...p,
        packId: p.id,
        nodeId: n.nodeId,
        nodeName: n.name,
        address: n.address,
        trusted: n.trusted,
        local: false,
        status:
          p.access === "closed"
            ? "closed"
            : p.status === "offline"
              ? "unreachable"
              : p.status ||
                (n.reachable === false ? "unreachable" : "unknown"),
      });
  }
  return all;
}
function resolve(ref) {
  const found = entries().find((e) => identity(e) === identity(ref));
  return found
    ? { ...ref, ...found }
    : {
        ...ref,
        id: ref.packId,
        name: ref.name || ref.packId,
        nodeName: ref.nodeName || tr("未知设备", "Unknown device"),
        status: "unknown",
        local: ref.nodeId === localId(),
      };
}
function title(e) {
  return prefs.aliases?.packs?.[identity(e)] || e.name;
}
function source(e) {
  return (
    prefs.aliases?.nodes?.[e.nodeId] || (e.local ? t("local") : e.nodeName)
  );
}
function status(e) {
  return e.status;
}
function sourceHtml(e) {
  return `<span class="source">@${esc(source(e))}</span>`;
}
function stateHtml(e) {
  const s = status(e),
    protectedPack = !e.local && e.access === "password",
    label = t(s) + (protectedPack ? " · " + t("password") : "");
  if (protectedPack)
    return `<span class="availability-symbol ${s === "available" ? "ready" : s === "unreachable" ? "unavailable" : "pending"}" title="${esc(label)}" role="img" aria-label="${esc(label)}">${icon("lock")}</span>`;
  return `<span class="availability ${s === "available" ? "ready" : s === "unreachable" || s === "closed" ? "unavailable" : "pending"}" title="${esc(label)}" role="img" aria-label="${esc(label)}"></span>`;
}
function entryAttrs(e) {
  return `data-key="${esc(identity(e))}"`;
}
function networkPolicy(e) {
  const selected = (state.published || []).includes(e.id) && e.access !== "closed";
  const on = state.running && state.shared;
  const policy = !selected ? "private" : e.access === "password" ? "password" : "public";
  const label = policy === "private" ? tr("不分享", "Not shared") : t(policy === "password" ? "protect" : "public");
  return { policy: on ? policy : "private", label: label + (selected && !on ? tr(" · 已暂停", " · Paused") : "") };
}
function rowMenu(e, local = false, context = "discover") {
  return `<button class="row-more icon-button" data-action="${local ? "local-menu" : "menu"}" data-menu-context="${context}" ${entryAttrs(e)} aria-label="${esc(title(e) + " · " + tr("更多操作", "More actions"))}" title="${tr("更多操作", "More actions")}" aria-haspopup="menu" aria-expanded="false">${icon("more")}</button>`;
}
function starButton(e) {
  const pinned = prefs.favorites.some(ref => identity(ref) === identity(e));
  return `<button class="star-button icon-button ${pinned ? "starred" : ""}" data-action="favorite" ${entryAttrs(e)} aria-label="${esc((pinned ? tr("移出常用", "Remove favorite") : t("add")) + " · " + title(e))}" aria-pressed="${pinned}">${icon("star")}</button>`;
}
function card(e, { local = false, grouped = false, context = "discover" } = {}) {
  const access = networkPolicy(e);
  return `<article class="app-row"><button class="app-main" data-action="launch" ${entryAttrs(e)} aria-label="${esc(t("launch") + " " + title(e))}">${artwork(e)}<span class="app-copy"><span class="app-name" title="${esc(title(e))}">${esc(title(e))}</span>${local ? `<span class="access-value ${access.policy}">${esc(access.label)}</span>` : grouped ? "" : sourceHtml(e)}</span></button><div class="row-actions">${local ? `<button class="icon-button link-action" data-action="share-link" ${entryAttrs(e)} aria-label="${esc(tr("分享访问链接", "Share access link") + " · " + title(e))}" title="${tr("分享访问链接", "Share access link")}">${icon("link")}<span>${tr("分享链接", "Share link")}</span></button>` : `<span class="row-state">${stateHtml(e)}</span>${starButton(e)}`}${rowMenu(e, local, context)}</div></article>`;
}
function favoriteTile(e) {
  return `<article class="favorite-tile" draggable="true" data-drag-key="${esc(identity(e))}"><button class="favorite-main" data-action="launch" ${entryAttrs(e)} aria-label="${esc(t("launch") + " " + title(e))}"><span class="icon-wrap">${artwork(e)}<span class="favorite-corner">${stateHtml(e)}</span></span><span class="favorite-label"><span class="favorite-title">${esc(title(e))}</span>${sourceHtml(e)}</span></button><div class="favorite-actions"><span class="row-state">${stateHtml(e)}</span><button class="icon-button" data-action="launch" ${entryAttrs(e)} aria-label="${esc(t("launch") + " " + title(e))}">${icon("play")}</button>${rowMenu(e, false, "favorite")}</div></article>`;
}
function empty(titleKey, descKey, action) {
  return `<div class="empty"><h3>${t(titleKey)}</h3>${action || ""}</div>`;
}
function searchField() {
  return `<div class="search-wrap"><label class="search">${icon("search")}<input id="search" value="${esc(query)}" placeholder="${tr("搜索节点或功能", "Search apps or devices")}" aria-label="${t("search")}"></label></div>`;
}
function matchesEntry(e) {
  return `${title(e)} ${source(e)}`.toLocaleLowerCase().includes(query.trim().toLocaleLowerCase());
}
function home() {
  const favorites = prefs.favorites.map(resolve).filter(matchesEntry), recent = (prefs.recent || []).map(resolve).filter(matchesEntry);
  return `${homeSearch ? searchField() : ""}<section class="section"><div class="section-head"><h2>${tr("我的常用", "My favorites")}</h2><button class="text-button" data-action="organize">${tr("编辑", "Edit")}</button></div><div class="favorites">${favorites.map(favoriteTile).join("")}<div class="favorite-tile add-tile ${prefs.favorites.length >= 4 ? "desktop-only" : ""}"><button class="favorite-main" data-action="add"><span class="add-icon">${icon("plus")}</span><span class="favorite-title">${tr("添加", "Add")}</span></button></div></div>${query && !favorites.length ? `<div class="empty">${tr("没有匹配的常用功能", "No matching favorites")}</div>` : ""}</section><section class="section"><div class="section-head"><h2>${t("recent")}</h2>${recent.length > 6 ? `<button class="text-button" data-action="recent-more">${showAllRecent ? tr("收起", "Show less") : tr("更多", "More")}${icon("chevron")}</button>` : ""}</div><div class="app-list recent">${recent.length ? recent.slice(0, showAllRecent ? undefined : 6).map(e => card(e, { context: "recent" })).join("") : empty("emptyRecent")}</div></section>`;
}
function nodeMatchesAdvertisement(n, advertisement) {
  try { const address = new URL(n.address); return address.hostname === advertisement.host && Number(address.port) === advertisement.port; } catch (_) { return false; }
}
function nodeBlock(n, apps) {
  const name = prefs.aliases.nodes[n.nodeId] || n.name || t("local");
  const filtered = apps.filter(matchesEntry);
  if (query && !filtered.length && !name.toLocaleLowerCase().includes(query.toLocaleLowerCase())) return "";
  const open = !!query || expandedNodes.has(n.nodeId);
  const label = n.reachable === false ? t("unreachable") : tr(`${apps.length} 个功能`, `${apps.length} apps`);
  return `<div class="node-block"><button class="node-heading" data-node-toggle="${esc(n.nodeId)}" aria-expanded="${open}"><span class="node-icon">${icon("device")}</span><span class="app-copy"><span class="app-name">${esc(name)}</span><span class="source">${esc(label)}</span></span><span class="row-state">${stateHtml({ status: n.reachable === false ? "unreachable" : n.reachable === true ? "available" : "unknown" })}</span><span class="chevron ${open ? "expanded" : ""}">${icon("chevron")}</span></button>${open ? `<div class="node-apps">${(query ? filtered : apps).map(e => card(e, { grouped: true, context: "discover" })).join("") || `<div class="empty">${t("noApps")}</div>`}</div>` : ""}</div>`;
}
function discover() {
  const nodes = (state.knownNodes || []).filter(n => !n.legacy), advertisements = (state.nodes || []).filter(n => /^[\d.]+$/.test(n.host) && Number.isInteger(n.port));
  if (!initializedNodes && nodes.length) { expandedNodes.add(nodes[0].nodeId); initializedNodes = true; }
  const nearby = nodes.filter(n => advertisements.some(a => nodeMatchesAdvertisement(n, a))), saved = nodes.filter(n => !nearby.includes(n));
  const renderNodes = list => list.map(n => nodeBlock(n, entries().filter(e => e.nodeId === n.nodeId))).join("");
  const pending = advertisements.filter(a => !nodes.some(n => nodeMatchesAdvertisement(n, a))).filter(a => !query || a.name.toLocaleLowerCase().includes(query.toLocaleLowerCase()));
  const nearbyHtml = renderNodes(nearby) + pending.map(n => `<div class="node-block"><button class="node-heading" data-action="probe" data-address="${esc("http://" + n.host + ":" + n.port + "/")}"><span class="node-icon">${icon("device")}</span><span class="app-name">${esc(n.name)}</span><span class="chevron">${icon("chevron")}</span></button></div>`).join("");
  const savedHtml = renderNodes(saved);
  return searchField() + `${nearbyHtml ? `<h2 class="group-label">${tr("附近的节点", "Nearby devices")}</h2><section class="section node-list">${nearbyHtml}</section>` : ""}${savedHtml ? `<h2 class="group-label">${tr("已保存的节点", "Saved devices")}</h2><section class="section node-list">${savedHtml}</section>` : ""}${!nearbyHtml && !savedHtml ? `<div class="empty">${t("noApps")}</div>` : ""}<section class="section add-node-section">${settingRow("plus", tr("添加节点", "Add device"), "", "address", true)}</section>${state.discoveryError ? `<p class="quiet-note">${tr("自动发现暂不可用，可输入设备地址。", "Automatic discovery is unavailable. Enter a device address.")}</p>` : ""}`;
}
function device() {
  const local = entries().filter(e => e.local), on = !!(state.running && state.shared);
  return `<section class="section"><button class="setting-row share-row" data-action="toggle-share" role="switch" aria-checked="${on}" aria-label="${tr("网络共享", "Network sharing")}"><span class="setting-icon">${icon("wifi")}</span><span class="setting-label">${tr("网络共享", "Network sharing")}</span><span class="setting-value">${on ? tr("已开启", "On") : tr("已关闭", "Off")}</span><span class="switch ${on ? "on" : ""}" aria-hidden="true"></span></button></section><section class="section"><div class="section-head"><h2>${tr("已安装", "Installed")}</h2><button class="text-button" data-action="install">${icon("plus")}${tr("导入", "Import")}</button></div><div class="app-list local-list">${local.map(e => card(e, { local: true, context: "local" })).join("") || empty("noApps")}</div></section><input id="install" type="file" accept=".lanlet,.zip" hidden>`;
}
function settingRow(symbol, label, value, action, direct = false) {
  return `<button class="setting-row" ${direct ? "data-action" : "data-setting"}="${action}" ${["theme", "language"].includes(action) ? 'aria-haspopup="menu" aria-expanded="false"' : ""}><span class="setting-icon">${icon(symbol)}</span><span class="setting-label">${esc(label)}</span>${value ? `<span class="setting-value">${esc(value)}</span>` : ""}<span class="chevron">${icon("chevron")}</span></button>`;
}
function settings() {
  let startup = "";
  if (!preview) {
    const label = tr("登录时自动启动", "Start automatically at sign-in");
    if (startupBusy) {
      startup = `<button class="setting-row" disabled aria-busy="true"><span class="setting-icon">${icon("power")}</span><span class="setting-label">${label}</span><span class="setting-value">${tr("正在读取…", "Checking…")}</span></button>`;
    } else if (startupError) {
      startup = `<button class="setting-row startup-error" data-action="startup-refresh"><span class="setting-icon">${icon("power")}</span><span class="setting-label">${label}</span><span class="setting-value">${tr("读取失败，点按重试", "Couldn’t read · Retry")}</span><span class="chevron">${icon("chevron")}</span></button>`;
    } else if (startupStatus?.registered && (!startupStatus.available || !startupStatus.enabled)) {
      startup = `<button class="setting-row startup-error" data-action="cleanup-startup"><span class="setting-icon">${icon("power")}</span><span class="setting-label">${label}</span><span class="setting-value">${startupStatus.available ? tr("已被系统停用 · 点按清理", "Disabled by system · Remove") : tr("残留启动项 · 点按清理", "Owned startup entry · Remove")}</span><span class="chevron">${icon("chevron")}</span></button>`;
    } else if (startupStatus?.available) {
      const enabled = startupStatus.enabled === true;
      startup = `<button class="setting-row" data-action="toggle-startup" role="switch" aria-checked="${enabled}" aria-label="${label}"><span class="setting-icon">${icon("power")}</span><span class="setting-label">${label}</span><span class="setting-value">${enabled ? tr("已开启", "On") : tr("已关闭", "Off")}</span><span class="switch ${enabled ? "on" : ""}" aria-hidden="true"></span></button>`;
    } else {
      startup = `<button class="setting-row" disabled><span class="setting-icon">${icon("power")}</span><span class="setting-label">${label}</span><span class="setting-value">${tr("此安装不可用", "Unavailable in this installation")}</span></button>`;
    }
  }
  return `<div class="settings-page"><section class="section">${settingRow("device", tr("本机名称", "Device name"), state.nodeName || "Lanlet", "name")}${settingRow("lock", t("identity"), "", "identity")}</section>${startup ? `<section class="section">${startup}<p class="quiet-note startup-note">${tr("自动启动时，Lanlet 在后台运行。", "Lanlet runs in the background when it starts automatically.")}</p></section>` : ""}<section class="section">${settingRow("palette", t("theme"), t(prefs.theme), "theme")}${settingRow("globe", t("language"), prefs.language === "en" ? "English" : "简体中文", "language")}</section><section class="section">${settingRow("globe", t("community"), state.communityUrl ? tr("已设置", "Configured") : "", "community")}${settingRow("info", tr("关于邻站", "About Lanlet"), "", "about")}</section></div>`;
}
async function refreshStartup() {
  if (preview) return;
  const request = ++startupRequest;
  startupBusy = true;
  startupError = null;
  if (route === "settings") render();
  try {
    const status = await api("startup");
    if (request !== startupRequest) return;
    startupStatus = status;
  } catch (error) {
    if (request !== startupRequest) return;
    startupStatus = null;
    startupError = error;
  } finally {
    if (request === startupRequest) {
      startupBusy = false;
      if (route === "settings") render();
    }
  }
}
async function setStartup(enabled) {
  if (
    preview ||
    startupBusy ||
    !startupStatus ||
    (enabled && !startupStatus.available) ||
    (!enabled && !startupStatus.available && !startupStatus.registered)
  )
    return;
  const request = ++startupRequest;
  startupBusy = true;
  startupError = null;
  render();
  try {
    const status = await api("startup", {
      enabled,
      userAction: true,
    });
    if (request !== startupRequest) return;
    startupStatus = status;
    notify(
      enabled
        ? tr("登录启动已开启", "Sign-in startup enabled")
        : tr("登录启动项已移除", "Sign-in startup entry removed"),
    );
  } catch (error) {
    if (request !== startupRequest) return;
    startupError = null;
    notify(error.message, true);
    // Keep save failures action-specific, then obtain a fresh OS status. Only
    // a failure of this readback should render the "couldn't read" row.
    startupBusy = false;
    await refreshStartup();
  } finally {
    if (request === startupRequest) {
      startupBusy = false;
      if (route === "settings") render();
    }
  }
}
function settingDialog(kind, trigger) {
  if (kind === "theme" || kind === "language") {
    const values = kind === "theme" ? ["system", "light", "dark"] : ["zh", "en"];
    openAppMenu(values.map(value => ({
      label: kind === "theme" ? t(value) : value === "zh" ? "简体中文" : "English",
      checked: prefs[kind] === value,
      icon: kind === "theme" ? "palette" : "globe",
      run: () => act(async () => {
        prefs[kind] = value;
        await savePrefs();
        render();
      }, { refresh: false }),
    })), trigger, null, t(kind));
  } else if (kind === "name") {
    const d = dialog(tr("本机名称", "Device name"), `<form id="name-form"><div class="field"><label for="nodeName">${t("nodeName")}</label><input id="nodeName" value="${esc(state.nodeName || "")}" maxlength="80" required></div><div class="actions"><button class="primary">${t("save")}</button></div></form>`);
    $("name-form").onsubmit = event => { event.preventDefault(); const name = $("nodeName").value; act(async () => { await api("name", { name }); d.close(); }); };
  } else if (kind === "identity") {
    dialog(t("identity"), `<p>${tr("核对设备身份时，请比较此指纹。", "Compare this fingerprint when confirming this device.")}</p><p class="fingerprint u4">${esc(state.nodeId || tr("暂无", "Unavailable"))}</p>`);
  } else if (kind === "community") {
    const d = dialog(t("community"), `<p>${t("communityDesc")}</p><form id="community-form"><div class="field"><label for="communityUrl">${tr("社区地址", "Community address")}</label><input id="communityUrl" type="url" value="${esc(state.communityUrl || "")}" placeholder="https://"></div><div class="actions">${state.communityUrl ? `<a class="secondary" href="${esc(state.communityUrl)}" target="_blank" rel="noreferrer">${tr("打开社区", "Open community")} ↗</a>` : ""}<button class="primary">${t("save")}</button></div></form>`);
    $("community-form").onsubmit = event => { event.preventDefault(); const url = $("communityUrl").value; act(async () => { await api("community", { url }); d.close(); }); };
  } else {
    dialog(tr("关于邻站", "About Lanlet"), `${state.desktopVersion ? `<p>Lanlet ${esc(state.desktopVersion)}</p>` : ""}<p>${tr("关闭窗口后，已开启的服务继续运行。登录启动可在设置中管理；退出应用请使用系统托盘或服务管理器。", "Services continue after closing this window. Manage sign-in startup in Settings; use the system tray or service manager to quit.")}</p><p class="u4">${tr("管理界面仅限本机，请勿分享管理链接。", "Management stays on this device. Keep its link private.")}</p>`);
  }
}
function applyTheme() {
  const dark =
    prefs.theme === "dark" ||
    (prefs.theme === "system" &&
      matchMedia("(prefers-color-scheme: dark)").matches);
  document.documentElement.classList.toggle("dark", dark);
  document.documentElement.lang = prefs.language === "en" ? "en" : "zh-CN";
}
function render() {
  if (!state) return;
  const active = document.activeElement;
  const focus =
    active && $("app").contains(active)
      ? {
          id: active.id,
          route: active.dataset.route,
          filter: active.dataset.filter,
          key: active.dataset.key,
          action: active.dataset.action,
          node: active.dataset.nodeToggle,
          setting: active.dataset.setting,
        }
      : null;
  applyTheme();
  const brand = preview ? "../../../desktop/brand/identity/" : "brand/identity/";
  const scrollTop = $("content")?.scrollTop || 0;
  const headerButton = (symbol, action, label) => `<button class="icon-button" data-action="${action}" aria-label="${label}" title="${label}">${icon(symbol)}</button>`;
  const actions = route === "home" ? headerButton("search", "home-search", t("search")) + headerButton("add", "add", t("add")) : route === "discover" ? headerButton("refresh", "refresh", t("refresh")) + headerButton("add", "address", tr("添加节点", "Add device")) : "";
  $("app").innerHTML = `<div class="shell"><header class="app-header"><div class="desktop-brand"><img class="brand brand-light" src="${brand}lockup-en.svg" alt="Lanlet"><img class="brand brand-dark" src="${brand}lockup-en-dark.svg" alt="Lanlet"></div><h1 id="page-title" tabindex="-1">${route === "home" ? tr("邻站", "Lanlet") : t(route)}</h1><div class="top-actions">${actions}</div></header><nav class="nav" aria-label="${tr("主导航", "Main navigation")}">${["home", "discover", "device", "settings"].map(r => `<button data-route="${r}" class="${route === r ? "active" : ""}" ${route === r ? 'aria-current="page"' : ""}>${icon(r)}<span>${t(r)}</span></button>`).join("")}</nav><main class="workspace" id="content" aria-labelledby="page-title">${{ home, discover, device, settings }[route]()}</main></div>`;
  $("content").scrollTop = scrollTop;
  bind();
  void syncPackArtwork();
  const pageTitle = $("page-title");
  pageTitle.id = "page-title";
  pageTitle.tabIndex = -1;
  if (focus) {
    let target = focus.id ? $(focus.id) : null;
    if (!target)
      target = [
        ...document.querySelectorAll("[data-route],[data-filter],[data-key],[data-node-toggle],[data-setting]"),
      ].find(
        (el) =>
          (focus.node && el.dataset.nodeToggle === focus.node) ||
          (focus.setting && el.dataset.setting === focus.setting) ||
          (focus.route && el.dataset.route === focus.route) ||
          (focus.filter && el.dataset.filter === focus.filter) ||
          (focus.key &&
            el.dataset.key === focus.key &&
            el.dataset.action === focus.action),
      );
    target?.focus({ preventScroll: true });
  }
}
function dialog(titleText, body, actions = "") {
  const d = $("dialog");
  const origin = document.activeElement;
  if (origin?.dataset.key) d.dataset.returnKey = origin.dataset.key;
  else if (!d.open) delete d.dataset.returnKey;
  d.onclose = () => {
    const target = [...document.querySelectorAll("[data-key]")].find(
      (el) => el.dataset.key === d.dataset.returnKey,
    );
    target?.focus({ preventScroll: true });
  };
  d.innerHTML = `<div class="dialog-head"><h2>${esc(titleText)}</h2><button class="close" aria-label="${t("cancel")}" data-close>×</button></div>${body}${actions ? `<div class="actions">${actions}</div>` : ""}`;
  d.querySelector("[data-close]").onclick = () => d.close();
  if (!d.open) d.showModal();
  refreshArtworkElements();
  return d;
}
function actionButton(label, id, primary = false) {
  return `<button id="${id}" class="${primary ? "primary" : "secondary"}">${esc(label)}</button>`;
}
async function savePrefs() {
  if (preview) {
    await api("experience", { ...prefs });
    return;
  }
  const before = persistedPrefs || {
    favorites: [],
    aliases: { nodes: {}, packs: {} },
  };
  const oldKeys = before.favorites.map(identity),
    newKeys = prefs.favorites.map(identity);
  for (const key of oldKeys.filter((k) => !newKeys.includes(k)))
    await api("personal/pin", { key, pinned: false });
  for (const key of newKeys.filter((k) => !oldKeys.includes(k)))
    await api("personal/pin", { key, pinned: true });
  if (JSON.stringify(oldKeys) !== JSON.stringify(newKeys))
    await api("personal/reorder", { keys: newKeys });
  for (const [kind, path] of [
    ["packs", "alias-pack"],
    ["nodes", "alias-node"],
  ])
    for (const key of new Set([
      ...Object.keys(before.aliases[kind] || {}),
      ...Object.keys(prefs.aliases[kind] || {}),
    ])) {
      const alias = prefs.aliases[kind][key] || null;
      if (alias !== (before.aliases[kind][key] || null))
        await api("personal/" + path, {
          [kind === "packs" ? "key" : "nodeId"]: key,
          alias,
        });
    }
  if (before.theme !== prefs.theme || before.language !== prefs.language)
    await api("personal/preferences", {
      theme: prefs.theme,
      language: prefs.language,
    });
  persistedPrefs = structuredClone(prefs);
}
async function favorite(e, remove = false) {
  const key = identity(e);
  prefs.favorites = prefs.favorites.filter((x) => identity(x) !== key);
  if (!remove)
    prefs.favorites.push({
      nodeId: e.nodeId,
      packId: e.packId,
      name: e.name,
      nodeName: e.nodeName,
      address: e.address,
    });
  await savePrefs();
  notify(t(remove ? "removed" : "added"));
  render();
}
function addDialog() {
  const all = entries();
  const d = dialog(
    t("add"),
    `<p>${tr("选一个好用的功能，留在首页。", "Choose an app to keep on your home screen.")}</p><div class="dialog-list">${all.map((e) => `<div class="choice-row">${artwork(e)}<div><strong>${esc(title(e))}</strong><small>${esc(source(e))}</small></div><button class="secondary" data-add="${esc(identity(e))}" aria-label="${esc(t("add") + " " + title(e))}" ${prefs.favorites.some((x) => identity(x) === identity(e)) ? "disabled" : ""}>${prefs.favorites.some((x) => identity(x) === identity(e)) ? icon("check") : icon("plus")}</button></div>`).join("") || `<p>${t("noAppsDesc")}</p>`}</div>`,
  );
  d.querySelectorAll("[data-add]").forEach(
    (b) =>
      (b.onclick = () =>
        act(
          async () => {
            await favorite(all.find((x) => identity(x) === b.dataset.add));
            addDialog();
          },
          { refresh: false },
        )),
  );
}
function organizeDialog() {
  if (!prefs.favorites.length) {
    addDialog();
    return;
  }
  const d = dialog(
    t("edit"),
    `<div class="dialog-list">${prefs.favorites
      .map((ref, i) => {
        const e = resolve(ref);
        return `<div class="choice-row">${artwork(e)}<div><strong>${esc(title(e))}</strong><small>${esc(source(e))}</small></div><button class="secondary" data-order="${i}" data-top aria-label="${esc(t("pin") + " " + title(e))}" title="${t("pin")}" ${i === 0 ? "disabled" : ""}>⇈</button><button class="secondary" data-order="${i}" data-step="-1" aria-label="${esc(t("up") + " " + title(e))}" ${i === 0 ? "disabled" : ""}>↑</button><button class="secondary" data-order="${i}" data-step="1" aria-label="${esc(t("down") + " " + title(e))}" ${i === prefs.favorites.length - 1 ? "disabled" : ""}>↓</button></div>`;
      })
      .join("")}</div>`,
    actionButton(t("done"), "organize-done", true),
  );
  $("organize-done").onclick = () => d.close();
  d.querySelectorAll("[data-order]").forEach(
    (b) =>
      (b.onclick = () =>
        act(
          async () => {
            const from = Number(b.dataset.order),
              to = b.hasAttribute("data-top") ? 0 : from + Number(b.dataset.step),
              [e] = prefs.favorites.splice(from, 1);
            prefs.favorites.splice(to, 0, e);
            await savePrefs();
            render();
            organizeDialog();
            $("dialog")
              .querySelector(
                b.hasAttribute("data-top") ? `[data-order="${to}"]:not(:disabled)` : `[data-order="${to}"][data-step="${b.dataset.step}"]:not(:disabled)`,
              )
              ?.focus();
          },
          { refresh: false },
        )),
  );
}
function aliases(e) {
  const d = dialog(
    t("rename"),
    `<p>${t("aliasNote")}</p><div class="field"><label for="packAlias">${t("functionName")}</label><input id="packAlias" value="${esc(prefs.aliases?.packs?.[identity(e)] || "")}" placeholder="${esc(e.name)}" maxlength="80"></div><div class="field"><label for="nodeAlias">${t("sourceName")}</label><input id="nodeAlias" value="${esc(prefs.aliases?.nodes?.[e.nodeId] || "")}" placeholder="${esc(e.nodeName)}" maxlength="80"></div>`,
    actionButton(t("reset"), "alias-reset") +
      actionButton(t("save"), "alias-save", true),
  );
  async function store(reset) {
    prefs.aliases ||= { nodes: {}, packs: {} };
    prefs.aliases.packs[identity(e)] = reset ? "" : $("packAlias").value.trim();
    prefs.aliases.nodes[e.nodeId] = reset ? "" : $("nodeAlias").value.trim();
    await savePrefs();
    d.close();
    render();
    notify(t("saved"));
  }
  for (const id of ["packAlias", "nodeAlias"])
    $(id).onkeydown = (event) => {
      if (event.key === "Enter") {
        event.preventDefault();
        $("alias-save").click();
      }
    };
  $("alias-save").onclick = () => act(() => store(false), { refresh: false });
  $("alias-reset").onclick = () => act(() => store(true), { refresh: false });
}
let activeAppMenu = null;
function closeAppMenu(restoreFocus = true) {
  if (!activeAppMenu) return;
  const { element, trigger, outside } = activeAppMenu;
  activeAppMenu = null;
  document.removeEventListener("click", outside, true);
  trigger?.setAttribute("aria-expanded", "false");
  element.remove();
  if (restoreFocus && trigger?.isConnected)
    trigger.focus({ preventScroll: true });
}
function openAppMenu(items, trigger, point, label = tr("应用操作", "App actions")) {
  closeAppMenu(false);
  const element = document.createElement("div");
  element.className = "app-menu";
  element.setAttribute("role", "menu");
  element.setAttribute("aria-label", label);
  element.innerHTML = items.map((item, index) =>
    `<button role="${item.checked === undefined ? "menuitem" : "menuitemradio"}" ${item.checked === undefined ? "" : `aria-checked="${item.checked}"`} data-menu-index="${index}" class="${item.danger ? "danger" : ""}">${icon(item.icon)}<span>${esc(item.label)}</span>${item.checked ? icon("check") : ""}</button>`,
  ).join("");
  document.body.appendChild(element);
  trigger?.setAttribute("aria-expanded", "true");
  const margin = 8, gap = 4, rect = trigger?.getBoundingClientRect();
  let left = point ? point.x : (rect?.right || innerWidth) - element.offsetWidth;
  let top = point ? point.y : (rect?.bottom || margin) + gap;
  left = Math.max(margin, Math.min(left, innerWidth - element.offsetWidth - margin));
  if (top + element.offsetHeight > innerHeight - margin)
    top = point ? innerHeight - element.offsetHeight - margin : (rect?.top || margin) - element.offsetHeight - gap;
  element.style.left = `${Math.max(margin, left)}px`;
  element.style.top = `${Math.max(margin, top)}px`;
  const buttons = [...element.querySelectorAll('button[data-menu-index]')];
  const outside = event => {
    if (!element.contains(event.target) && event.target !== trigger) {
      event.preventDefault();
      event.stopPropagation();
      closeAppMenu(true);
    }
  };
  activeAppMenu = { element, trigger, outside };
  document.addEventListener("click", outside, true);
  buttons.forEach((button, index) => button.onclick = () => {
    closeAppMenu(true);
    items[index].run();
  });
  element.onkeydown = event => {
    const index = buttons.indexOf(document.activeElement);
    let next = null;
    if (event.key === "ArrowDown") next = (index + 1) % buttons.length;
    else if (event.key === "ArrowUp") next = (index - 1 + buttons.length) % buttons.length;
    else if (event.key === "Home") next = 0;
    else if (event.key === "End") next = buttons.length - 1;
    else if (event.key === "Escape") {
      event.preventDefault();
      closeAppMenu(true);
      return;
    } else if (event.key === "Tab") {
      closeAppMenu(false);
      return;
    }
    if (next !== null) {
      event.preventDefault();
      buttons[next].focus();
    }
  };
  buttons[0]?.focus({ preventScroll: true });
}
function menu(e, local = false, context = local ? "local" : "discover", trigger = document.activeElement, point = null) {
  const index = prefs.favorites.findIndex((x) => identity(x) === identity(e));
  const items = [];
  const add = (label, iconName, run, danger = false) => items.push({ label, icon: iconName, run, danger });
  if (local) {
    add(tr("分享功能包文件", "Share package file"), "upload", () => act(() => exportPack(e), { refresh: false }));
    add(tr("访问权限", "Access permissions"), "lock", () => permissionsDialog(e));
  }
  add(index < 0 ? t("add") : tr("移出常用", "Remove favorite"), "star", () =>
    act(() => favorite(e, index >= 0), { refresh: false }));
  add(t("rename"), "edit", () => aliases(e));
  if (!local) {
    add(tr("下载包文件", "Download package"), "download", () =>
      act(() => downloadRemote(e), { refresh: false }));
    if (e.access === "password")
      add(tr("忘记保存的密码", "Forget saved password"), "lock", () =>
        act(async () => {
          try {
            await api("node/forget", { nodeId: e.nodeId, packId: e.packId });
            notify(t("saved"));
          } catch (error) {
            if (!/系统密码库|password store/.test(error.message)) throw error;
            notify(tr(
              "本次访问凭据已清除。系统密码库暂不可用，无法确认已删除保存的密码；请解锁后重试。",
              "Session credentials were cleared. The system password store is unavailable, so saved-password deletion could not be confirmed. Unlock it and retry.",
            ), true);
          }
        }, { refresh: false }));
    if (context === "recent")
      add(tr("从最近访问移除", "Remove from recent"), "clock", () =>
        act(async () => {
          if (preview) {
            prefs.recent = prefs.recent.filter((r) => identity(r) !== identity(e));
            await savePrefs();
            render();
          } else await api("personal/remove-recent", { key: identity(e) });
        }));
  }
  if (local)
    add(t("uninstall"), "trash", () => confirmRemove(e), true);
  add(t("launch"), "play", () => launch(e));
  openAppMenu(items, trigger, point);
}
function permissionsDialog(e) {
  const d = dialog(
    tr("访问权限", "Access permissions") + " · " + title(e),
    `<label class="setting-row" for="permissions-publish"><span>${t("share")}</span><input id="permissions-publish" type="checkbox" ${(state.published || []).includes(e.id) ? "checked" : ""}></label><label class="setting-row" for="permissions-access"><span>${tr("访问方式", "Access")}</span><select id="permissions-access">${["public", "password", "closed"].map(value => `<option value="${value}" ${e.access === value ? "selected" : ""}>${t(value === "password" ? "protect" : value === "closed" ? "private" : "public")}</option>`).join("")}</select></label>`,
  );
  $("permissions-publish").onchange = () => act(async () => {
    const ids = new Set(state.published || []);
    if ($("permissions-publish").checked) ids.add(e.id); else ids.delete(e.id);
    await api("publish", { shared: state.running && state.shared, published: [...ids] });
    d.close();
  });
  $("permissions-access").onchange = () => {
    const value = $("permissions-access").value;
    d.close();
    accessDialog(e.id, value);
  };
  return d;
}
function confirmRemove(e) {
  const d = dialog(
    t("uninstall"),
    `<p>${tr("将卸载本机功能包", "Uninstall this local app")}: <strong>${esc(title(e))}</strong>。${tr("这会删除包文件及共享文件。浏览器保存的数据可能保留。可先导出包文件；导出不包含共享文件。", "This deletes the package and shared files. Browser data may remain. Package exports do not contain shared files.")}</p>`,
    actionButton(t("cancel"), "remove-cancel") +
      `<button class="danger" id="remove-confirm">${t("uninstall")}</button>`,
  );
  $("remove-cancel").onclick = () => d.close();
  $("remove-confirm").onclick = () =>
    act(async () => {
      await api("remove", { id: e.packId });
      d.close();
    });
}
function addressDialog() {
  const d = dialog(
    t("addAddress"),
    `<p>${tr("输入对方分享的节点地址。", "Enter the device address shared with you.")}</p><form id="address-form"><div class="field"><label for="address">${tr("节点地址", "Device address")}</label><input id="address" type="url" placeholder="http://192.0.2.2:19430/" required autofocus></div><div class="actions"><button class="primary">${tr("查看功能", "See apps")}${icon("arrow")}</button></div></form>`,
  );
  $("address-form").onsubmit = (e) => {
    e.preventDefault();
    act(async () => {
      const verified = await probe($("address").value);
      if (verified) {
        d.close();
        route = "discover";
      }
    });
  };
}
async function probe(address) {
  const node = await api("node/probe", { address });
  if (node.legacy) {
    const d = dialog(
      node.name || tr("公开网页", "Public page"),
      `<p>${tr("这个地址不提供可验证的节点身份。仅打开公开网页，不会发送已保存的密码。", "This address has no verifiable device identity. Open only its public page; saved passwords are never sent.")}</p>`,
      `<a class="primary" href="${esc(address)}" target="_blank" rel="noreferrer">${tr("打开公开目录", "Open public page")} ↗</a>`,
    );
    return false;
  }
  return true;
}
async function recordRecent(e, launchId) {
  if (!preview) {
    if (launchId) await api("launch/confirm", { launchId });
    return;
  }
  prefs.recent = [
    {
      nodeId: e.nodeId,
      packId: e.packId,
      name: e.name,
      nodeName: e.nodeName,
      address: e.address,
      lastOpened: new Date().toISOString(),
    },
    ...(prefs.recent || []).filter((x) => identity(x) !== identity(e)),
  ].slice(0, 20);
  await savePrefs();
}
function launch(e) {
  if (e.status === "closed") {
    notify(
      tr(
        "对方已关闭这个功能的访问。",
        "The owner has closed access to this app.",
      ),
      true,
    );
    return;
  }
  if (preview) {
    preview.launch(
      e,
      () => {
        act(
          async () => {
            await recordRecent(e);
            render();
          },
          { refresh: false },
        );
      },
      () => passwordDialog(e),
    );
    return;
  }
  if (e.local) {
    act(async () => {
      await api("local/open", { id: e.packId });
      await recordRecent(e);
      notify(tr("已在浏览器打开", "Opened in your browser"));
    });
    return;
  }
  const next = window.open("about:blank", "_blank");
  if (next) next.opener = null;
  act(async () => {
    try {
      const result = await api("node/open", {
        address: e.address,
        nodeId: e.nodeId,
        packId: e.packId,
      });
      if (result.passwordRequired) {
        if (next) next.close();
        passwordDialog(e, result);
        return;
      }
      if (!result.url)
        throw Error(
          tr("请重新查看节点后再打开。", "Refresh the device before opening."),
        );
      if (next) next.location.replace(result.url);
      else verifiedLink(e, result.url, result.launchId);
      await recordRecent(e, next ? result.launchId : null);
      if (result.warning) notify(friendly(result.warning), true);
    } catch (err) {
      if (next) next.close();
      throw err;
    }
  });
}
function verifiedLink(e, url, launchId) {
  const d = dialog(
    title(e),
    `<p>${tr("访问已确认，可以进入。", "Access confirmed. Ready to continue.")}</p>`,
    `<a class="primary" href="${esc(url)}" target="_blank" rel="noreferrer">${t("launch")} ↗</a>`,
  );
  d.querySelector("a").onclick = () =>
    act(async () => {
      await recordRecent(e, launchId);
      d.close();
    });
}
function passwordDialog(e, result = {}) {
  const d = dialog(
    title(e),
    `<p>${tr("输入此功能的访问密码。", "Enter this app’s access password.")}</p><div class="field"><label for="password">${tr("访问密码", "Access password")}</label><input id="password" type="password" autocomplete="current-password" autofocus></div><label class="switch-label u3"><input id="remember" type="checkbox">${tr("在系统凭据库中记住", "Remember in the system credential store")}</label><div id="trust-info" hidden><p class="u6">${tr("保存前，请与设备主人核对节点指纹：", "Before saving, compare this fingerprint with the device owner:")}</p><p class="fingerprint">${esc(e.nodeId)}</p><label class="switch-label u2"><input id="trust-confirm" type="checkbox">${tr("已核对指纹", "I have verified the fingerprint")}</label></div><p id="password-error" class="error-inline">${esc(result.warning ? friendly(result.warning) : "")}</p>`,
    actionButton(t("launch"), "password-open", true),
  );
  $("password").onkeydown = (event) => {
    if (event.key === "Enter") {
      event.preventDefault();
      $("password-open").click();
    }
  };
  $("remember").onchange = () => {
    $("trust-info").hidden = !$("remember").checked || e.trusted;
  };
  $("password-open").onclick = () => {
    const wantsRemember = $("remember").checked;
    if (wantsRemember && !e.trusted && !$("trust-confirm").checked) {
      $("password-error").textContent = tr(
        "请先核对并确认节点指纹。",
        "Verify the fingerprint first.",
      );
      return;
    }
    const next = preview ? null : window.open("about:blank", "_blank");
    if (next) next.opener = null;
    act(async () => {
      try {
        const remember = $("remember").checked;
        if (remember && !e.trusted) {
          if (!$("trust-confirm").checked) {
            $("password-error").textContent = tr(
              "请先核对并确认节点指纹。",
              "Verify the fingerprint first.",
            );
            return;
          }
          await api("node/trust", { address: e.address, nodeId: e.nodeId });
          e.trusted = true;
        }
        const opened = await api("node/open", {
          address: e.address,
          nodeId: e.nodeId,
          packId: e.packId,
          password: $("password").value || null,
          remember,
        });
        if (opened.passwordRequired) {
          if (next) next.close();
          $("password-error").textContent = opened.rejected
            ? tr("密码不正确，请重试。", "Incorrect password. Try again.")
            : tr("请输入访问密码。", "Enter an access password.");
          $("password").focus();
          return;
        }
        $("password").value = "";
        d.close();
        if (next) next.location.replace(opened.url);
        await recordRecent(e, next ? opened.launchId : null);
        if (preview) notify(tr("预览：功能已打开", "Preview: app opened"));
        else if (!next) verifiedLink(e, opened.url, opened.launchId);
        if (opened.warning) notify(friendly(opened.warning), true);
      } catch (err) {
        if (next) next.close();
        throw err;
      }
    });
  };
}
function downloadBlob(blob, name) {
  const url = URL.createObjectURL(blob),
    a = document.createElement("a");
  a.href = url;
  a.download = name + ".lanlet";
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}
async function downloadRemote(e, password) {
  const result = await api("node/export", {
    address: e.address,
    nodeId: e.nodeId,
    packId: e.packId,
    password: password || null,
  });
  if (result instanceof Blob) {
    downloadBlob(result, e.packId);
    $("dialog").close();
    notify(
      tr(
        "包文件已下载，可在本机安装。",
        "Package downloaded. You can install it on this device.",
      ),
    );
    return;
  }
  if (!result.passwordRequired)
    throw Error(tr("无法下载这个包文件。", "Unable to download this package."));
  const d = dialog(
    tr("下载包文件", "Download package"),
    `<p>${esc(title(e))} · ${tr("请输入访问密码。", "Enter the access password.")}</p><div class="field"><label for="download-password">${tr("访问密码", "Access password")}</label><input id="download-password" type="password" autocomplete="current-password"></div><p class="error-inline">${result.rejected ? tr("密码不正确，请重试。", "Incorrect password. Try again.") : ""}</p>`,
    actionButton(tr("下载", "Download"), "download-submit", true),
  );
  $("download-password").onkeydown = (event) => {
    if (event.key === "Enter") {
      event.preventDefault();
      $("download-submit").click();
    }
  };
  $("download-submit").onclick = () =>
    act(
      async () => {
        const password = $("download-password").value;
        $("download-password").value = "";
        await downloadRemote(e, password);
      },
      { refresh: false },
    );
}
async function exportPack(e) {
  const blob = await api("export?id=" + encodeURIComponent(e.packId));
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = e.packId + ".lanlet";
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
  notify(tr("已下载功能包，可将文件转发给对方", "Package downloaded. You can send the file to someone."));
}
async function shareAccessLink(e) {
  const showError = message => dialog(tr("分享访问链接", "Share access link") + " · " + title(e), `<p>${esc(message)}</p>`);
  const openNetwork = () => {
    route = "device"; render(); document.querySelector(".share-row").focus();
    notify(tr("请先开启网络共享", "Turn on network sharing first"));
  };
  const openPermissions = () => {
    permissionsDialog(e);
    $(e.access === "closed" ? "permissions-access" : "permissions-publish").focus();
    notify(tr("请在此处允许网络访问", "Allow network access here"));
  };
  if (!(state.running && state.shared)) { openNetwork(); return; }
  if (!(state.published || []).includes(e.id) || e.access === "closed") { openPermissions(); return; }
  let result;
  try { result = await api("share-link?id=" + encodeURIComponent(e.packId)); }
  catch (error) {
    if (error.code === "sharing-disabled") openNetwork();
    else if (["pack-not-published", "access-closed"].includes(error.code)) {
      openPermissions();
      if (error.code === "access-closed") $("permissions-access").focus();
    } else if (error.code === "no-lan-address") {
      showError(tr("暂时没有可分享的局域网地址。请连接局域网后重试。", "No shareable LAN address is available. Connect to a local network and retry."));
    } else showError(error.message);
    return;
  }
  let url;
  try {
    url = new URL(result.url);
    if ((e.access === "password" && url.protocol !== "https:") || !['http:', 'https:'].includes(url.protocol) || url.username || url.password || url.search || url.hash || /^(localhost|127\.|0\.0\.0\.0$|\[?::1\]?$)/i.test(url.hostname)) throw Error();
  } catch (_) { showError(tr("暂时没有可分享的局域网地址。请连接局域网后重试。", "No shareable LAN address is available. Connect to a local network and retry.")); return; }
  const d = dialog(tr("分享访问链接", "Share access link") + " · " + title(e), `<p>${e.access === "password" ? tr("对方打开后仍需输入访问密码。", "Recipients still need the access password.") : tr("同一网络中的设备可使用此链接。", "Devices on the same network can use this link.")}</p><div class="field"><label for="share-url">${tr("访问链接", "Access link")}</label><input id="share-url" readonly value="${esc(url.href)}"></div>`, actionButton(tr("复制链接", "Copy link"), "copy-link", true));
  $("copy-link").onclick = async () => {
    try { await navigator.clipboard.writeText(url.href); notify(tr("链接已复制", "Link copied")); d.close(); }
    catch (_) { $("share-url").focus(); $("share-url").select(); notify(tr("请复制已选中的链接", "Copy the selected link")); }
  };
}
function accessDialog(id, value) {
  if (value !== "password") {
    act(() => api("access", { id, access: value, password: null }));
    return;
  }
  const d = dialog(
    tr("设置访问密码", "Set access password"),
    `<p>${tr("密码至少 4 位，仅用于访问这个功能。", "Use at least 4 characters. This password protects this app.")}</p><div class="field"><label for="new-password">${tr("新密码", "New password")}</label><input id="new-password" type="password" minlength="4" autocomplete="new-password"></div>`,
    actionButton(t("save"), "save-password", true),
  );
  $("save-password").onclick = () =>
    act(async () => {
      if ($("new-password").value.length < 4)
        throw Error(tr("密码至少需要 4 位。", "Use at least 4 characters."));
      await api("access", {
        id,
        access: "password",
        password: $("new-password").value,
      });
      $("new-password").value = "";
      d.close();
    });
  d.addEventListener("close", () => render(), { once: true });
}
function bind() {
  document.querySelectorAll(".app-row,.favorite-tile:not(.add-tile)").forEach(row => {
    const more = row.querySelector(".row-more");
    const entry = () => entries().find((candidate) => identity(candidate) === more?.dataset.key) ||
      [...prefs.favorites, ...prefs.recent].map(resolve).find((candidate) => identity(candidate) === more?.dataset.key);
    const show = event => {
      event.preventDefault();
      more?.focus({ preventScroll: true });
      const point = event.type === "contextmenu" ? { x: event.clientX, y: event.clientY } : null;
      const selected = entry();
      if (selected) menu(selected, more.dataset.action === "local-menu", more.dataset.menuContext, more, point);
    };
    row.oncontextmenu = show;
    row.onkeydown = event => {
      if (event.key === "ContextMenu" || (event.shiftKey && event.key === "F10")) show(event);
    };
  });
  document.querySelectorAll(".app-main[data-key],.favorite-main[data-key]").forEach(button => {
    let timer, point;
    button.onpointerdown = event => {
      if (event.pointerType === "mouse") return;
      point = { x: event.clientX, y: event.clientY };
      timer = setTimeout(() => {
        suppressClickUntil = Date.now() + 700;
        const more = button.closest(".app-row,.favorite-tile").querySelector(".row-more");
        const selected = entries().find(candidate => identity(candidate) === more.dataset.key) ||
          [...prefs.favorites, ...prefs.recent].map(resolve).find(candidate => identity(candidate) === more.dataset.key);
        more.focus({ preventScroll: true });
        if (selected) menu(selected, more.dataset.action === "local-menu", more.dataset.menuContext, more, point);
      }, 550);
    };
    for (const name of ["onpointerup", "onpointercancel", "onpointermove"]) button[name] = () => clearTimeout(timer);
  });
  document.querySelectorAll("[data-node-toggle]").forEach(button => button.onclick = () => {
    const id = button.dataset.nodeToggle; expandedNodes.has(id) ? expandedNodes.delete(id) : expandedNodes.add(id); render();
  });
  document.querySelectorAll("[data-setting]").forEach(button => button.onclick = () => settingDialog(button.dataset.setting, button));
  document.querySelectorAll("[data-drag-key]").forEach((card) => {
    card.ondragstart = (event) => {
      event.dataTransfer.setData("text/plain", card.dataset.dragKey);
      event.dataTransfer.effectAllowed = "move";
    };
    card.ondragover = (event) => {
      event.preventDefault();
      event.dataTransfer.dropEffect = "move";
      card.classList.add("drag-over");
    };
    card.ondragleave = () => card.classList.remove("drag-over");
    card.ondrop = (event) => {
      event.preventDefault();
      card.classList.remove("drag-over");
      const key = event.dataTransfer.getData("text/plain"),
        target = card.dataset.dragKey;
      if (key === target || !prefs.favorites.some((e) => identity(e) === key))
        return;
      act(
        async () => {
          const from = prefs.favorites.findIndex((e) => identity(e) === key),
            to = prefs.favorites.findIndex((e) => identity(e) === target),
            [entry] = prefs.favorites.splice(from, 1);
          prefs.favorites.splice(to, 0, entry);
          await savePrefs();
          render();
        },
        { refresh: false },
      );
    };
  });
  document.querySelectorAll("[data-route]").forEach(
    (b) =>
      (b.onclick = () => {
        route = b.dataset.route;
        query = "";
        homeSearch = false;
        showAllRecent = false;
        $("notice").hidden = true;
        if (route === "settings" && !preview) {
          startupBusy = true;
          startupError = null;
        }
        render();
        if (route === "settings" && !preview) void refreshStartup();
        const heading = $("page-title");
        heading.tabIndex = -1;
        heading.focus({ preventScroll: true });
        $("content").scrollTop = 0;
      }),
  );
  document.querySelectorAll("[data-filter]").forEach(
    (b) =>
      (b.onclick = () => {
        filter = b.dataset.filter;
        render();
      }),
  );
  if ($("search"))
    $("search").oninput = (e) => {
      const start = e.target.selectionStart;
      query = e.target.value;
      render();
      $("search").focus();
      $("search").setSelectionRange(start, start);
    };
  document.querySelectorAll("[data-action]").forEach(
    (b) =>
      (b.onclick = () => {
        if (Date.now() < suppressClickUntil && b.dataset.action === "launch") return;
        const key = b.dataset.key;
        const e =
          entries().find((x) => identity(x) === key) ||
          [...prefs.favorites, ...prefs.recent]
            .map(resolve)
            .find((x) => identity(x) === key);
        switch (b.dataset.action) {
          case "share-link":
            act(() => shareAccessLink(e), { refresh: false });
            break;
          case "favorite":
            act(() => favorite(e, prefs.favorites.some(ref => identity(ref) === identity(e))), { refresh: false });
            break;
          case "home-search":
            homeSearch = !homeSearch; if (!homeSearch) query = ""; render(); $("search")?.focus();
            break;
          case "recent-more":
            showAllRecent = !showAllRecent; render();
            break;
          case "toggle-share":
            act(async () => {
              const next = !(state.running && state.shared);
              if (next && !state.running) await api("start", {});
              await api("publish", { shared: next, published: state.published || [] });
            });
            break;
          case "launch":
            launch(e);
            break;
          case "menu":
            menu(e, false, b.dataset.menuContext, b);
            break;
          case "local-menu":
            menu(e, true, b.dataset.menuContext, b);
            break;
          case "add":
            addDialog();
            break;
          case "organize":
            organizeDialog();
            break;
          case "address":
            addressDialog();
            break;
          case "refresh":
            act(async () => {
              for (const n of state.knownNodes || [])
                try {
                  await api("node/probe", { address: n.address });
                } catch (_) {}
              await Promise.all(
                entries()
                  .filter((e) => !e.local)
                  .map((e) =>
                    api("node/verify", {
                      address: e.address,
                      nodeId: e.nodeId,
                      packId: e.packId,
                    }).catch(() => {}),
                  ),
              );
              notify(tr("状态已刷新", "Status refreshed"));
            });
            break;
          case "probe":
            act(() => probe(b.dataset.address));
            break;
          case "network":
            act(() => api(state.running ? "stop" : "start", {}));
            break;
          case "startup-refresh":
            void refreshStartup();
            break;
          case "toggle-startup":
            void setStartup(startupStatus?.enabled !== true);
            break;
          case "cleanup-startup":
            void setStartup(false);
            break;
          case "install":
            $("install").click();
            break;
          case "export":
            act(() => exportPack(e), { refresh: false });
            break;
        }
      }),
  );
  document.querySelectorAll("[data-publish]").forEach(
    (c) =>
      (c.onchange = () =>
        act(async () => {
          const ids = new Set(state.published || []);
          if (c.checked) ids.add(c.dataset.publish);
          else ids.delete(c.dataset.publish);
          await api("publish", { shared: ids.size > 0, published: [...ids] });
        })),
  );
  document
    .querySelectorAll("[data-access]")
    .forEach(
      (s) => (s.onchange = () => accessDialog(s.dataset.access, s.value)),
    );
  if ($("install"))
    $("install").onchange = () =>
      act(async () => {
        const file = $("install").files[0];
        if (file)
          await api(
            "install?name=" + encodeURIComponent(file.name),
            file,
            true,
          );
        notify(t("saved"));
      });
  for (const name of ["theme", "language"])
    if ($(name))
      $(name).onchange = () => {
        const value = $(name).value;
        act(
          async () => {
            prefs[name] = value;
            await savePrefs();
            render();
          },
          { refresh: false },
        );
      };
  if ($("name-form"))
    $("name-form").onsubmit = (e) => {
      e.preventDefault();
      act(() => api("name", { name: $("nodeName").value }));
    };
  if ($("community-form"))
    $("community-form").onsubmit = (e) => {
      e.preventDefault();
      act(() => api("community", { url: $("communityUrl").value }));
    };
}
async function load(initial = false) {
  if (busy) return;
  busy = true;
  try {
    state = await api("state");
    if (state.personal) prefs = readPersonal(state.personal);
    else if (state.experience)
      prefs = {
        ...prefs,
        ...state.experience,
        aliases: { nodes: {}, packs: {}, ...state.experience.aliases },
      };
    render();
    if (initial && !preview && state.firstLaunchPending)
      await api("first-launch", {});
    if (state.runtimeError && route === "device")
      notify(
        tr("部分本机功能暂时无法启动：", "Some local apps could not start: ") +
          friendly(state.runtimeError),
        true,
      );
    if (state.personalError && route === "home")
      notify(
        tr(
          "个人设置暂时无法读取；原数据已保留。",
          "Personal settings could not be read; existing data was preserved.",
        ),
        true,
      );
  } catch (e) {
    if (!state) {
      $("app").innerHTML =
        `<main class="connection-error panel"><h1>Lanlet</h1><p>${esc(e.message)}</p><button class="primary" id="retry">${t("refresh")}</button></main>`;
      $("retry").onclick = () => act(() => load(true), { refresh: false });
    }
    throw e;
  } finally {
    busy = false;
  }
}
matchMedia("(prefers-color-scheme: dark)").addEventListener(
  "change",
  applyTheme,
);
window.addEventListener("focus", () => {
  if (
    !preview &&
    state &&
    route === "settings" &&
    !startupBusy &&
    !acting
  )
    void refreshStartup();
});
act(() => load(true), { refresh: false });
// Keep credentials and unsaved dialogs intact while refreshing live availability.
setInterval(async () => {
  if (
    document.hidden ||
    $("dialog").open ||
    activeAppMenu ||
    document.activeElement?.matches("input,select") ||
    busy ||
    acting
  )
    return;
  try {
    const fresh = await api("state");
    if (JSON.stringify(fresh) === JSON.stringify(state)) return;
    state = fresh;
    void syncPackArtwork();
    if (state.personal) prefs = readPersonal(state.personal);
    if (["home", "discover"].includes(route)) render();
  } catch (_) {}
}, 5000);
