'use strict';
const APP_VERSION = '0.5.9';
const APP_BUILD = 26;
const $ = id => document.getElementById(id);
const host = window.chrome?.webview;
const frame = $('call').querySelector('iframe');
const selected = new Map(), drafts = new Map(), entries = new Map(), roomNodes = new Map(), contactCache = new Map();
const loadedAvatars = new Set();
let server, token, user, restricted, ws, retry, alertTimer, queryTimer, pendingCall;
let rooms = [], directory = [], orgGroups = [], sideTab = 'rooms', selectedContactPid = null, selectedContactData = null, profileTarget = null, current, generation = 0, loadId = 0, roomRequest = 0;
let adminGroups = [], adminUsers = [], adminWhitelist = [], adminTab = 'groups', adminTokenLive = '';
let hasMore = false, reading = 0, reconnects = 0, looking = 0, dirRequest = 0;
let pendingUpdate = null, avStream = null, avAudioCtx = null, avMeterTimer = null;
let authMode = 'login', editingField = null, uploadingAvatar = false;
let codeCooldown = 0, codeTimer = null;
let captcha = null, captchaVerified = false, captchaX = 0, draggingCaptcha = false;
let readCursors = new Map(), replyTarget = null, highlightTimer = null;
let threadSearchHits = [], threadSearchIdx = 0, warmingCache = false;
let connOnline = false, connLabel = '连接中', pendingPasteFile = null, pendingPasteUrl = '', dragDepth = 0;
let customStickers = [], emojiTab = 'default', uploadingSticker = false;
let groupDrawerOpen = false, gdRemoveMode = false, dismissedAnnKey = '';
const groupAddSelected = new Map();
const localImageCache = new Map();
const pendingHdUploads = new Map();
const pendingVideoUploads = new Map();
const pendingNotifCounts = new Map();
let tempMsgSeq = 0;

/* ---------- 私有高清图片授权缓存与 SHA-256 完整性校验 ---------- */
const AuthMediaCache = (() => {
  const MAX_ENTRIES = 150;
  const cache = new Map();      // key -> { blobUrl, blob, sizeBytes, sha256, mimeType }
  const inflight = new Map();   // key -> Promise<entry>

  function fullUrl(apiPath) {
    if (!apiPath) return '';
    if (/^https?:\/\//i.test(apiPath)) return apiPath;
    const base = String(server || '').replace(/\/+$/, '');
    return base + (apiPath.startsWith('/') ? apiPath : '/' + apiPath);
  }

  function touch(key, entry) {
    cache.delete(key);
    cache.set(key, entry);
    while (cache.size > MAX_ENTRIES) {
      const oldestKey = cache.keys().next().value;
      const old = cache.get(oldestKey);
      cache.delete(oldestKey);
      if (old?.blobUrl) { try { URL.revokeObjectURL(old.blobUrl); } catch {} }
    }
  }

  async function sha256Hex(arrayBuffer) {
    if (!window.crypto?.subtle) return '';
    const digest = await crypto.subtle.digest('SHA-256', arrayBuffer);
    return Array.from(new Uint8Array(digest)).map(b => b.toString(16).padStart(2, '0')).join('');
  }

  async function fetchEntry(apiPath, opts = {}) {
    const key = String(apiPath || '');
    if (!key) throw Error('无效的图片路径');
    const cached = cache.get(key);
    if (cached && !opts.force) {
      touch(key, cached);
      return cached;
    }
    if (!opts.force && inflight.has(key)) return inflight.get(key);

    const task = (async () => {
      const headers = {};
      if (token) headers.Authorization = token;
      const res = await fetch(fullUrl(key), { headers, credentials: 'omit', cache: 'default' });
      if (!res.ok) {
        let msg = `图片读取失败 (${res.status})`;
        try {
          const j = await res.json();
          if (j?.message) msg = j.message;
        } catch {}
        const err = Error(msg);
        err.status = res.status;
        throw err;
      }
      const total = Number(res.headers.get('Content-Length') || 0);
      const serverSha = (res.headers.get('X-Image-Sha256') || '').trim().toLowerCase();
      const mimeType = res.headers.get('Content-Type') || 'application/octet-stream';
      let buf;
      if (opts.onProgress && res.body?.getReader) {
        const reader = res.body.getReader();
        const chunks = [];
        let loaded = 0;
        while (true) {
          const { done, value } = await reader.read();
          if (done) break;
          chunks.push(value);
          loaded += value.byteLength;
          opts.onProgress(loaded, total);
        }
        const merged = new Uint8Array(loaded);
        let off = 0;
        for (const c of chunks) { merged.set(c, off); off += c.byteLength; }
        buf = merged.buffer;
      } else {
        buf = await res.arrayBuffer();
      }
      let actualSha = '';
      let verified = false;
      if (opts.verifySha256) {
        actualSha = await sha256Hex(buf);
        const expected = (opts.expectedSha256 || serverSha || '').trim().toLowerCase();
        if (expected && actualSha && actualSha !== expected) {
          throw Error('原图完整性校验失败（SHA-256 不一致），请重新下载');
        }
        verified = Boolean(expected && actualSha && actualSha === expected);
      }
      const blob = new Blob([buf], { type: mimeType });
      const blobUrl = URL.createObjectURL(blob);
      const entry = {
        blobUrl,
        blob,
        sizeBytes: buf.byteLength,
        sha256: actualSha || serverSha,
        verified,
        mimeType,
      };
      touch(key, entry);
      return entry;
    })();

    inflight.set(key, task);
    try {
      return await task;
    } finally {
      inflight.delete(key);
    }
  }

  return {
    getCachedUrl(apiPath) { return cache.get(String(apiPath || ''))?.blobUrl || ''; },
    async resolveUrl(apiPath, opts = {}) { return (await fetchEntry(apiPath, opts)).blobUrl; },
    async fetchBlob(apiPath, opts = {}) { return (await fetchEntry(apiPath, opts)).blob; },
    async fetchVariantWithVerify(apiPath, expectedSha256, onProgress) {
      return fetchEntry(apiPath, { verifySha256: true, expectedSha256, onProgress });
    },
    clear() {
      for (const e of cache.values()) {
        if (e?.blobUrl) { try { URL.revokeObjectURL(e.blobUrl); } catch {} }
      }
      cache.clear();
      inflight.clear();
    },
  };
})();
let multiSelectMode = false;
const multiSelectedIds = new Set();
let forwardMessages = [];
let hiddenMsgIds = new Set();

/* ---------- 本地 IndexedDB 消息全文索引 ---------- */
const LocalStore = (() => {
  const DB_NAME = 'wenhe_chat_local_v1';
  const STORE = 'messages';
  const MAX_PER_CONV = 2000;
  let db = null;
  let accountKey = '';
  const byConv = new Map();

  function openDb() {
    if (db) return Promise.resolve(db);
    if (!window.indexedDB) return Promise.resolve(null);
    return new Promise(resolve => {
      try {
        const req = indexedDB.open(DB_NAME, 1);
        req.onupgradeneeded = () => {
          const d = req.result;
          if (!d.objectStoreNames.contains(STORE)) {
            const os = d.createObjectStore(STORE, { keyPath: ['accountKey', 'conversationId', 'id'] });
            os.createIndex('byAccount', 'accountKey', { unique: false });
          }
        };
        req.onsuccess = () => { db = req.result; resolve(db); };
        req.onerror = () => resolve(null);
      } catch { resolve(null); }
    });
  }

  async function init(key) {
    accountKey = key || '';
    byConv.clear();
    if (!accountKey) return;
    const d = await openDb();
    if (!d) return;
    await new Promise(resolve => {
      try {
        const tx = d.transaction(STORE, 'readonly');
        const idx = tx.objectStore(STORE).index('byAccount');
        const req = idx.getAll(IDBKeyRange.only(accountKey));
        req.onsuccess = () => {
          for (const rec of (req.result || [])) {
            if (!byConv.has(rec.conversationId)) byConv.set(rec.conversationId, new Map());
            byConv.get(rec.conversationId).set(rec.id, rec);
          }
          resolve();
        };
        req.onerror = () => resolve();
      } catch { resolve(); }
    });
  }

  function upsert(convId, list) {
    if (!accountKey || !convId || !list?.length) return;
    if (!byConv.has(convId)) byConv.set(convId, new Map());
    const map = byConv.get(convId);
    const toWrite = [];
    for (const m of list) {
      if (!m || !m.id || m.id <= 0) continue;
      const rec = { ...m, accountKey, conversationId: convId };
      map.set(m.id, rec);
      toWrite.push(rec);
    }
    if (map.size > MAX_PER_CONV) {
      const ids = [...map.keys()].sort((a, b) => a - b);
      for (let i = 0; i < map.size - MAX_PER_CONV; i++) map.delete(ids[i]);
    }
    if (db && toWrite.length) {
      try {
        const tx = db.transaction(STORE, 'readwrite');
        const os = tx.objectStore(STORE);
        for (const rec of toWrite) os.put(rec);
      } catch {}
    }
  }

  function markRecalled(convId, msgId, recalledAt) {
    const map = byConv.get(convId);
    if (!map) return;
    const toWrite = [];
    const existing = map.get(msgId);
    if (existing) {
      const updated = { ...existing, content: '', imageUrl: null, recalled: true, recalledAt: recalledAt || new Date().toISOString() };
      map.set(msgId, updated);
      toWrite.push(updated);
    }
    for (const [id, m] of map) {
      if (m.replyTo && m.replyTo.id === msgId && !m.replyTo.recalled) {
        const updated = { ...m, replyTo: { ...m.replyTo, content: '', recalled: true } };
        map.set(id, updated);
        toWrite.push(updated);
      }
    }
    if (db && toWrite.length) {
      try {
        const tx = db.transaction(STORE, 'readwrite');
        const os = tx.objectStore(STORE);
        for (const rec of toWrite) os.put(rec);
      } catch {}
    }
  }

  function hasConv(convId) { return (byConv.get(convId)?.size || 0) > 0; }

  function buildSnippet(text, token, maxLen = 68) {
    const clean = String(text || '').replace(/\s+/g, ' ').trim();
    if (clean.length <= maxLen) return clean;
    const idx = clean.toLowerCase().indexOf(token.toLowerCase());
    if (idx < 0 || idx < maxLen / 2) return clean.slice(0, maxLen) + '…';
    const start = Math.max(0, idx - 18);
    const end = Math.min(clean.length, start + maxLen);
    return (start > 0 ? '…' : '') + clean.slice(start, end) + (end < clean.length ? '…' : '');
  }

  function search(rawQuery, convId = null, limit = 50) {
    const tokens = String(rawQuery || '').trim().toLowerCase().split(/\s+/).filter(Boolean);
    if (!tokens.length) return [];
    const hits = [];
    const ids = convId != null ? [convId] : [...byConv.keys()];
    for (const cid of ids) {
      const map = byConv.get(cid);
      if (!map) continue;
      for (const m of map.values()) {
        if (!m.id || m.id <= 0 || m.recalled || m.kind === 'system') continue;
        const text = m.kind === 'image' ? '[图片] ' + (m.content || '')
          : (m.kind === 'sticker' ? '[动画表情]'
            : (m.kind === 'video' ? '[视频]'
              : (m.kind === 'voice' ? '[语音]'
                : (m.kind === 'file' ? '[文件] ' + (m.content || '') : (m.content || '')))));
        const hay = (text + ' ' + (m.senderName || '')).toLowerCase();
        if (!tokens.every(t => hay.includes(t))) continue;
        hits.push({ conversationId: cid, message: m, snippet: buildSnippet(text, tokens[0]), tokens });
      }
    }
    hits.sort((a, b) => {
      const ta = new Date(a.message.createdAt || 0).getTime();
      const tb = new Date(b.message.createdAt || 0).getTime();
      return tb !== ta ? tb - ta : b.message.id - a.message.id;
    });
    return hits.slice(0, limit);
  }

  async function clearAccount() {
    const key = accountKey;
    byConv.clear();
    accountKey = '';
    if (!key || !db) return;
    await new Promise(resolve => {
      try {
        const tx = db.transaction(STORE, 'readwrite');
        const os = tx.objectStore(STORE);
        const req = os.index('byAccount').openCursor(IDBKeyRange.only(key));
        req.onsuccess = () => {
          const cur = req.result;
          if (cur) { cur.delete(); cur.continue(); }
          else resolve();
        };
        req.onerror = () => resolve();
      } catch { resolve(); }
    });
  }

  async function clearConv(convId) {
    byConv.delete(convId);
    if (!accountKey || !db) return;
    await new Promise(resolve => {
      try {
        const tx = db.transaction(STORE, 'readwrite');
        const os = tx.objectStore(STORE);
        const req = os.index('byAccount').openCursor(IDBKeyRange.only(accountKey));
        req.onsuccess = () => {
          const cur = req.result;
          if (cur) {
            if (cur.value?.conversationId === convId) cur.delete();
            cur.continue();
          } else resolve();
        };
        req.onerror = () => resolve();
      } catch { resolve(); }
    });
  }

  return { init, upsert, markRecalled, hasConv, search, clearConv, clearAccount };
})();

function node(tag, text, className) {
  const el = document.createElement(tag);
  if (text != null) el.textContent = text;
  if (className) el.className = className;
  return el;
}
function icon(name) {
  const ns = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(ns,'svg');
  const use = document.createElementNS(ns,'use');
  use.setAttribute('href','#' + name + 'Icon');
  svg.setAttribute('aria-hidden','true');
  svg.append(use);
  return svg;
}
const initials = new Intl.Segmenter('zh', { granularity:'grapheme' });
function avatarThumb(url) {
  if (!url || !/^https:\/\/[a-z0-9-]+\.oss-cn-beijing\.aliyuncs\.com\/[^?]+$/i.test(url)) return url || '';
  return url + '?x-oss-process=image/resize,m_fill,w_256,h_256/quality,q_82';
}
function chatImageThumb(url, maxLongEdge = 0) {
  if (!url) return '';
  if (localImageCache.has(url)) return localImageCache.get(url);
  // 聊天图片直接加载无损原图，彻底杜绝二次有损 WebP 压缩与长边裁切造成的文字模糊；
  // 仅对表情面板里的小尺寸格栅缩略图（<= 320px）做轻量缩放。
  if (!maxLongEdge || maxLongEdge > 360 || /^blob:/i.test(url) || /\?/.test(url) || /\.gif$/i.test(url)) {
    return url;
  }
  if (/^https:\/\/wenheblue\.cn\/oss-img\/chat\//i.test(url)) {
    return url + `?x-oss-process=image/resize,l_${maxLongEdge},limit_1/quality,q_92`;
  }
  return url;
}
function formatVideoDur(raw) {
  const sec = Math.max(0, Math.round(Number(raw) || 0));
  if (!sec) return '视频';
  const m = Math.floor(sec / 60);
  const s = sec % 60;
  return `${m}:${String(s).padStart(2, '0')}`;
}
function loadHiddenMsgIds() {
  hiddenMsgIds = new Set();
  if (!user?.pid) return;
  try {
    const raw = JSON.parse(localStorage.getItem('wenhe_hidden_msgs_' + user.pid) || '[]');
    if (Array.isArray(raw)) raw.forEach(id => hiddenMsgIds.add(Number(id)));
  } catch {}
}
function saveHiddenMsgIds() {
  if (!user?.pid) return;
  try {
    const arr = [...hiddenMsgIds].slice(-1000);
    localStorage.setItem('wenhe_hidden_msgs_' + user.pid, JSON.stringify(arr));
  } catch {}
}
function preloadAvatars(urls) {
  for (const raw of urls) {
    const thumb = avatarThumb(raw);
    if (!thumb || loadedAvatars.has(thumb)) continue;
    const pre = new Image();
    pre.referrerPolicy = 'no-referrer';
    pre.onload = () => loadedAvatars.add(thumb);
    pre.src = thumb;
  }
}
function groupCollageRows(count) {
  const n = Math.max(0, Math.min(9, count));
  const map = { 0:[], 1:[1], 2:[2], 3:[1,2], 4:[2,2], 5:[2,3], 6:[3,3], 7:[1,3,3], 8:[2,3,3], 9:[3,3,3] };
  return map[n] || [3,3,3];
}
function groupMembersAvKey(members) {
  if (!Array.isArray(members) || !members.length) return '';
  return members.slice(0, 9).map(m => (m.pid || m.name || '') + ':' + avatarThumb(m.avatarUrl)).join(',');
}
function avatar(name, url, group = false, members = null) {
  const thumb = avatarThumb(url);
  if (group && !/^https:\/\//i.test(thumb) && Array.isArray(members) && members.length > 0) {
    const picked = members.slice(0, 9);
    const rows = groupCollageRows(picked.length);
    const cols = picked.length <= 1 ? 1 : (picked.length <= 4 ? 2 : 3);
    const wrap = node('span', null, 'avatar group groupCollage');
    wrap.style.setProperty('--cols', String(cols));
    wrap.setAttribute('aria-hidden', 'true');
    let cursor = 0;
    for (const cnt of rows) {
      const rowEl = node('span', null, 'gcRow');
      for (let i = 0; i < cnt; i++) {
        const mem = picked[cursor++];
        const mLabel = (mem?.name || mem?.groupNickname || '?').trim() || '?';
        let mTone = 0;
        for (const ch of mLabel) mTone = (mTone * 31 + ch.codePointAt(0)) % 6;
        const tile = node('span', null, 'gcTile tone' + mTone);
        tile.append(initials.segment(mLabel).containing(0).segment);
        const mThumb = avatarThumb(mem?.avatarUrl);
        if (/^https:\/\//i.test(mThumb)) {
          const img = node('img');
          img.alt = '';
          img.referrerPolicy = 'no-referrer';
          img.decoding = loadedAvatars.has(mThumb) ? 'sync' : 'async';
          img.loading = 'eager';
          if (loadedAvatars.has(mThumb)) img.classList.add('ready');
          img.onload = () => { loadedAvatars.add(mThumb); img.classList.add('ready'); };
          img.onerror = () => img.remove();
          img.src = mThumb;
          if (img.complete && img.naturalWidth > 0) { loadedAvatars.add(mThumb); img.classList.add('ready'); }
          tile.append(img);
        }
        rowEl.append(tile);
      }
      wrap.append(rowEl);
    }
    return wrap;
  }
  const label = name?.trim() || '?';
  // 与移动端使用相同的 Unicode 码点计算，保证联系人跨端颜色一致。
  let tone = 0;
  for (const c of label) tone = (tone * 31 + c.codePointAt(0)) % 6;
  const el = node('span',null,'avatar tone' + tone + (group ? ' group' : ''));
  el.setAttribute('aria-hidden','true');
  el.append(group ? icon('group') : initials.segment(label).containing(0).segment);
  if (/^https:\/\//i.test(thumb)) {
    const img = node('img', null, 'avatarImg');
    img.alt = '';
    img.referrerPolicy = 'no-referrer';
    img.decoding = loadedAvatars.has(thumb) ? 'sync' : 'async';
    img.loading = 'eager';
    if (loadedAvatars.has(thumb)) img.classList.add('ready');
    img.onload = () => { loadedAvatars.add(thumb); img.classList.add('ready'); };
    img.onerror = () => img.remove();
    img.src = thumb;
    el.dataset.src = thumb;
    el.append(img);
  }
  return el;
}
function chatIdOf(pid) {
  const clean = String(pid || '').replace(/-/g, '').toUpperCase();
  return clean ? 'WH-' + clean.slice(0, 8) : '';
}
function genderText(g) {
  return g === 'male' ? '男' : g === 'female' ? '女' : g === 'other' ? '其他' : '';
}
function setConnStatus(online, label) {
  connOnline = Boolean(online);
  connLabel = label;
  if ($('status')) {
    $('status').textContent = label;
    $('status').className = connOnline ? 'online' : '';
  }
  if ($('statusDot')) $('statusDot').classList.toggle('online', connOnline);
  if ($('profileConnState')) $('profileConnState').textContent = label;
  const nick = user?.nickname || user?.name || '个人信息';
  if ($('profileBar')) $('profileBar').title = nick + ' · ' + label;
}
function renderMyProfile() {
  if (!user) return;
  const nick = user.nickname || user.name || '未命名';
  if ($('me')) $('me').textContent = nick;
  $('myAvatar').replaceChildren(avatar(nick, user.avatarUrl));
  if ($('profileBar')) $('profileBar').title = nick + ' · ' + connLabel;
  paintMyProfile();
}
function paintMyProfile() {
  if (!user) return;
  const nick = user.nickname || user.name || '未命名';
  if ($('mePreview')) $('mePreview').replaceChildren(avatar(nick, user.avatarUrl));
  if ($('valNickname')) $('valNickname').textContent = nick;
  if ($('meChatId')) $('meChatId').textContent = user.chatId || chatIdOf(user.pid);
  if ($('valGender')) $('valGender').textContent = genderText(user.gender) || '保密';
  if ($('valRegion')) $('valRegion').textContent = user.region || '未设置';
  if ($('valBio')) $('valBio').textContent = user.bio || '未设置';
  if ($('valGroup')) $('valGroup').textContent = user.groupName || '未分组';
}
async function copyText(text, label = '已复制') {
  if (!text) return;
  try { await navigator.clipboard.writeText(text); toast(label); }
  catch { toast('复制失败，请手动选中复制'); }
}
function toast(message, duration = 3400) {
  $('toast').textContent = message;
  $('toast').showPopover();
  clearTimeout(alertTimer);
  alertTimer = setTimeout(() => $('toast').hidePopover(), duration);
}
function diagnose(origin) {
  if (!host || !origin) return Promise.resolve('network');
  return new Promise(resolve => {
    const timer = setTimeout(() => { host.removeEventListener('message', onMsg); resolve('network'); }, 6000);
    function onMsg(e) {
      if (typeof e.data !== 'string' || !e.data.startsWith('diag:')) return;
      clearTimeout(timer);
      host.removeEventListener('message', onMsg);
      resolve(e.data.slice(5));
    }
    host.addEventListener('message', onMsg);
    host.postMessage('diagnose:' + origin);
  });
}
function report(err) {
  toast(err.name === 'TimeoutError' ? '连接超时，请检查网络' :
    err instanceof TypeError ? '连接失败，请检查代理、网络或服务端版本' : err.message, 5200);
}
function handle(fn) {
  return async event => {
    try { await fn(event); } catch (err) { report(err); }
  };
}
function click(id, fn) { $(id).onclick = handle(fn); }
function notify(text) {
  if ($('alerts').checked) host?.postMessage('notify:' + text);
}
function time(date, short = false) {
  if (!date) return '';
  const d = new Date(date);
  if (!Number.isFinite(+d)) return '';
  const now = new Date();
  const day = dt => Date.UTC(dt.getFullYear(),dt.getMonth(),dt.getDate());
  const gap = (day(now) - day(d)) / 86400000;
  const clock = d.toLocaleTimeString('zh-CN',{hour:'2-digit', minute:'2-digit',hour12:false});
  if (!gap) return short ? clock : '今天 ' + clock;
  if (gap === 1) return short ? '昨天' : '昨天 ' + clock;
  if (short && gap > 1 && gap < 7) return '星期' + '日一二三四五六'[d.getDay()];
  const label = d.getFullYear() === now.getFullYear() ?
    (d.getMonth()+1) + '月' + d.getDate() + '日' : d.toLocaleDateString('zh-CN');
  return short ? label : label + ' ' + clock;
}
async function api(path, body, options = {}) {
  const { method = body ? 'POST' : 'GET', admin, binary, auth = true } = options;
  const headers = {};
  const form = body instanceof FormData;
  if (token && !admin && auth) headers.Authorization = token;
  if (admin) {
    const isLocal = /^http:\/\/(127\.0\.0\.1|localhost)(:|\/|$)/.test(server || '');
    if (!server.startsWith('https://') && !isLocal) throw Error('仅允许在 HTTPS 下管理权限');
    headers['X-Chat-Admin-Token'] = admin;
  }
  if (body && !form) headers['Content-Type'] = 'application/json';
  const gen = generation;
  let res;
  try {
    res = await fetch(server + '/api/' + path, {
      method, headers, body:form ? body : JSON.stringify(body), credentials:'omit',
      cache:'no-store', redirect:'error', signal:AbortSignal.timeout(form || binary ? 120000 : 15000)
    });
  } catch (err) {
    if (err instanceof TypeError && host && server) {
      const reason = await diagnose(server);
      if (reason === 'cors') throw Error('服务端版本过低或未放行桌面端来源，请先升级服务端');
      throw Error('连接失败，请检查代理、网络或服务器地址');
    }
    throw err;
  }
  if (gen !== generation) throw Error('会话已结束');
  if (res.status === 401) {
    if (token) logout(false);
    throw Error('登录已失效，请重新登录');
  }
  if (res.status === 413) throw Error('文件超过服务器限制');
  if (binary && res.ok && res.headers.get('Content-Type')?.startsWith('application/octet-stream')) return res.blob();
  const result = await res.json().catch(() => { throw Error('服务不可用，请检查服务器地址和版本'); });
  if (!res.ok || result.code !== 0) throw Error(result.message || '请求失败');
  return result.data;
}
function chat(path, body, options) { return api('chat/' + path, body, options); }
$('server').value = localStorage.server || 'https://wenheblue.cn';
$('account').value = localStorage.account || '';
$('proxy').value = window.chatProxy || '';
$('alerts').checked = localStorage.alerts !== 'off';
function revealPassword(visible) {
  $('password').type = visible ? 'text' : 'password';
  $('reveal').setAttribute('aria-pressed', String(visible));
  $('reveal').title = visible ? '隐藏密码' : '显示密码';
}
click('reveal', () => revealPassword($('password').type === 'password'));
click('applyProxy', () => {
  const value = $('proxy').value.trim();
  if (value && (!/^[a-z0-9.-]+:[0-9]{1,5}$/i.test(value) || +value.split(':')[1] < 1 || +value.split(':')[1] > 65535))
    throw Error('代理格式应为 主机:端口');
  if (!host) throw Error('请使用 Windows 客户端配置代理');
  host.postMessage('proxy:' + value);
});
function isPhoneOrEmail(v) {
  const s = String(v || '').trim();
  return /^1[3-9]\d{9}$/.test(s) || /^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$/.test(s);
}
function resolveServer() {
  if ($('proxy').value.trim() !== (window.chatProxy || '')) throw Error('请先点击应用代理');
  let url;
  try { url = new URL($('server').value.trim()); } catch { throw Error('服务器地址无效'); }
  if ((url.protocol !== 'https:' && !['http://localhost','http://127.0.0.1'].includes(url.protocol+'//'+url.hostname))
      || url.username || url.password || url.pathname !== '/' || url.search || url.hash) throw Error('请使用 HTTPS 服务器地址');
  server = url.origin;
  return server;
}
function updateCodeButton() {
  const btn = $('sendCodeBtn');
  if (!btn) return;
  btn.disabled = codeCooldown > 0;
  btn.textContent = codeCooldown > 0 ? codeCooldown + 's' : '获取验证码';
}
function startCodeCooldown() {
  clearInterval(codeTimer);
  codeCooldown = 60;
  updateCodeButton();
  codeTimer = setInterval(() => {
    codeCooldown = Math.max(0, codeCooldown - 1);
    updateCodeButton();
    if (codeCooldown <= 0) { clearInterval(codeTimer); codeTimer = null; }
  }, 1000);
}
const CAPTCHA_MAX = 260;
const CAPTCHA_KNOB = 44;
function paintCaptcha() {
  const track = $('captchaTrack');
  if (!track || $('captchaWrap').hidden) return;
  const travel = Math.max(1, track.clientWidth - CAPTCHA_KNOB);
  const knobPx = (captchaX / CAPTCHA_MAX) * travel;
  $('captchaKnob').style.transform = 'translateX(' + knobPx + 'px)';
  $('captchaKnob').textContent = captchaVerified ? '✓' : '→';
  $('captchaFill').style.width = (knobPx + CAPTCHA_KNOB / 2) + 'px';
  if (captcha) {
    const targetPx = (captcha.targetX / CAPTCHA_MAX) * travel;
    $('captchaTarget').style.left = targetPx + 'px';
    $('captchaTarget').hidden = false;
  } else {
    $('captchaTarget').hidden = true;
  }
  track.classList.toggle('ok', captchaVerified);
  $('captchaLabel').textContent = captchaVerified ? '已通过滑动验证' :
    (captcha ? '向右拖动滑块对齐' : '点击加载滑动验证');
}
function resetCaptcha() {
  captcha = null;
  captchaVerified = false;
  captchaX = 0;
  draggingCaptcha = false;
  paintCaptcha();
}
async function loadCaptcha() {
  resolveServer();
  captchaVerified = false;
  captchaX = 0;
  $('captchaLabel').textContent = '正在加载验证…';
  captcha = await api('auth/captcha', undefined, { method: 'GET', auth: false });
  paintCaptcha();
}
function switchAuthMode(mode) {
  authMode = mode;
  const isLogin = mode === 'login', isReg = mode === 'register', isForgot = mode === 'forgot';
  $('authTabs').hidden = isForgot;
  $('modeLogin').classList.toggle('active', isLogin);
  $('modeLogin').setAttribute('aria-selected', String(isLogin));
  $('modeRegister').classList.toggle('active', isReg);
  $('modeRegister').setAttribute('aria-selected', String(isReg));
  $('regNicknameWrap').hidden = !isReg;
  $('codeRow').hidden = isLogin;
  $('captchaWrap').hidden = !isReg;
  $('forgotLink').hidden = !isLogin;
  $('backLoginLink').hidden = !isForgot;
  $('password').placeholder = isLogin ? '密码' : (isReg ? '设置密码（6–40 位）' : '新密码（6–40 位）');
  $('password').autocomplete = isLogin ? 'current-password' : 'new-password';
  $('submit').textContent = isLogin ? '登录' : (isReg ? '注册并登录' : '重置密码');
  if (isReg) {
    resetCaptcha();
    requestAnimationFrame(() => loadCaptcha().catch(() => paintCaptcha()));
  } else {
    resetCaptcha();
  }
}
click('modeLogin', () => switchAuthMode('login'));
click('modeRegister', () => switchAuthMode('register'));
click('forgotLink', () => switchAuthMode('forgot'));
click('backLoginLink', () => switchAuthMode('login'));
click('sendCodeBtn', async () => {
  if (codeCooldown > 0) return;
  const account = $('account').value.trim();
  if (!isPhoneOrEmail(account)) throw Error('请输入正确的手机号或邮箱');
  resolveServer();
  $('sendCodeBtn').disabled = true;
  $('sendCodeBtn').textContent = '发送中…';
  try {
    await api('auth/send-code', { account }, { auth: false });
    startCodeCooldown();
    toast('验证码已发送');
  } catch (err) {
    updateCodeButton();
    throw err;
  }
});
function moveCaptchaPointer(e) {
  const track = $('captchaTrack');
  const rect = track.getBoundingClientRect();
  const travel = Math.max(1, rect.width - CAPTCHA_KNOB);
  const px = Math.max(0, Math.min(travel, e.clientX - rect.left - CAPTCHA_KNOB / 2));
  captchaX = (px / travel) * CAPTCHA_MAX;
  paintCaptcha();
}
$('captchaTrack').addEventListener('pointerdown', handle(async e => {
  if (captchaVerified) return;
  if (!captcha) { await loadCaptcha(); return; }
  draggingCaptcha = true;
  $('captchaTrack').setPointerCapture(e.pointerId);
  moveCaptchaPointer(e);
}));
$('captchaTrack').addEventListener('pointermove', e => {
  if (!draggingCaptcha || captchaVerified) return;
  moveCaptchaPointer(e);
});
function finishCaptchaDrag() {
  if (!draggingCaptcha) return;
  draggingCaptcha = false;
  if (captcha && Math.abs(Math.round(captchaX) - captcha.targetX) <= 5) {
    captchaVerified = true;
    captchaX = captcha.targetX;
    paintCaptcha();
  } else {
    captchaX = 0;
    paintCaptcha();
    toast('请将滑块对齐目标框');
  }
}
$('captchaTrack').addEventListener('pointerup', finishCaptchaDrag);
$('captchaTrack').addEventListener('pointercancel', finishCaptchaDrag);
window.addEventListener('resize', paintCaptcha);

async function enterSession(result, account) {
  token = result.token;
  user = result.user;
  const access = await chat('access');
  if (!access.enabled) throw Error('请联系管理员开通聊天权限');
  restricted = Boolean(access.restricted);
  localStorage.account = account;
  localStorage.server = server;
  $('password').value = '';
  $('verifyCode').value = '';
  $('regNickname').value = '';
  revealPassword(false);
  switchAuthMode('login');
  renderMyProfile();
  $('welcome').hidden = true;
  $('app').hidden = false;
  switchSideTab('rooms');
  await LocalStore.init(server + '|' + user.pid);
  loadHiddenMsgIds();
  await refresh();
  warmLocalCache().catch(() => {});
  chat('profile').then(p => {
    if (!user || p.pid !== user.pid) return;
    user = { ...user, ...p, nickname: p.name };
    renderMyProfile();
  }).catch(() => {});
  loadDirectory().catch(() => {});
  loadStickers().catch(() => {});
  connect();
  checkUpdate(false).catch(() => {});
  const count = rooms.reduce((total,r)=>total+r.unread,0);
  if (count) toast('你有 ' + count + ' 条未读消息');
}
$('login').onsubmit = handle(async e => {
  e.preventDefault();
  resolveServer();
  const account = $('account').value.trim();
  const pwd = $('password').value;
  if (!account) throw Error('请输入手机号或邮箱');
  $('submit').disabled = true;
  try {
    if (authMode === 'login') {
      if (!pwd) throw Error('请输入密码');
      const result = await api('auth/login', { account, password: pwd }, { auth: false });
      await enterSession(result, account);
    } else if (authMode === 'register') {
      if (!isPhoneOrEmail(account)) throw Error('请输入正确的手机号或邮箱');
      const nickname = $('regNickname').value.trim();
      if (nickname.length < 2 || nickname.length > 20) throw Error('昵称需 2–20 字');
      const code = $('verifyCode').value.trim();
      if (!/^\d{6}$/.test(code)) throw Error('请输入 6 位验证码');
      if (pwd.length < 6 || pwd.length > 40) throw Error('密码需 6–40 个字符');
      if (new TextEncoder().encode(pwd).length > 72) throw Error('密码不能超过 72 字节');
      if (!captchaVerified || !captcha) throw Error('请先完成滑动验证');
      const tokenCopy = captcha.token, xCopy = Math.round(captchaX);
      try {
        const result = await api('auth/register', {
          account, password: pwd, nickname, code, captchaToken: tokenCopy, captchaX: xCopy
        }, { auth: false });
        await enterSession(result, account);
      } catch (err) {
        resetCaptcha();
        loadCaptcha().catch(() => {});
        throw err;
      }
    } else {
      if (!isPhoneOrEmail(account)) throw Error('请输入正确的手机号或邮箱');
      const code = $('verifyCode').value.trim();
      if (!/^\d{6}$/.test(code)) throw Error('请输入 6 位验证码');
      if (pwd.length < 6 || pwd.length > 40) throw Error('密码需 6–40 个字符');
      if (new TextEncoder().encode(pwd).length > 72) throw Error('密码不能超过 72 字节');
      await api('auth/reset-password', { account, code, newPassword: pwd }, { auth: false });
      $('password').value = '';
      $('verifyCode').value = '';
      switchAuthMode('login');
      toast('密码已重置，请登录');
    }
  } catch (err) {
    if (token) logout();
    throw err;
  } finally { $('submit').disabled = false; }
});
function logout(invalidate = true) {
  if (invalidate && token) api('auth/logout',{}).catch(()=>{});
  generation++;
  clearTimeout(retry);
  clearTimeout(queryTimer);
  ws?.close();
  closeCall();
  LocalStore.clearAccount().catch(() => {});
  token = user = current = ws = null;
  replyTarget = null;
  readCursors.clear();
  threadSearchHits = [];
  threadSearchIdx = 0;
  $('replyBar').hidden = true;
  $('threadSearchBar').hidden = true;
  $('timeline').classList.remove('searching');
  $('threadSearchInput').value = '';
  closeEmojiPanel();
  closeComposerPlusTray();
  cancelVoiceRecording();
  stopActiveVoice();
  closeGroupDrawer();
  closeCtxMenu();
  exitMultiSelect();
  clearPastePreview();
  customStickers = [];
  hiddenMsgIds.clear();
  for (const blobUrl of localImageCache.values()) { try { URL.revokeObjectURL(blobUrl); } catch {} }
  localImageCache.clear();
  AuthMediaCache.clear();
  for (const job of pendingHdUploads.values()) { try { job.abort?.(); } catch {} }
  pendingHdUploads.clear();
  for (const job of pendingVideoUploads.values()) { try { job.abort?.(); } catch {} }
  pendingVideoUploads.clear();
  pendingNotifCounts.clear();
  emojiTab = 'default';
  dismissedAnnKey = '';
  groupAddSelected.clear();
  dragDepth = 0;
  if ($('dropOverlay')) $('dropOverlay').hidden = true;
  if ($('railBadge')) $('railBadge').hidden = true;
  setConnStatus(false, '连接中');
  rooms = [];
  directory = [];
  orgGroups = [];
  selectedContactPid = null;
  selectedContactData = null;
  lockAdmin();
  cancelVoiceRecording();
  stopActiveVoice();
  closeComposerPlusTray();
  profileTarget = null;
  entries.clear();
  drafts.clear();
  selected.clear();
  roomNodes.clear();
  contactCache.clear();
  for (const dialog of document.querySelectorAll('dialog[open]')) dialog.close();
  for (const id of ['rooms','directory','messages','choices','whitelist','myAvatar']) $(id).replaceChildren();
  for (const id of ['password','search','text','secret','grantAccount']) $(id).value = '';
  $('thread').hidden = $('app').hidden = true;
  if ($('contactPane')) $('contactPane').hidden = true;
  $('empty').hidden = $('welcome').hidden = false;
  $('password').focus();
}
click('logout',()=>logout());

async function connect() {
  const gen = generation;
  clearTimeout(retry);
  function disconnected() {
    if (gen !== generation) return;
    closeCall();
    setConnStatus(false, '正在重连…');
    retry = setTimeout(connect, Math.min(15000,1000 * 2 ** reconnects++));
  }
  setConnStatus(false, reconnects ? '正在重连…' : '连接中');
  try {
    const {ticket} = await chat('ws-ticket',{});
    if (gen !== generation) return;
    ws = new WebSocket(server.replace(/^http/,'ws') + '/ws/chat?ticket=' + encodeURIComponent(ticket));
    ws.onclose = disconnected;
    ws.onmessage = handle(async e => {
      if (gen !== generation) return;
      const f = JSON.parse(e.data);
      if (f.type === 'ping') return ws.send(JSON.stringify({type:'pong',ts:f.ts}));
      if (f.type === 'revoked') { logout(); return toast('聊天权限已被撤销'); }
      if (f.type === 'update' && f.release?.platform === 'windows') {
        handleIncomingUpdate(f.release);
        return;
      }
      if (f.type === 'connected') {
        ws.send(JSON.stringify({type:'call',action:'ready'}));
        reconnects = 0;
        setConnStatus(true, '在线');
        await refresh();
        if (current) await historyPage();
      }
      if (f.type === 'message') {
        const msg = f.message;
        LocalStore.upsert(msg.conversationId, [msg]);
        const active = current?.id === msg.conversationId;
        const roomMeta = rooms.find(r => r.id === msg.conversationId);
        if (msg.senderPid !== user.pid && msg.kind !== 'system' && !roomMeta?.muted && (!active || !document.hasFocus())) {
          const nextCnt = (pendingNotifCounts.get(msg.conversationId) || 0) + 1;
          pendingNotifCounts.set(msg.conversationId, nextCnt);
          const totalCnt = [...pendingNotifCounts.values()].reduce((a, b) => a + b, 0);
          const label = roomMeta?.type === 'group' && roomMeta?.displayName
            ? roomMeta.displayName
            : (msg.senderName || '好友');
          const preview = msg.kind === 'image' ? '[图片]'
            : (msg.kind === 'video' ? '[视频]'
              : (msg.kind === 'voice' ? '[语音]'
                : (msg.kind === 'sticker' ? '[动画表情]'
                  : (msg.kind === 'file' ? '[文件]' : ''))));
          const body = preview ? `[${nextCnt}条] ${preview}` : `收到 ${nextCnt} 条新消息`;
          const tail = totalCnt > nextCnt ? `（共 ${totalCnt} 条未读）` : '';
          notify(`${label}：${body}${tail}`);
        }
        if (active) append(msg);
        await refresh();
      }
      if (f.type === 'conversation_updated') {
        await refresh();
        if (current && !rooms.some(r => r.id === current.id)) {
          closeGroupDrawer();
          current = null;
          entries.clear();
          $('messages').replaceChildren();
          syncRightPane();
        } else if (current && current.id === f.conversationId) {
          syncThreadHeader();
          if (groupDrawerOpen) renderGroupDrawer();
        }
        if (sideTab === 'contacts') renderDirectory();
      }
      if (f.type === 'recall') {
        LocalStore.markRecalled(f.conversationId, f.messageId, f.recalledAt);
        if (current?.id === f.conversationId) {
          applyRecallInThread(f.messageId, f.recalledAt);
        }
        await refresh();
      }
      if (f.type === 'read') {
        if (current?.id === f.conversationId && f.readerPid) {
          const prev = readCursors.get(f.readerPid) || 0;
          if (f.lastReadMessageId > prev) {
            readCursors.set(f.readerPid, f.lastReadMessageId);
            refreshReceiptsInDom();
          }
        }
        for (const r of rooms) {
          if (r.id === f.conversationId && r.members) {
            for (const m of r.members) {
              if (m.pid === f.readerPid && f.lastReadMessageId > (m.lastReadMessageId || 0)) {
                m.lastReadMessageId = f.lastReadMessageId;
              }
            }
          }
        }
        if (f.readerPid === user?.pid) await refresh();
      }
      if (f.type === 'directory_updated') {
        loadDirectory().catch(() => {});
        chat('profile').then(p => {
          if (!user || p.pid !== user.pid) return;
          user = { ...user, ...p, nickname: p.name };
          renderMyProfile();
        }).catch(() => {});
      }
      if (f.type === 'call') {
        if (f.action === 'invite') {
          notify(f.name + ' 邀请你通话');
          await openCall(f);
        } else if (pendingCall?.callId === f.callId) {
          if (!pendingCall.ready && f.action === 'end') { closeCall(); toast(f.reason || '通话已结束'); }
          else frame.contentWindow.postMessage(f, location.origin);
        }
      }
    });
  } catch (err) {
    if (gen !== generation) return;
    if (err.message.includes('未开通')) { logout(); report(err); }
    else disconnected();
  }
}
async function refresh() {
  const seq = ++roomRequest;
  const data = await chat('conversations');
  if (seq !== roomRequest) return;
  preloadAvatars(data.flatMap(r => [r.avatarUrl, ...(r.members || []).map(m => m.avatarUrl)]));
  if (JSON.stringify(rooms) !== JSON.stringify(data) || !$('rooms').childElementCount) {
    rooms = data;
    if (current) {
      const fresh = rooms.find(r => r.id === current.id);
      if (fresh) {
        const prevShowNick = current.showMemberNicknames !== false;
        current = fresh;
        for (const m of (fresh.members || [])) {
          if ((m.lastReadMessageId || 0) > (readCursors.get(m.pid) || 0)) {
            readCursors.set(m.pid, m.lastReadMessageId);
          }
        }
        syncThreadHeader();
        if (prevShowNick !== (fresh.showMemberNicknames !== false)) rebuildMessagesDom();
        else refreshReceiptsInDom();
        if (groupDrawerOpen) renderGroupDrawer();
      }
    }
    renderRooms();
    if (sideTab === 'contacts') renderDirectory();
  }
}
async function warmLocalCache() {
  if (warmingCache || !user || !rooms.length) return;
  warmingCache = true;
  const gen = generation;
  try {
    let fetched = 0;
    for (const r of [...rooms]) {
      if (gen !== generation || fetched >= 12) break;
      if (LocalStore.hasConv(r.id)) continue;
      try {
        const page = await chat('messages?conversationId=' + r.id + '&size=50');
        if (gen !== generation) break;
        LocalStore.upsert(r.id, page.messages || []);
        fetched++;
      } catch {}
    }
    if (gen === generation && $('search').value.trim()) renderRooms();
  } finally { warmingCache = false; }
}
function syncRightPane() {
  const onAdmin = sideTab === 'admin';
  const onContacts = sideTab === 'contacts';
  $('app').classList.toggle('adminMode', onAdmin);
  if ($('adminWorkspace')) $('adminWorkspace').hidden = !onAdmin;
  $('contactPane').hidden = !onContacts;
  if (onAdmin) {
    $('thread').hidden = true;
    $('empty').hidden = true;
  } else if (onContacts) {
    $('thread').hidden = true;
    $('empty').hidden = true;
    const hasPick = Boolean(selectedContactPid && selectedContactData);
    $('contactEmpty').hidden = hasPick;
    $('contactDetail').hidden = !hasPick;
  } else {
    $('thread').hidden = !current;
    $('empty').hidden = Boolean(current);
  }
}
function paintContactPane(p) {
  selectedContactData = p;
  $('cdAvatarBtn').replaceChildren(avatar(p.name, p.avatarUrl));
  $('cdAvatarBtn').onclick = /^https:\/\//i.test(p.avatarUrl || '') ? () => {
    openImageViewer(p.avatarUrl, { title: (p.name || '头像') + ' 的头像', canFav: false });
  } : null;
  $('cdName').textContent = p.name || '未命名用户';
  const g = genderText(p.gender);
  $('cdGender').textContent = g;
  $('cdGender').hidden = !g;
  const cid = p.chatId || chatIdOf(p.pid);
  $('cdChatId').textContent = cid ? '聊天号：' + cid : '';
  $('cdCopyId').hidden = !cid;
  const reg = (p.region || '').trim();
  $('cdRegionLine').hidden = !reg;
  $('cdRegionTop').textContent = reg;
  $('cdGroup').textContent = p.groupName || '未分组';
  $('cdBio').textContent = p.bio || '未设置';
  $('cdRegion').textContent = reg || '未设置';
  $('cdActive').textContent = p.lastSeenAt ? time(p.lastSeenAt) : '未知';
  $('cdJoined').textContent = p.createdAt ? new Date(p.createdAt).toLocaleDateString('zh-CN') : '未知';
  $('cdActions').hidden = p.pid === user?.pid;
  syncRightPane();
}
async function selectContact(pid, fallback) {
  if (!pid) return;
  selectedContactPid = pid;
  const cached = fallback || contactCache.get(pid) || { pid, name: '' };
  paintContactPane(cached);
  renderDirectory();
  try {
    const data = await chat('profile/' + encodeURIComponent(pid));
    contactCache.set(pid, data);
    if (selectedContactPid === pid) paintContactPane(data);
  } catch {}
}
click('cdCopyId', () => copyText(selectedContactData?.chatId || chatIdOf(selectedContactData?.pid), '已复制聊天号'));
click('cdMsg', async () => {
  if (!selectedContactData) return;
  const room = await chat('conversations', { type: 'single', memberPids: [selectedContactData.pid] });
  await refresh();
  switchSideTab('rooms');
  await openRoom(room);
});
async function callSelectedContact(video) {
  if (!selectedContactData) return;
  const room = await chat('conversations', { type: 'single', memberPids: [selectedContactData.pid] });
  await refresh();
  switchSideTab('rooms');
  await openRoom(room);
  await openCall(null, video);
}
click('cdAudio', () => callSelectedContact(false));
click('cdVideo', () => callSelectedContact(true));

function closeAddMenu() {
  if ($('addMenu')) $('addMenu').hidden = true;
  if ($('add')) $('add').setAttribute('aria-expanded', 'false');
}

function switchSideTab(tab) {
  closeAddMenu();
  sideTab = tab;
  const isRooms = tab === 'rooms';
  const isContacts = tab === 'contacts';
  const isAdmin = tab === 'admin';
  $('tabRooms').classList.toggle('active', isRooms);
  $('tabRooms').setAttribute('aria-selected', String(isRooms));
  $('tabContacts').classList.toggle('active', isContacts);
  $('tabContacts').setAttribute('aria-selected', String(isContacts));
  if ($('tabAdmin')) {
    $('tabAdmin').classList.toggle('active', isAdmin);
    $('tabAdmin').setAttribute('aria-selected', String(isAdmin));
  }
  $('rooms').hidden = !isRooms;
  $('directory').hidden = !isContacts;
  $('sideTitle').textContent = isAdmin ? '管理面板' : (isRooms ? '消息' : '通讯录');
  $('search').placeholder = isRooms ? '搜索' : '搜索联系人';
  syncRightPane();
  if (isAdmin) {
    if (adminTokenLive) {
      loadAdminAll().catch(report);
    } else if ($('secret')) {
      setTimeout(() => $('secret').focus(), 20);
    }
  } else if (isRooms) {
    renderRooms();
  } else {
    renderDirectory();
    loadDirectory().catch(() => {});
  }
}
function groupKey(name) {
  const ch = (name || '#').trim().charAt(0).toUpperCase();
  return /^[A-Z]$/.test(ch) ? ch : '#';
}
async function loadDirectory() {
  const seq = ++dirRequest;
  const [data, groups] = await Promise.all([
    chat('contacts'),
    chat('org-groups').catch(() => []),
  ]);
  if (seq !== dirRequest) return;
  directory = data;
  orgGroups = Array.isArray(groups) ? groups : [];
  contactCache.clear();
  for (const p of data) contactCache.set(p.pid, p);
  if (selectedContactPid && !contactCache.has(selectedContactPid)) {
    selectedContactPid = null;
    selectedContactData = null;
    if (sideTab === 'contacts') syncRightPane();
  }
  preloadAvatars(data.map(p => p.avatarUrl));
  if (sideTab === 'contacts') renderDirectory();
}
function renderDirectory() {
  const q = $('search').value.trim().toLowerCase();
  const list = directory.filter(p => !q || [p.name, p.bio, p.region, p.groupName].some(v => v?.toLowerCase().includes(q)));
  const frag = document.createDocumentFragment();
  if (!q) {
    const grp = node('button', null, 'dirAction');
    const ic = node('span', null, 'dirIcon');
    ic.append(icon('group'));
    grp.append(ic, node('strong', '新建群聊'));
    grp.onclick = handle(async () => { await openNewChatDialog('group'); });
    frag.append(grp);
    const savedGroups = rooms.filter(r => r.type === 'group' && r.savedToContacts);
    if (savedGroups.length) {
      frag.append(node('div', `群聊 · ${savedGroups.length}`, 'dirGroup'));
      for (const g of savedGroups) {
        const row = node('button', null, 'room');
        const info = node('div', null, 'grow');
        info.append(node('strong', g.displayName || g.name || '群聊'),
          node('small', `${g.members?.length || 0} 位成员`));
        row.append(avatar(g.displayName || g.name, g.avatarUrl, true, g.members), info);
        row.onclick = handle(async () => { switchSideTab('rooms'); await openRoom(g); });
        frag.append(row);
      }
    }
  }
  // 严格按照管理员配置的扁平有序分组平铺展示（非层级文件夹）
  const sections = [];
  const byGroupId = new Map();
  for (const g of orgGroups) {
    const sec = { id: g.id, name: g.name, items: [] };
    byGroupId.set(g.id, sec);
    sections.push(sec);
  }
  const unassigned = [];
  for (const p of list) {
    if (p.groupId != null && byGroupId.has(p.groupId)) {
      byGroupId.get(p.groupId).items.push(p);
    } else if (p.groupId != null && p.groupName) {
      let extra = byGroupId.get(p.groupId);
      if (!extra) {
        extra = { id: p.groupId, name: p.groupName, items: [] };
        byGroupId.set(p.groupId, extra);
        sections.push(extra);
      }
      extra.items.push(p);
    } else {
      unassigned.push(p);
    }
  }
  const nonEmpty = sections.filter(s => s.items.length > 0);
  if (unassigned.length) {
    nonEmpty.push({ id: null, name: orgGroups.length ? '未分组' : '全部联系人', items: unassigned });
  }
  for (const sec of nonEmpty) {
    sec.items.sort((a, b) => (a.name || '').localeCompare(b.name || '', 'zh-CN'));
    frag.append(node('div', `${sec.name} · ${sec.items.length}`, 'dirGroup'));
    for (const p of sec.items) {
      const row = node('button', null, 'room' + (p.pid === selectedContactPid ? ' selected' : ''));
      const info = node('div', null, 'grow');
      info.append(node('strong', p.name || '未命名用户'),
        node('small', p.bio || p.region || '点击查看资料'));
      row.append(avatar(p.name, p.avatarUrl), info);
      row.onclick = handle(() => selectContact(p.pid, p));
      frag.append(row);
    }
  }
  if (!list.length) frag.append(node('p', q ? '没有匹配的联系人' : '暂无联系人', 'hint'));
  $('directory').replaceChildren(frag);
}
function buildHighlightedNode(text, tokens) {
  const frag = document.createDocumentFragment();
  if (!tokens?.length) { frag.append(document.createTextNode(text)); return frag; }
  const lower = text.toLowerCase();
  let pos = 0;
  while (pos < text.length) {
    let bestIdx = -1, bestLen = 0;
    for (const tok of tokens) {
      const i = lower.indexOf(tok, pos);
      if (i >= 0 && (bestIdx < 0 || i < bestIdx)) { bestIdx = i; bestLen = tok.length; }
    }
    if (bestIdx < 0 || bestLen <= 0) {
      frag.append(document.createTextNode(text.slice(pos)));
      break;
    }
    if (bestIdx > pos) frag.append(document.createTextNode(text.slice(pos, bestIdx)));
    frag.append(node('mark', text.slice(bestIdx, bestIdx + bestLen), 'hitMark'));
    pos = bestIdx + bestLen;
  }
  return frag;
}
function renderRooms() {
  const q = $('search').value.trim().toLowerCase();
  const visible = [];
  const alive = new Set();
  for (const room of rooms) {
    if (q && ![room.displayName, room.lastMessage, ...room.members.map(m=>m.name)]
      .some(v => v?.toLowerCase().includes(q))) continue;
    alive.add(room.id);
    const name = room.displayName || '未命名会话';
    const group = room.type === 'group';
    const avKey = name + '|' + avatarThumb(room.avatarUrl) + '|' + group + '|' + (group ? groupMembersAvKey(room.members) : '');
    let row = roomNodes.get(room.id);
    if (!row) {
      row = node('button',null,'room');
      row.dataset.id = String(room.id);
      const info = node('div',null,'grow');
      const titleLine = node('div', null, 'roomTitleLine');
      titleLine.append(node('strong',''));
      info.append(titleLine, node('small',''));
      const tail = node('div',null,'tail');
      tail.append(node('time',''));
      row.append(avatar(name,room.avatarUrl,group,room.members),info,tail);
      row._avKey = avKey;
      roomNodes.set(room.id, row);
    } else if (row._avKey !== avKey) {
      row.replaceChild(avatar(name,room.avatarUrl,group,room.members), row.firstChild);
      row._avKey = avKey;
    }
    row.classList.toggle('pinned', Boolean(room.pinned));
    row.classList.toggle('unread',room.unread > 0 && !room.muted);
    const isSel = current?.id === room.id;
    row.classList.toggle('selected', isSel);
    if (isSel) row.setAttribute('aria-current','true');
    else row.removeAttribute('aria-current');
    const info = row.children[1];
    const titleLine = info.children[0];
    titleLine.children[0].textContent = name;
    for (const oldFlag of [...titleLine.querySelectorAll('.roomFlagIcon')]) oldFlag.remove();
    if (room.pinned) {
      const pi = icon('pin');
      pi.classList.add('roomFlagIcon', 'pinFlag');
      titleLine.append(pi);
    }
    if (room.muted) {
      const mi = icon('mute');
      mi.classList.add('roomFlagIcon');
      titleLine.append(mi);
    }
    info.children[1].textContent = room.lastMessage || '暂无消息';
    const tail = row.children[2];
    tail.children[0].textContent = time(room.lastMessageAt,true);
    let badge = tail.querySelector('.badge');
    if (room.unread) {
      if (!badge) { badge = node('span','','badge'); tail.append(badge); }
      badge.classList.toggle('mutedBadge', Boolean(room.muted));
      badge.textContent = room.muted ? '' : (room.unread > 99 ? '99+' : room.unread);
      badge.setAttribute('aria-label',room.unread + ' 条未读消息');
    } else if (badge) badge.remove();
    row.onclick = handle(()=>openRoom(room));
    visible.push(row);
  }
  for (const [id] of roomNodes) { if (!alive.has(id)) roomNodes.delete(id); }
  const totalUnread = rooms.reduce((sum, r) => sum + (r.muted ? 0 : (r.unread || 0)), 0);
  if ($('railBadge')) {
    $('railBadge').hidden = !totalUnread;
    if (totalUnread) $('railBadge').textContent = totalUnread > 99 ? '99+' : String(totalUnread);
  }
  const container = $('rooms');
  const hits = q ? LocalStore.search(q, null, 35) : [];
  if (!visible.length && !hits.length) {
    container.replaceChildren(node('p', q ? '没有匹配的会话或聊天记录':'还没有会话','hint'));
    return;
  }
  if (!q) {
    // 非搜索状态原位复用节点，避免刷新未读数时反复销毁/重建头像 img。
    for (let i = 0; i < visible.length; i++) {
      if (container.children[i] !== visible[i]) container.insertBefore(visible[i], container.children[i] || null);
    }
    while (container.children.length > visible.length) container.lastElementChild.remove();
    return;
  }
  const frag = document.createDocumentFragment();
  if (visible.length) {
    if (hits.length) frag.append(node('div', '会话', 'searchSection'));
    for (const row of visible) frag.append(row);
  }
  if (hits.length) {
    frag.append(node('div', '本地聊天记录（' + hits.length + '）', 'searchSection'));
    const byId = new Map(rooms.map(r => [r.id, r]));
    for (const hit of hits) {
      const r = byId.get(hit.conversationId);
      const title = r?.displayName || hit.message.senderName || '会话';
      const row = node('button', null, 'room');
      const info = node('div', null, 'grow');
      const sn = node('small', '');
      const prefix = r?.type === 'group' && hit.message.senderName ? hit.message.senderName + ': ' : '';
      sn.append(buildHighlightedNode(prefix + hit.snippet, hit.tokens));
      info.append(node('strong', title), sn);
      const tail = node('div', null, 'tail');
      tail.append(node('time', time(hit.message.createdAt, true)));
      row.append(avatar(title, r?.avatarUrl || hit.message.senderAvatar, r?.type === 'group', r?.members), info, tail);
      row.onclick = handle(() => r ? openRoom(r, hit.message.id) : null);
      frag.append(row);
    }
  }
  container.replaceChildren(frag);
}
$('search').oninput = () => sideTab === 'rooms' ? renderRooms() : renderDirectory();
click('tabRooms', () => switchSideTab('rooms'));
click('tabContacts', () => switchSideTab('contacts'));
click('tabAdmin', () => switchSideTab('admin'));
function syncThreadHeader() {
  if (!current) return;
  const isGroup = current.type === 'group';
  const count = current.members?.length || 0;
  const title = current.displayName || current.name || '未命名会话';
  $('roomName').textContent = isGroup ? `${title} (${count})` : title;
  $('roomAvatar').replaceChildren(avatar(title, current.avatarUrl, isGroup, current.members));
  const peer = !isGroup ? (current.members || []).find(m => m.pid !== user?.pid) : null;
  $('roomAvatar').classList.toggle('clickable', Boolean(peer || isGroup));
  $('roomName').classList.toggle('clickable', Boolean(peer || isGroup));
  $('roomAvatar').onclick = $('roomName').onclick = peer
    ? handle(() => openProfileCard(peer.pid, peer))
    : (isGroup ? () => toggleGroupDrawer() : null);
  if (!isGroup) {
    $('members').textContent = '';
  } else {
    const names = (current.members || []).map(m => m.groupNickname || m.name).join('、');
    const prefix = current.remark && current.name && current.remark !== current.name
      ? `群名：${current.name} · ` : '';
    $('members').textContent = `${prefix}${count} 位成员 · ${names}`;
  }
  $('members').title = $('members').textContent;
  $('video').hidden = $('audio').hidden = isGroup;
  $('roomMoreBtn').title = isGroup ? '群聊信息' : '聊天信息';
  const ann = isGroup ? (current.announcement || '').trim() : '';
  const annKey = ann ? `${current.id}|${current.announcementAt || ann}` : '';
  const showBanner = Boolean(ann && annKey !== dismissedAnnKey);
  $('groupAnnBanner').hidden = !showBanner;
  if (showBanner) {
    $('groupAnnOpenBtn').textContent = '群公告：' + ann;
    $('groupAnnOpenBtn').title = ann;
  }
  $('timeline').classList.toggle('hasBanner', showBanner);
}
async function openRoom(room, highlightMessageId = null) {
  if (current) drafts.set(current.id,$('text').value);
  pendingNotifCounts.delete(room.id);
  current = room;
  reading = 0;
  hasMore = false;
  setReplyTarget(null);
  closeThreadSearch();
  closeEmojiPanel();
  closeComposerPlusTray();
  cancelVoiceRecording();
  stopActiveVoice();
  closeGroupDrawer();
  closeCtxMenu();
  exitMultiSelect();
  clearPastePreview();
  dragDepth = 0;
  if ($('dropOverlay')) $('dropOverlay').hidden = true;
  readCursors.clear();
  for (const m of (room.members || [])) {
    if (m.lastReadMessageId > 0) readCursors.set(m.pid, m.lastReadMessageId);
  }
  $('text').value = drafts.get(room.id) || '';
  syncThreadHeader();
  $('empty').hidden = $('older').hidden = $('latest').hidden = true;
  if (sideTab !== 'rooms') switchSideTab('rooms');
  else syncRightPane();
  updateComposer();
  $('messages').replaceChildren();
  entries.clear();
  renderRooms();
  $('text').focus({preventScroll:true});
  await historyPage(false, highlightMessageId);
}
function bottom() {
  const h = $('history');
  return h.scrollHeight - h.scrollTop - h.clientHeight < 65;
}
function jump() {
  $('history').scrollTop = $('history').scrollHeight;
  $('latest').hidden = true;
  markRead();
}
async function markRead() {
  if (!current || !bottom() || !document.hasFocus() || document.querySelector('dialog[open]')) return;
  const id = current.id;
  const last = Math.max(0,...entries.keys());
  if (last <= reading) return;
  reading = last;
  try { await chat('read',{conversationId:id,messageId:last}); await refresh(); }
  catch { if (current?.id === id && reading === last) reading = 0; }
}
$('history').onscroll = () => {
  $('latest').hidden = bottom();
  if (bottom()) markRead();
};
window.addEventListener('focus', () => {
  if (current) pendingNotifCounts.delete(current.id);
  markRead();
});
click('latest',jump);
click('older',()=>historyPage(true));
async function historyPage(older = false, highlightMessageId = null) {
  const id = current.id;
  const seq = ++loadId;
  $('older').disabled = true;
  try {
    const before = older && entries.size ? '&beforeId=' + Math.min(...entries.keys()) : '';
    const page = await chat('messages?conversationId=' + id + before);
    if (seq !== loadId || current?.id !== id) return;
    LocalStore.upsert(id, page.messages || []);
    if (page.readCursors) {
      for (const [pid, mid] of Object.entries(page.readCursors)) {
        if (mid > (readCursors.get(pid) || 0)) readCursors.set(pid, mid);
      }
    }
    const history = $('history');
    const height = history.scrollHeight;
    const y = history.scrollTop;
    const overlap = page.messages.some(m=>entries.has(m.id));
    if (!older && !overlap && page.messages.length) {
      const end = page.messages.at(-1).id;
      for (const key of entries.keys()) if (key < end) entries.delete(key);
    }
    for (const msg of page.messages) entries.set(msg.id,msg);
    if (older || !overlap || !page.hasMore) hasMore = page.hasMore;
    $('older').hidden = !hasMore;
    $('threadSearchMore').hidden = !hasMore;
    rebuildMessagesDom();
    if (highlightMessageId) await jumpToMessage(highlightMessageId);
    else if (older) history.scrollTop = y + history.scrollHeight-height;
    else jump();
    if (!$('threadSearchBar').hidden) runThreadSearch(false);
  } finally { if(seq === loadId) $('older').disabled = false; }
}
function rebuildMessagesDom() {
  $('messages').replaceChildren();
  const ordered = Array.from(entries.values())
    .filter(m => !hiddenMsgIds.has(m.id))
    .sort((a, b) => {
      const ta = a._optimistic ? Number.MAX_SAFE_INTEGER + a.id : a.id;
      const tb = b._optimistic ? Number.MAX_SAFE_INTEGER + b.id : b.id;
      return ta - tb;
    });
  for (const msg of ordered) renderMessage(msg);
}
function append(msg) {
  if (current?.id !== msg.conversationId || entries.has(msg.id) || hiddenMsgIds.has(msg.id)) return;
  if (msg.id > 0) LocalStore.upsert(msg.conversationId, [msg]);
  const follow = bottom() || msg.senderPid === user.pid;
  entries.set(msg.id,msg);
  renderMessage(msg);
  if (follow) jump();
  else $('latest').hidden = false;
  if (!$('threadSearchBar').hidden) runThreadSearch(false);
}
function canRecallNow(m) {
  if (!m || m.recalled || m.kind === 'system' || !m.id || m.id <= 0 || m.senderPid !== user?.pid) return false;
  const created = new Date(m.createdAt).getTime();
  return Number.isNaN(created) || (Date.now() - created) <= 120000;
}
function setReplyTarget(m) {
  replyTarget = m || null;
  if (!replyTarget) {
    $('replyBar').hidden = true;
    return;
  }
  const text = replyTarget.kind === 'image' ? '[图片]'
    : (replyTarget.kind === 'sticker' ? '[动画表情]'
      : (replyTarget.kind === 'video' ? '[视频]'
        : (replyTarget.kind === 'voice' ? '[语音]'
          : (replyTarget.kind === 'file' ? '[文件] ' + replyTarget.content : replyTarget.content))));
  $('replyBarName').textContent = '回复 ' + (replyTarget.senderName || '对方');
  $('replyBarText').textContent = text;
  $('replyBar').hidden = false;
  $('text').focus();
}
click('replyCancel', () => setReplyTarget(null));
function applyRecallInThread(msgId, recalledAt) {
  if (replyTarget?.id === msgId) setReplyTarget(null);
  let changed = false;
  const existing = entries.get(msgId);
  if (existing) {
    entries.set(msgId, { ...existing, content: '', imageUrl: null, recalled: true, recalledAt: recalledAt || new Date().toISOString() });
    changed = true;
  }
  for (const [id, m] of entries) {
    if (m.replyTo && m.replyTo.id === msgId && !m.replyTo.recalled) {
      entries.set(id, { ...m, replyTo: { ...m.replyTo, content: '', recalled: true } });
      changed = true;
    }
  }
  if (changed) rebuildMessagesDom();
  if (!$('threadSearchBar').hidden) runThreadSearch(false);
}
async function recallMessage(m) {
  const updated = await chat('messages/' + m.id + '/recall', {});
  LocalStore.markRecalled(m.conversationId, m.id, updated.recalledAt);
  applyRecallInThread(m.id, updated.recalledAt);
  await refresh();
  toast('已撤回消息');
}
function receiptInfo(m) {
  if (!current || m.senderPid !== user?.pid || m.recalled || !m.id || m.id <= 0) return null;
  const others = (current.members || []).filter(mem => mem.pid !== user.pid);
  if (!others.length) return { text: '已发送', read: false, group: false };
  let readCount = 0;
  for (const mem of others) {
    const cur = Math.max(readCursors.get(mem.pid) || 0, mem.lastReadMessageId || 0);
    if (cur >= m.id) readCount++;
  }
  if (current.type === 'single') {
    return readCount > 0 ? { text: '已读', read: true, group: false } : { text: '未读', read: false, group: false };
  }
  if (readCount <= 0) return { text: '未读', read: false, group: true };
  if (readCount >= others.length) return { text: '全部已读', read: true, group: true };
  return { text: readCount + ' 人已读', read: true, group: true };
}
function refreshReceiptsInDom() {
  if (!current) return;
  for (const el of $('messages').querySelectorAll('.sent[data-msg-id]')) {
    const mid = Number(el.dataset.msgId);
    const m = entries.get(mid);
    const info = m ? receiptInfo(m) : null;
    if (!info) continue;
    el.textContent = (info.read ? '✓✓ ' : '✓ ') + info.text;
    el.classList.toggle('read', info.read);
  }
}
function openReadDetailDialog(m) {
  if (!current) return;
  const others = (current.members || []).filter(mem => mem.pid !== user.pid);
  const readList = [], unreadList = [];
  for (const mem of others) {
    const cur = Math.max(readCursors.get(mem.pid) || 0, mem.lastReadMessageId || 0);
    (cur >= m.id ? readList : unreadList).push(mem);
  }
  const body = $('readDetailBody');
  const frag = document.createDocumentFragment();
  frag.append(node('div', '已读（' + readList.length + '）', 'readGroupTitle done'));
  if (!readList.length) frag.append(node('small', '暂无人已读'));
  else for (const mem of readList) {
    const row = node('div', null, 'readMemberRow');
    row.append(avatar(mem.name, mem.avatarUrl), node('span', mem.name || '未命名成员'));
    frag.append(row);
  }
  frag.append(node('div', '未读（' + unreadList.length + '）', 'readGroupTitle'));
  if (!unreadList.length) frag.append(node('small', '全部成员均已读'));
  else for (const mem of unreadList) {
    const row = node('div', null, 'readMemberRow');
    row.append(avatar(mem.name, mem.avatarUrl), node('span', mem.name || '未命名成员'));
    frag.append(row);
  }
  body.replaceChildren(frag);
  if (!$('readDetailDialog').open) $('readDetailDialog').showModal();
}
async function jumpToMessage(targetId) {
  let guard = 0;
  while (current && !entries.has(targetId) && hasMore && guard < 6) {
    guard++;
    await historyPage(true);
  }
  const el = $('messages').querySelector('[data-id="' + targetId + '"]');
  if (!el) { toast('原消息较早，可点击加载更早的消息查看'); return; }
  el.scrollIntoView({ behavior: 'smooth', block: 'center' });
  clearTimeout(highlightTimer);
  for (const prev of $('messages').querySelectorAll('.entry.flash')) prev.classList.remove('flash');
  el.classList.add('flash');
  highlightTimer = setTimeout(() => el.classList.remove('flash'), 2200);
}
function openThreadSearch() {
  if (!current) return;
  $('threadSearchBar').hidden = false;
  $('timeline').classList.add('searching');
  $('threadSearchMore').hidden = !hasMore;
  $('threadSearchInput').focus();
  $('threadSearchInput').select();
}
function closeThreadSearch() {
  $('threadSearchBar').hidden = true;
  $('timeline').classList.remove('searching');
  $('threadSearchInput').value = '';
  $('threadSearchCount').textContent = '';
  $('threadSearchPrev').hidden = $('threadSearchNext').hidden = true;
  threadSearchHits = [];
  threadSearchIdx = 0;
}
function runThreadSearch(autoJump = true) {
  if (!current) return;
  const q = $('threadSearchInput').value.trim();
  if (!q) {
    threadSearchHits = [];
    threadSearchIdx = 0;
    $('threadSearchCount').textContent = '';
    $('threadSearchPrev').hidden = $('threadSearchNext').hidden = true;
    return;
  }
  threadSearchHits = LocalStore.search(q, current.id, 100);
  threadSearchIdx = 0;
  $('threadSearchCount').textContent = threadSearchHits.length ? ('1/' + threadSearchHits.length) : '0 条';
  $('threadSearchPrev').hidden = $('threadSearchNext').hidden = threadSearchHits.length <= 1;
  if (autoJump && threadSearchHits.length) jumpToMessage(threadSearchHits[0].message.id);
}
click('threadSearchBtn', () => $('threadSearchBar').hidden ? openThreadSearch() : closeThreadSearch());
click('threadSearchClose', closeThreadSearch);
click('threadSearchMore', () => historyPage(true));
click('threadSearchPrev', () => {
  if (threadSearchHits.length <= 1) return;
  threadSearchIdx = (threadSearchIdx + 1) % threadSearchHits.length;
  $('threadSearchCount').textContent = (threadSearchIdx + 1) + '/' + threadSearchHits.length;
  jumpToMessage(threadSearchHits[threadSearchIdx].message.id);
});
click('threadSearchNext', () => {
  if (threadSearchHits.length <= 1) return;
  threadSearchIdx = (threadSearchIdx - 1 + threadSearchHits.length) % threadSearchHits.length;
  $('threadSearchCount').textContent = (threadSearchIdx + 1) + '/' + threadSearchHits.length;
  jumpToMessage(threadSearchHits[threadSearchIdx].message.id);
});
$('threadSearchInput').oninput = () => runThreadSearch(true);
$('threadSearchInput').onkeydown = e => {
  if (e.key === 'Escape') closeThreadSearch();
  if (e.key === 'Enter' && threadSearchHits.length) {
    e.preventDefault();
    $('threadSearchPrev').click();
  }
};
window.addEventListener('keydown', e => {
  if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'f' && current && !$('thread').hidden) {
    e.preventDefault();
    openThreadSearch();
  }
});
function fileBadgeMeta(filename) {
  const m = String(filename || '').match(/\.([a-zA-Z0-9]{1,8})$/);
  const ext = m ? m[1].toUpperCase() : '';
  if (['PPT','PPTX','KEY'].includes(ext)) return { label: 'P', ext, cls: 'ft-ppt' };
  if (ext === 'PDF') return { label: 'PDF', ext, cls: 'ft-pdf' };
  if (['DOC','DOCX','RTF','PAGES'].includes(ext)) return { label: 'W', ext, cls: 'ft-doc' };
  if (['XLS','XLSX','CSV','NUMBERS'].includes(ext)) return { label: 'X', ext, cls: 'ft-xls' };
  if (['ZIP','RAR','7Z','TAR','GZ','BZ2'].includes(ext)) return { label: 'ZIP', ext, cls: 'ft-zip' };
  if (['MP4','MOV','AVI','MKV','WEBM','MP3','WAV','FLAC','AAC','M4A'].includes(ext)) return { label: ext.slice(0,3), ext, cls: 'ft-media' };
  if (['JS','TS','JAVA','PY','KT','CS','GO','RS','C','CPP','HTML','CSS','JSON','MD','SQL','XML','YML','YAML','TXT','LOG'].includes(ext)) return { label: ext.slice(0,4), ext, cls: 'ft-code' };
  return { label: ext ? ext.slice(0,4) : 'FILE', ext: ext || 'FILE', cls: 'ft-generic' };
}
function renderMessage(m) {
  const list = $('messages');
  const last = list.lastElementChild;
  const prev = last && entries.get(Number(last.dataset.id));
  const date = new Date(m.createdAt);
  const before = new Date(prev?.createdAt);
  const minutes = Math.floor((date - before) / 60000);
  const divider = !prev || date.toDateString() !== before.toDateString() || minutes >= 5;
  if (divider && m.createdAt) list.append(node('div',time(m.createdAt),'divider'));

  if (m.kind === 'system') {
    const sysRow = node('div', null, 'recalledRow systemRow');
    sysRow.dataset.id = m.id;
    sysRow.append(node('span', m.content || '系统通知'));
    list.append(sysRow);
    return;
  }

  const mine = m.senderPid === user.pid;
  if (m.recalled) {
    const recRow = node('div', null, 'recalledRow');
    recRow.dataset.id = m.id;
    recRow.append(node('span', mine ? '你撤回了一条消息' : (m.senderName || '对方') + ' 撤回了一条消息'));
    list.append(recRow);
    return;
  }

  const follow = !divider && prev && !prev.recalled && prev.kind !== 'system' && prev.senderPid === m.senderPid && minutes <= 3;
  if (follow && last?.classList.contains('entry')) last.classList.add('continues');
  const row = node('div',null,mine ? 'entry mine':'entry');
  row.dataset.id = m.id;
  row.title = (mine ? '我' : m.senderName) + ' · ' + time(m.createdAt);
  row.classList.toggle('follow',follow);
  if (multiSelectMode && m.id > 0 && !m._optimistic) {
    row.classList.add('multiMode');
    row.classList.toggle('multiSelected', multiSelectedIds.has(m.id));
    const chk = node('input', null, 'msgCheck');
    chk.type = 'checkbox';
    chk.checked = multiSelectedIds.has(m.id);
    chk.onclick = e => { e.stopPropagation(); toggleMultiSelectMsg(m.id); };
    row.onclick = () => toggleMultiSelectMsg(m.id);
    row.append(chk);
  }
  const cluster = node('div',null,'cluster');
  if (!mine) {
    if (follow) row.append(node('span',null,'spacer'));
    else {
      const av = avatar(m.senderName,m.senderAvatar);
      av.classList.add('clickable');
      av.title = '查看 ' + m.senderName + ' 的资料';
      av.onclick = handle(() => openProfileCard(m.senderPid, { pid: m.senderPid, name: m.senderName, avatarUrl: m.senderAvatar }));
      row.append(av);
    }
    if (!follow && current.type === 'group' && current.showMemberNicknames !== false) {
      cluster.append(node('div',m.senderName,'meta'));
    }
  }

  const bubbleRow = node('div', null, 'bubbleRow');
  let mainBubble;
  if (m.kind === 'file') {
    const btn = node('button',null,'bubble fileCard');
    const meta = node('div', null, 'fileMeta');
    const fm = fileBadgeMeta(m.content);
    meta.append(node('span', m.content, 'fileName'), node('small', '点击另存为 · ' + fm.ext, 'fileSub'));
    const badge = node('div', fm.label, 'fileBadge ' + fm.cls);
    btn.append(meta, badge);
    btn.onclick = handle(async () => {
      if (multiSelectMode) return;
      btn.disabled = true;
      try {
        await downloadChatFile(m);
      } finally { btn.disabled=false; }
    });
    mainBubble = btn;
  } else if ((m.kind === 'image' || m.kind === 'sticker') && (m.imageAsset || /^(https:\/\/|blob:|\/api\/images\/)/i.test(m.imageUrl || ''))) {
    const isHd = m.kind === 'image' && Boolean(m.imageAsset);
    const box = node('button', null, m.kind === 'sticker' ? 'bubble stickerBubble' : 'bubble picture');
    const img = node('img');
    img.alt = m.kind === 'sticker' ? '表情包' : '图片';
    img.referrerPolicy = 'no-referrer';
    img.decoding = 'async';
    img.loading = 'lazy';
    if (isHd) {
      const a = m.imageAsset;
      const w = a.thumbnailWidth || a.width || 240;
      const h = a.thumbnailHeight || a.height || 180;
      const scale = Math.min(1, 300 / Math.max(w, h));
      const dw = Math.max(76, Math.round(w * scale));
      const dh = Math.max(56, Math.round(h * scale));
      img.style.width = dw + 'px';
      img.style.height = dh + 'px';
      img.style.aspectRatio = `${w} / ${h}`;
      const thumbPath = a.thumbnailUrl || `/api/images/${a.imageId}/thumbnail`;
      const cached = localImageCache.get(thumbPath) || AuthMediaCache.getCachedUrl(thumbPath);
      if (cached) {
        img.src = cached;
      } else {
        img.dataset.hdThumb = thumbPath;
        AuthMediaCache.resolveUrl(thumbPath).then(blobUrl => {
          if (img.dataset.hdThumb === thumbPath) img.src = blobUrl;
        }).catch(() => {});
      }
    } else {
      img.src = m.kind === 'sticker' ? chatImageThumb(m.imageUrl, 320) : chatImageThumb(m.imageUrl, 0);
      img.onerror = () => {
        if (img.src !== m.imageUrl) { img.onerror = null; img.src = m.imageUrl; }
      };
    }
    box.append(img);
    if (isHd && m.imageAsset.originalAvailable && !m._optimistic) {
      box.append(node('span', '原图', 'origBadge'));
    }
    if (m._optimistic) {
      const ov = node('div', null, 'imgUploadOverlay' + (m._failed ? ' imgFailOverlay' : ''));
      if (m._failed) {
        ov.append(node('span', m._uploadText || '上传失败'));
        const actRow = node('div', null, 'imgOverlayActions');
        const retryBtn = node('button', '重试', 'imgMiniBtn');
        retryBtn.type = 'button';
        retryBtn.onclick = handle(async e => {
          e.stopPropagation();
          const job = pendingHdUploads.get(m.id);
          if (job) await retryHdUpload(m.id);
        });
        const rmBtn = node('button', '取消', 'imgMiniBtn');
        rmBtn.type = 'button';
        rmBtn.onclick = e => {
          e.stopPropagation();
          cancelHdUpload(m.id);
        };
        actRow.append(retryBtn, rmBtn);
        ov.append(actRow);
      } else {
        const job = pendingHdUploads.get(m.id);
        ov.append(buildWxUploadRing(m._progress ?? 0.08, false, job?.abort ? () => cancelHdUpload(m.id) : null));
      }
      box.append(ov);
    }
    box.onclick = () => {
      if (multiSelectMode || m._optimistic) return;
      if (isHd) {
        const a = m.imageAsset;
        openImageViewer(a.previewUrl || `/api/images/${a.imageId}/preview`, {
          messageId: m.id,
          imageAsset: a,
          title: (m.senderName || '图片') + (m.createdAt ? ' · ' + time(m.createdAt) : ''),
          canFav: false,
          fromThread: true,
        });
      } else {
        openImageViewer(m.imageUrl, {
          messageId: m.id,
          title: (m.senderName || '图片') + (m.createdAt ? ' · ' + time(m.createdAt) : ''),
          canFav: /^https:\/\//i.test(m.imageUrl || ''),
          fromThread: true,
        });
      }
    };
    mainBubble = box;
  } else if (m.kind === 'video' && /^(https:\/\/|blob:)/i.test(m.imageUrl || '')) {
    const box = node('button', null, 'bubble videoBubble');
    const vid = node('video');
    vid.src = localImageCache.get(m.imageUrl) || m.imageUrl;
    vid.muted = true;
    vid.playsInline = true;
    vid.preload = 'metadata';
    box.append(vid);
    if (!m._optimistic) {
      const playBadge = node('div', null, 'videoPlayBadge');
      playBadge.append(icon('play'));
      box.append(playBadge);
    }
    box.append(node('span', formatVideoDur(m.content), 'videoDurBadge'));
    if (m._optimistic) {
      const ov = node('div', null, 'imgUploadOverlay');
      const vJob = pendingVideoUploads.get(m.id);
      ov.append(buildWxUploadRing(m._progress ?? 0.08, true, vJob?.abort ? () => cancelVideoUpload(m.id) : null));
      box.append(ov);
    }
    box.onclick = () => {
      if (multiSelectMode || m._optimistic) return;
      openVideoPlayer(m);
    };
    mainBubble = box;
  } else if (m.kind === 'voice' && /^(https:\/\/|blob:)/i.test(m.imageUrl || '')) {
    const sec = Math.max(1, Math.min(60, parseInt(m.content, 10) || 1));
    const width = Math.max(82, Math.min(210, Math.round(68 + sec * 2.4)));
    const btn = node('button', null, 'bubble voiceBubble');
    btn.type = 'button';
    btn.style.width = width + 'px';
    btn.dataset.voiceId = String(m.id);
    if (activeVoiceMsgId && String(activeVoiceMsgId) === String(m.id)) btn.classList.add('playing');
    const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
    svg.setAttribute('viewBox', '0 0 24 24');
    svg.setAttribute('class', 'voiceWaveSvg');
    svg.setAttribute('fill', 'none');
    svg.setAttribute('stroke', 'currentColor');
    svg.setAttribute('stroke-width', '2.2');
    svg.setAttribute('stroke-linecap', 'round');
    svg.innerHTML = '<circle cx="5.5" cy="12" r="1.6" fill="currentColor" stroke="none"/>'
      + '<path class="voiceArc2" d="M9.5 8.5a5 5 0 0 1 0 7"/>'
      + '<path class="voiceArc3" d="M13.2 5.5a9.2 9.2 0 0 1 0 13"/>';
    btn.append(svg, node('span', sec + '"', 'voiceDur'));
    btn.onclick = () => {
      if (multiSelectMode || m._optimistic) return;
      togglePlayVoice(m, btn);
    };
    mainBubble = btn;
  } else {
    mainBubble = node('div',m.content,'bubble');
  }
  if (m.replyTo) {
    const qBlock = node('div', null, 'quoteBlock' + (m.replyTo.recalled ? ' recalled' : ''));
    const qText = m.replyTo.recalled ? '原消息已撤回'
      : (m.replyTo.kind === 'image' ? '[图片]'
        : (m.replyTo.kind === 'sticker' ? '[动画表情]'
          : (m.replyTo.kind === 'video' ? '[视频]'
            : (m.replyTo.kind === 'voice' ? '[语音]'
              : (m.replyTo.kind === 'file' ? '[文件] ' + (m.replyTo.content || '') : (m.replyTo.content || ''))))));
    qBlock.append(node('strong', m.replyTo.senderName || '对方'), node('span', qText));
    qBlock.onclick = e => { e.stopPropagation(); jumpToMessage(m.replyTo.id); };
    if (m.kind === 'text') {
      const textWrap = node('div', m.content);
      mainBubble.textContent = '';
      mainBubble.append(qBlock, textWrap);
    } else {
      const wrap = node('div', null, 'bubble');
      wrap.append(qBlock, mainBubble);
      mainBubble = wrap;
    }
  }
  mainBubble.addEventListener('contextmenu', e => {
    if (m._optimistic || m.id <= 0) return;
    e.preventDefault();
    e.stopPropagation();
    openMessageContextMenu(e, m);
  });

  const actions = node('div', null, 'msgActions');
  const replyBtn = node('button', null, 'msgActBtn');
  replyBtn.type = 'button';
  replyBtn.title = '引用回复';
  replyBtn.append(icon('reply'), node('span', '回复'));
  replyBtn.onclick = () => setReplyTarget(m);
  actions.append(replyBtn);

  if ((m.kind === 'image' || m.kind === 'sticker') && /^https:\/\//.test(m.imageUrl || '')) {
    const favBtn = node('button', null, 'msgActBtn');
    favBtn.type = 'button';
    favBtn.title = '添加到自定义表情包';
    favBtn.append(icon('heart'), node('span', '存为表情'));
    favBtn.onclick = handle(() => saveStickerFromUrl(m.imageUrl));
    actions.append(favBtn);
  }

  if (m.kind === 'text' && m.content) {
    const copyBtn = node('button', null, 'msgActBtn');
    copyBtn.type = 'button';
    copyBtn.title = '复制内容';
    copyBtn.append(icon('copy'));
    copyBtn.onclick = () => copyText(m.content, '已复制');
    actions.append(copyBtn);
  }
  if (canRecallNow(m)) {
    const undoBtn = node('button', null, 'msgActBtn dangerAct');
    undoBtn.type = 'button';
    undoBtn.title = '撤回消息（2 分钟内）';
    undoBtn.append(icon('undo'), node('span', '撤回'));
    undoBtn.onclick = handle(() => recallMessage(m));
    actions.append(undoBtn);
  }

  bubbleRow.append(mainBubble, actions);
  cluster.append(bubbleRow);

  if (mine) {
    if (m._optimistic) {
      if ((m.kind !== 'image' && m.kind !== 'video') || m._failed) {
        cluster.append(node('small', m._failed ? '发送失败' : '发送中…', 'meta sent'));
      }
    } else {
      const info = receiptInfo(m);
      const st = node('small', info ? ((info.read ? '✓✓ ' : '✓ ') + info.text) : '已发送', 'meta sent');
      st.dataset.msgId = String(m.id);
      if (info?.read) st.classList.add('read');
      if (info?.group) {
        st.classList.add('clickable');
        st.title = '点击查看群聊已读详情';
        st.onclick = () => openReadDetailDialog(m);
      }
      cluster.append(st);
    }
  }
  row.append(cluster);
  if (mine) {
    if (follow) row.append(node('span', null, 'spacer'));
    else {
      const myNick = user?.nickname || user?.name || '我';
      const myAv = avatar(myNick, user?.avatarUrl || m.senderAvatar);
      myAv.classList.add('clickable');
      myAv.title = '个人信息';
      myAv.onclick = () => openMyProfileDialog();
      row.append(myAv);
    }
  }
  list.append(row);
}
let sending = false;
function updateComposer() {
  const input = $('text');
  const follow = bottom();
  if (!localStorage.wenhe_composer_h) {
    input.style.height = 'auto';
    input.style.height = Math.min(148, input.scrollHeight) + 'px';
  } else {
    input.style.height = '';
  }
  $('send').disabled = sending || !input.value.trim();
  if (follow) $('history').scrollTop = $('history').scrollHeight;
}
$('text').oninput = updateComposer;
window.addEventListener('resize', () => { if (current) updateComposer(); });
click('send', async ()=>{
  const content = $('text').value.trim();
  if (!current || !content) return;
  const id = current.id;
  const original = $('text').value;
  const replyId = replyTarget?.id || null;
  sending = $('send').disabled = true;
  try {
    const payload = { conversationId:id, kind:'text', content, clientMsgId:crypto.randomUUID() };
    if (replyId) payload.replyToId = replyId;
    const msg = await chat('messages', payload);
    if (current?.id === id && $('text').value === original) {
      $('text').value = '';
      setReplyTarget(null);
      updateComposer();
    }
    if (drafts.get(id) === original) drafts.delete(id);
    append(msg);
    await refresh();
  } finally {
    sending = false;
    updateComposer();
  }
});
$('text').onkeydown = e => {
  if (!e.isComposing && e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); $('send').click(); }
};
function closeComposerPlusTray() {
  if ($('composerPlusTray')) $('composerPlusTray').hidden = true;
  if ($('composerPlusBtn')) {
    $('composerPlusBtn').classList.remove('active');
    $('composerPlusBtn').setAttribute('aria-expanded', 'false');
  }
}
if ($('composerPlusBtn')) {
  $('composerPlusBtn').addEventListener('click', e => {
    e.stopPropagation();
    const tray = $('composerPlusTray');
    if (!tray) return;
    const willOpen = tray.hidden;
    if (willOpen) closeEmojiPanel();
    tray.hidden = !willOpen;
    $('composerPlusBtn').classList.toggle('active', willOpen);
    $('composerPlusBtn').setAttribute('aria-expanded', String(willOpen));
  });
}
document.addEventListener('click', e => {
  const tray = $('composerPlusTray');
  const btn = $('composerPlusBtn');
  if (tray && !tray.hidden && !tray.contains(e.target) && e.target !== btn && !btn?.contains(e.target)) {
    closeComposerPlusTray();
  }
});
document.addEventListener('keydown', e => {
  if (e.key === 'Escape' && $('composerPlusTray') && !$('composerPlusTray').hidden) {
    closeComposerPlusTray();
  }
});
function pick(photo) {
  closeComposerPlusTray();
  $('file').value = '';
  $('file').accept = photo ? 'image/jpeg,image/png,image/webp,image/gif' : '';
  $('file').click();
}
click('attach', () => pick(false));
click('photo', () => pick(true));

/* ---------- 语音消息录制与播放（PC 端与 Android 互通） ---------- */
let activeVoiceAudio = null, activeVoiceMsgId = null;
function stopActiveVoice() {
  if (activeVoiceAudio) {
    try { activeVoiceAudio.pause(); } catch {}
    activeVoiceAudio = null;
  }
  activeVoiceMsgId = null;
  for (const el of document.querySelectorAll('.voiceBubble.playing')) {
    el.classList.remove('playing');
  }
}
function togglePlayVoice(m, btn) {
  const id = String(m.id);
  if (activeVoiceMsgId === id && activeVoiceAudio) {
    stopActiveVoice();
    return;
  }
  stopActiveVoice();
  const src = localImageCache.get(m.imageUrl) || m.imageUrl;
  const audio = new Audio(src);
  activeVoiceAudio = audio;
  activeVoiceMsgId = id;
  btn?.classList.add('playing');
  const cleanup = () => {
    if (activeVoiceAudio === audio) stopActiveVoice();
  };
  audio.onended = cleanup;
  audio.onerror = () => { cleanup(); toast('语音播放失败，请稍后重试'); };
  audio.play().catch(() => { cleanup(); toast('无法播放语音'); });
}

let voiceRecStream = null, voiceRecorder = null, voiceChunks = [], voiceRecStartedAt = 0;
let voiceRecTick = null, voiceRecCtx = null, voiceRecAnalyser = null, voiceRecCancelFlag = false;

function stopVoiceRecResources() {
  clearInterval(voiceRecTick);
  voiceRecTick = null;
  if (voiceRecCtx) { try { voiceRecCtx.close(); } catch {} voiceRecCtx = null; voiceRecAnalyser = null; }
  if (voiceRecStream) {
    for (const t of voiceRecStream.getTracks()) { try { t.stop(); } catch {} }
    voiceRecStream = null;
  }
  if ($('voiceRecorderBar')) $('voiceRecorderBar').hidden = true;
  if ($('voiceBtn')) {
    $('voiceBtn').classList.remove('active');
    $('voiceBtn').setAttribute('aria-pressed', 'false');
  }
}
function cancelVoiceRecording() {
  if (!voiceRecorder) { stopVoiceRecResources(); return; }
  voiceRecCancelFlag = true;
  try { if (voiceRecorder.state !== 'inactive') voiceRecorder.stop(); } catch {}
  voiceRecorder = null;
  stopVoiceRecResources();
}
function pickAudioRecorderMime() {
  if (typeof MediaRecorder === 'undefined') return '';
  for (const m of ['audio/webm;codecs=opus', 'audio/webm', 'audio/mp4', 'audio/ogg;codecs=opus']) {
    try { if (MediaRecorder.isTypeSupported(m)) return m; } catch {}
  }
  return '';
}
async function startVoiceRecording() {
  if (!current) return;
  if (voiceRecorder) { finishVoiceRecording(); return; }
  closeEmojiPanel();
  closeComposerPlusTray();
  stopActiveVoice();
  if (!navigator.mediaDevices?.getUserMedia || typeof MediaRecorder === 'undefined') {
    toast('当前系统环境不支持麦克风录音');
    return;
  }
  try {
    const devId = localStorage.micId || '';
    voiceRecStream = await navigator.mediaDevices.getUserMedia({
      audio: devId ? { deviceId: { ideal: devId } } : true,
    });
  } catch {
    toast('无法打开麦克风，请在系统或设置中允许麦克风权限');
    return;
  }
  voiceChunks = [];
  voiceRecCancelFlag = false;
  voiceRecStartedAt = Date.now();
  const mime = pickAudioRecorderMime();
  try {
    voiceRecorder = mime ? new MediaRecorder(voiceRecStream, { mimeType: mime }) : new MediaRecorder(voiceRecStream);
  } catch {
    voiceRecorder = new MediaRecorder(voiceRecStream);
  }
  voiceRecorder.ondataavailable = e => { if (e.data && e.data.size > 0) voiceChunks.push(e.data); };
  voiceRecorder.onstop = () => {
    const cancelled = voiceRecCancelFlag;
    const elapsedMs = Date.now() - voiceRecStartedAt;
    const chunks = voiceChunks;
    const usedMime = voiceRecorder?.mimeType || mime || 'audio/webm';
    voiceRecorder = null;
    stopVoiceRecResources();
    if (cancelled || !chunks.length) return;
    if (elapsedMs < 700) { toast('说话时间太短'); return; }
    const sec = Math.max(1, Math.min(60, Math.round(elapsedMs / 1000)));
    const ext = /mp4/i.test(usedMime) ? 'm4a' : (/ogg/i.test(usedMime) ? 'ogg' : 'webm');
    const blob = new Blob(chunks, { type: usedMime });
    const file = new File([blob], `voice-${Date.now()}.${ext}`, { type: usedMime });
    sendVoiceFile(file, sec).catch(report);
  };
  try {
    const AC = window.AudioContext || window.webkitAudioContext;
    if (AC) {
      voiceRecCtx = new AC();
      const src = voiceRecCtx.createMediaStreamSource(voiceRecStream);
      voiceRecAnalyser = voiceRecCtx.createAnalyser();
      voiceRecAnalyser.fftSize = 128;
      src.connect(voiceRecAnalyser);
    }
  } catch {}
  voiceRecorder.start(200);
  $('voiceRecorderBar').hidden = false;
  $('voiceBtn').classList.add('active');
  $('voiceBtn').setAttribute('aria-pressed', 'true');
  $('voiceRecTimer').textContent = '00:00 / 01:00';
  const freq = voiceRecAnalyser ? new Uint8Array(voiceRecAnalyser.frequencyBinCount) : null;
  voiceRecTick = setInterval(() => {
    const sec = Math.min(60, Math.floor((Date.now() - voiceRecStartedAt) / 1000));
    $('voiceRecTimer').textContent = `${String(Math.floor(sec / 60)).padStart(2, '0')}:${String(sec % 60).padStart(2, '0')} / 01:00`;
    if (voiceRecAnalyser && freq) {
      voiceRecAnalyser.getByteFrequencyData(freq);
      const bars = $('voiceRecBars')?.children;
      if (bars) {
        for (let i = 0; i < bars.length; i++) {
          const v = freq[(i * 4 + 2) % freq.length] || 0;
          bars[i].style.height = Math.max(5, Math.min(22, Math.round(5 + (v / 255) * 18))) + 'px';
        }
      }
    }
    if (sec >= 60) finishVoiceRecording();
  }, 110);
}
function finishVoiceRecording() {
  if (!voiceRecorder) return;
  voiceRecCancelFlag = false;
  try { if (voiceRecorder.state !== 'inactive') voiceRecorder.stop(); } catch {}
}
async function sendVoiceFile(file, durationSec) {
  if (!current || !file) return;
  const convId = current.id;
  const replySnap = replyTarget;
  if (replySnap) setReplyTarget(null);
  const localUrl = URL.createObjectURL(file);
  const tempId = --tempMsgSeq;
  append({
    id: tempId,
    conversationId: convId,
    senderPid: user.pid,
    senderName: user.nickname || user.name || '我',
    senderAvatar: user.avatarUrl || '',
    kind: 'voice',
    content: String(durationSec),
    imageUrl: localUrl,
    createdAt: new Date().toISOString(),
    _optimistic: true,
  });
  $('transfer').textContent = '正在发送语音…';
  try {
    const form = new FormData();
    form.append('file', file, file.name || 'voice.webm');
    const uploaded = await chat('voice', form);
    const meta = {
      conversationId: convId,
      kind: 'voice',
      imageUrl: uploaded.url,
      content: String(durationSec),
      clientMsgId: crypto.randomUUID(),
    };
    if (replySnap?.id) meta.replyToId = replySnap.id;
    const msg = await chat('messages', meta);
    localImageCache.set(msg.imageUrl, localUrl);
    entries.delete(tempId);
    if (current?.id === convId) {
      LocalStore.upsert(convId, [msg]);
      entries.set(msg.id, msg);
      rebuildMessagesDom();
      jump();
    }
    refresh().catch(() => {});
  } catch (err) {
    entries.delete(tempId);
    URL.revokeObjectURL(localUrl);
    if (current?.id === convId) rebuildMessagesDom();
    throw err;
  } finally {
    $('transfer').textContent = '';
  }
}
click('voiceBtn', () => startVoiceRecording());
click('voiceRecCancel', () => cancelVoiceRecording());
click('voiceRecSend', () => finishVoiceRecording());

function isStaticHdImageFile(file) {
  const t = String(file?.type || '').toLowerCase();
  if (t === 'image/jpeg' || t === 'image/jpg' || t === 'image/png') return true;
  if (!t && /\.(jpe?g|png)$/i.test(file?.name || '')) return true;
  return false;
}

function uploadHdImageAsset(file, originalMode, clientRequestId, onProgress, onAbortSetter) {
  return new Promise((resolve, reject) => {
    const base = String(server || '').replace(/\/+$/, '');
    const xhr = new XMLHttpRequest();
    xhr.open('POST', base + '/api/images');
    if (token) xhr.setRequestHeader('Authorization', token);
    xhr.upload.onprogress = e => {
      if (e.lengthComputable && e.total > 0) {
        onProgress?.(Math.min(99, Math.round((e.loaded * 100) / e.total)));
      }
    };
    xhr.onload = () => {
      try {
        const parsed = JSON.parse(xhr.responseText || '{}');
        if (xhr.status >= 200 && xhr.status < 300 && parsed.code === 0 && parsed.data?.imageId) {
          resolve(parsed.data);
          return;
        }
        const err = Error(parsed.message || `图片上传失败 (${xhr.status})`);
        err.status = xhr.status;
        err.failureCode = parsed.data?.failureCode;
        reject(err);
      } catch {
        reject(Error(`图片上传失败 (${xhr.status})`));
      }
    };
    xhr.onerror = () => reject(Error('网络异常，图片上传中断'));
    xhr.onabort = () => {
      const e = Error('已取消上传');
      e.aborted = true;
      reject(e);
    };
    onAbortSetter?.(() => xhr.abort());
    const fd = new FormData();
    // 原图模式直接上传原始 File/Blob，严禁经 Canvas 重绘或客户端压缩替换源文件
    fd.append('file', file, file.name || 'image.jpg');
    fd.append('mode', originalMode ? 'ORIGINAL' : 'NORMAL');
    if (clientRequestId) fd.append('clientRequestId', clientRequestId);
    xhr.send(fd);
  });
}

async function waitForHdImageReady(imageId, signalObj) {
  const deadline = Date.now() + 45_000;
  const base = String(server || '').replace(/\/+$/, '');
  while (Date.now() < deadline) {
    if (signalObj?.cancelled) {
      const e = Error('已取消上传');
      e.aborted = true;
      throw e;
    }
    const res = await fetch(base + '/api/images/' + encodeURIComponent(imageId), {
      headers: token ? { Authorization: token } : {},
      credentials: 'omit',
    });
    const parsed = await res.json().catch(() => ({}));
    if (!res.ok || parsed.code !== 0) {
      throw Error(parsed.message || '查询图片处理状态失败');
    }
    const st = parsed.data?.status;
    if (st === 'READY') return parsed.data;
    if (st === 'FAILED') {
      throw Error('服务端图片处理失败 (' + (parsed.data?.failureCode || 'FAILED') + ')');
    }
    await new Promise(r => setTimeout(r, 240));
  }
  throw Error('图片处理超时，请稍后重试');
}

const WX_RING_R = 20;
const WX_RING_CIRC = 2 * Math.PI * WX_RING_R;

function buildWxUploadRing(progress, isVideo, onCancel) {
  const ratio = Math.max(0.06, Math.min(1, Number(progress) || 0.08));
  const wrap = node('div', null, 'wxUploadRing' + (isVideo ? ' videoRing' : '') + (onCancel ? ' cancellable' : ''));
  const ns = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(ns, 'svg');
  svg.setAttribute('viewBox', '0 0 48 48');
  svg.setAttribute('width', isVideo ? '46' : '44');
  svg.setAttribute('height', isVideo ? '46' : '44');
  const track = document.createElementNS(ns, 'circle');
  track.setAttribute('class', 'wxRingTrack');
  track.setAttribute('cx', '24');
  track.setAttribute('cy', '24');
  track.setAttribute('r', String(WX_RING_R));
  const arc = document.createElementNS(ns, 'circle');
  arc.setAttribute('class', 'wxRingArc');
  arc.setAttribute('cx', '24');
  arc.setAttribute('cy', '24');
  arc.setAttribute('r', String(WX_RING_R));
  arc.style.strokeDasharray = WX_RING_CIRC.toFixed(2);
  arc.style.strokeDashoffset = (WX_RING_CIRC * (1 - ratio)).toFixed(2);
  svg.append(track, arc);
  wrap.append(svg);
  if (isVideo) {
    const bars = node('span', null, 'wxPauseBars');
    bars.append(node('i'), node('i'));
    wrap.append(bars);
  }
  if (onCancel) {
    wrap.title = '点击取消发送';
    wrap.onclick = e => { e.stopPropagation(); onCancel(); };
  }
  return wrap;
}

function updateOptimisticProgress(tempId, ratio) {
  const m = entries.get(tempId);
  if (!m) return;
  const clamped = Math.max(0.06, Math.min(1, Number(ratio) || 0.06));
  m._progress = clamped;
  if (current?.id !== m.conversationId) return;
  const arc = $('messages').querySelector('[data-id="' + tempId + '"] .wxRingArc');
  if (arc) {
    arc.style.strokeDashoffset = (WX_RING_CIRC * (1 - clamped)).toFixed(2);
  }
}

function updateOptimisticUploadLabel(tempId, text, failed = false) {
  const m = entries.get(tempId);
  if (!m) return;
  const wasFailed = Boolean(m._failed);
  m._uploadText = text;
  m._failed = failed;
  if (current?.id === m.conversationId && (failed || wasFailed)) rebuildMessagesDom();
}

function cancelHdUpload(tempId) {
  const job = pendingHdUploads.get(tempId);
  if (job) {
    job.cancelled = true;
    try { job.abort?.(); } catch {}
    if (job.localPreviewUrl) { try { URL.revokeObjectURL(job.localPreviewUrl); } catch {} }
    pendingHdUploads.delete(tempId);
  }
  const m = entries.get(tempId);
  if (m) {
    entries.delete(tempId);
    if (current?.id === m.conversationId) rebuildMessagesDom();
  }
}

async function retryHdUpload(tempId) {
  const job = pendingHdUploads.get(tempId);
  if (!job || job.running) return;
  await executeHdImageUploadJob(tempId, job);
}

async function executeHdImageUploadJob(tempId, job) {
  job.running = true;
  job.cancelled = false;
  updateOptimisticUploadLabel(tempId, '', false);
  updateOptimisticProgress(tempId, 0.06);
  try {
    const uploaded = await uploadHdImageAsset(
      job.file,
      job.originalMode,
      job.clientRequestId,
      pct => {
        updateOptimisticProgress(tempId, 0.06 + (pct / 100) * 0.78);
      },
      abortFn => {
        job.abort = abortFn;
        const m = entries.get(tempId);
        if (m && current?.id === m.conversationId) rebuildMessagesDom();
      }
    );
    job.abort = null;
    updateOptimisticProgress(tempId, 0.88);
    const readyStatus = await waitForHdImageReady(uploaded.imageId, job);
    updateOptimisticProgress(tempId, 0.96);

    const payload = {
      conversationId: job.convId,
      kind: 'image',
      imageAssetId: readyStatus.imageId,
      clientMsgId: job.clientMsgId,
    };
    if (job.replyToId) payload.replyToId = job.replyToId;
    const msg = await chat('messages', payload);
    if (job.localPreviewUrl) {
      try { URL.revokeObjectURL(job.localPreviewUrl); } catch {}
      job.localPreviewUrl = '';
    }
    pendingHdUploads.delete(tempId);
    entries.delete(tempId);
    if (current?.id === job.convId) {
      LocalStore.upsert(job.convId, [msg]);
      entries.set(msg.id, msg);
      rebuildMessagesDom();
      jump();
    }
    refresh().catch(() => {});
  } catch (err) {
    job.running = false;
    job.abort = null;
    if (err?.aborted || job.cancelled) {
      cancelHdUpload(tempId);
      return;
    }
    updateOptimisticUploadLabel(tempId, err?.message || '上传失败，点击重试', true);
    toast(err?.message || '图片发送失败，可点击气泡重试');
  } finally {
    job.running = false;
    $('transfer').textContent = '';
  }
}

async function sendMediaFiles(fileList, mode = 'auto', opts = {}) {
  if (!current) return;
  const files = [...(fileList || [])].filter(Boolean).slice(0, 5);
  if (!files.length) return;
  if ((fileList?.length || 0) > 5) toast('单次最多发送 5 个文件，已自动截取前 5 个');
  const convId = current.id;
  const originalMode = Boolean(opts.originalMode);
  $('attach').disabled = $('photo').disabled = $('emojiBtn').disabled = true;
  try {
    let idx = 0;
    for (const file of files) {
      idx++;
      if (!file.size || file.size > 20 * 1024 * 1024) {
        throw Error((file.name || '文件') + ' 超出大小限制（1 字节至 20 MB）');
      }
      const isImgType = /^image\/(jpeg|png|webp|gif|bmp)$/i.test(file.type || '');
      const asPhoto = mode === 'image' || (mode === 'auto' && isImgType);

      // 静态 JPEG/PNG 走新版分层高清图片管道（POST /api/images）：原图字节零改写，普通模式自动清理 EXIF/GPS 并生成 360px/2048px 衍生图
      if (asPhoto && isStaticHdImageFile(file)) {
        const localPreviewUrl = URL.createObjectURL(file);
        const tempId = --tempMsgSeq;
        const replySnap = idx === 1 ? replyTarget : null;
        const job = {
          convId,
          file,
          originalMode,
          clientRequestId: crypto.randomUUID(),
          clientMsgId: crypto.randomUUID(),
          replyToId: replySnap?.id || null,
          localPreviewUrl,
          abort: null,
          running: false,
          cancelled: false,
        };
        pendingHdUploads.set(tempId, job);
        if (current?.id === convId) {
          append({
            id: tempId,
            conversationId: convId,
            senderPid: user.pid,
            senderName: user.nickname || user.name || '我',
            senderAvatar: user.avatarUrl || '',
            kind: 'image',
            content: '',
            imageUrl: localPreviewUrl,
            createdAt: new Date().toISOString(),
            replyTo: replySnap ? {
              id: replySnap.id, senderPid: replySnap.senderPid, senderName: replySnap.senderName,
              kind: replySnap.kind, content: replySnap.content, recalled: false,
            } : null,
            _optimistic: true,
            _uploadText: originalMode ? '准备上传原图…' : '准备上传…',
          });
        }
        if (idx === 1) setReplyTarget(null);
        await executeHdImageUploadJob(tempId, job);
        continue;
      }

      if (asPhoto && originalMode && !isStaticHdImageFile(file)) {
        toast('原图模式当前支持静态 JPEG / PNG，该格式将使用普通图片渠道发送');
      }

      // GIF / WebP / 非静态图兼容旧图片通道，其他类型按私密文件发送
      const legacyPhoto = mode === 'image' || (mode === 'auto' && isImgType && file.size <= 10 * 1024 * 1024);
      let ready = file;
      let tempId = null;
      let localPreviewUrl = '';
      if (legacyPhoto) {
        localPreviewUrl = URL.createObjectURL(file);
        tempId = --tempMsgSeq;
        if (current?.id === convId) {
          append({
            id: tempId,
            conversationId: convId,
            senderPid: user.pid,
            senderName: user.nickname || user.name || '我',
            senderAvatar: user.avatarUrl || '',
            kind: 'image',
            content: '',
            imageUrl: localPreviewUrl,
            createdAt: new Date().toISOString(),
            replyTo: idx === 1 && replyTarget ? {
              id: replyTarget.id, senderPid: replyTarget.senderPid, senderName: replyTarget.senderName,
              kind: replyTarget.kind, content: replyTarget.content, recalled: false,
            } : null,
            _optimistic: true,
          });
        }
        const standardImg = /^image\/(jpeg|png|webp|gif)$/i.test(file.type || '');
        if (file.type !== 'image/gif' && (file.size > 3.5 * 1024 * 1024 || !standardImg)) {
          ready = await shrinkImageFile(file, 3200, 0.94, false);
        }
        if (ready.size > 10 * 1024 * 1024) {
          ready = await shrinkImageFile(file, 2400, 0.90, true);
        }
        if (ready.size > 10 * 1024 * 1024) {
          if (tempId != null) { entries.delete(tempId); rebuildMessagesDom(); }
          if (localPreviewUrl) URL.revokeObjectURL(localPreviewUrl);
          throw Error('图片超过 10 MB，请改用文件发送');
        }
      }
      const body = new FormData();
      const replyId = idx === 1 ? (replyTarget?.id || null) : null;
      const meta = { conversationId: convId, clientMsgId: crypto.randomUUID() };
      if (replyId) meta.replyToId = replyId;
      body.append('file', ready, ready.name || file.name || (legacyPhoto ? 'screenshot.webp' : 'file.bin'));
      $('transfer').textContent = files.length > 1 ? `正在上传 (${idx}/${files.length})…` : '正在上传…';
      try {
        if (legacyPhoto) {
          const image = await chat('image', body);
          const msg = await chat('messages', { ...meta, kind: 'image', imageUrl: image.url });
          if (localPreviewUrl) localImageCache.set(msg.imageUrl, localPreviewUrl);
          if (tempId != null) entries.delete(tempId);
          if (current?.id === convId) {
            LocalStore.upsert(convId, [msg]);
            entries.set(msg.id, msg);
            rebuildMessagesDom();
            jump();
          }
        } else {
          for (const [k, v] of Object.entries(meta)) body.append(k, v);
          const msg = await chat('files', body);
          if (current?.id === convId) append(msg);
        }
      } catch (err) {
        if (tempId != null) {
          entries.delete(tempId);
          if (current?.id === convId) rebuildMessagesDom();
        }
        if (localPreviewUrl) URL.revokeObjectURL(localPreviewUrl);
        throw err;
      }
      if (idx === 1) setReplyTarget(null);
    }
    refresh().catch(() => {});
  } finally {
    $('transfer').textContent = '';
    $('attach').disabled = $('photo').disabled = $('emojiBtn').disabled = false;
  }
}
$('file').onchange = handle(async () => {
  const list = [...($('file').files || [])];
  $('file').value = '';
  if (!current || !list.length) return;
  const mode = $('file').accept ? 'image' : 'file';
  if (mode === 'image') {
    openImageSendQueue(list);
  } else {
    openFileSendQueue(list);
  }
});

/* ---------- 1. 微信风格表情面板 & 云端自定义表情包 ---------- */
const ALL_EMOJIS = [
  ['🙂','微笑 礼貌'],['😊','开心 愉快 笑'],['😁','呲牙 大笑'],['😄','哈哈 开心'],['😂','笑哭 破涕为笑'],['🤣','笑翻 哈哈'],
  ['🥰','喜欢 爱心 宠溺'],['😍','色 花痴 爱慕'],['😘','飞吻 亲亲'],['😉','眨眼 调皮'],['😋','馋 好吃 美味'],['😛','吐舌 调皮'],
  ['😜','鬼脸 淘气'],['🤪','滑稽 搞怪'],['🥳','庆祝 派对'],['😎','酷 墨镜 大佬'],['🤩','星星眼 崇拜'],['🤗','拥抱 抱抱'],
  ['🤭','偷笑 捂嘴'],['🤫','嘘 安静 保密'],['🤔','思考 想想 疑问'],['🫡','敬礼 收到 好的'],['😏','坏笑 得意'],['😒','无语 翻白眼'],
  ['🙄','白眼 呵呵'],['😬','尴尬 咧嘴'],['😌','安心 释然'],['😔','失落 难过'],['😪','困 犯困 睡觉'],['😴','睡觉 晚安'],
  ['😷','口罩 生病'],['🤒','发烧 感冒'],['🤕','受伤 头疼'],['🤢','恶心 想吐'],['🤮','呕吐 吐了'],['🤧','打喷嚏 感冒'],
  ['🥵','热 出汗'],['🥶','冷 发抖'],['😵','晕 眩晕'],['🤯','震惊 爆炸 裂开'],['🤠','牛仔 酷'],['🥺','可怜 委屈 拜托'],
  ['🥹','感动 含泪'],['😢','流泪 伤心'],['😭','大哭 哭泣 泪崩'],['😱','惊恐 吓死'],['😖','纠结 痛苦'],['😣','忍耐 难受'],
  ['😞','失望 沮丧'],['😓','汗 尴尬'],['😩','累 疲惫'],['😫','抓狂 崩溃'],['🥱','哈欠 困'],['😤','傲娇 生气'],
  ['😡','愤怒 生气 发火'],['🤬','发怒 骂人'],['😈','恶魔 坏笑'],['💀','骷髅 笑死 绝了'],['🤡','小丑 尴尬'],['💩','便便 搞怪'],
  ['👍','赞 点赞 棒 强'],['👎','踩 差评'],['👏','鼓掌 掌声 好棒'],['🙌','举手 欢呼 万岁'],['🤝','握手 合作 成交'],['🙏','拜托 谢谢 感谢'],
  ['👌','ok 好的 没问题'],['✌️','耶 胜利 剪刀手'],['🤞','加油 祝好运'],['🫶','比心 爱你'],['💪','加油 强壮 努力'],['👋','再见 挥手 你好'],
  ['👊','拳头 碰拳'],['✊','加油 握拳'],['☝️','注意 第一'],['👉','右 指'],['👈','左 指'],['👀','围观 偷看 盯'],
  ['❤️','爱心 红心 喜欢'],['🧡','橙心'],['💛','黄心'],['💚','绿心'],['💙','蓝心'],['💜','紫心'],
  ['💔','心碎 难过'],['💯','满分 100 完美'],['🔥','火 热门 厉害'],['✨','闪亮 星星 棒'],['⚡','闪电 快'],['💥','爆炸 炸裂'],
  ['🎉','庆祝 礼花 恭喜'],['🎊','彩带 祝贺'],['🎁','礼物 惊喜'],['🎈','气球 派对'],['🎂','蛋糕 生日'],['🌹','玫瑰 鲜花'],
  ['🌸','樱花 春天'],['🌻','向日葵 阳光'],['🍀','幸运 四叶草'],['🌈','彩虹 好运'],['☀️','太阳 晴天'],['🌙','月亮 晚安'],
  ['⭐','星星 收藏'],['☕','咖啡 加班 提神'],['🍵','喝茶 休息'],['🍺','啤酒 干杯'],['🥂','碰杯 庆祝'],['🍕','披萨 美食'],
  ['🍜','面条 吃面'],['🐱','猫 猫咪 可爱'],['🐶','狗 狗狗 旺财'],['🐼','熊猫 国宝'],['🦊','狐狸'],['💡','灵感 点子 想法'],
  ['📌','置顶 重点'],['📎','附件 文件'],['📁','文件夹 资料'],['✅','完成 通过 确认'],['❌','取消 错误 拒绝'],['⚠️','警告 注意'],
];
const DEFAULT_RECENT_EMOJIS = ['😘','😷','🥹','🤭','😳','😏','😭','😡','😁','😄'];
function getRecentEmojis() {
  try {
    const raw = JSON.parse(localStorage.getItem('wenhe_recent_emojis') || 'null');
    if (Array.isArray(raw) && raw.length) return raw.slice(0, 10);
  } catch {}
  return [...DEFAULT_RECENT_EMOJIS];
}
function recordRecentEmoji(ch) {
  const list = getRecentEmojis().filter(x => x !== ch);
  list.unshift(ch);
  try { localStorage.setItem('wenhe_recent_emojis', JSON.stringify(list.slice(0, 10))); } catch {}
}
async function loadStickers() {
  if (!token) return;
  try {
    const data = await chat('stickers');
    customStickers = Array.isArray(data) ? data : [];
    renderEmojiQuickPacks();
    if (!$('emojiPanel').hidden) renderEmojiPanel();
  } catch {}
}
function renderEmojiQuickPacks() {
  const box = $('emojiQuickPacks');
  if (!box) return;
  box.replaceChildren(...customStickers.slice(0, 4).map(s => {
    const b = node('button', null, 'emojiQuickThumb');
    b.type = 'button';
    b.title = s.name || '自定义表情包';
    const img = node('img');
    img.src = s.imageUrl;
    img.alt = s.name || '表情';
    img.referrerPolicy = 'no-referrer';
    b.append(img);
    b.onclick = () => { emojiTab = 'stickers'; renderEmojiPanel(); };
    return b;
  }));
}
function switchEmojiTab(tab) {
  emojiTab = tab;
  renderEmojiPanel();
  if (tab === 'search') $('emojiSearchInput')?.focus();
}
function buildEmojiGrid(chars) {
  const grid = node('div', null, 'emojiGrid');
  for (const item of chars) {
    const ch = Array.isArray(item) ? item[0] : item;
    const kw = Array.isArray(item) ? item[1] : '';
    const b = node('button', ch, 'emojiItem');
    b.type = 'button';
    b.title = kw ? `${ch} ${kw.split(' ')[0]}` : ch;
    b.onclick = () => {
      recordRecentEmoji(ch);
      insertEmojiAtCaret(ch);
      if (emojiTab === 'default') renderEmojiPanel();
    };
    grid.append(b);
  }
  return grid;
}
function buildStickerTile(s) {
  const tile = node('div', null, 'stickerTile');
  tile.title = s.name ? `${s.name}（点击发送）` : '点击发送表情包';
  const img = node('img');
  img.src = chatImageThumb(s.imageUrl, 240);
  img.onerror = () => {
    if (img.src !== s.imageUrl) { img.onerror = null; img.src = s.imageUrl; }
  };
  img.alt = s.name || '表情包';
  img.referrerPolicy = 'no-referrer';
  tile.onclick = handle(() => sendStickerMessage(s));
  const del = node('button', '×', 'stickerDelBtn');
  del.type = 'button';
  del.title = '移除此表情包';
  del.onclick = handle(async e => {
    e.stopPropagation();
    if (!confirm('确定从自定义表情包中移除此表情？')) return;
    await chat('stickers/' + s.id, undefined, { method: 'DELETE' });
    customStickers = customStickers.filter(x => x.id !== s.id);
    renderEmojiQuickPacks();
    renderEmojiPanel();
    toast('已移除表情包');
  });
  tile.append(img, del);
  return tile;
}
function renderEmojiPanel() {
  const body = $('emojiBody');
  if (!body) return;
  $('emojiSearchWrap').hidden = emojiTab !== 'search';
  for (const btn of document.querySelectorAll('.emojiNavBtn')) {
    const active = btn.dataset.etab === emojiTab;
    btn.classList.toggle('active', active);
    btn.setAttribute('aria-selected', String(active));
  }
  renderEmojiQuickPacks();
  const frag = document.createDocumentFragment();
  if (emojiTab === 'default') {
    const recent = getRecentEmojis();
    if (recent.length) {
      const h1 = node('div', null, 'emojiSectionTitle');
      h1.append(node('span', '最近使用'));
      frag.append(h1, buildEmojiGrid(recent));
    }
    const h2 = node('div', null, 'emojiSectionTitle');
    h2.append(node('span', '所有表情'));
    frag.append(h2, buildEmojiGrid(ALL_EMOJIS));
  } else if (emojiTab === 'stickers') {
    const h = node('div', null, 'emojiSectionTitle');
    h.append(node('span', `添加的表情（${customStickers.length}）`),
      node('small', uploadingSticker ? '上传中…' : '支持 PNG/JPG/GIF/WebP'));
    frag.append(h);
    const grid = node('div', null, 'stickerGrid');
    const addBtn = node('button', null, 'stickerAddTile');
    addBtn.type = 'button';
    addBtn.disabled = uploadingSticker;
    addBtn.title = '添加自定义表情包';
    addBtn.append(icon('plus'), node('span', uploadingSticker ? '上传中' : '添加'));
    addBtn.onclick = () => $('stickerFile').click();
    grid.append(addBtn);
    for (const s of customStickers) grid.append(buildStickerTile(s));
    frag.append(grid);
    if (!customStickers.length) {
      frag.append(node('p', '点击上方「+」上传自定义表情包，或在聊天记录中点击任意图片的「存为表情」收藏', 'hint'));
    }
  } else {
    const q = ($('emojiSearchInput').value || '').trim().toLowerCase();
    const matchedEmojis = q
      ? ALL_EMOJIS.filter(([ch, kw]) => ch.includes(q) || kw.toLowerCase().includes(q))
      : ALL_EMOJIS.slice(0, 40);
    const matchedStickers = q
      ? customStickers.filter(s => (s.name || '').toLowerCase().includes(q))
      : customStickers.slice(0, 10);
    if (matchedEmojis.length) {
      const h1 = node('div', null, 'emojiSectionTitle');
      h1.append(node('span', q ? `匹配表情（${matchedEmojis.length}）` : '热门表情'));
      frag.append(h1, buildEmojiGrid(matchedEmojis));
    }
    if (matchedStickers.length) {
      const h2 = node('div', null, 'emojiSectionTitle');
      h2.append(node('span', `自定义表情包（${matchedStickers.length}）`));
      frag.append(h2);
      const grid = node('div', null, 'stickerGrid');
      for (const s of matchedStickers) grid.append(buildStickerTile(s));
      frag.append(grid);
    }
    if (!matchedEmojis.length && !matchedStickers.length) {
      frag.append(node('p', '没有找到匹配的表情或表情包', 'hint'));
    }
  }
  body.replaceChildren(frag);
}
async function sendStickerMessage(sticker) {
  if (!current || !sticker?.imageUrl) return;
  const convId = current.id;
  const replyId = replyTarget?.id || null;
  closeEmojiPanel();
  const payload = { conversationId: convId, kind: 'sticker', imageUrl: sticker.imageUrl, clientMsgId: crypto.randomUUID() };
  if (replyId) payload.replyToId = replyId;
  const msg = await chat('messages', payload);
  setReplyTarget(null);
  if (current?.id === convId) append(msg);
  await refresh();
}
async function saveStickerFromUrl(imageUrl) {
  const saved = await chat('stickers/from-url', { imageUrl });
  if (!customStickers.some(s => s.id === saved.id)) {
    customStickers.unshift(saved);
  }
  renderEmojiQuickPacks();
  if (!$('emojiPanel').hidden) renderEmojiPanel();
  toast('已添加到自定义表情包');
}
async function uploadCustomStickers(fileList) {
  const files = [...(fileList || [])].filter(Boolean).slice(0, 10);
  if (!files.length || uploadingSticker) return;
  uploadingSticker = true;
  renderEmojiPanel();
  let added = 0;
  let lastErr = null;
  try {
    for (const file of files) {
      if (file.size > 5 * 1024 * 1024) { toast(`${file.name || '图片'} 超过 5 MB，已跳过`); continue; }
      let ready = file;
      if (file.type !== 'image/gif' && (file.size > 400 * 1024 || !/^image\/(jpeg|png|webp)$/.test(file.type || ''))) {
        ready = await shrinkImageFile(file, 512, 0.88, true);
      }
      const form = new FormData();
      form.append('file', ready, ready.name || file.name || 'sticker.webp');
      const stem = (file.name || '').replace(/\.[^.]+$/, '').slice(0, 60);
      if (stem) form.append('name', stem);
      try {
        const saved = await chat('stickers', form);
        customStickers.unshift(saved);
        added++;
      } catch (err) {
        lastErr = err;
      }
    }
    if (added) toast(`已上传 ${added} 个自定义表情包至云端 OSS`);
    else if (lastErr) throw lastErr;
  } finally {
    uploadingSticker = false;
    emojiTab = 'stickers';
    renderEmojiQuickPacks();
    renderEmojiPanel();
  }
}
$('stickerFile').onchange = handle(async () => {
  // 必须先拷贝 FileList 快照再清空 value，否则 WebView2 会同步清空实时 FileList 导致上传为空
  const files = Array.from($('stickerFile').files || []);
  $('stickerFile').value = '';
  await uploadCustomStickers(files);
});
for (const btn of document.querySelectorAll('.emojiNavBtn')) {
  btn.onclick = () => switchEmojiTab(btn.dataset.etab);
}
click('emojiUploadQuick', () => {
  emojiTab = 'stickers';
  renderEmojiPanel();
  $('stickerFile').click();
});
$('emojiSearchInput').oninput = () => renderEmojiPanel();
function insertEmojiAtCaret(emoji) {
  const el = $('text');
  const start = el.selectionStart ?? el.value.length;
  const end = el.selectionEnd ?? el.value.length;
  const next = el.value.slice(0, start) + emoji + el.value.slice(end);
  if (next.length > el.maxLength) return;
  el.value = next;
  const pos = start + emoji.length;
  el.setSelectionRange(pos, pos);
  el.focus();
  updateComposer();
}
function closeEmojiPanel() {
  if (!$('emojiPanel') || $('emojiPanel').hidden) return;
  $('emojiPanel').hidden = true;
  if ($('emojiBtn')) {
    $('emojiBtn').classList.remove('active');
    $('emojiBtn').setAttribute('aria-expanded', 'false');
  }
}
click('emojiBtn', () => {
  const panel = $('emojiPanel');
  if (!panel) return;
  if (!panel.hidden) { closeEmojiPanel(); return; }
  renderEmojiPanel();
  panel.hidden = false;
  $('emojiBtn').classList.add('active');
  $('emojiBtn').setAttribute('aria-expanded', 'true');
  if (!customStickers.length) loadStickers().catch(() => {});
});
document.addEventListener('click', e => {
  const panel = $('emojiPanel');
  if (!panel || panel.hidden) return;
  if (panel.contains(e.target) || $('emojiBtn').contains(e.target)) return;
  closeEmojiPanel();
});
document.addEventListener('keydown', e => {
  if (e.key === 'Escape') {
    closeEmojiPanel();
    if (groupDrawerOpen && !document.querySelector('dialog[open]')) closeGroupDrawer();
  }
});

/* ---------- 1.5 微信风格群聊 / 聊天信息抽屉 & 真实群二维码 ---------- */
const QrSvg = (() => {
  const EXP = new Uint8Array(512), LOG = new Uint8Array(256);
  for (let i = 0, v = 1; i < 255; i++) { EXP[i] = v; LOG[v] = i; v = (v << 1) ^ (v >= 128 ? 0x11d : 0); }
  for (let i = 255; i < 512; i++) EXP[i] = EXP[i - 255];
  const gfMul = (a, b) => (a && b) ? EXP[LOG[a] + LOG[b]] : 0;
  function rsPoly(deg) {
    let p = [1];
    for (let i = 0; i < deg; i++) {
      const next = new Array(p.length + 1).fill(0);
      for (let j = 0; j < p.length; j++) { next[j] ^= p[j]; next[j + 1] ^= gfMul(p[j], EXP[i]); }
      p = next;
    }
    return p;
  }
  function rsEc(data, ecLen) {
    const gen = rsPoly(ecLen);
    const res = new Uint8Array(ecLen);
    for (const b of data) {
      const factor = b ^ res[0];
      res.copyWithin(0, 1);
      res[ecLen - 1] = 0;
      for (let j = 0; j < ecLen; j++) res[j] ^= gfMul(gen[j + 1], factor);
    }
    return res;
  }
  const SPECS = [
    [1, 21, 19, 7, []],
    [2, 25, 34, 10, [6, 18]],
    [3, 29, 55, 15, [6, 22]],
    [4, 33, 80, 20, [6, 26]],
    [5, 37, 108, 26, [6, 30]],
  ];
  function encode(text) {
    const bytes = new TextEncoder().encode(text);
    const spec = SPECS.find(s => bytes.length + 2 <= s[2]) || SPECS[SPECS.length - 1];
    const [ver, n, dataCap, ecLen, align] = spec;
    const payload = bytes.slice(0, Math.max(0, dataCap - 2));
    const bits = [];
    const pushBits = (val, len) => { for (let i = len - 1; i >= 0; i--) bits.push((val >> i) & 1); };
    pushBits(0b0100, 4);
    pushBits(payload.length, 8);
    for (const b of payload) pushBits(b, 8);
    pushBits(0, Math.min(4, dataCap * 8 - bits.length));
    while (bits.length % 8) bits.push(0);
    const data = [];
    for (let i = 0; i < bits.length; i += 8) {
      let v = 0;
      for (let j = 0; j < 8; j++) v = (v << 1) | bits[i + j];
      data.push(v);
    }
    for (let pad = 0; data.length < dataCap; pad++) data.push(pad % 2 === 0 ? 0xec : 0x11);
    const ec = rsEc(data, ecLen);
    const code = [...data, ...ec];
    const mat = Array.from({ length: n }, () => new Int8Array(n).fill(-1));
    const func = Array.from({ length: n }, () => new Uint8Array(n));
    const setF = (r, c, v) => { if (r >= 0 && c >= 0 && r < n && c < n) { mat[r][c] = v; func[r][c] = 1; } };
    const finder = (r0, c0) => {
      for (let dr = -1; dr <= 7; dr++) for (let dc = -1; dc <= 7; dc++) {
        const inside = dr >= 0 && dr <= 6 && dc >= 0 && dc <= 6;
        const on = inside && (dr === 0 || dr === 6 || dc === 0 || dc === 6 || (dr >= 2 && dr <= 4 && dc >= 2 && dc <= 4));
        setF(r0 + dr, c0 + dc, on ? 1 : 0);
      }
    };
    finder(0, 0); finder(0, n - 7); finder(n - 7, 0);
    for (let i = 8; i < n - 8; i++) { setF(6, i, i % 2 === 0 ? 1 : 0); setF(i, 6, i % 2 === 0 ? 1 : 0); }
    for (const r of align) for (const c of align) {
      if (func[r][c]) continue;
      for (let dr = -2; dr <= 2; dr++) for (let dc = -2; dc <= 2; dc++) {
        setF(r + dr, c + dc, Math.max(Math.abs(dr), Math.abs(dc)) !== 1 ? 1 : 0);
      }
    }
    setF(4 * ver + 9, 8, 1);
    for (let i = 0; i < 9; i++) { if (!func[8][i]) setF(8, i, 0); if (!func[i][8]) setF(i, 8, 0); }
    for (let i = 0; i < 8; i++) { setF(8, n - 1 - i, 0); setF(n - 1 - i, 8, 0); }
    let bitIdx = 0;
    for (let col = n - 1; col >= 1; col -= 2) {
      if (col === 6) col--;
      const upward = ((n - 1 - col) >> 1) % 2 === 0;
      for (let step = 0; step < n; step++) {
        const r = upward ? n - 1 - step : step;
        for (const c of [col, col - 1]) {
          if (func[r][c]) continue;
          const b = bitIdx < code.length * 8 ? ((code[bitIdx >> 3] >> (7 - (bitIdx & 7))) & 1) : 0;
          bitIdx++;
          mat[r][c] = b ^ ((r + c) % 2 === 0 ? 1 : 0);
        }
      }
    }
    const fmt = 0x77c4;
    const fBit = i => (fmt >> i) & 1;
    for (let i = 0; i <= 5; i++) mat[8][i] = fBit(14 - i);
    mat[8][7] = fBit(8); mat[8][8] = fBit(7); mat[7][8] = fBit(6);
    for (let i = 0; i <= 5; i++) mat[5 - i][8] = fBit(5 - i);
    for (let i = 0; i < 8; i++) mat[8][n - 8 + i] = fBit(7 - i);
    for (let i = 0; i < 7; i++) mat[n - 1 - i][8] = fBit(14 - i);
    return mat;
  }
  function toSvg(text) {
    const mat = encode(text);
    const n = mat.length, quiet = 4, total = n + quiet * 2;
    const ns = 'http://www.w3.org/2000/svg';
    const svg = document.createElementNS(ns, 'svg');
    svg.setAttribute('viewBox', `0 0 ${total} ${total}`);
    svg.setAttribute('shape-rendering', 'crispEdges');
    const bg = document.createElementNS(ns, 'rect');
    bg.setAttribute('width', String(total));
    bg.setAttribute('height', String(total));
    bg.setAttribute('fill', '#ffffff');
    svg.append(bg);
    let d = '';
    for (let r = 0; r < n; r++) {
      for (let c = 0; c < n; c++) {
        if (mat[r][c] === 1) d += `M${c + quiet},${r + quiet}h1v1h-1z`;
      }
    }
    const path = document.createElementNS(ns, 'path');
    path.setAttribute('d', d);
    path.setAttribute('fill', '#111827');
    svg.append(path);
    return svg;
  }
  return { toSvg };
})();

function isCurrentGroupOwner() {
  return Boolean(current && current.type === 'group' && (current.myRole === 'owner' || current.ownerPid === user?.pid));
}
function closeGroupDrawer() {
  groupDrawerOpen = false;
  gdRemoveMode = false;
  if ($('groupDrawer')) $('groupDrawer').hidden = true;
  if ($('groupDrawerBackdrop')) $('groupDrawerBackdrop').hidden = true;
  if ($('roomMoreBtn')) {
    $('roomMoreBtn').classList.remove('active');
    $('roomMoreBtn').setAttribute('aria-expanded', 'false');
  }
}
function toggleGroupDrawer() {
  if (!current) return;
  if (groupDrawerOpen) { closeGroupDrawer(); return; }
  closeEmojiPanel();
  groupDrawerOpen = true;
  gdRemoveMode = false;
  $('gdMemberSearch').value = '';
  renderGroupDrawer();
  $('groupDrawer').hidden = false;
  $('groupDrawerBackdrop').hidden = false;
  $('roomMoreBtn').classList.add('active');
  $('roomMoreBtn').setAttribute('aria-expanded', 'true');
  chat('conversations/' + current.id).then(fresh => {
    if (!current || fresh.id !== current.id) return;
    current = fresh;
    rooms = rooms.map(r => r.id === fresh.id ? fresh : r);
    syncThreadHeader();
    if (groupDrawerOpen) renderGroupDrawer();
  }).catch(() => {});
}
function renderGroupDrawer() {
  if (!current) return;
  const isGroup = current.type === 'group';
  const owner = isCurrentGroupOwner();
  $('gdMemberSection').hidden = false;
  $('gdMemberSearch').parentElement.hidden = !isGroup;
  $('gdMetaSection').hidden = !isGroup;
  $('gdRowQr').hidden = !isGroup;
  $('gdWrapInviteConfirm').hidden = !isGroup;
  $('gdWrapSaveContacts').hidden = !isGroup;
  $('gdWrapShowNick').hidden = !isGroup;
  $('gdLeaveGroupBtn').hidden = !isGroup;

  const q = isGroup ? ($('gdMemberSearch').value || '').trim().toLowerCase() : '';
  const members = (current.members || []).filter(m =>
    !q || (m.groupNickname || '').toLowerCase().includes(q) || (m.name || '').toLowerCase().includes(q)
  );
  const grid = $('gdMemberGrid');
  const frag = document.createDocumentFragment();
  for (const m of members) {
    const label = m.groupNickname || m.name || '成员';
    const tile = node('button', null, 'gdMemberTile');
    tile.type = 'button';
    tile.title = label + (m.role === 'owner' ? '（群主）' : '');
    tile.append(avatar(label, m.avatarUrl));
    if (isGroup && m.role === 'owner') tile.append(node('span', '群主', 'gdOwnerTag'));
    if (isGroup && gdRemoveMode && owner && m.pid !== user?.pid) {
      tile.append(node('span', '−', 'gdKickBadge'));
      tile.onclick = handle(async () => {
        if (!confirm(`确定将「${label}」移出群聊？`)) return;
        const updated = await chat(`conversations/${current.id}/members/${encodeURIComponent(m.pid)}`, undefined, { method: 'DELETE' });
        applyUpdatedConversation(updated);
        toast(`已将「${label}」移出群聊`);
      });
    } else {
      tile.onclick = handle(() => openProfileCard(m.pid, { pid: m.pid, name: m.name, avatarUrl: m.avatarUrl }));
    }
    tile.append(node('span', label, 'gdMemberName'));
    frag.append(tile);
  }
  if (isGroup && (!current.inviteConfirm || owner)) {
    const addTile = node('button', null, 'gdMemberTile');
    addTile.type = 'button';
    const box = node('span', null, 'gdDashBox');
    box.append(icon('plus'));
    addTile.append(box, node('span', '添加', 'gdMemberName'));
    addTile.onclick = handle(openGroupAddDialog);
    frag.append(addTile);
  }
  if (isGroup && owner && (current.members?.length || 0) > 1) {
    const remTile = node('button', null, 'gdMemberTile' + (gdRemoveMode ? ' active' : ''));
    remTile.type = 'button';
    const box = node('span', null, 'gdDashBox');
    box.append(icon('minus'));
    remTile.append(box, node('span', gdRemoveMode ? '完成' : '移出', 'gdMemberName'));
    remTile.onclick = () => { gdRemoveMode = !gdRemoveMode; renderGroupDrawer(); };
    frag.append(remTile);
  }
  grid.replaceChildren(frag);

  if (isGroup) {
    $('gdValGroupName').textContent = current.name || '未命名群聊';
    $('gdValAnnouncement').textContent = current.announcement || '发布后会通知全部群成员';
    $('gdValRemark').textContent = current.remark || '群聊的备注仅自己可见';
    $('gdValMyNick').textContent = current.myNicknameInGroup || user?.nickname || user?.name || '';
    $('gdSwInviteConfirm').checked = Boolean(current.inviteConfirm);
    $('gdSwInviteConfirm').disabled = !owner;
    $('gdSwSaveContacts').checked = Boolean(current.savedToContacts);
    $('gdSwShowNick').checked = current.showMemberNicknames !== false;
  }
  $('gdSwMuted').checked = Boolean(current.muted);
  $('gdSwPinned').checked = Boolean(current.pinned);
}
function applyUpdatedConversation(updated) {
  if (!updated) return;
  const idx = rooms.findIndex(r => r.id === updated.id);
  if (idx >= 0) rooms[idx] = updated;
  else rooms.unshift(updated);
  rooms.sort((a, b) => {
    const p = Number(Boolean(b.pinned)) - Number(Boolean(a.pinned));
    if (p !== 0) return p;
    const ta = a.lastMessageAt ? new Date(a.lastMessageAt).getTime() : 0;
    const tb = b.lastMessageAt ? new Date(b.lastMessageAt).getTime() : 0;
    return tb !== ta ? tb - ta : b.id - a.id;
  });
  if (current?.id === updated.id) {
    const prevShowNick = current.showMemberNicknames !== false;
    current = updated;
    syncThreadHeader();
    if (prevShowNick !== (updated.showMemberNicknames !== false)) rebuildMessagesDom();
    if (groupDrawerOpen) renderGroupDrawer();
  }
  renderRooms();
  if (sideTab === 'contacts') renderDirectory();
}
click('roomMoreBtn', toggleGroupDrawer);
click('groupDrawerBackdrop', closeGroupDrawer);
$('gdMemberSearch').oninput = () => renderGroupDrawer();
click('groupAnnDismissBtn', () => {
  if (!current) return;
  dismissedAnnKey = `${current.id}|${current.announcementAt || current.announcement || ''}`;
  syncThreadHeader();
});
click('groupAnnOpenBtn', openGroupAnnouncementDialog);
click('gdRowAnnouncement', openGroupAnnouncementDialog);
function openGroupAnnouncementDialog() {
  if (!current || current.type !== 'group') return;
  const meta = current.announcement
    ? `${current.announcementBy || '成员'} 发布于 ${current.announcementAt ? time(current.announcementAt) : '刚刚'}`
    : '暂无群公告，发布后会发送通知给全部群成员';
  $('groupAnnMeta').textContent = meta;
  $('groupAnnInput').value = current.announcement || '';
  $('groupAnnClear').hidden = !current.announcement;
  $('groupAnnDialog').showModal();
  $('groupAnnInput').focus();
}
click('groupAnnSave', async () => {
  if (!current) return;
  const text = $('groupAnnInput').value.trim();
  const updated = await chat(`conversations/${current.id}/group`, { announcement: text }, { method: 'PUT' });
  $('groupAnnDialog').close();
  dismissedAnnKey = '';
  applyUpdatedConversation(updated);
  toast(text ? '群公告已发布' : '已清空群公告');
});
click('groupAnnClear', async () => {
  if (!current || !confirm('确定清空当前群公告？')) return;
  const updated = await chat(`conversations/${current.id}/group`, { announcement: '' }, { method: 'PUT' });
  $('groupAnnDialog').close();
  applyUpdatedConversation(updated);
  toast('已清空群公告');
});
click('gdRowGroupName', () => openFieldEditor('groupName'));
click('gdRowRemark', () => openFieldEditor('roomRemark'));
click('gdRowMyNick', () => openFieldEditor('myGroupNick'));
click('gdRowSearchChat', () => {
  closeGroupDrawer();
  openThreadSearch();
});
click('gdRowQr', () => {
  if (!current || current.type !== 'group') return;
  const title = current.name || current.displayName || '群聊';
  const code = 'GRP-' + String(current.id).padStart(6, '0');
  const qrPayload = `wenhechat://group/${current.id}`;
  $('qrAvatar').replaceChildren(avatar(title, current.avatarUrl, true, current.members));
  $('qrGroupName').textContent = title;
  $('qrGroupSub').textContent = `${current.members?.length || 0} 位成员 · 企业群聊`;
  $('qrGroupCode').textContent = '群号：' + code;
  $('qrSvgWrap').replaceChildren(QrSvg.toSvg(qrPayload));
  $('qrCopyBtn').onclick = () => copyText(`WenHeChat 群聊「${title}」（群号：${code}）`, '已复制群名片');
  $('groupQrDialog').showModal();
});
$('gdSwInviteConfirm').onchange = handle(async () => {
  if (!current) return;
  const val = $('gdSwInviteConfirm').checked;
  try {
    const updated = await chat(`conversations/${current.id}/group`, { inviteConfirm: val }, { method: 'PUT' });
    applyUpdatedConversation(updated);
    toast(val ? '已开启进群确认' : '已关闭进群确认', 1800);
  } catch (err) {
    $('gdSwInviteConfirm').checked = !val;
    throw err;
  }
});
async function toggleRoomPref(field, val, msgOn, msgOff) {
  if (!current) return;
  const updated = await chat(`conversations/${current.id}/preferences`, { [field]: val }, { method: 'PUT' });
  applyUpdatedConversation(updated);
  toast(val ? msgOn : msgOff, 1800);
}
$('gdSwMuted').onchange = handle(() => toggleRoomPref('muted', $('gdSwMuted').checked, '已开启消息免打扰', '已关闭消息免打扰'));
$('gdSwPinned').onchange = handle(() => toggleRoomPref('pinned', $('gdSwPinned').checked, '已置顶该聊天', '已取消置顶'));
$('gdSwSaveContacts').onchange = handle(() => toggleRoomPref('savedToContacts', $('gdSwSaveContacts').checked, '已保存到通讯录', '已从通讯录移除'));
$('gdSwShowNick').onchange = handle(() => toggleRoomPref('showMemberNicknames', $('gdSwShowNick').checked, '已显示群成员昵称', '已隐藏群成员昵称'));

click('gdClearHistoryBtn', async () => {
  if (!current) return;
  if (!confirm('确定清空当前会话的聊天记录？\n仅清除你自己的查看记录，不影响其他成员。')) return;
  const convId = current.id;
  const updated = await chat(`conversations/${convId}/clear`, {});
  await LocalStore.clearConv(convId);
  entries.clear();
  $('messages').replaceChildren();
  hasMore = false;
  $('older').hidden = true;
  applyUpdatedConversation(updated);
  toast('已清空聊天记录');
});
click('gdLeaveGroupBtn', async () => {
  if (!current || current.type !== 'group') return;
  const isOwner = isCurrentGroupOwner();
  const tip = isOwner
    ? '你是当前群主，退出后群主身份将自动移交给最早入群的成员。\n确定退出该群聊？'
    : `确定退出群聊「${current.name || current.displayName}」？`;
  if (!confirm(tip)) return;
  const convId = current.id;
  await chat(`conversations/${convId}/leave`, {});
  await LocalStore.clearConv(convId);
  closeGroupDrawer();
  current = null;
  entries.clear();
  $('messages').replaceChildren();
  rooms = rooms.filter(r => r.id !== convId);
  renderRooms();
  syncRightPane();
  toast('已退出群聊');
});

async function openGroupAddDialog() {
  if (!current || current.type !== 'group') return;
  groupAddSelected.clear();
  $('groupAddSearch').value = '';
  updateGroupAddPicked();
  $('groupAddDialog').showModal();
  $('groupAddSearch').focus();
  if (!directory.length) await loadDirectory();
  renderGroupAddChoices();
}
function updateGroupAddPicked() {
  $('groupAddPicked').textContent = groupAddSelected.size
    ? `已选 ${groupAddSelected.size} 人 · ${[...groupAddSelected.values()].join('、')}`
    : '勾选要邀请加入本群的同事';
  $('groupAddConfirm').disabled = !groupAddSelected.size;
}
function renderGroupAddChoices() {
  const existing = new Set((current?.members || []).map(m => m.pid));
  const q = ($('groupAddSearch').value || '').trim().toLowerCase();
  const candidates = directory.filter(p => !existing.has(p.pid)
    && (!q || [p.name, p.groupName, p.region].some(v => v?.toLowerCase().includes(q))));
  const rows = candidates.map(p => {
    const label = node('label', null, 'person');
    const box = node('input');
    box.type = 'checkbox';
    box.checked = groupAddSelected.has(p.pid);
    box.onchange = () => {
      if (box.checked) groupAddSelected.set(p.pid, p.name);
      else groupAddSelected.delete(p.pid);
      updateGroupAddPicked();
    };
    label.append(avatar(p.name, p.avatarUrl), node('span', p.name));
    if (p.groupName) label.append(node('span', p.groupName, 'groupTag'));
    label.append(box);
    return label;
  });
  $('groupAddChoices').replaceChildren(...(rows.length ? rows : [node('p', '没有可添加的联系人', 'hint')]));
}
$('groupAddSearch').oninput = renderGroupAddChoices;
click('groupAddConfirm', async () => {
  if (!current || !groupAddSelected.size) return;
  const pids = [...groupAddSelected.keys()];
  const updated = await chat(`conversations/${current.id}/members`, { memberPids: pids });
  $('groupAddDialog').close();
  applyUpdatedConversation(updated);
  toast(`已邀请 ${pids.length} 位成员加入群聊`);
});

/* ---------- 2. 微信风格图片发送预览与内置编辑器（画笔 / 马赛克 / 文字 / 旋转 / 裁剪 / 原图） + 文件发送前编辑 ---------- */
function formatFileSize(bytes) {
  if (bytes < 1024) return bytes + ' B';
  if (bytes < 1024 * 1024) return (bytes / 1024).toFixed(1) + ' KB';
  return (bytes / (1024 * 1024)).toFixed(2) + ' MB';
}
let pendingImgQueue = [], pendingImgIdx = 0;
let imgEditing = false, imgEditTool = 'brush', imgEditColor = '#fa5151';
let imgEditDrawing = false, imgEditUndoStack = [];
let imgCropStart = null, imgCropRect = null, imgCropSnapshot = null;

function clearPastePreview() {
  for (const it of pendingImgQueue) {
    if (it.url) URL.revokeObjectURL(it.url);
  }
  pendingImgQueue = [];
  pendingImgIdx = 0;
  imgEditing = false;
  imgEditUndoStack = [];
  imgCropStart = null;
  imgCropRect = null;
  imgCropSnapshot = null;
  if ($('pastePreviewImg')) $('pastePreviewImg').removeAttribute('src');
  if ($('pasteEditCanvas')) $('pasteEditCanvas').hidden = true;
  if ($('pastePreviewImg')) $('pastePreviewImg').hidden = false;
  if ($('pasteEditBar')) $('pasteEditBar').hidden = true;
  if ($('pasteSendBar')) $('pasteSendBar').hidden = false;
  if ($('pasteMeta')) $('pasteMeta').textContent = '';
}
function syncPasteOrigLabel() {
  const it = pendingImgQueue[pendingImgIdx];
  const orig = Boolean($('pasteOriginalToggle')?.checked);
  const totalBytes = pendingImgQueue.reduce((s, x) => s + (x.file?.size || 0), 0);
  if ($('pasteOrigLabel')) {
    $('pasteOrigLabel').textContent = orig ? `原图 (${formatFileSize(totalBytes)})` : '原图';
  }
  if ($('pasteConfirm')) {
    $('pasteConfirm').textContent = pendingImgQueue.length > 1
      ? `发送 (${pendingImgQueue.length})` : '发送';
  }
  if ($('pasteOrigWrap')) {
    const anyHd = pendingImgQueue.some(x => isStaticHdImageFile(x.file));
    $('pasteOrigWrap').hidden = !anyHd;
  }
  if (it && $('pasteTitle')) {
    $('pasteTitle').textContent = imgEditing ? '编辑图片' : '发送图片';
  }
}
function renderPasteQueueItem() {
  const it = pendingImgQueue[pendingImgIdx];
  if (!it) return;
  const img = $('pastePreviewImg');
  img.onload = () => {
    const tag = it.edited ? ' · 已编辑' : '';
    $('pasteMeta').textContent = `${it.file.name || '图片'} · ${img.naturalWidth}×${img.naturalHeight} · ${formatFileSize(it.file.size)}${tag}`;
  };
  img.src = it.url;
  $('pasteMeta').textContent = `${it.file.name || '图片'} · ${formatFileSize(it.file.size)}`;
  const multi = pendingImgQueue.length > 1;
  if ($('pasteMultiNav')) $('pasteMultiNav').hidden = !multi;
  if (multi) {
    $('pasteIdxLabel').textContent = `${pendingImgIdx + 1} / ${pendingImgQueue.length}`;
    $('pastePrevBtn').disabled = pendingImgIdx <= 0;
    $('pasteNextBtn').disabled = pendingImgIdx >= pendingImgQueue.length - 1;
  }
  syncPasteOrigLabel();
}
function openImageSendQueue(fileList) {
  const list = [...(fileList || [])].filter(Boolean).slice(0, 5);
  if (!list.length) return;
  if ((fileList?.length || 0) > 5) toast('单次最多选择 5 张图片，已自动截取前 5 张');
  clearPastePreview();
  pendingImgQueue = list.map(f => ({
    file: f,
    url: URL.createObjectURL(f),
    edited: false,
  }));
  pendingImgIdx = 0;
  if ($('pasteOriginalToggle')) $('pasteOriginalToggle').checked = false;
  renderPasteQueueItem();
  if (!$('pasteDialog').open) $('pasteDialog').showModal();
  $('pasteConfirm').focus();
}
function openPastePreview(file) {
  openImageSendQueue([file]);
}

function enterPasteEditMode() {
  const it = pendingImgQueue[pendingImgIdx];
  const img = $('pastePreviewImg');
  const canvas = $('pasteEditCanvas');
  if (!it || !img.naturalWidth || !canvas) return;
  const maxDim = 2200;
  const scale = Math.min(1, maxDim / Math.max(img.naturalWidth, img.naturalHeight));
  canvas.width = Math.max(1, Math.round(img.naturalWidth * scale));
  canvas.height = Math.max(1, Math.round(img.naturalHeight * scale));
  const ctx = canvas.getContext('2d');
  ctx.clearRect(0, 0, canvas.width, canvas.height);
  ctx.drawImage(img, 0, 0, canvas.width, canvas.height);
  imgEditUndoStack = [];
  imgCropStart = null;
  imgCropRect = null;
  imgCropSnapshot = null;
  imgEditing = true;
  imgEditTool = 'brush';
  syncEditToolUi();
  img.hidden = true;
  canvas.hidden = false;
  $('pasteSendBar').hidden = true;
  $('pasteEditBar').hidden = false;
  if ($('pasteMultiNav')) $('pasteMultiNav').hidden = true;
  syncPasteOrigLabel();
}
function exitPasteEditMode() {
  imgEditing = false;
  imgEditUndoStack = [];
  imgCropStart = null;
  imgCropRect = null;
  imgCropSnapshot = null;
  $('pasteEditCanvas').hidden = true;
  $('pastePreviewImg').hidden = false;
  $('pasteEditBar').hidden = true;
  $('pasteSendBar').hidden = false;
  renderPasteQueueItem();
}
function pushEditUndo() {
  const canvas = $('pasteEditCanvas');
  const ctx = canvas.getContext('2d');
  imgEditUndoStack.push({ w: canvas.width, h: canvas.height, data: ctx.getImageData(0, 0, canvas.width, canvas.height) });
  if (imgEditUndoStack.length > 14) imgEditUndoStack.shift();
}
function syncEditToolUi() {
  for (const b of document.querySelectorAll('#pasteEditBar [data-etool]')) {
    b.classList.toggle('active', b.dataset.etool === imgEditTool);
  }
  if ($('pasteColorRow')) {
    $('pasteColorRow').hidden = !(imgEditTool === 'brush' || imgEditTool === 'text');
  }
  if ($('pasteApplyCrop')) {
    $('pasteApplyCrop').hidden = !(imgEditTool === 'crop' && imgCropRect && imgCropRect.w >= 12 && imgCropRect.h >= 12);
  }
}
function canvasPointFromEvent(e) {
  const canvas = $('pasteEditCanvas');
  const rect = canvas.getBoundingClientRect();
  return {
    x: Math.max(0, Math.min(canvas.width, (e.clientX - rect.left) * (canvas.width / Math.max(1, rect.width)))),
    y: Math.max(0, Math.min(canvas.height, (e.clientY - rect.top) * (canvas.height / Math.max(1, rect.height)))),
  };
}
function applyMosaicAt(ctx, canvas, x, y) {
  const cell = Math.max(10, Math.round(Math.min(canvas.width, canvas.height) * 0.022));
  const gx0 = Math.floor(x / cell) - 1;
  const gy0 = Math.floor(y / cell) - 1;
  for (let gx = gx0; gx <= gx0 + 2; gx++) {
    for (let gy = gy0; gy <= gy0 + 2; gy++) {
      const px = gx * cell, py = gy * cell;
      if (px < 0 || py < 0 || px >= canvas.width || py >= canvas.height) continue;
      const bw = Math.min(cell, canvas.width - px);
      const bh = Math.min(cell, canvas.height - py);
      const d = ctx.getImageData(px, py, bw, bh).data;
      let r = 0, g = 0, b = 0, cnt = 0;
      for (let i = 0; i < d.length; i += 16) {
        r += d[i]; g += d[i + 1]; b += d[i + 2]; cnt++;
      }
      if (cnt > 0) {
        ctx.fillStyle = `rgb(${Math.round(r / cnt)},${Math.round(g / cnt)},${Math.round(b / cnt)})`;
        ctx.fillRect(px, py, bw, bh);
      }
    }
  }
}
for (const btn of document.querySelectorAll('#pasteEditBar [data-etool]')) {
  btn.addEventListener('click', () => {
    if (imgCropSnapshot && imgEditTool === 'crop') {
      const c = $('pasteEditCanvas');
      c.getContext('2d').putImageData(imgCropSnapshot, 0, 0);
      imgCropSnapshot = null;
      imgCropRect = null;
    }
    imgEditTool = btn.dataset.etool;
    syncEditToolUi();
  });
}
for (const dot of document.querySelectorAll('#pasteColorRow .wxColorDot')) {
  dot.addEventListener('click', () => {
    imgEditColor = dot.dataset.color || '#fa5151';
    for (const d of document.querySelectorAll('#pasteColorRow .wxColorDot')) {
      d.classList.toggle('active', d === dot);
    }
  });
}
click('pasteEditRotate', () => {
  if (!imgEditing) return;
  const canvas = $('pasteEditCanvas');
  if (imgCropSnapshot) {
    canvas.getContext('2d').putImageData(imgCropSnapshot, 0, 0);
    imgCropSnapshot = null;
    imgCropRect = null;
  }
  pushEditUndo();
  const tmp = document.createElement('canvas');
  tmp.width = canvas.height;
  tmp.height = canvas.width;
  const tctx = tmp.getContext('2d');
  tctx.translate(tmp.width / 2, tmp.height / 2);
  tctx.rotate(Math.PI / 2);
  tctx.drawImage(canvas, -canvas.width / 2, -canvas.height / 2);
  canvas.width = tmp.width;
  canvas.height = tmp.height;
  canvas.getContext('2d').drawImage(tmp, 0, 0);
  syncEditToolUi();
});
click('pasteApplyCrop', () => {
  if (!imgEditing || !imgCropRect || !imgCropSnapshot) return;
  const canvas = $('pasteEditCanvas');
  const ctx = canvas.getContext('2d');
  ctx.putImageData(imgCropSnapshot, 0, 0);
  pushEditUndo();
  const { x, y, w, h } = imgCropRect;
  const cropped = ctx.getImageData(Math.round(x), Math.round(y), Math.max(1, Math.round(w)), Math.max(1, Math.round(h)));
  canvas.width = cropped.width;
  canvas.height = cropped.height;
  ctx.putImageData(cropped, 0, 0);
  imgCropSnapshot = null;
  imgCropRect = null;
  imgEditTool = 'brush';
  syncEditToolUi();
});
click('pasteEditUndo', () => {
  if (!imgEditing) return;
  const canvas = $('pasteEditCanvas');
  if (imgCropSnapshot) {
    canvas.getContext('2d').putImageData(imgCropSnapshot, 0, 0);
    imgCropSnapshot = null;
    imgCropRect = null;
    syncEditToolUi();
    return;
  }
  const snap = imgEditUndoStack.pop();
  if (!snap) return;
  canvas.width = snap.w;
  canvas.height = snap.h;
  canvas.getContext('2d').putImageData(snap.data, 0, 0);
});
if ($('pasteEditCanvas')) {
  const ec = $('pasteEditCanvas');
  ec.addEventListener('pointerdown', e => {
    if (!imgEditing || e.button !== 0) return;
    const pt = canvasPointFromEvent(e);
    const ctx = ec.getContext('2d');
    if (imgEditTool === 'text') {
      const txt = prompt('输入要叠加在图片上的文字：', '');
      if (!txt || !txt.trim()) return;
      pushEditUndo();
      const fs = Math.max(20, Math.round(Math.min(ec.width, ec.height) * 0.052));
      ctx.save();
      ctx.font = `700 ${fs}px "Microsoft YaHei", system-ui, sans-serif`;
      ctx.fillStyle = imgEditColor;
      ctx.shadowColor = imgEditColor === '#191919' ? 'rgba(255,255,255,0.85)' : 'rgba(0,0,0,0.8)';
      ctx.shadowBlur = 5;
      ctx.textBaseline = 'middle';
      ctx.fillText(txt.trim(), Math.max(8, pt.x), Math.max(fs, pt.y));
      ctx.restore();
      return;
    }
    try { ec.setPointerCapture?.(e.pointerId); } catch {}
    imgEditDrawing = true;
    if (imgEditTool === 'crop') {
      if (imgCropSnapshot) ctx.putImageData(imgCropSnapshot, 0, 0);
      imgCropSnapshot = ctx.getImageData(0, 0, ec.width, ec.height);
      imgCropStart = pt;
      imgCropRect = null;
      syncEditToolUi();
      return;
    }
    pushEditUndo();
    if (imgEditTool === 'mosaic') {
      applyMosaicAt(ctx, ec, pt.x, pt.y);
    } else {
      ctx.beginPath();
      ctx.moveTo(pt.x, pt.y);
      ctx.strokeStyle = imgEditColor;
      ctx.lineWidth = Math.max(4, Math.round(Math.min(ec.width, ec.height) * 0.012));
      ctx.lineCap = 'round';
      ctx.lineJoin = 'round';
    }
  });
  ec.addEventListener('pointermove', e => {
    if (!imgEditing || !imgEditDrawing) return;
    const pt = canvasPointFromEvent(e);
    const ctx = ec.getContext('2d');
    if (imgEditTool === 'crop' && imgCropStart && imgCropSnapshot) {
      ctx.putImageData(imgCropSnapshot, 0, 0);
      const x = Math.min(imgCropStart.x, pt.x);
      const y = Math.min(imgCropStart.y, pt.y);
      const w = Math.abs(pt.x - imgCropStart.x);
      const h = Math.abs(pt.y - imgCropStart.y);
      imgCropRect = { x, y, w, h };
      ctx.save();
      ctx.fillStyle = 'rgba(0,0,0,0.48)';
      ctx.fillRect(0, 0, ec.width, y);
      ctx.fillRect(0, y + h, ec.width, ec.height - y - h);
      ctx.fillRect(0, y, x, h);
      ctx.fillRect(x + w, y, ec.width - x - w, h);
      ctx.strokeStyle = '#ffffff';
      ctx.lineWidth = Math.max(2, Math.round(Math.min(ec.width, ec.height) * 0.004));
      ctx.strokeRect(x, y, w, h);
      ctx.restore();
      syncEditToolUi();
      return;
    }
    if (imgEditTool === 'mosaic') {
      applyMosaicAt(ctx, ec, pt.x, pt.y);
    } else {
      ctx.lineTo(pt.x, pt.y);
      ctx.stroke();
    }
  });
  const endCanvasDraw = () => { imgEditDrawing = false; };
  ec.addEventListener('pointerup', endCanvasDraw);
  ec.addEventListener('pointercancel', endCanvasDraw);
}
click('pasteEditToggle', () => enterPasteEditMode());
click('pasteEditCancel', () => exitPasteEditMode());
click('pasteEditDone', async () => {
  if (!imgEditing) return;
  const it = pendingImgQueue[pendingImgIdx];
  const canvas = $('pasteEditCanvas');
  if (imgCropSnapshot) {
    canvas.getContext('2d').putImageData(imgCropSnapshot, 0, 0);
    imgCropSnapshot = null;
    imgCropRect = null;
  }
  const blob = await new Promise(res => canvas.toBlob(res, 'image/png'));
  if (!blob) { toast('保存编辑图片失败'); return; }
  const baseName = (it.file.name || 'image').replace(/\.[^.]+$/, '');
  const editedFile = new File([blob], `${baseName}_edited.png`, { type: 'image/png' });
  if (it.url) URL.revokeObjectURL(it.url);
  it.file = editedFile;
  it.url = URL.createObjectURL(editedFile);
  it.edited = true;
  exitPasteEditMode();
});
click('pastePrevBtn', () => {
  if (pendingImgIdx > 0) { pendingImgIdx--; renderPasteQueueItem(); }
});
click('pasteNextBtn', () => {
  if (pendingImgIdx < pendingImgQueue.length - 1) { pendingImgIdx++; renderPasteQueueItem(); }
});
if ($('pasteOriginalToggle')) {
  $('pasteOriginalToggle').addEventListener('change', syncPasteOrigLabel);
}
$('pasteDialog').addEventListener('close', clearPastePreview);
click('pasteCancel', () => $('pasteDialog').close());
click('pasteConfirm', async () => {
  if (!pendingImgQueue.length || !current) return;
  const filesToSend = pendingImgQueue.map(x => x.file);
  const orig = Boolean($('pasteOriginalToggle')?.checked);
  $('pasteDialog').close();
  await sendMediaFiles(filesToSend, 'image', { originalMode: orig });
});

/* 文件发送前重命名 & 文本文件内容在线编辑 */
let pendingFileQueue = [];
function isEditableTextFilename(name) {
  return /\.(txt|md|json|csv|xml|ya?ml|ini|log|env|html|css|js|ts|dart|java|kt|py|sql|sh|conf|properties)$/i.test(name || '');
}
function openFileSendQueue(fileList) {
  const list = [...(fileList || [])].filter(Boolean).slice(0, 5);
  if (!list.length) return;
  if ((fileList?.length || 0) > 5) toast('单次最多发送 5 个文件，已自动截取前 5 个');
  pendingFileQueue = list;
  presentNextFileSend();
}
async function presentNextFileSend() {
  const f = pendingFileQueue[0];
  if (!f || !current) {
    if ($('fileSendDialog').open) $('fileSendDialog').close();
    return;
  }
  const fm = fileBadgeMeta(f.name);
  $('fileSendBadge').textContent = fm.label;
  $('fileSendBadge').className = 'fileBadge ' + fm.cls;
  $('fileSendSize').textContent = `原始大小：${formatFileSize(f.size)}`;
  $('fileSendQueueHint').textContent = pendingFileQueue.length > 1
    ? `队列中还有 ${pendingFileQueue.length} 个文件待确认发送` : '可修改文件名后发送';
  $('fileSendName').value = f.name || 'attachment.bin';
  const canEditText = isEditableTextFilename(f.name) && f.size <= 512 * 1024;
  $('fileTextEditWrap').hidden = !canEditText;
  if (canEditText) {
    try {
      $('fileTextEditor').value = await f.text();
    } catch {
      $('fileTextEditWrap').hidden = true;
    }
  } else {
    $('fileTextEditor').value = '';
  }
  if (!$('fileSendDialog').open) $('fileSendDialog').showModal();
  $('fileSendName').focus();
}
click('fileSendCancel', () => {
  pendingFileQueue = [];
  $('fileSendDialog').close();
});
$('fileSendDialog').addEventListener('close', () => { pendingFileQueue = []; });
click('fileSendConfirm', async () => {
  const f = pendingFileQueue.shift();
  if (!f || !current) return;
  const cleanName = $('fileSendName').value.trim();
  if (!cleanName || cleanName === '.' || cleanName === '..' || /[<>:"/\\|?*]/.test(cleanName)) {
    pendingFileQueue.unshift(f);
    throw Error('请输入合法的文件名');
  }
  let outFile = f;
  if (!$('fileTextEditWrap').hidden) {
    const editedText = $('fileTextEditor').value;
    if (!editedText.length) {
      pendingFileQueue.unshift(f);
      throw Error('文本文件内容不能为空');
    }
    outFile = new File([editedText], cleanName, { type: f.type || 'text/plain;charset=utf-8' });
  } else if (cleanName !== f.name) {
    outFile = new File([f], cleanName, { type: f.type || 'application/octet-stream' });
  }
  const rest = [...pendingFileQueue];
  pendingFileQueue = [];
  $('fileSendDialog').close();
  await sendMediaFiles([outFile], 'file');
  if (rest.length) {
    pendingFileQueue = rest;
    await presentNextFileSend();
  }
});
document.addEventListener('paste', e => {
  if (!current || $('thread').hidden || document.querySelector('dialog[open]')) return;
  const cd = e.clipboardData;
  if (!cd) return;
  let imgFile = null;
  if (cd.items) {
    for (const item of cd.items) {
      if (item.kind === 'file' && /^image\//i.test(item.type)) {
        imgFile = item.getAsFile();
        break;
      }
    }
  }
  if (!imgFile && cd.files?.length) {
    for (const f of cd.files) {
      if (/^image\//i.test(f.type)) { imgFile = f; break; }
    }
  }
  if (!imgFile) return;
  e.preventDefault();
  closeEmojiPanel();
  openPastePreview(imgFile);
});

/* ---------- 3. 拖拽图片 / 文件进窗口直发 ---------- */
function hasFiles(e) {
  const types = e.dataTransfer?.types;
  return Boolean(types && [...types].includes('Files'));
}
window.addEventListener('dragover', e => { if (hasFiles(e)) e.preventDefault(); });
window.addEventListener('drop', e => { if (hasFiles(e)) e.preventDefault(); });
$('thread').addEventListener('dragenter', e => {
  if (!current || !hasFiles(e)) return;
  e.preventDefault();
  dragDepth++;
  $('dropOverlay').hidden = false;
});
$('thread').addEventListener('dragover', e => {
  if (!current || !hasFiles(e)) return;
  e.preventDefault();
  if (e.dataTransfer) e.dataTransfer.dropEffect = 'copy';
});
$('thread').addEventListener('dragleave', e => {
  if (!hasFiles(e)) return;
  dragDepth = Math.max(0, dragDepth - 1);
  if (dragDepth === 0) $('dropOverlay').hidden = true;
});
$('thread').addEventListener('drop', handle(async e => {
  if (!hasFiles(e)) return;
  e.preventDefault();
  dragDepth = 0;
  $('dropOverlay').hidden = true;
  if (!current) return;
  const files = [...(e.dataTransfer?.files || [])].filter(Boolean);
  if (!files.length) return;
  const allImgs = files.every(f => /^image\/(jpeg|png|webp|gif|bmp)$/i.test(f.type || ''));
  if (allImgs) openImageSendQueue(files);
  else openFileSendQueue(files);
}));

for (const btn of document.querySelectorAll('[data-close]')) {
  btn.onclick = () => btn.closest('dialog').close();
}
for (const dialog of document.querySelectorAll('dialog')) dialog.addEventListener('close',markRead);
let newChatMode = 'any';
function selection() {
  if (newChatMode === 'single') {
    $('picked').textContent = selected.size ? '已选 ' + [...selected.values()].join('、') : '选择一位联系人发起单聊';
    $('create').textContent = '发起单聊';
  } else if (newChatMode === 'group') {
    $('picked').textContent = selected.size ? '已选 ' + selected.size + ' 人 · ' + [...selected.values()].join('、') : '勾选成员并填写群聊名称';
    $('create').textContent = selected.size ? `创建群聊（${selected.size}）` : '创建群聊';
  } else {
    $('picked').textContent = selected.size ? '已选 ' + selected.size + ' 人 · ' + [...selected.values()].join('、') : '选择一位联系人单聊，选择多人创建群聊';
    $('create').textContent = '开始聊天';
  }
  $('create').disabled = !selected.size;
}
async function contacts() {
  const seq = ++looking;
  const data = await chat('contacts?q='+encodeURIComponent($('person').value.trim()));
  if (seq !== looking) return;
  const choices = data.filter(p => p.pid !== user.pid).map(p=>{
    const label = node('label',null,'person');
    const box = node('input');
    box.type = 'checkbox';
    box.checked = selected.has(p.pid);
    box.onchange = () => {
      if (newChatMode === 'single') {
        selected.clear();
        for (const other of $('choices').querySelectorAll('input[type="checkbox"]')) {
          if (other !== box) other.checked = false;
        }
      }
      if (box.checked) selected.set(p.pid,p.name);
      else selected.delete(p.pid);
      selection();
    };
    label.append(avatar(p.name, p.avatarUrl), node('span', p.name));
    if (p.groupName) label.append(node('span', p.groupName, 'groupTag'));
    label.append(box);
    return label;
  });
  $('choices').replaceChildren(...(choices.length ? choices : [node('p','未找到可用联系人','hint')]));
}
$('person').oninput = ()=>{
  clearTimeout(queryTimer);
  queryTimer = setTimeout(handle(contacts),200);
};
async function openNewChatDialog(mode = 'any') {
  closeAddMenu();
  newChatMode = mode;
  selected.clear();
  if ($('contactsTitle')) {
    $('contactsTitle').textContent = mode === 'group' ? '发起群聊' : (mode === 'single' ? '发起单聊' : '新建会话');
  }
  $('group').hidden = mode === 'single';
  $('group').placeholder = mode === 'group' ? '群聊名称（必填）' : '群聊名称（选中多人时必填）';
  selection();
  $('group').value = $('person').value = '';
  $('choices').replaceChildren();
  $('contacts').showModal();
  $('person').focus();
  await contacts();
}
click('start', () => openNewChatDialog('any'));
$('add').addEventListener('click', e => {
  e.stopPropagation();
  const menu = $('addMenu');
  if (!menu) { handle(() => openNewChatDialog('any'))(); return; }
  const willOpen = menu.hidden;
  menu.hidden = !willOpen;
  $('add').setAttribute('aria-expanded', String(willOpen));
});
click('addMenuGroup', () => openNewChatDialog('group'));
click('addMenuSingle', () => openNewChatDialog('single'));
click('addMenuAdmin', () => { closeAddMenu(); switchSideTab('admin'); });
document.addEventListener('click', e => {
  const menu = $('addMenu');
  if (menu && !menu.hidden && !menu.contains(e.target) && e.target !== $('add') && !$('add').contains(e.target)) {
    closeAddMenu();
  }
});
document.addEventListener('keydown', e => {
  if (e.key === 'Escape' && $('addMenu') && !$('addMenu').hidden) closeAddMenu();
});
click('create',async ()=>{
  const name = newChatMode === 'single' ? '' : $('group').value.trim();
  if (newChatMode === 'group' && !name) throw Error('请填写群聊名称');
  if (selected.size > 1 && !name) throw Error('请填写群聊名称');
  const type = (newChatMode === 'group' || name || selected.size > 1) ? 'group' : 'single';
  const room = await chat('conversations',{type,name,memberPids:[...selected.keys()]});
  $('contacts').close();
  await refresh();
  await openRoom(room);
});
function paintProfileCard(p) {
  profileTarget = p;
  $('cardAvatarBtn').replaceChildren(avatar(p.name, p.avatarUrl));
  $('cardAvatarBtn').onclick = /^https:\/\//i.test(p.avatarUrl || '') ? () => {
    openImageViewer(p.avatarUrl, { title: (p.name || '头像') + ' 的头像', canFav: false });
  } : null;
  $('cardName').textContent = p.name || '未命名用户';
  const g = genderText(p.gender);
  $('cardGender').textContent = g;
  $('cardGender').hidden = !g;
  const cid = p.chatId || chatIdOf(p.pid);
  $('cardChatId').textContent = cid ? '聊天号：' + cid : '';
  $('copyCardId').hidden = !cid;
  if ($('cardGroup')) $('cardGroup').textContent = p.groupName || '未分组';
  $('cardBio').textContent = p.bio || '未设置';
  $('cardRegion').textContent = p.region || '未设置';
  $('cardActive').textContent = p.lastSeenAt ? time(p.lastSeenAt) : '未知';
  $('cardJoined').textContent = p.createdAt ? new Date(p.createdAt).toLocaleDateString('zh-CN') : '未知';
  $('cardActions').hidden = p.pid === user?.pid;
}
async function openProfileCard(pid, fallback) {
  if (!pid) return;
  const cached = fallback || contactCache.get(pid) || { pid, name: '' };
  paintProfileCard(cached);
  if (!$('profileCard').open) $('profileCard').showModal();
  const data = await chat('profile/' + encodeURIComponent(pid));
  contactCache.set(pid, data);
  if ($('profileCard').open && profileTarget?.pid === pid) paintProfileCard(data);
}
click('copyCardId', () => copyText(profileTarget?.chatId || chatIdOf(profileTarget?.pid), '已复制聊天号'));
click('cardMsg', async () => {
  if (!profileTarget) return;
  const room = await chat('conversations', { type:'single', memberPids:[profileTarget.pid] });
  $('profileCard').close();
  await refresh();
  await openRoom(room);
});
async function callProfilePeer(video) {
  if (!profileTarget) return;
  const room = await chat('conversations', { type:'single', memberPids:[profileTarget.pid] });
  $('profileCard').close();
  await refresh();
  await openRoom(room);
  await openCall(null, video);
}
click('cardAudio', () => callProfilePeer(false));
click('cardVideo', () => callProfilePeer(true));

async function openMyProfileDialog() {
  paintMyProfile();
  if (!$('myProfileDialog').open) $('myProfileDialog').showModal();
  try {
    const p = await chat('profile');
    if (user && p.pid === user.pid) {
      user = { ...user, ...p, nickname: p.name };
      renderMyProfile();
    }
  } catch {}
}
function openSettingsModal() {
  $('alerts').checked = localStorage.alerts !== 'off';
  $('address').textContent = server + (window.chatProxy ? ' · ' + window.chatProxy : '');
  if (!$('settings').open) $('settings').showModal();
}
click('settingsBtn', openSettingsModal);
$('profileBar').onclick = e => { if (e.target.closest('#settingsBtn')) return; openMyProfileDialog(); };
$('profileBar').onkeydown = e => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); openMyProfileDialog(); } };
click('openSettingsFromProfile', () => { $('myProfileDialog').close(); openSettingsModal(); });
click('logoutFromProfile', () => logout());
click('rowChatId', () => copyText(user?.chatId || chatIdOf(user?.pid), '已复制'));
click('rowAvatar', () => { if (!uploadingAvatar) $('avatarFile').click(); });

function openFieldEditor(field) {
  editingField = field;
  const isGender = field === 'gender';
  $('editTextWrap').hidden = isGender;
  $('editGenderWrap').hidden = !isGender;
  if (isGender) {
    $('editFieldTitle').textContent = '性别';
    const cur = user?.gender || '';
    for (const btn of $('editGenderWrap').querySelectorAll('.genderOpt')) {
      btn.querySelector('.wxCheck').textContent = btn.dataset.gender === cur ? '✓' : '';
    }
  } else {
    const isBio = field === 'bio';
    const titles = {
      nickname: '名字', region: '地区', bio: '个性签名',
      groupName: '群聊名称', roomRemark: '群聊备注（仅自己可见）', myGroupNick: '我在本群的昵称',
    };
    $('editFieldTitle').textContent = titles[field] || '编辑';
    $('editTextInput').hidden = isBio;
    $('editTextArea').hidden = !isBio;
    if (isBio) {
      $('editTextArea').maxLength = 120;
      $('editTextArea').placeholder = '个性签名';
      $('editTextArea').value = user?.bio || '';
    } else if (field === 'groupName') {
      $('editTextInput').maxLength = 80;
      $('editTextInput').placeholder = '请输入群聊名称（1–80 字）';
      $('editTextInput').value = current?.name || '';
    } else if (field === 'roomRemark') {
      $('editTextInput').maxLength = 60;
      $('editTextInput').placeholder = '留空则恢复默认群名';
      $('editTextInput').value = current?.remark || '';
    } else if (field === 'myGroupNick') {
      $('editTextInput').maxLength = 32;
      $('editTextInput').placeholder = '留空则显示个人昵称';
      $('editTextInput').value = current?.myNicknameInGroup || '';
    } else {
      $('editTextInput').maxLength = field === 'nickname' ? 20 : 40;
      $('editTextInput').placeholder = field === 'nickname' ? '2–20 字' : '例如：上海';
      $('editTextInput').value = field === 'nickname' ? (user?.nickname || user?.name || '') : (user?.region || '');
    }
  }
  $('editFieldDialog').showModal();
  if (!isGender) (field === 'bio' ? $('editTextArea') : $('editTextInput')).focus();
}
async function saveProfilePatch(patch) {
  const updated = await chat('profile', patch);
  user = { ...user, ...updated, nickname: updated.name };
  renderMyProfile();
  $('editFieldDialog').close();
  toast('已保存');
}
click('rowNickname', () => openFieldEditor('nickname'));
click('rowGender', () => openFieldEditor('gender'));
click('rowRegion', () => openFieldEditor('region'));
click('rowBio', () => openFieldEditor('bio'));
click('editFieldSave', async () => {
  if (!editingField) return;
  if (editingField === 'nickname') {
    const nickname = $('editTextInput').value.trim();
    if (nickname.length < 2 || nickname.length > 20) throw Error('名字需 2–20 字');
    await saveProfilePatch({ nickname });
  } else if (editingField === 'region') {
    await saveProfilePatch({ region: $('editTextInput').value.trim() });
  } else if (editingField === 'bio') {
    await saveProfilePatch({ bio: $('editTextArea').value.trim() });
  } else if (editingField === 'groupName' && current) {
    const name = $('editTextInput').value.trim();
    if (!name || name.length > 80) throw Error('群聊名称需 1–80 字');
    const updated = await chat(`conversations/${current.id}/group`, { name }, { method: 'PUT' });
    $('editFieldDialog').close();
    applyUpdatedConversation(updated);
    toast('群聊名称已更新');
  } else if (editingField === 'roomRemark' && current) {
    const remark = $('editTextInput').value.trim();
    const updated = await chat(`conversations/${current.id}/preferences`, { remark }, { method: 'PUT' });
    $('editFieldDialog').close();
    applyUpdatedConversation(updated);
    toast(remark ? '备注已保存' : '已清除备注');
  } else if (editingField === 'myGroupNick' && current) {
    const nicknameInGroup = $('editTextInput').value.trim();
    const updated = await chat(`conversations/${current.id}/preferences`, { nicknameInGroup }, { method: 'PUT' });
    $('editFieldDialog').close();
    applyUpdatedConversation(updated);
    toast(nicknameInGroup ? '本群昵称已更新' : '已恢复默认昵称');
  }
});
$('editTextInput').onkeydown = e => {
  if (!e.isComposing && e.key === 'Enter') { e.preventDefault(); $('editFieldSave').click(); }
};
for (const btn of $('editGenderWrap').querySelectorAll('.genderOpt')) {
  btn.onclick = handle(() => saveProfilePatch({ gender: btn.dataset.gender }));
}
$('alerts').onchange = () => {
  localStorage.alerts = $('alerts').checked ? 'on' : 'off';
  toast($('alerts').checked ? '已开启通知' : '已关闭通知', 1800);
};

async function shrinkImageFile(file, maxDim = 512, quality = 0.86, preferWebp = false) {
  if (file.type === 'image/gif') return file;
  try {
    const bmp = await createImageBitmap(file);
    const scale = Math.min(1, maxDim / Math.max(bmp.width, bmp.height));
    const w = Math.max(1, Math.round(bmp.width * scale));
    const h = Math.max(1, Math.round(bmp.height * scale));
    const canvas = document.createElement('canvas');
    canvas.width = w; canvas.height = h;
    canvas.getContext('2d').drawImage(bmp, 0, 0, w, h);
    bmp.close?.();
    const mime = preferWebp ? 'image/webp' : 'image/jpeg';
    const ext = preferWebp ? 'webp' : 'jpg';
    const blob = await new Promise(res => canvas.toBlob(res, mime, quality));
    const standardType = /^image\/(jpeg|png|webp)$/.test(file.type);
    if (blob && blob.size > 0 && (blob.size < file.size || !standardType || scale < 1)) {
      return new File([blob], 'image.' + ext, { type: mime });
    }
  } catch {}
  return file;
}
$('avatarFile').onchange = handle(async () => {
  const file = $('avatarFile').files[0];
  $('avatarFile').value = '';
  if (!file || uploadingAvatar) return;
  if (file.size > 8 * 1024 * 1024) throw Error('请选择 8 MB 以内的图片');
  uploadingAvatar = true;
  try {
    const ready = await shrinkImageFile(file, 512, 0.86);
    if (ready.size > 2 * 1024 * 1024) throw Error('头像超过 2 MB，请换一张图片');
    const form = new FormData();
    form.append('file', ready);
    toast('正在上传头像…');
    const updated = await api('auth/avatar', form);
    user = { ...user, ...updated, nickname: updated.nickname || user.nickname };
    renderMyProfile();
    await refresh();
    loadDirectory().catch(() => {});
    toast('头像已更新');
  } finally {
    uploadingAvatar = false;
  }
});
function lockAdmin() {
  adminTokenLive = '';
  adminGroups = [];
  adminUsers = [];
  adminWhitelist = [];
  if ($('secret')) $('secret').value = '';
  if ($('grantAccount')) $('grantAccount').value = '';
  if ($('newGroupName')) $('newGroupName').value = '';
  if ($('adminUserSearch')) $('adminUserSearch').value = '';
  if ($('adminAuthBox')) $('adminAuthBox').hidden = false;
  if ($('permissions')) $('permissions').hidden = true;
  if ($('adminWsActions')) $('adminWsActions').hidden = true;
  for (const id of ['adminGroupList', 'adminUserList', 'whitelist']) {
    if ($(id)) $(id).replaceChildren();
  }
}
$('settings').onclose = ()=>{
  $('avTest').open = false;
  stopAvTest();
  $('alerts').checked = localStorage.alerts !== 'off';
};
click('openAdminBtn', () => {
  $('settings').close();
  switchSideTab('admin');
});
click('adminLockBtn', () => {
  lockAdmin();
  cancelVoiceRecording();
  stopActiveVoice();
  closeComposerPlusTray();
  toast('已锁定管理面板并清除令牌');
  if ($('secret')) $('secret').focus();
});
click('adminRefreshAllBtn', () => loadAdminAll());

function switchAdminTab(tab) {
  adminTab = tab;
  const tabs = [
    ['groups', 'adminTabGroups', 'adminPaneGroups'],
    ['users', 'adminTabUsers', 'adminPaneUsers'],
    ['whitelist', 'adminTabWhitelist', 'adminPaneWhitelist'],
  ];
  for (const [k, btnId, paneId] of tabs) {
    const active = k === tab;
    $(btnId).classList.toggle('active', active);
    $(btnId).setAttribute('aria-selected', String(active));
    $(paneId).hidden = !active;
  }
}
click('adminTabGroups', () => switchAdminTab('groups'));
click('adminTabUsers', () => switchAdminTab('users'));
click('adminTabWhitelist', () => switchAdminTab('whitelist'));

async function loadAdminAll() {
  const admin = adminTokenLive || $('secret').value.trim();
  if (!admin) throw Error('请输入管理员令牌');
  const q = $('adminUserSearch').value.trim();
  const [groups, users, wl] = await Promise.all([
    chat('admin/org-groups', undefined, { method: 'GET', admin }),
    chat('admin/users' + (q ? '?q=' + encodeURIComponent(q) : ''), undefined, { method: 'GET', admin }),
    chat('admin/whitelist', undefined, { method: 'GET', admin }),
  ]);
  if (sideTab !== 'admin') return;
  adminTokenLive = admin;
  adminGroups = groups || [];
  adminUsers = users || [];
  adminWhitelist = wl || [];
  $('adminAuthBox').hidden = true;
  $('permissions').hidden = false;
  if ($('adminWsActions')) $('adminWsActions').hidden = false;
  if ($('adminStatGroups')) $('adminStatGroups').textContent = String(adminGroups.length);
  if ($('adminStatUsers')) $('adminStatUsers').textContent = String(adminUsers.length);
  if ($('adminStatWhitelist')) $('adminStatWhitelist').textContent = String(adminWhitelist.length);
  $('policy').textContent = restricted ? '仅白名单成员可登录。移除后立即断开聊天。' :
    '当前开放全站注册用户互通聊天。移出白名单不会禁用账号。';
  renderAdminGroups();
  renderAdminUsers();
  renderAdminWhitelist();
  loadDirectory().catch(() => {});
}

function renderAdminGroups() {
  const box = $('adminGroupList');
  if (!adminGroups.length) {
    box.replaceChildren(node('p', '暂未创建分组，点击上方「添加分组」即可按顺序建立企业通讯录分组', 'hint'));
    return;
  }
  const frag = document.createDocumentFragment();
  adminGroups.forEach((g, idx) => {
    const row = node('div', null, 'adminGroupRow');
    row.append(node('span', String(idx + 1), 'orderNum'));
    const meta = node('div', null, 'adminGroupMeta');
    meta.append(node('strong', g.name), node('small', `${g.memberCount || 0} 位成员`));
    const acts = node('div', null, 'adminRowActions');

    const up = node('button', '↑');
    up.type = 'button';
    up.title = '上移';
    up.disabled = idx === 0;
    up.onclick = handle(async () => {
      const ids = adminGroups.map(x => x.id);
      [ids[idx - 1], ids[idx]] = [ids[idx], ids[idx - 1]];
      await chat('admin/org-groups/reorder', { groupIds: ids }, { method: 'PUT', admin: adminTokenLive });
      await loadAdminAll();
    });

    const down = node('button', '↓');
    down.type = 'button';
    down.title = '下移';
    down.disabled = idx === adminGroups.length - 1;
    down.onclick = handle(async () => {
      const ids = adminGroups.map(x => x.id);
      [ids[idx], ids[idx + 1]] = [ids[idx + 1], ids[idx]];
      await chat('admin/org-groups/reorder', { groupIds: ids }, { method: 'PUT', admin: adminTokenLive });
      await loadAdminAll();
    });

    const renameBtn = node('button', '改名');
    renameBtn.type = 'button';
    renameBtn.onclick = handle(async () => {
      const next = prompt('输入新的分组名称：', g.name);
      if (next === null) return;
      const trimmed = next.trim();
      if (!trimmed || trimmed === g.name) return;
      await chat('admin/org-groups/' + g.id, { name: trimmed }, { method: 'PUT', admin: adminTokenLive });
      toast('分组已重命名');
      await loadAdminAll();
    });

    const delBtn = node('button', '删除', 'danger');
    delBtn.type = 'button';
    delBtn.onclick = handle(async () => {
      if (!confirm(`确定删除分组「${g.name}」？\n组内成员将自动移回「未分组」，不会注销员工账号。`)) return;
      await chat('admin/org-groups/' + g.id, undefined, { method: 'DELETE', admin: adminTokenLive });
      toast('已删除分组');
      await loadAdminAll();
    });

    acts.append(up, down, renameBtn, delBtn);
    row.append(meta, acts);
    frag.append(row);
  });
  box.replaceChildren(frag);
}

function renderAdminUsers() {
  const box = $('adminUserList');
  if (!adminUsers.length) {
    box.replaceChildren(node('p', '没有找到匹配的员工', 'hint'));
    return;
  }
  const frag = document.createDocumentFragment();
  for (const emp of adminUsers) {
    const row = node('div', null, 'adminUserRow');
    row.append(avatar(emp.name, emp.avatarUrl));
    const meta = node('div', null, 'adminUserMeta');
    const subParts = [emp.chatId || chatIdOf(emp.pid)];
    if (emp.accountHint) subParts.push(emp.accountHint);
    meta.append(node('strong', emp.name || '未命名'), node('small', subParts.join(' · ')));

    const sel = document.createElement('select');
    sel.className = 'adminGroupSelect';
    sel.setAttribute('aria-label', `设置 ${emp.name} 的所属分组`);
    const noneOpt = document.createElement('option');
    noneOpt.value = '';
    noneOpt.textContent = '未分组';
    sel.append(noneOpt);
    for (const g of adminGroups) {
      const opt = document.createElement('option');
      opt.value = String(g.id);
      opt.textContent = g.name;
      sel.append(opt);
    }
    sel.value = emp.groupId != null ? String(emp.groupId) : '';
    sel.onchange = handle(async () => {
      const gid = sel.value ? Number(sel.value) : null;
      sel.disabled = true;
      try {
        await chat('admin/users/' + encodeURIComponent(emp.pid) + '/group', { groupId: gid }, { method: 'PUT', admin: adminTokenLive });
        toast(`已更新「${emp.name}」的分组`);
        await loadAdminAll();
      } finally {
        sel.disabled = false;
      }
    });

    const delBtn = node('button', '注销', 'danger');
    delBtn.type = 'button';
    delBtn.title = '注销该员工账号';
    delBtn.onclick = handle(async () => {
      if (!confirm(`确定永久注销员工「${emp.name}（${emp.chatId || emp.pid}）」？\n\n注销后将立即踢下线、吊销全部登录凭证并从通讯录移除，不可恢复。`)) return;
      await chat('admin/users/' + encodeURIComponent(emp.pid), undefined, { method: 'DELETE', admin: adminTokenLive });
      toast(`已注销员工「${emp.name}」`);
      await loadAdminAll();
    });

    row.append(meta, sel, delBtn);
    frag.append(row);
  }
  box.replaceChildren(frag);
}

function renderAdminWhitelist() {
  const box = $('whitelist');
  if (!adminWhitelist.length) {
    box.replaceChildren(node('p', '当前白名单为空', 'hint'));
    return;
  }
  box.replaceChildren(...adminWhitelist.map(p => {
    const row = node('div', null, 'person');
    const info = node('div', p.name, 'grow');
    info.append(node('small', p.pid));
    const revoke = node('button', '移除', 'danger');
    revoke.onclick = handle(async () => {
      if (!confirm('确定将「' + p.name + '」移出白名单？')) return;
      await chat('admin/whitelist?pid=' + encodeURIComponent(p.pid), undefined, { method: 'DELETE', admin: adminTokenLive });
      await loadAdminAll();
    });
    row.append(info, revoke);
    return row;
  }));
}

click('verify', async () => {
  switchAdminTab('groups');
  await loadAdminAll();
});
$('secret').onkeydown = e => {
  if (!e.isComposing && e.key === 'Enter') { e.preventDefault(); $('verify').click(); }
};
click('createGroupBtn', async () => {
  const name = $('newGroupName').value.trim();
  if (!name) throw Error('请输入分组名称');
  await chat('admin/org-groups', { name }, { method: 'POST', admin: adminTokenLive });
  $('newGroupName').value = '';
  toast('分组已创建');
  await loadAdminAll();
});
click('sortGroupsAlphaBtn', async () => {
  if (!adminGroups.length) return;
  await chat('admin/org-groups/sort-alpha', {}, { method: 'POST', admin: adminTokenLive });
  toast('已按首字母排序');
  await loadAdminAll();
});
$('newGroupName').onkeydown = e => {
  if (!e.isComposing && e.key === 'Enter') { e.preventDefault(); $('createGroupBtn').click(); }
};
click('adminRefreshUsersBtn', () => loadAdminAll());
let adminUserTimer;
$('adminUserSearch').oninput = () => {
  clearTimeout(adminUserTimer);
  adminUserTimer = setTimeout(handle(loadAdminAll), 220);
};
click('grant', async () => {
  const acc = $('grantAccount').value.trim();
  if (!acc) throw Error('请输入手机号或邮箱');
  await chat('admin/whitelist', { account: acc }, { method: 'POST', admin: adminTokenLive });
  $('grantAccount').value = '';
  toast('已添加至白名单');
  await loadAdminAll();
});

function closeCall() {
  pendingCall = null;
  if ($('call').open) $('call').close();
  frame.removeAttribute('src');
}
function endCall() {
  if (pendingCall && ws?.readyState === WebSocket.OPEN)
    ws.send(JSON.stringify({type:'call',action:'end',callId:pendingCall.callId}));
  closeCall();
}
$('call').oncancel = endCall;
async function openCall(invite, video) {
  if (ws?.readyState !== WebSocket.OPEN) throw Error('连接恢复后才能通话');
  if (pendingCall) {
    if (invite) ws.send(JSON.stringify({type:'call',action:'end',callId:invite.callId}));
    else throw Error('已有通话进行中');
    return;
  }
  const config = {
    type:'start',callId:invite?.callId || crypto.randomUUID(),incoming:!!invite,
    conversationId:invite?.conversationId ?? current.id, name:invite?.name ?? current.displayName,
    video:invite?.video ?? video,
    audioDeviceId: localStorage.audioDeviceId || '',
    videoDeviceId: localStorage.videoDeviceId || ''
  };
  pendingCall = config;
  try {
    config.iceServers = await chat('rtc');
    if (pendingCall !== config) return;
    frame.src = 'rtc/index.html';
    $('call').showModal();
  } catch (err) { endCall(); throw err; }
}
click('audio',()=>openCall(null,false));
click('video',()=>openCall(null,true));
window.addEventListener('message',e=>{
  if (e.source !== frame.contentWindow || e.origin !== location.origin || !pendingCall) return;
  const data = e.data;
  if (data.type === 'ready') {
    pendingCall.ready = true;
    frame.contentWindow.postMessage(pendingCall,location.origin);
  } else if (data.type === 'closed') closeCall();
  else if (data.type === 'call' && data.callId === pendingCall.callId && ws?.readyState === WebSocket.OPEN)
    ws.send(JSON.stringify(data));
});

/* ---------- 摄像头与麦克风检测及默认设备 ---------- */
function stopAvTest() {
  if (avMeterTimer) { cancelAnimationFrame(avMeterTimer); avMeterTimer = null; }
  if (avAudioCtx) { avAudioCtx.close().catch(() => {}); avAudioCtx = null; }
  if (avStream) { avStream.getTracks().forEach(t => t.stop()); avStream = null; }
  $('avPreview').srcObject = null;
  $('avPreview').hidden = true;
  $('micMeter').hidden = true;
  $('micLevel').style.width = '0%';
  $('avToggle').textContent = '开始检测';
}
async function listAvDevices() {
  if (!navigator.mediaDevices?.enumerateDevices) return;
  const list = await navigator.mediaDevices.enumerateDevices();
  const fill = (select, kind, saved) => {
    const opts = list.filter(d => d.kind === kind).map((d, i) => {
      const o = node('option', d.label || (kind === 'audioinput' ? '麦克风 ' : '摄像头 ') + (i + 1));
      o.value = d.deviceId;
      return o;
    });
    const def = node('option', '系统默认');
    def.value = '';
    select.replaceChildren(def, ...opts);
    if (saved && [...select.options].some(o => o.value === saved)) select.value = saved;
  };
  fill($('micSelect'), 'audioinput', localStorage.audioDeviceId || '');
  fill($('camSelect'), 'videoinput', localStorage.videoDeviceId || '');
}
$('avTest').ontoggle = handle(async () => {
  if ($('avTest').open) await listAvDevices();
  else stopAvTest();
});
click('avSave', () => {
  localStorage.audioDeviceId = $('micSelect').value;
  localStorage.videoDeviceId = $('camSelect').value;
  toast('已保存默认音视频设备');
});
click('avToggle', async () => {
  if (avStream) { stopAvTest(); $('avStatus').textContent = ''; return; }
  $('avStatus').textContent = '正在打开设备…';
  const audioOpt = { echoCancellation: true, noiseSuppression: true, autoGainControl: true };
  if ($('micSelect').value) audioOpt.deviceId = { exact: $('micSelect').value };
  const videoOpt = $('camSelect').value ? { deviceId: { exact: $('camSelect').value } } : true;
  let gotVideo = true;
  try {
    avStream = await navigator.mediaDevices.getUserMedia({ audio: audioOpt, video: videoOpt });
  } catch (err) {
    if (err.name === 'NotFoundError' || err.name === 'NotReadableError') {
      avStream = await navigator.mediaDevices.getUserMedia({ audio: audioOpt, video: false });
      gotVideo = false;
    } else {
      $('avStatus').textContent = err.name === 'NotAllowedError'
        ? '请允许访问麦克风和摄像头' : '打开设备失败：' + err.message;
      throw err;
    }
  }
  await listAvDevices();
  if (gotVideo) {
    $('avPreview').srcObject = avStream;
    $('avPreview').hidden = false;
  }
  $('micMeter').hidden = false;
  const Ctx = window.AudioContext || window.webkitAudioContext;
  if (Ctx && avStream.getAudioTracks().length) {
    avAudioCtx = new Ctx();
    const src = avAudioCtx.createMediaStreamSource(avStream);
    const analyser = avAudioCtx.createAnalyser();
    analyser.fftSize = 256;
    src.connect(analyser);
    const data = new Uint8Array(analyser.frequencyBinCount);
    const draw = () => {
      if (!avStream) return;
      analyser.getByteTimeDomainData(data);
      let max = 0;
      for (const v of data) max = Math.max(max, Math.abs(v - 128));
      $('micLevel').style.width = Math.min(100, Math.round((max / 64) * 100)) + '%';
      avMeterTimer = requestAnimationFrame(draw);
    };
    draw();
  }
  $('avStatus').textContent = gotVideo ? '检测中：摄像头与麦克风均正常' : '检测中：麦克风正常（未检测到可用摄像头）';
  $('avToggle').textContent = '停止检测';
});

/* ---------- 4. 文件下载、图片复制/保存、自由拖动占比、微信图片查看器与右键菜单 (v0.5.3) ---------- */
async function downloadChatFile(m) {
  if (!m || !m.id) return;
  const blob = await chat('files/' + m.id, undefined, { binary: true });
  const link = document.createElement('a');
  const objUrl = URL.createObjectURL(blob);
  link.href = objUrl;
  link.download = m.content || ('file-' + m.id);
  document.body.append(link);
  link.click();
  link.remove();
  setTimeout(() => URL.revokeObjectURL(objUrl), 60000);
}

async function fetchImageBlob(url) {
  if (String(url || '').startsWith('/api/images/')) {
    return AuthMediaCache.fetchBlob(url);
  }
  const src = localImageCache.get(url) || url;
  const res = await fetch(src, { mode: 'cors', credentials: 'omit', cache: 'force-cache' });
  if (!res.ok) throw Error('图片加载失败 (' + res.status + ')');
  return await res.blob();
}

async function copyImageToClipboard(url) {
  if (!url) return;
  if (!navigator.clipboard?.write || typeof ClipboardItem === 'undefined') {
    throw Error('当前环境不支持复制图片，请使用另存为');
  }
  const blob = await fetchImageBlob(url);
  let pngBlob = blob;
  if (blob.type !== 'image/png') {
    const bmp = await createImageBitmap(blob);
    const canvas = document.createElement('canvas');
    canvas.width = bmp.width;
    canvas.height = bmp.height;
    canvas.getContext('2d').drawImage(bmp, 0, 0);
    bmp.close?.();
    pngBlob = await new Promise((resolve, reject) => {
      canvas.toBlob(b => (b ? resolve(b) : reject(Error('图片转码失败'))), 'image/png');
    });
  }
  await navigator.clipboard.write([new ClipboardItem({ 'image/png': pngBlob })]);
  toast('已复制图片到剪贴板');
}

function triggerBlobDownload(blob, name) {
  const objUrl = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = objUrl;
  a.download = name;
  document.body.append(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(objUrl), 60000);
}

async function saveImageAs(url, filename, imageAsset = null) {
  if (!url && !imageAsset) return;
  const inferExt = (u, mime) => {
    const byMime = { 'image/png': 'png', 'image/jpeg': 'jpg', 'image/webp': 'webp', 'image/gif': 'gif', 'image/bmp': 'bmp' };
    if (mime && byMime[mime.toLowerCase()]) return byMime[mime.toLowerCase()];
    const m = String(u || '').split('?')[0].match(/\.([a-zA-Z0-9]{2,5})$/);
    return m ? m[1].toLowerCase() : 'jpg';
  };
  if (imageAsset) {
    const origAvail = Boolean(imageAsset.originalAvailable && imageAsset.originalUrl);
    const targetUrl = origAvail ? imageAsset.originalUrl : (imageAsset.previewUrl || url);
    if (origAvail) {
      const entry = await AuthMediaCache.fetchVariantWithVerify(targetUrl, imageAsset.originalSha256);
      const name = filename || imageAsset.originalFilename || ('WenHeChat_orig_' + Date.now() + '.' + inferExt(targetUrl, entry.mimeType));
      triggerBlobDownload(entry.blob, name);
      toast(entry.verified ? `已保存原图（SHA-256 校验通过）：${name}` : `已保存原图：${name}`);
      return;
    }
    const blob = await AuthMediaCache.fetchBlob(targetUrl);
    const name = filename || imageAsset.originalFilename || ('WenHeChat_' + Date.now() + '.' + inferExt(targetUrl, blob.type));
    triggerBlobDownload(blob, name);
    toast('已保存高清预览图：' + name);
    return;
  }
  try {
    const blob = await fetchImageBlob(url);
    const ext = inferExt(url, blob.type);
    const name = filename || ('WenHeChat_' + Date.now() + '.' + ext);
    triggerBlobDownload(blob, name);
    toast('已保存图片：' + name);
  } catch {
    if (String(url).startsWith('/api/images/')) {
      toast('下载受保护图片失败，请重试');
      return;
    }
    const a = document.createElement('a');
    a.href = url;
    a.download = filename || ('WenHeChat_' + Date.now() + '.' + inferExt(url, ''));
    a.target = '_blank';
    a.rel = 'noopener';
    document.body.append(a);
    a.click();
    a.remove();
    toast('已尝试下载图片');
  }
}

/* ---------- 4.1 自由拖动调节左侧栏宽度与底部输入区高度（记忆布局占比） ---------- */
function initSplitters() {
  const appEl = $('app');
  const splitV = $('splitSidebar');
  const splitH = $('splitComposer');
  const composerCard = document.querySelector('.composerCard');

  const clampSidebar = w => {
    const maxW = Math.max(240, Math.min(480, Math.round(window.innerWidth * 0.44)));
    return Math.round(Math.max(220, Math.min(maxW, w)));
  };
  const clampComposer = h => {
    const maxH = Math.max(180, Math.min(460, Math.round(window.innerHeight * 0.50)));
    return Math.round(Math.max(122, Math.min(maxH, h)));
  };

  const savedW = parseInt(localStorage.wenhe_sidebar_w || '', 10);
  if (Number.isFinite(savedW) && savedW >= 200) {
    appEl.style.setProperty('--sidebar-w', clampSidebar(savedW) + 'px');
  }
  const savedH = parseInt(localStorage.wenhe_composer_h || '', 10);
  if (composerCard && Number.isFinite(savedH) && savedH >= 110) {
    composerCard.style.setProperty('--composer-h', clampComposer(savedH) + 'px');
  }

  if (splitV) {
    let draggingV = false, startX = 0, startW = 0, latestW = 0;
    const stopV = () => {
      if (!draggingV) return;
      draggingV = false;
      splitV.classList.remove('active');
      document.body.classList.remove('resizing-col');
      if (latestW > 0) localStorage.wenhe_sidebar_w = String(latestW);
    };
    splitV.addEventListener('pointerdown', e => {
      if (e.button !== 0) return;
      e.preventDefault();
      const pane = splitV.closest('.listPane');
      if (!pane) return;
      draggingV = true;
      startX = e.clientX;
      startW = pane.getBoundingClientRect().width;
      latestW = Math.round(startW);
      splitV.classList.add('active');
      document.body.classList.add('resizing-col');
      try { splitV.setPointerCapture?.(e.pointerId); } catch {}
    });
    splitV.addEventListener('pointermove', e => {
      if (!draggingV) return;
      latestW = clampSidebar(startW + (e.clientX - startX));
      appEl.style.setProperty('--sidebar-w', latestW + 'px');
    });
    splitV.addEventListener('pointerup', stopV);
    splitV.addEventListener('pointercancel', stopV);
    splitV.addEventListener('dblclick', () => {
      appEl.style.removeProperty('--sidebar-w');
      localStorage.removeItem('wenhe_sidebar_w');
      toast('已恢复默认侧栏宽度', 1800);
    });
  }

  if (splitH && composerCard) {
    let draggingH = false, startY = 0, startH = 0, latestH = 0;
    const stopH = () => {
      if (!draggingH) return;
      draggingH = false;
      splitH.classList.remove('active');
      document.body.classList.remove('resizing-row');
      if (latestH > 0) {
        localStorage.wenhe_composer_h = String(latestH);
        updateComposer();
      }
    };
    splitH.addEventListener('pointerdown', e => {
      if (e.button !== 0) return;
      e.preventDefault();
      draggingH = true;
      startY = e.clientY;
      startH = composerCard.getBoundingClientRect().height;
      latestH = Math.round(startH);
      splitH.classList.add('active');
      document.body.classList.add('resizing-row');
      try { splitH.setPointerCapture?.(e.pointerId); } catch {}
    });
    splitH.addEventListener('pointermove', e => {
      if (!draggingH) return;
      latestH = clampComposer(startH + (startY - e.clientY));
      composerCard.style.setProperty('--composer-h', latestH + 'px');
      $('text').style.height = '';
    });
    splitH.addEventListener('pointerup', stopH);
    splitH.addEventListener('pointercancel', stopH);
    splitH.addEventListener('dblclick', () => {
      composerCard.style.removeProperty('--composer-h');
      localStorage.removeItem('wenhe_composer_h');
      updateComposer();
      toast('已恢复默认输入区高度', 1800);
    });
  }

  window.addEventListener('resize', () => {
    const sw = parseInt(localStorage.wenhe_sidebar_w || '', 10);
    if (Number.isFinite(sw)) appEl.style.setProperty('--sidebar-w', clampSidebar(sw) + 'px');
    const sh = parseInt(localStorage.wenhe_composer_h || '', 10);
    if (composerCard && Number.isFinite(sh)) composerCard.style.setProperty('--composer-h', clampComposer(sh) + 'px');
  });
}
initSplitters();

/* ---------- 4.2 微信 PC 风格专业看图工具（滚轮缩放 / 拖拽平移 / 1:1 / 旋转 / 翻图 / 复制 / 保存） ---------- */
let viewerItems = [], viewerIdx = 0;
let viewerScale = 1, viewerRotate = 0, viewerTx = 0, viewerTy = 0;
let viewerOneToOne = false, viewerDragging = false, viewerDragX = 0, viewerDragY = 0;
let viewerSwipeActive = false, viewerSwipeStartX = 0, viewerSwipeStartY = 0;
const viewerPointers = new Map();
let viewerPinchDist = 0, viewerPinchBaseScale = 1;
let viewerHudTimer = null;

function viewerCurrentItem() {
  return viewerItems[viewerIdx] || null;
}
function showViewerHud(text) {
  const hud = $('viewerHud');
  if (!hud) return;
  hud.textContent = text;
  hud.hidden = false;
  clearTimeout(viewerHudTimer);
  viewerHudTimer = setTimeout(() => { hud.hidden = true; }, 900);
}
function clampViewerOffset(rotFit = 1) {
  if (viewerScale <= 1.02) {
    viewerTx = 0;
    viewerTy = 0;
    return;
  }
  const canvas = $('viewerCanvas');
  const img = $('image');
  if (!canvas || !img || !img.clientWidth || !img.clientHeight) return;
  const rotated = Math.abs(viewerRotate) % 180 === 90;
  const baseW = rotated ? img.clientHeight : img.clientWidth;
  const baseH = rotated ? img.clientWidth : img.clientHeight;
  const effScale = viewerScale * rotFit;
  const overX = baseW * effScale - canvas.clientWidth;
  const overY = baseH * effScale - canvas.clientHeight;
  const maxTx = overX > 0 ? Math.round(overX / 2) + 24 : 0;
  const maxTy = overY > 0 ? Math.round(overY / 2) + 12 : 0;
  viewerTx = Math.max(-maxTx, Math.min(maxTx, viewerTx));
  viewerTy = Math.max(-maxTy, Math.min(maxTy, viewerTy));
}
function applyViewerTransform(withHud = false) {
  const img = $('image');
  const canvas = $('viewerCanvas');
  let rotFit = 1;
  if (Math.abs(viewerRotate) % 180 === 90 && img.clientWidth > 0 && img.clientHeight > 0 && canvas) {
    const availW = Math.max(120, canvas.clientWidth - 108);
    const availH = Math.max(120, canvas.clientHeight - 28);
    rotFit = Math.min(1, availW / img.clientHeight, availH / img.clientWidth);
  }
  clampViewerOffset(rotFit);
  const effScale = Number((viewerScale * rotFit).toFixed(4));
  img.style.transform = `translate(${viewerTx}px, ${viewerTy}px) scale(${effScale}) rotate(${viewerRotate}deg)`;
  if (canvas) canvas.classList.toggle('zoomed', viewerScale > 1.02);
  const pct = Math.round(viewerScale * 100) + '%';
  $('viewerZoomPill').textContent = pct;
  if (withHud) showViewerHud(pct);
}
function viewerReset(withHud = false) {
  viewerScale = 1;
  viewerRotate = 0;
  viewerTx = 0;
  viewerTy = 0;
  viewerOneToOne = false;
  applyViewerTransform(withHud);
}
function viewerSetScale(next, withHud = true) {
  viewerScale = Math.max(1, Math.min(8, Number(next.toFixed(3))));
  viewerOneToOne = false;
  if (viewerScale <= 1.02) { viewerTx = 0; viewerTy = 0; }
  applyViewerTransform(withHud);
}
function viewerToggleOneToOne() {
  const img = $('image');
  if (!img.naturalWidth || !img.clientWidth) {
    viewerReset(true);
    return;
  }
  if (viewerOneToOne || Math.abs(viewerScale - 1) > 0.08) {
    viewerScale = 1;
    viewerTx = 0;
    viewerTy = 0;
    viewerOneToOne = false;
    applyViewerTransform(false);
    showViewerHud('适应窗口');
  } else {
    const ratio = img.naturalWidth / Math.max(1, img.clientWidth);
    viewerScale = Math.max(1, Math.min(8, Number(ratio.toFixed(3))));
    viewerTx = 0;
    viewerTy = 0;
    viewerOneToOne = true;
    applyViewerTransform(false);
    showViewerHud(`1:1 原图 (${Math.round(viewerScale * 100)}%)`);
  }
}
let viewerLoadSeq = 0;

function updateViewerOriginalBtn(item) {
  const btn = $('viewerOriginalBtn');
  if (!btn) return;
  const a = item?.imageAsset;
  if (!a || !a.originalAvailable || !a.originalUrl) {
    btn.hidden = true;
    btn.disabled = false;
    btn.classList.remove('loaded');
    return;
  }
  btn.hidden = false;
  if (item._originalLoaded) {
    btn.textContent = item._originalVerified ? '已加载原图 ✓' : '已加载原图';
    btn.disabled = true;
    btn.classList.add('loaded');
  } else {
    const sizeText = a.originalSizeBytes ? ` (${formatFileSize(a.originalSizeBytes)})` : '';
    btn.textContent = '查看原图' + sizeText;
    btn.disabled = false;
    btn.classList.remove('loaded');
  }
}

function renderViewerItem() {
  const item = viewerCurrentItem();
  if (!item) return;
  const seq = ++viewerLoadSeq;
  viewerScale = 1;
  viewerRotate = 0;
  viewerTx = 0;
  viewerTy = 0;
  viewerOneToOne = false;
  const img = $('image');
  img.style.transform = '';
  const total = viewerItems.length;
  const idxTag = total > 1 ? `${viewerIdx + 1} / ${total}` : '';
  $('viewerTitle').textContent = item.title || '图片预览';
  $('viewerZoomPill').textContent = '100%';
  $('viewerPrev').hidden = total <= 1;
  $('viewerNext').hidden = total <= 1;
  $('viewerPrev').disabled = viewerIdx <= 0;
  $('viewerNext').disabled = viewerIdx >= total - 1;
  if ($('viewerBarPrev')) {
    $('viewerBarPrev').hidden = total <= 1;
    $('viewerBarPrev').disabled = viewerIdx <= 0;
  }
  if ($('viewerBarNext')) {
    $('viewerBarNext').hidden = total <= 1;
    $('viewerBarNext').disabled = viewerIdx >= total - 1;
  }
  if ($('viewerNavSep')) $('viewerNavSep').hidden = total <= 1;
  $('viewerFavSticker').hidden = !item.canFav || Boolean(item.imageAsset) || !/^https:\/\//i.test(item.url || '');
  if ($('viewerRetryBox')) $('viewerRetryBox').hidden = true;
  updateViewerOriginalBtn(item);
  img.referrerPolicy = 'no-referrer';

  if (item.imageAsset) {
    const a = item.imageAsset;
    const thumbPath = a.thumbnailUrl || `/api/images/${a.imageId}/thumbnail`;
    const previewPath = a.previewUrl || `/api/images/${a.imageId}/preview`;
    const cachedThumb = AuthMediaCache.getCachedUrl(thumbPath);
    if (cachedThumb) {
      img.onload = null;
      img.onerror = null;
      img.src = cachedThumb;
    } else {
      img.removeAttribute('src');
    }
    const alreadyOrig = item._originalLoaded && AuthMediaCache.getCachedUrl(a.originalUrl);
    if (alreadyOrig) {
      img.onload = () => {
        if (seq !== viewerLoadSeq) return;
        const dim = `${img.naturalWidth} × ${img.naturalHeight}`;
        $('viewerSub').textContent = [idxTag, dim, item._originalVerified ? '原图 · SHA-256 已校验' : '原图'].filter(Boolean).join(' · ');
      };
      img.src = alreadyOrig;
      applyViewerTransform(false);
      return;
    }

    $('viewerSub').textContent = [idxTag, '加载高清预览中…'].filter(Boolean).join(' · ');
    const loadPreview = () => {
      if ($('viewerRetryBox')) $('viewerRetryBox').hidden = true;
      $('viewerSub').textContent = [idxTag, '加载高清预览中…'].filter(Boolean).join(' · ');
      AuthMediaCache.resolveUrl(previewPath).then(blobUrl => {
        if (seq !== viewerLoadSeq) return;
        img.onload = () => {
          if (seq !== viewerLoadSeq) return;
          const dim = img.naturalWidth && img.naturalHeight ? `${img.naturalWidth} × ${img.naturalHeight}` : '';
          const modeLabel = a.originalAvailable ? '高清预览（可查原图）' : '高清预览';
          $('viewerSub').textContent = [idxTag, dim, modeLabel].filter(Boolean).join(' · ');
        };
        img.onerror = () => {
          if (seq !== viewerLoadSeq) return;
          $('viewerSub').textContent = [idxTag, '高清预览解码失败'].filter(Boolean).join(' · ');
          if ($('viewerRetryBox')) $('viewerRetryBox').hidden = false;
        };
        img.src = blobUrl;
      }).catch(err => {
        if (seq !== viewerLoadSeq) return;
        $('viewerSub').textContent = [idxTag, '高清预览加载失败（已保留缩略图）'].filter(Boolean).join(' · ');
        if ($('viewerRetryText')) $('viewerRetryText').textContent = err?.message || '高清预览加载失败';
        if ($('viewerRetryBox')) $('viewerRetryBox').hidden = false;
      });
    };
    if ($('viewerRetryBtn')) $('viewerRetryBtn').onclick = loadPreview;
    loadPreview();
    applyViewerTransform(false);
    return;
  }

  $('viewerSub').textContent = total > 1 ? `${viewerIdx + 1} / ${total} · 加载图片中…` : '加载图片中…';
  img.onload = () => {
    const dim = img.naturalWidth && img.naturalHeight ? `${img.naturalWidth} × ${img.naturalHeight}` : '';
    $('viewerSub').textContent = [idxTag, dim].filter(Boolean).join(' · ');
  };
  img.onerror = () => { $('viewerSub').textContent = '图片加载失败'; };
  img.src = localImageCache.get(item.url) || item.url;
  applyViewerTransform(false);
}

function openImageViewer(url, opts = {}) {
  if (!url && !opts.imageAsset) return;
  closeCtxMenu();
  closeEmojiPanel();
  if (opts.fromThread) {
    const ordered = Array.from(entries.values())
      .filter(m => !m.recalled && !hiddenMsgIds.has(m.id) && (m.kind === 'image' || m.kind === 'sticker')
        && (m.imageAsset || /^(https:\/\/|blob:|\/api\/images\/)/i.test(m.imageUrl || '')))
      .sort((a, b) => {
        const ta = a._optimistic ? Number.MAX_SAFE_INTEGER + a.id : a.id;
        const tb = b._optimistic ? Number.MAX_SAFE_INTEGER + b.id : b.id;
        return ta - tb;
      });
    viewerItems = ordered.map(m => ({
      messageId: m.id,
      url: m.imageAsset ? (m.imageAsset.previewUrl || `/api/images/${m.imageAsset.imageId}/preview`) : m.imageUrl,
      imageAsset: m.imageAsset || null,
      title: (m.senderName || '图片') + (m.createdAt ? ' · ' + time(m.createdAt) : ''),
      canFav: !m.imageAsset && /^https:\/\//i.test(m.imageUrl || ''),
      _originalLoaded: false,
      _originalVerified: false,
    }));
    const found = viewerItems.findIndex(x => (opts.messageId != null && x.messageId === opts.messageId) || x.url === url);
    if (found >= 0) {
      viewerIdx = found;
    } else {
      viewerItems = [{
        url,
        imageAsset: opts.imageAsset || null,
        title: opts.title || '图片预览',
        canFav: !opts.imageAsset && Boolean(opts.canFav),
        _originalLoaded: false,
        _originalVerified: false,
      }];
      viewerIdx = 0;
    }
  } else {
    viewerItems = [{
      url,
      imageAsset: opts.imageAsset || null,
      title: opts.title || '图片预览',
      canFav: !opts.imageAsset && Boolean(opts.canFav),
      _originalLoaded: false,
      _originalVerified: false,
    }];
    viewerIdx = 0;
  }
  renderViewerItem();
  if (!$('viewer').open) $('viewer').showModal();
}
function viewerStep(delta) {
  const next = viewerIdx + delta;
  if (next < 0 || next >= viewerItems.length) return;
  viewerIdx = next;
  renderViewerItem();
}
click('viewerClose', () => $('viewer').close());
click('viewerMax', () => {
  const dlg = $('viewer');
  const max = dlg.classList.toggle('maximized');
  $('viewerMax').textContent = max ? '❐' : '□';
  $('viewerMax').title = max ? '还原窗口' : '最大化';
  requestAnimationFrame(() => applyViewerTransform(false));
});
click('viewerPrev', () => viewerStep(-1));
click('viewerNext', () => viewerStep(1));
click('viewerBarPrev', () => viewerStep(-1));
click('viewerBarNext', () => viewerStep(1));
click('viewerZoomIn', () => viewerSetScale(viewerScale * 1.25, true));
click('viewerZoomOut', () => viewerSetScale(viewerScale / 1.25, true));
click('viewerOneToOne', () => viewerToggleOneToOne());
click('viewerFit', () => viewerReset(true));
click('viewerRotate', () => {
  viewerRotate = (viewerRotate + 90) % 360;
  applyViewerTransform(false);
  showViewerHud(viewerRotate + '°');
});
click('viewerOriginalBtn', async () => {
  const item = viewerCurrentItem();
  const a = item?.imageAsset;
  if (!a || !a.originalAvailable || !a.originalUrl || item._originalLoaded) return;
  const btn = $('viewerOriginalBtn');
  btn.disabled = true;
  btn.textContent = '下载原图 0%…';
  try {
    const entry = await AuthMediaCache.fetchVariantWithVerify(
      a.originalUrl,
      a.originalSha256,
      (loaded, total) => {
        const pct = total > 0 ? Math.min(99, Math.round((loaded * 100) / total)) : 0;
        btn.textContent = total > 0 ? `下载原图 ${pct}%…` : `下载原图 ${formatFileSize(loaded)}…`;
      }
    );
    if (viewerCurrentItem() !== item) return;
    const pixels = (a.width || 0) * (a.height || 0);
    if (pixels > 20_000_000) {
      // 超大尺寸原图不强制浏览器全尺寸解码，保留 2048px 高清预览并直接触发无损文件下载
      const name = a.originalFilename || ('WenHeChat_orig_' + Date.now() + '.jpg');
      triggerBlobDownload(entry.blob, name);
      item._originalLoaded = true;
      item._originalVerified = entry.verified;
      updateViewerOriginalBtn(item);
      toast('原图分辨率极高，已校验 SHA-256 并直接下载原文件');
      return;
    }
    const img = $('image');
    const total = viewerItems.length;
    const idxTag = total > 1 ? `${viewerIdx + 1} / ${total}` : '';
    img.onload = () => {
      if (viewerCurrentItem() !== item) return;
      const dim = `${img.naturalWidth} × ${img.naturalHeight}`;
      $('viewerSub').textContent = [idxTag, dim, entry.verified ? '原图 · SHA-256 已校验' : '原图'].filter(Boolean).join(' · ');
    };
    img.src = entry.blobUrl;
    item._originalLoaded = true;
    item._originalVerified = entry.verified;
    updateViewerOriginalBtn(item);
    showViewerHud(entry.verified ? '原图已加载 · SHA-256 ✓' : '原图已加载');
  } catch (err) {
    updateViewerOriginalBtn(item);
    toast(err?.message || '原图加载失败，请重试');
  }
});
click('viewerCopy', async () => {
  const item = viewerCurrentItem();
  if (!item) return;
  const copyUrl = item.imageAsset
    ? (item._originalLoaded && item.imageAsset.originalUrl ? item.imageAsset.originalUrl : item.imageAsset.previewUrl)
    : item.url;
  await copyImageToClipboard(copyUrl);
});
click('viewerFavSticker', async () => {
  const item = viewerCurrentItem();
  if (item?.url && !item.imageAsset) await saveStickerFromUrl(item.url);
});
click('viewerSave', async () => {
  const item = viewerCurrentItem();
  if (item) await saveImageAs(item.url, item.imageAsset?.originalFilename, item.imageAsset);
});
$('viewerStage').addEventListener('wheel', e => {
  if (!$('viewer').open) return;
  e.preventDefault();
  viewerSetScale(viewerScale * (e.deltaY < 0 ? 1.15 : 1 / 1.15), true);
}, { passive: false });
$('viewerCanvas').addEventListener('dblclick', () => viewerToggleOneToOne());
$('viewerCanvas').addEventListener('pointerdown', e => {
  if (e.pointerType === 'mouse' && e.button !== 0) return;
  e.preventDefault();
  viewerPointers.set(e.pointerId, { x: e.clientX, y: e.clientY });
  try { $('viewerCanvas').setPointerCapture?.(e.pointerId); } catch {}
  if (viewerPointers.size === 2) {
    // 双指捏合缩放
    viewerDragging = false;
    viewerSwipeActive = false;
    $('viewerCanvas').classList.remove('dragging');
    const [p1, p2] = [...viewerPointers.values()];
    viewerPinchDist = Math.hypot(p2.x - p1.x, p2.y - p1.y) || 1;
    viewerPinchBaseScale = viewerScale;
    return;
  }
  if (viewerScale > 1.02) {
    // 仅放大状态允许在图片边界内平移查看细节
    viewerDragging = true;
    viewerSwipeActive = false;
    viewerDragX = e.clientX - viewerTx;
    viewerDragY = e.clientY - viewerTy;
    $('viewerCanvas').classList.add('dragging');
  } else {
    // 100% 适应窗口状态禁止拖动乱移，改为左右滑动切换上一张/下一张
    viewerDragging = false;
    viewerSwipeActive = true;
    viewerSwipeStartX = e.clientX;
    viewerSwipeStartY = e.clientY;
  }
});
$('viewerCanvas').addEventListener('pointermove', e => {
  if (viewerPointers.has(e.pointerId)) {
    viewerPointers.set(e.pointerId, { x: e.clientX, y: e.clientY });
  }
  if (viewerPointers.size === 2 && viewerPinchDist > 0) {
    const [p1, p2] = [...viewerPointers.values()];
    const dist = Math.hypot(p2.x - p1.x, p2.y - p1.y);
    if (dist > 0) {
      viewerSetScale(viewerPinchBaseScale * (dist / viewerPinchDist), true);
    }
    return;
  }
  if (!viewerDragging || viewerScale <= 1.02) return;
  viewerTx = Math.round(e.clientX - viewerDragX);
  viewerTy = Math.round(e.clientY - viewerDragY);
  applyViewerTransform(false);
});
const stopViewerDrag = e => {
  if (e && viewerPointers.has(e.pointerId)) {
    viewerPointers.delete(e.pointerId);
  } else if (!e) {
    viewerPointers.clear();
  }
  if (viewerPointers.size < 2) viewerPinchDist = 0;
  if (viewerSwipeActive && e && e.type === 'pointerup' && viewerScale <= 1.02 && viewerItems.length > 1) {
    const dx = e.clientX - viewerSwipeStartX;
    const dy = e.clientY - viewerSwipeStartY;
    if (Math.abs(dx) >= 56 && Math.abs(dx) > Math.abs(dy) * 1.2) {
      viewerStep(dx < 0 ? 1 : -1);
    }
  }
  viewerSwipeActive = false;
  if (!viewerDragging) return;
  viewerDragging = false;
  $('viewerCanvas').classList.remove('dragging');
};
$('viewerCanvas').addEventListener('pointerup', stopViewerDrag);
$('viewerCanvas').addEventListener('pointercancel', stopViewerDrag);
$('viewer').addEventListener('keydown', e => {
  if (!$('viewer').open) return;
  if (e.key === 'ArrowLeft') { e.preventDefault(); viewerStep(-1); }
  else if (e.key === 'ArrowRight') { e.preventDefault(); viewerStep(1); }
  else if (e.key === '+' || e.key === '=') { e.preventDefault(); viewerSetScale(viewerScale * 1.25, true); }
  else if (e.key === '-') { e.preventDefault(); viewerSetScale(viewerScale / 1.25, true); }
  else if (e.key === '0') { e.preventDefault(); viewerReset(true); }
  else if (e.key.toLowerCase() === 'r') { e.preventDefault(); $('viewerRotate').click(); }
});
$('viewer').addEventListener('close', () => {
  stopViewerDrag();
  $('image').removeAttribute('src');
});

/* ---------- 4.3 微信 4.0 风格右键菜单（聊天记录右键 & 输入框右键粘贴图文） ---------- */
function closeCtxMenu() {
  const menu = $('ctxMenu');
  if (!menu || menu.hidden) return;
  menu.hidden = true;
  menu.replaceChildren();
}
function showCtxMenu(clientX, clientY, items) {
  const menu = $('ctxMenu');
  if (!menu) return;
  const frag = document.createDocumentFragment();
  for (const it of items) {
    if (!it) continue;
    if (it.sep) {
      frag.append(node('div', null, 'ctxSep'));
      continue;
    }
    const btn = node('button', null, 'ctxItem' + (it.danger ? ' danger' : ''));
    btn.type = 'button';
    btn.setAttribute('role', 'menuitem');
    if (it.disabled) btn.disabled = true;
    btn.append(it.icon ? icon(it.icon) : node('span', null, 'ctxSpacer'), node('span', it.label));
    btn.onclick = handle(async e => {
      e.stopPropagation();
      closeCtxMenu();
      await it.action?.();
    });
    frag.append(btn);
  }
  menu.replaceChildren(frag);
  menu.hidden = false;
  menu.style.left = '0px';
  menu.style.top = '0px';
  const mw = menu.offsetWidth || 180;
  const mh = menu.offsetHeight || 220;
  const x = Math.max(8, Math.min(clientX, window.innerWidth - mw - 8));
  const y = Math.max(8, Math.min(clientY, window.innerHeight - mh - 8));
  menu.style.left = x + 'px';
  menu.style.top = y + 'px';
}
document.addEventListener('click', e => {
  const menu = $('ctxMenu');
  if (menu && !menu.hidden && !menu.contains(e.target)) closeCtxMenu();
});
document.addEventListener('scroll', () => closeCtxMenu(), true);
window.addEventListener('resize', closeCtxMenu);
window.addEventListener('blur', closeCtxMenu);
document.addEventListener('keydown', e => {
  if (e.key === 'Escape') {
    closeCtxMenu();
    if (multiSelectMode && !document.querySelector('dialog[open]')) exitMultiSelect();
  }
});

function openBigReadDialog(m) {
  if (!m) return;
  $('bigReadTitle').textContent = (m.senderName || '消息') + (m.createdAt ? ' · ' + time(m.createdAt) : '');
  $('bigReadBody').textContent = m.content || '';
  $('bigReadCopy').onclick = () => copyText(m.content || '', '已复制');
  if (!$('bigReadDialog').open) $('bigReadDialog').showModal();
}

function openMessageContextMenu(e, m) {
  const items = [];
  if (m.kind === 'text') {
    items.push({ label: '复制', icon: 'copy', action: () => copyText(m.content, '已复制') });
    items.push({ label: '放大阅读', icon: 'expandText', action: () => openBigReadDialog(m) });
    items.push({
      label: '搜一搜', icon: 'search',
      action: () => {
        openThreadSearch();
        $('threadSearchInput').value = String(m.content || '').trim().slice(0, 24);
        runThreadSearch(true);
      },
    });
  } else if (m.kind === 'image' || m.kind === 'sticker') {
    const targetUrl = m.imageAsset ? (m.imageAsset.previewUrl || `/api/images/${m.imageAsset.imageId}/preview`) : m.imageUrl;
    items.push({ label: '复制', icon: 'copy', action: () => copyImageToClipboard(targetUrl) });
    items.push({
      label: '放大查看', icon: 'expandText',
      action: () => openImageViewer(targetUrl, {
        messageId: m.id,
        imageAsset: m.imageAsset || null,
        title: (m.senderName || '图片') + (m.createdAt ? ' · ' + time(m.createdAt) : ''),
        canFav: !m.imageAsset && /^https:\/\//i.test(m.imageUrl || ''),
        fromThread: true,
      }),
    });
    if (!m.imageAsset && /^https:\/\//i.test(m.imageUrl || '')) {
      items.push({ label: '存为表情', icon: 'heart', action: () => saveStickerFromUrl(m.imageUrl) });
    }
    items.push({ label: m.imageAsset?.originalAvailable ? '下载原图…' : '另存为…', icon: 'download', action: () => saveImageAs(targetUrl, m.imageAsset?.originalFilename, m.imageAsset) });
  } else if (m.kind === 'video') {
    items.push({ label: '播放视频', icon: 'play', action: () => openVideoPlayer(m) });
    items.push({ label: '另存为…', icon: 'download', action: () => saveMediaAs(m.imageUrl, 'WenHeChat_' + Date.now() + '.mp4') });
  } else if (m.kind === 'voice') {
    items.push({ label: '播放语音', icon: 'play', action: () => togglePlayVoice(m, document.querySelector(`.voiceBubble[data-voice-id="${m.id}"]`)) });
  } else if (m.kind === 'file') {
    items.push({ label: '复制文件名', icon: 'copy', action: () => copyText(m.content, '已复制文件名') });
    items.push({ label: '另存为…', icon: 'download', action: () => downloadChatFile(m) });
  }
  items.push({ sep: true });
  items.push({ label: '引用', icon: 'reply', action: () => setReplyTarget(m) });
  if (m.kind === 'text' || m.kind === 'image' || m.kind === 'sticker' || m.kind === 'video') {
    items.push({ label: '转发…', icon: 'forward', action: () => openForwardDialog([m]) });
  }
  items.push({ label: '多选', icon: 'checkList', action: () => enterMultiSelect(m.id) });
  items.push({ sep: true });
  if (canRecallNow(m)) {
    items.push({ label: '撤回', icon: 'undo', danger: true, action: () => recallMessage(m) });
  }
  items.push({
    label: '删除', icon: 'trash', danger: true,
    action: () => {
      hiddenMsgIds.add(m.id);
      saveHiddenMsgIds();
      rebuildMessagesDom();
      toast('已从当前设备隐藏该消息');
    },
  });
  showCtxMenu(e.clientX, e.clientY, items);
}

async function pasteIntoEditable(el) {
  el.focus();
  const isComposer = el.id === 'text' && Boolean(current);
  if (isComposer && navigator.clipboard?.read) {
    try {
      const clipItems = await navigator.clipboard.read();
      for (const item of clipItems) {
        const imgType = item.types.find(t => /^image\//i.test(t));
        if (imgType) {
          const blob = await item.getType(imgType);
          const ext = (imgType.split('/')[1] || 'png').replace('jpeg', 'jpg');
          const file = new File([blob], 'clipboard-' + Date.now() + '.' + ext, { type: imgType });
          closeEmojiPanel();
          openPastePreview(file);
          return;
        }
      }
    } catch {}
  }
  let clipText = '';
  try {
    if (navigator.clipboard?.readText) clipText = await navigator.clipboard.readText();
  } catch {
    toast('未获取到剪贴板内容，可按 Ctrl+V 粘贴');
    return;
  }
  if (!clipText) { toast('剪贴板为空'); return; }
  const start = el.selectionStart ?? el.value.length;
  const end = el.selectionEnd ?? el.value.length;
  const maxLen = el.maxLength > 0 ? el.maxLength : 100000;
  const next = (el.value.slice(0, start) + clipText + el.value.slice(end)).slice(0, maxLen);
  el.value = next;
  const pos = Math.min(next.length, start + clipText.length);
  el.setSelectionRange?.(pos, pos);
  el.dispatchEvent(new Event('input', { bubbles: true }));
  if (el.id === 'text') updateComposer();
}

document.addEventListener('contextmenu', e => {
  const el = e.target.closest('textarea, input');
  if (!el || el.disabled) return;
  if (el.tagName === 'INPUT' && !['text', 'search', 'url', 'email', 'tel', 'password', ''].includes((el.type || '').toLowerCase())) return;
  e.preventDefault();
  e.stopPropagation();
  const s = el.selectionStart ?? 0;
  const t = el.selectionEnd ?? 0;
  const hasSel = t > s;
  const selText = hasSel ? el.value.slice(s, t) : '';
  const items = [
    { label: '粘贴', icon: 'paste', disabled: el.readOnly, action: () => pasteIntoEditable(el) },
    { label: '复制', icon: 'copy', disabled: !hasSel, action: () => copyText(selText, '已复制') },
    {
      label: '剪切', icon: 'cut', disabled: !hasSel || el.readOnly,
      action: async () => {
        await copyText(selText, '已剪切');
        el.value = el.value.slice(0, s) + el.value.slice(t);
        el.setSelectionRange?.(s, s);
        el.focus();
        el.dispatchEvent(new Event('input', { bubbles: true }));
        if (el.id === 'text') updateComposer();
      },
    },
    { sep: true },
    { label: '全选', icon: 'checkList', disabled: !el.value, action: () => { el.focus(); el.select(); } },
  ];
  if (el.id === 'text' && el.value && !el.readOnly) {
    items.push({ sep: true });
    items.push({
      label: '清空输入', icon: 'trash', danger: true,
      action: () => { el.value = ''; updateComposer(); el.focus(); },
    });
  }
  showCtxMenu(e.clientX, e.clientY, items);
});

/* ---------- 4.4 消息多选 & 转发弹窗 ---------- */
function syncMultiBar() {
  const n = multiSelectedIds.size;
  $('multiCount').textContent = `已选择 ${n} 条消息`;
  $('multiForwardBtn').disabled = n === 0;
  $('multiCopyBtn').disabled = n === 0;
  $('multiHideBtn').disabled = n === 0;
}
function enterMultiSelect(firstId) {
  multiSelectMode = true;
  multiSelectedIds.clear();
  if (firstId != null) multiSelectedIds.add(firstId);
  $('multiBar').hidden = false;
  syncMultiBar();
  rebuildMessagesDom();
}
function toggleMultiSelectMsg(id) {
  if (!multiSelectMode) return;
  if (multiSelectedIds.has(id)) multiSelectedIds.delete(id);
  else multiSelectedIds.add(id);
  syncMultiBar();
  const row = $('messages').querySelector(`.entry[data-id="${id}"]`);
  if (row) {
    const on = multiSelectedIds.has(id);
    row.classList.toggle('multiSelected', on);
    const chk = row.querySelector('.msgCheck');
    if (chk) chk.checked = on;
  }
}
function exitMultiSelect() {
  if (!multiSelectMode) return;
  multiSelectMode = false;
  multiSelectedIds.clear();
  if ($('multiBar')) $('multiBar').hidden = true;
  if (current) rebuildMessagesDom();
}
function getSelectedMessagesOrdered() {
  return [...multiSelectedIds]
    .map(id => entries.get(id))
    .filter(m => m && !m.recalled && m.kind !== 'system')
    .sort((a, b) => a.id - b.id);
}
click('multiCancelBtn', () => exitMultiSelect());
click('multiForwardBtn', () => {
  const list = getSelectedMessagesOrdered();
  if (!list.length) return;
  openForwardDialog(list);
});
click('multiCopyBtn', async () => {
  const list = getSelectedMessagesOrdered();
  if (!list.length) return;
  const text = list.map(m => {
    const body = m.kind === 'image' ? '[图片]' : (m.kind === 'sticker' ? '[动画表情]' : (m.kind === 'video' ? '[视频]' : (m.kind === 'voice' ? '[语音]' : (m.kind === 'file' ? '[文件] ' + m.content : m.content))));
    return `${m.senderName || '对方'} (${time(m.createdAt)}):\n${body}`;
  }).join('\n\n');
  await copyText(text, `已合并复制 ${list.length} 条消息`);
  exitMultiSelect();
});
click('multiHideBtn', () => {
  const ids = [...multiSelectedIds];
  if (!ids.length) return;
  for (const id of ids) hiddenMsgIds.add(id);
  saveHiddenMsgIds();
  exitMultiSelect();
  toast(`已隐藏 ${ids.length} 条消息`);
});

function summarizeForwardMsg(m) {
  if (m.kind === 'image') return '[图片]';
  if (m.kind === 'sticker') return '[动画表情]';
  if (m.kind === 'video') return '[视频]';
  if (m.kind === 'voice') return '[语音]';
  if (m.kind === 'file') return '[文件] ' + (m.content || '');
  return String(m.content || '').replace(/\s+/g, ' ').trim().slice(0, 60);
}
function openForwardDialog(msgs) {
  const valid = (msgs || []).filter(m => m && (m.kind === 'text' || m.kind === 'image' || m.kind === 'sticker' || m.kind === 'video'));
  if (!valid.length) { toast('所选消息暂不支持直接转发'); return; }
  forwardMessages = valid;
  $('forwardPreview').textContent = valid.length === 1
    ? '转发：' + summarizeForwardMsg(valid[0])
    : `逐条转发 ${valid.length} 条消息`;
  $('forwardSearch').value = '';
  renderForwardChoices();
  if (!$('forwardDialog').open) $('forwardDialog').showModal();
  $('forwardSearch').focus();
  if (!directory.length) loadDirectory().then(() => { if ($('forwardDialog').open) renderForwardChoices(); }).catch(() => {});
}
function renderForwardChoices() {
  const q = ($('forwardSearch').value || '').trim().toLowerCase();
  const seenSinglePids = new Set();
  const targets = [];
  for (const r of rooms) {
    const title = r.remark || r.displayName || r.name || '未命名会话';
    if (r.type === 'single') {
      const peer = (r.members || []).find(mem => mem.pid !== user?.pid);
      if (peer) seenSinglePids.add(peer.pid);
    }
    if (!q || title.toLowerCase().includes(q)) {
      targets.push({ kind: 'room', room: r, name: title, avatarUrl: r.avatarUrl, group: r.type === 'group', members: r.members, tag: r.type === 'group' ? '群聊' : '最近会话' });
    }
  }
  for (const p of directory) {
    if (p.pid === user?.pid || seenSinglePids.has(p.pid)) continue;
    if (!q || [p.name, p.groupName].some(v => v?.toLowerCase().includes(q))) {
      targets.push({ kind: 'person', person: p, name: p.name, avatarUrl: p.avatarUrl, group: false, members: null, tag: p.groupName || '通讯录' });
    }
  }
  const rows = targets.map(t => {
    const row = node('button', null, 'person');
    row.type = 'button';
    row.style.width = '100%';
    row.style.display = 'flex';
    row.style.alignItems = 'center';
    row.style.gap = '10px';
    row.style.textAlign = 'left';
    row.append(avatar(t.name, t.avatarUrl, t.group, t.members), node('span', t.name, 'grow'));
    if (t.tag) row.append(node('span', t.tag, 'groupTag'));
    row.onclick = handle(async () => {
      row.disabled = true;
      try {
        let convId = t.kind === 'room' ? t.room.id : null;
        if (!convId) {
          const room = await chat('conversations', { type: 'single', memberPids: [t.person.pid] });
          convId = room.id;
        }
        for (const m of forwardMessages) {
          const payload = { conversationId: convId, kind: m.kind, clientMsgId: crypto.randomUUID() };
          if (m.kind === 'text') payload.content = m.content;
          else if (m.kind === 'video') { payload.imageUrl = m.imageUrl; payload.content = m.content || ''; }
          else if (m.kind === 'image' && m.imageAsset?.imageId) { payload.imageAssetId = m.imageAsset.imageId; }
          else payload.imageUrl = m.imageUrl;
          const sent = await chat('messages', payload);
          if (current?.id === convId) append(sent);
        }
        $('forwardDialog').close();
        exitMultiSelect();
        await refresh();
        toast(`已转发至「${t.name}」`);
      } finally {
        row.disabled = false;
      }
    });
    return row;
  });
  $('forwardChoices').replaceChildren(...(rows.length ? rows : [node('p', '未找到可转发的会话或联系人', 'hint')]));
}
$('forwardSearch').oninput = renderForwardChoices;

/* ---------- 4.5 拍摄照片与 15 秒内短视频 + 独立视频播放器 (v0.5.4) ---------- */
async function saveMediaAs(url, filename) {
  if (!url) return;
  try {
    const src = localImageCache.get(url) || url;
    const res = await fetch(src, { mode: 'cors', credentials: 'omit' });
    if (!res.ok) throw Error('下载失败');
    const blob = await res.blob();
    const ext = (blob.type || '').includes('webm') ? 'webm' : 'mp4';
    const name = filename || ('WenHeChat_' + Date.now() + '.' + ext);
    const objUrl = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = objUrl;
    a.download = name;
    document.body.append(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(objUrl), 60000);
    toast('已保存视频：' + name);
  } catch {
    const a = document.createElement('a');
    a.href = url;
    a.download = filename || ('WenHeChat_' + Date.now() + '.mp4');
    a.target = '_blank';
    a.rel = 'noopener';
    document.body.append(a);
    a.click();
    a.remove();
  }
}

let activeVideoMsg = null;
function openVideoPlayer(m) {
  if (!m?.imageUrl) return;
  closeCtxMenu();
  closeEmojiPanel();
  activeVideoMsg = m;
  $('videoPlayerTitle').textContent = (m.senderName || '视频') + (m.createdAt ? ' · ' + time(m.createdAt) : '');
  $('videoPlayerSub').textContent = formatVideoDur(m.content);
  const el = $('videoPlayerEl');
  el.referrerPolicy = 'no-referrer';
  el.onerror = () => {
    if ($('videoDialog').open) toast('视频加载失败，请稍后重试或另存为播放');
  };
  el.src = localImageCache.get(m.imageUrl) || m.imageUrl;
  el.load();
  el.currentTime = 0;
  if (!$('videoDialog').open) $('videoDialog').showModal();
  el.play().catch(() => {});
}
click('videoCloseBtn', () => $('videoDialog').close());
click('videoSaveBtn', async () => {
  if (!activeVideoMsg?.imageUrl) return;
  const ext = /\.webm(\?|$)/i.test(activeVideoMsg.imageUrl) ? 'webm' : 'mp4';
  await saveMediaAs(activeVideoMsg.imageUrl, 'WenHeChat_' + Date.now() + '.' + ext);
});
$('videoDialog').addEventListener('close', () => {
  const el = $('videoPlayerEl');
  el.pause();
  el.removeAttribute('src');
  el.load();
  activeVideoMsg = null;
});

function cancelVideoUpload(tempId) {
  const job = pendingVideoUploads.get(tempId);
  if (job) {
    job.cancelled = true;
    try { job.abort?.(); } catch {}
    if (job.localUrl) { try { URL.revokeObjectURL(job.localUrl); } catch {} }
    pendingVideoUploads.delete(tempId);
  }
  const m = entries.get(tempId);
  if (m) {
    entries.delete(tempId);
    if (current?.id === m.conversationId) rebuildMessagesDom();
  }
}

function uploadVideoWithProgress(file, onProgress, onAbortSetter) {
  return new Promise((resolve, reject) => {
    const base = String(server || '').replace(/\/+$/, '');
    const xhr = new XMLHttpRequest();
    xhr.open('POST', base + '/api/chat/video');
    if (token) xhr.setRequestHeader('Authorization', token);
    xhr.upload.onprogress = e => {
      if (e.lengthComputable && e.total > 0) {
        onProgress?.(Math.min(99, Math.round((e.loaded * 100) / e.total)));
      }
    };
    xhr.onload = () => {
      try {
        const parsed = JSON.parse(xhr.responseText || '{}');
        if (xhr.status >= 200 && xhr.status < 300 && parsed.code === 0 && parsed.data?.url) {
          resolve(parsed.data);
          return;
        }
        reject(Error(parsed.message || `视频上传失败 (${xhr.status})`));
      } catch {
        reject(Error(`视频上传失败 (${xhr.status})`));
      }
    };
    xhr.onerror = () => reject(Error('网络异常，视频上传中断'));
    xhr.onabort = () => {
      const e = Error('已取消视频发送');
      e.aborted = true;
      reject(e);
    };
    onAbortSetter?.(() => xhr.abort());
    const form = new FormData();
    form.append('file', file, file.name || 'capture.mp4');
    xhr.send(form);
  });
}

async function sendVideoFile(file, durationSec) {
  if (!current || !file) return;
  if (file.size > 25 * 1024 * 1024) throw Error('视频不能超过 25 MB');
  const convId = current.id;
  const localUrl = URL.createObjectURL(file);
  const tempId = --tempMsgSeq;
  const durStr = String(Math.max(1, Math.min(15, Math.round(durationSec || 1))));
  const replyId = replyTarget?.id || null;
  const job = { localUrl, abort: null, cancelled: false };
  pendingVideoUploads.set(tempId, job);
  if (current?.id === convId) {
    append({
      id: tempId,
      conversationId: convId,
      senderPid: user.pid,
      senderName: user.nickname || user.name || '我',
      senderAvatar: user.avatarUrl || '',
      kind: 'video',
      content: durStr,
      imageUrl: localUrl,
      createdAt: new Date().toISOString(),
      replyTo: replyTarget ? {
        id: replyTarget.id, senderPid: replyTarget.senderPid, senderName: replyTarget.senderName,
        kind: replyTarget.kind, content: replyTarget.content, recalled: false,
      } : null,
      _optimistic: true,
      _progress: 0.06,
    });
  }
  $('attach').disabled = $('photo').disabled = $('emojiBtn').disabled = $('cameraBtn').disabled = true;
  try {
    const uploaded = await uploadVideoWithProgress(
      file,
      pct => updateOptimisticProgress(tempId, 0.06 + (pct / 100) * 0.88),
      abortFn => {
        job.abort = abortFn;
        if (current?.id === convId) rebuildMessagesDom();
      }
    );
    job.abort = null;
    updateOptimisticProgress(tempId, 0.96);
    const payload = {
      conversationId: convId,
      kind: 'video',
      imageUrl: uploaded.url,
      content: durStr,
      clientMsgId: crypto.randomUUID(),
    };
    if (replyId) payload.replyToId = replyId;
    const msg = await chat('messages', payload);
    localImageCache.set(msg.imageUrl, localUrl);
    pendingVideoUploads.delete(tempId);
    entries.delete(tempId);
    if (current?.id === convId) {
      LocalStore.upsert(convId, [msg]);
      entries.set(msg.id, msg);
      rebuildMessagesDom();
      jump();
    }
    setReplyTarget(null);
    refresh().catch(() => {});
  } catch (err) {
    pendingVideoUploads.delete(tempId);
    entries.delete(tempId);
    if (current?.id === convId) rebuildMessagesDom();
    URL.revokeObjectURL(localUrl);
    if (!err?.aborted && !job.cancelled) throw err;
  } finally {
    $('transfer').textContent = '';
    $('attach').disabled = $('photo').disabled = $('emojiBtn').disabled = $('cameraBtn').disabled = false;
  }
}

const CAM_MAX_SEC = 15;
let camStream = null, camMode = 'photo', camRecorder = null, camChunks = [];
let camRecTimer = null, camRecStart = 0, camRecording = false;
let camCapturedFile = null, camCapturedUrl = '', camCapturedKind = '', camCapturedDuration = 0;

const CAM_RING_CIRC = 2 * Math.PI * 38;
const CAM_HOLD_MS = 260;
const CAM_MIN_VIDEO_MS = 800;
let camHoldTimer = null;
let camHoldingPointer = false;
let camDiscardShort = false;

function setCamRingProgress(ratio) {
  const arc = $('camRingArc');
  if (!arc) return;
  const clamped = Math.max(0, Math.min(1, ratio));
  arc.style.strokeDashoffset = (CAM_RING_CIRC * (1 - clamped)).toFixed(2);
}

function clearCamCaptured() {
  camCapturedFile = null;
  camCapturedKind = '';
  camCapturedDuration = 0;
  if (camCapturedUrl) { URL.revokeObjectURL(camCapturedUrl); camCapturedUrl = ''; }
  $('camPreviewImg').hidden = true;
  $('camPreviewImg').removeAttribute('src');
  $('camPreviewVideo').hidden = true;
  $('camPreviewVideo').pause();
  $('camPreviewVideo').removeAttribute('src');
  $('camLiveVideo').hidden = false;
  $('camModeWrap').hidden = false;
  $('camReviewWrap').hidden = true;
  if ($('camOrigWrap')) $('camOrigWrap').hidden = true;
  setCamRingProgress(0);
}
function clearCamHoldTimer() {
  clearTimeout(camHoldTimer);
  camHoldTimer = null;
  camHoldingPointer = false;
  $('camShutterBtn')?.classList.remove('pressing');
}
function stopCamRecording() {
  clearCamHoldTimer();
  clearInterval(camRecTimer);
  camRecTimer = null;
  camRecording = false;
  $('camShutterBtn').classList.remove('recording');
  $('camHintText')?.classList.remove('recording');
  $('camRecBadge').hidden = true;
  $('camProgressBar').hidden = true;
  $('camProgressFill').style.width = '0%';
  setCamRingProgress(0);
  if (camRecorder && camRecorder.state !== 'inactive') {
    try { camRecorder.stop(); } catch {}
  }
}
function stopCamStream() {
  camDiscardShort = true;
  stopCamRecording();
  camDiscardShort = false;
  if (camStream) {
    camStream.getTracks().forEach(t => t.stop());
    camStream = null;
  }
  $('camLiveVideo').srcObject = null;
}
async function startCamStream(deviceId = '') {
  stopCamStream();
  $('camErrorOverlay').hidden = true;
  $('camShutterBtn').disabled = true;
  if (!navigator.mediaDevices?.getUserMedia) {
    $('camErrorOverlay').textContent = '当前环境不支持调用摄像头';
    $('camErrorOverlay').hidden = false;
    return;
  }
  const videoConstraint = {
    width: { ideal: 1920 },
    height: { ideal: 1080 },
    ...(deviceId ? { deviceId: { exact: deviceId } } : {}),
  };
  try {
    camStream = await navigator.mediaDevices.getUserMedia({ video: videoConstraint, audio: true });
  } catch (err) {
    if (err.name === 'NotFoundError' || err.name === 'OverconstrainedError' || err.name === 'NotReadableError') {
      try {
        camStream = await navigator.mediaDevices.getUserMedia({ video: deviceId ? { deviceId: { exact: deviceId } } : true, audio: false });
      } catch (err2) {
        $('camErrorOverlay').textContent = '无法打开摄像头：' + (err2.message || '请检查摄像头连接与系统权限');
        $('camErrorOverlay').hidden = false;
        return;
      }
    } else {
      $('camErrorOverlay').textContent = err.name === 'NotAllowedError'
        ? '请允许 WenHeChat 访问摄像头和麦克风权限'
        : '无法打开摄像头：' + (err.message || err.name);
      $('camErrorOverlay').hidden = false;
      return;
    }
  }
  $('camLiveVideo').srcObject = camStream;
  $('camShutterBtn').disabled = false;
  try {
    const devices = (await navigator.mediaDevices.enumerateDevices()).filter(d => d.kind === 'videoinput');
    const sel = $('camDeviceSelect');
    if (devices.length > 1) {
      const curId = camStream.getVideoTracks()[0]?.getSettings?.().deviceId || deviceId;
      sel.replaceChildren(...devices.map((d, i) => {
        const opt = node('option', d.label || `摄像头 ${i + 1}`);
        opt.value = d.deviceId;
        return opt;
      }));
      if (curId) sel.value = curId;
      sel.hidden = false;
    } else {
      sel.hidden = true;
    }
  } catch {}
}
async function openCameraDialog() {
  if (!current) return;
  closeEmojiPanel();
  closeCtxMenu();
  clearCamCaptured();
  if (!$('cameraDialog').open) $('cameraDialog').showModal();
  await startCamStream(localStorage.videoDeviceId || '');
}
function takeCamPhoto() {
  const video = $('camLiveVideo');
  const w = video.videoWidth || 1280;
  const h = video.videoHeight || 720;
  const canvas = document.createElement('canvas');
  canvas.width = w;
  canvas.height = h;
  canvas.getContext('2d').drawImage(video, 0, 0, w, h);
  canvas.toBlob(blob => {
    if (!blob) { toast('拍照失败，请重试'); return; }
    clearCamCaptured();
    camCapturedKind = 'photo';
    camCapturedFile = new File([blob], 'photo-' + Date.now() + '.jpg', { type: 'image/jpeg' });
    camCapturedUrl = URL.createObjectURL(camCapturedFile);
    $('camLiveVideo').hidden = true;
    $('camPreviewImg').src = camCapturedUrl;
    $('camPreviewImg').hidden = false;
    $('camModeWrap').hidden = true;
    $('camReviewWrap').hidden = false;
    if ($('camOrigWrap')) {
      $('camOrigWrap').hidden = false;
      $('camOriginalToggle').checked = false;
    }
    $('camReviewMeta').textContent = `高清照片 · ${w}×${h} · ${formatFileSize(camCapturedFile.size)}`;
    $('camSendBtn').textContent = '发送照片';
  }, 'image/jpeg', 0.95);
}
function pickRecorderMime() {
  if (typeof MediaRecorder === 'undefined') return '';
  const candidates = [
    'video/mp4;codecs=avc1.42E01E,mp4a.40.2',
    'video/mp4',
    'video/webm;codecs=vp9,opus',
    'video/webm;codecs=vp8,opus',
    'video/webm',
  ];
  for (const m of candidates) {
    try { if (MediaRecorder.isTypeSupported(m)) return m; } catch {}
  }
  return '';
}
function startCamVideoRecording() {
  if (!camStream || typeof MediaRecorder === 'undefined') {
    toast('当前环境不支持录制视频');
    return;
  }
  const mime = pickRecorderMime();
  camChunks = [];
  camDiscardShort = false;
  try {
    camRecorder = mime
      ? new MediaRecorder(camStream, { mimeType: mime, videoBitsPerSecond: 3200000 })
      : new MediaRecorder(camStream);
  } catch (err) {
    toast('启动录像失败：' + err.message);
    return;
  }
  camRecStart = Date.now();
  camRecording = true;
  $('camShutterBtn').classList.remove('pressing');
  $('camShutterBtn').classList.add('recording');
  $('camHintText')?.classList.add('recording');
  $('camRecBadge').hidden = false;
  $('camProgressBar').hidden = false;
  $('camTimerText').textContent = '00:00 / 00:15';
  $('camProgressFill').style.width = '0%';
  setCamRingProgress(0);
  camRecorder.ondataavailable = e => { if (e.data && e.data.size > 0) camChunks.push(e.data); };
  camRecorder.onstop = () => {
    if (camDiscardShort) {
      camDiscardShort = false;
      return;
    }
    const elapsedSec = Math.max(1, Math.min(CAM_MAX_SEC, Math.round((Date.now() - camRecStart) / 1000)));
    const rawType = camRecorder.mimeType || mime || 'video/webm';
    const isMp4 = rawType.includes('mp4');
    const blob = new Blob(camChunks, { type: isMp4 ? 'video/mp4' : 'video/webm' });
    if (!blob.size) { toast('录制视频为空，请重试'); return; }
    clearCamCaptured();
    camCapturedKind = 'video';
    camCapturedDuration = elapsedSec;
    camCapturedFile = new File([blob], `video-${Date.now()}.${isMp4 ? 'mp4' : 'webm'}`, { type: blob.type });
    camCapturedUrl = URL.createObjectURL(camCapturedFile);
    $('camLiveVideo').hidden = true;
    $('camPreviewVideo').src = camCapturedUrl;
    $('camPreviewVideo').hidden = false;
    $('camPreviewVideo').play().catch(() => {});
    $('camModeWrap').hidden = true;
    $('camReviewWrap').hidden = false;
    if ($('camOrigWrap')) $('camOrigWrap').hidden = true;
    $('camReviewMeta').textContent = `短视频 · ${formatVideoDur(elapsedSec)} · ${formatFileSize(camCapturedFile.size)}`;
    $('camSendBtn').textContent = '发送视频';
  };
  camRecorder.start(250);
  camRecTimer = setInterval(() => {
    const elapsed = (Date.now() - camRecStart) / 1000;
    const clamped = Math.min(CAM_MAX_SEC, elapsed);
    const secInt = Math.floor(clamped);
    $('camTimerText').textContent = `00:${String(secInt).padStart(2, '0')} / 00:15`;
    const ratio = Math.min(1, clamped / CAM_MAX_SEC);
    $('camProgressFill').style.width = (ratio * 100) + '%';
    setCamRingProgress(ratio);
    if (elapsed >= CAM_MAX_SEC) {
      stopCamRecording();
    }
  }, 60);
}
function handleCamShutterDown(e) {
  if (!camStream || $('camShutterBtn').disabled || !$('camReviewWrap').hidden) return;
  if (e && e.button !== undefined && e.button !== 0) return;
  e?.preventDefault?.();
  if (camHoldingPointer || camRecording) return;
  camHoldingPointer = true;
  $('camShutterBtn').classList.add('pressing');
  if (e?.pointerId != null) {
    try { $('camShutterBtn').setPointerCapture(e.pointerId); } catch {}
  }
  camHoldTimer = setTimeout(() => {
    camHoldTimer = null;
    if (!camHoldingPointer || !camStream) return;
    startCamVideoRecording();
  }, CAM_HOLD_MS);
}
function handleCamShutterUp(e) {
  if (!camHoldingPointer && !camRecording) return;
  e?.preventDefault?.();
  if (camHoldTimer) {
    // 轻触 (< 260ms)：立即拍照
    clearCamHoldTimer();
    takeCamPhoto();
    return;
  }
  if (camRecording) {
    // 松手结束长按录像
    const elapsedMs = Date.now() - camRecStart;
    if (elapsedMs < CAM_MIN_VIDEO_MS) {
      camDiscardShort = true;
      stopCamRecording();
      toast('按住时间太短，轻触可拍照');
    } else {
      stopCamRecording();
    }
  } else {
    clearCamHoldTimer();
  }
}
click('cameraBtn', () => { closeComposerPlusTray(); openCameraDialog(); });
click('camCloseBtn', () => $('cameraDialog').close());
$('camDeviceSelect').onchange = handle(() => startCamStream($('camDeviceSelect').value));
$('camShutterBtn').addEventListener('pointerdown', handleCamShutterDown);
$('camShutterBtn').addEventListener('pointerup', handleCamShutterUp);
$('camShutterBtn').addEventListener('pointercancel', handleCamShutterUp);
$('camShutterBtn').addEventListener('contextmenu', e => e.preventDefault());
$('cameraDialog').addEventListener('keydown', e => {
  if (e.code === 'Space' && !e.repeat && $('camReviewWrap').hidden && !$('camShutterBtn').disabled) {
    handleCamShutterDown(e);
  }
});
$('cameraDialog').addEventListener('keyup', e => {
  if (e.code === 'Space' && (camHoldingPointer || camRecording)) {
    handleCamShutterUp(e);
  }
});
click('camRetakeBtn', () => {
  clearCamCaptured();
  if (!camStream) startCamStream($('camDeviceSelect').value || '').catch(() => {});
});
click('camSendBtn', async () => {
  const file = camCapturedFile;
  const kind = camCapturedKind;
  const dur = camCapturedDuration;
  const orig = Boolean($('camOriginalToggle')?.checked);
  if (!file || !current) return;
  $('cameraDialog').close();
  if (kind === 'photo') await sendMediaFiles([file], 'image', { originalMode: orig });
  else await sendVideoFile(file, dur);
});
$('cameraDialog').addEventListener('close', () => {
  stopCamStream();
  clearCamCaptured();
});

/* ---------- 应用内版本更新检查与下载 ---------- */
function formatSize(bytes) {
  if (!bytes || bytes <= 0) return '';
  return bytes >= 1048576 ? (bytes / 1048576).toFixed(1) + ' MB' : Math.round(bytes / 1024) + ' KB';
}
function isNewerBuild(release) {
  if (release.latestBuild && release.latestBuild > APP_BUILD) return true;
  if (release.latestBuild && release.latestBuild <= APP_BUILD) return false;
  const pa = String(release.latestVersion || '0.0.0').split('.').map(n => parseInt(n, 10) || 0);
  const pb = APP_VERSION.split('.').map(n => parseInt(n, 10) || 0);
  for (let i = 0; i < 3; i++) {
    if ((pa[i] || 0) !== (pb[i] || 0)) return (pa[i] || 0) > (pb[i] || 0);
  }
  return false;
}
function showUpdateDialog(info) {
  pendingUpdate = info;
  $('updateTitle').textContent = '发现新版本 v' + info.latestVersion;
  const size = formatSize(info.sizeBytes);
  $('updateMeta').textContent = '当前 v' + APP_VERSION + ' → 最新 v' + info.latestVersion + (size ? ' · ' + size : '');
  $('updateNotes').textContent = info.releaseNotes || '包含体验改进与问题修复。';
  $('updateMirror').hidden = !info.mirrorUrl;
  $('updateClose').hidden = Boolean(info.force);
  $('updateBarWrap').hidden = true;
  $('updateBar').value = 0;
  $('updateState').textContent = '';
  $('updateStart').disabled = $('updateMirror').disabled = false;
  if (!$('updateDialog').open) $('updateDialog').showModal();
}
function handleIncomingUpdate(release) {
  if (!isNewerBuild(release)) return;
  notify('WenHeChat 发现新版本 v' + release.latestVersion);
  showUpdateDialog(release);
}
async function checkUpdate(manual) {
  const base = server || $('server').value.trim();
  if (!base) return;
  const res = await fetch(base.replace(/\/+$/, '') + '/api/chat/update?platform=windows&currentVersion=' +
    encodeURIComponent(APP_VERSION) + '&build=' + APP_BUILD, { cache: 'no-store' });
  const payload = await res.json().catch(() => null);
  if (!res.ok || !payload || payload.code !== 0) {
    if (manual) throw Error('检查更新失败，请稍后重试');
    return;
  }
  const info = payload.data;
  if (info.hasUpdate) {
    showUpdateDialog(info);
  } else if (manual) {
    toast('当前已是最新版本 v' + APP_VERSION);
  }
}
function startNativeUpdate(useMirror) {
  if (!pendingUpdate) return;
  const url = useMirror ? pendingUpdate.mirrorUrl : pendingUpdate.downloadUrl;
  if (!host) throw Error('请在 Windows 客户端内执行自动更新');
  if (!url || !pendingUpdate.sha256) throw Error('更新信息不完整，无法校验安装包');
  $('updateBarWrap').hidden = false;
  $('updateBar').value = 0;
  $('updateState').textContent = '正在下载并校验安装包…';
  $('updateStart').disabled = $('updateMirror').disabled = true;
  host.postMessage('update:' + url + '|' + pendingUpdate.sha256 + '|' + pendingUpdate.latestVersion);
}
if (host) {
  host.addEventListener('message', e => {
    if (typeof e.data !== 'string') return;
    if (e.data.startsWith('updateProgress:')) {
      const pct = parseInt(e.data.slice(15), 10) || 0;
      $('updateBarWrap').hidden = false;
      $('updateBar').value = pct;
      $('updateState').textContent = pct >= 100 ? '下载完成，正在校验 SHA-256…' : '正在下载… ' + pct + '%';
    } else if (e.data.startsWith('updateReady:')) {
      $('updateBar').value = 100;
      $('updateState').textContent = '校验通过，等待确认重启更新';
      $('updateStart').disabled = $('updateMirror').disabled = false;
    } else if (e.data.startsWith('updateError:')) {
      $('updateState').textContent = e.data.slice(12);
      $('updateStart').disabled = $('updateMirror').disabled = false;
      toast(e.data.slice(12), 5200);
    }
  });
}
$('updateDialog').oncancel = e => { if (pendingUpdate?.force) e.preventDefault(); };
click('checkUpdate', () => checkUpdate(true));
click('updateStart', () => startNativeUpdate(false));
click('updateMirror', () => startNativeUpdate(true));
