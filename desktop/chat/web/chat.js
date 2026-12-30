'use strict';
const APP_VERSION = '0.4.6';
const APP_BUILD = 15;
const $ = id => document.getElementById(id);
const host = window.chrome?.webview;
const frame = $('call').querySelector('iframe');
const selected = new Map(), drafts = new Map(), entries = new Map(), roomNodes = new Map(), contactCache = new Map();
const loadedAvatars = new Set();
let server, token, user, restricted, ws, retry, alertTimer, queryTimer, pendingCall;
let rooms = [], directory = [], sideTab = 'rooms', profileTarget = null, current, generation = 0, loadId = 0, roomRequest = 0;
let hasMore = false, reading = 0, reconnects = 0, looking = 0, dirRequest = 0;
let pendingUpdate = null, avStream = null, avAudioCtx = null, avMeterTimer = null;
let authMode = 'login', editingField = null, uploadingAvatar = false;
let codeCooldown = 0, codeTimer = null;
let captcha = null, captchaVerified = false, captchaX = 0, draggingCaptcha = false;
let readCursors = new Map(), replyTarget = null, highlightTimer = null;
let threadSearchHits = [], threadSearchIdx = 0, warmingCache = false;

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
        if (!m.id || m.id <= 0 || m.recalled) continue;
        const text = m.kind === 'image' ? '[图片] ' + (m.content || '')
          : (m.kind === 'file' ? '[文件] ' + (m.content || '') : (m.content || ''));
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

  return { init, upsert, markRecalled, hasConv, search, clearAccount };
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
function avatar(name, url, group = false) {
  const label = name?.trim() || '?';
  // 与移动端使用相同的 Unicode 码点计算，保证联系人跨端颜色一致。
  let tone = 0;
  for (const c of label) tone = (tone * 31 + c.codePointAt(0)) % 6;
  const el = node('span',null,'avatar tone' + tone + (group ? ' group' : ''));
  el.setAttribute('aria-hidden','true');
  el.append(group ? icon('group') : initials.segment(label).containing(0).segment);
  const thumb = avatarThumb(url);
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
function renderMyProfile() {
  if (!user) return;
  const nick = user.nickname || user.name || '未命名';
  $('me').textContent = nick;
  $('myAvatar').replaceChildren(avatar(nick, user.avatarUrl));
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
    if (!server.startsWith('https://')) throw Error('仅允许在 HTTPS 下管理权限');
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
  await refresh();
  warmLocalCache().catch(() => {});
  chat('profile').then(p => {
    if (!user || p.pid !== user.pid) return;
    user = { ...user, ...p, nickname: p.name };
    renderMyProfile();
  }).catch(() => {});
  loadDirectory().catch(() => {});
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
  rooms = [];
  directory = [];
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
    $('status').textContent = '正在重连…';
    $('status').className = '';
    retry = setTimeout(connect, Math.min(15000,1000 * 2 ** reconnects++));
  }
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
        $('status').textContent = '在线';
        $('status').className = 'online';
        await refresh();
        if (current) await historyPage();
      }
      if (f.type === 'message') {
        const msg = f.message;
        LocalStore.upsert(msg.conversationId, [msg]);
        const active = current?.id === msg.conversationId;
        if (msg.senderPid !== user.pid && (!active || !document.hasFocus()))
          notify(msg.senderName + ' 发来一条消息');
        if (active) append(msg);
        await refresh();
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
        current = fresh;
        for (const m of (fresh.members || [])) {
          if ((m.lastReadMessageId || 0) > (readCursors.get(m.pid) || 0)) {
            readCursors.set(m.pid, m.lastReadMessageId);
          }
        }
        refreshReceiptsInDom();
      }
    }
    renderRooms();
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
function switchSideTab(tab) {
  sideTab = tab;
  const isRooms = tab === 'rooms';
  $('tabRooms').classList.toggle('active', isRooms);
  $('tabRooms').setAttribute('aria-selected', String(isRooms));
  $('tabContacts').classList.toggle('active', !isRooms);
  $('tabContacts').setAttribute('aria-selected', String(!isRooms));
  $('rooms').hidden = !isRooms;
  $('directory').hidden = isRooms;
  $('sideTitle').textContent = isRooms ? '消息' : '通讯录';
  $('search').placeholder = isRooms ? '搜索会话、成员或消息' : '搜索联系人、签名或地区';
  if (isRooms) renderRooms();
  else { renderDirectory(); loadDirectory().catch(() => {}); }
}
function groupKey(name) {
  const ch = (name || '#').trim().charAt(0).toUpperCase();
  return /^[A-Z]$/.test(ch) ? ch : '#';
}
async function loadDirectory() {
  const seq = ++dirRequest;
  const data = await chat('contacts');
  if (seq !== dirRequest) return;
  directory = data;
  contactCache.clear();
  for (const p of data) contactCache.set(p.pid, p);
  preloadAvatars(data.map(p => p.avatarUrl));
  if (sideTab === 'contacts') renderDirectory();
}
function renderDirectory() {
  const q = $('search').value.trim().toLowerCase();
  const list = directory.filter(p => !q || [p.name, p.bio, p.region].some(v => v?.toLowerCase().includes(q)));
  const frag = document.createDocumentFragment();
  if (!q) {
    const grp = node('button', null, 'dirAction');
    const ic = node('span', null, 'dirIcon');
    ic.append(icon('group'));
    grp.append(ic, node('strong', '新建群聊'));
    grp.onclick = handle(async () => { $('add').click(); });
    frag.append(grp);
  }
  const buckets = new Map();
  for (const p of list) {
    const k = groupKey(p.name);
    if (!buckets.has(k)) buckets.set(k, []);
    buckets.get(k).push(p);
  }
  const keys = [...buckets.keys()].sort((a, b) => a === '#' ? 1 : b === '#' ? -1 : a.localeCompare(b));
  for (const k of keys) {
    frag.append(node('div', k, 'dirGroup'));
    for (const p of buckets.get(k)) {
      const row = node('button', null, 'room');
      const info = node('div', null, 'grow');
      info.append(node('strong', p.name || '未命名用户'),
        node('small', p.bio || p.region || '点击查看资料'));
      row.append(avatar(p.name, p.avatarUrl), info);
      row.onclick = handle(() => openProfileCard(p.pid, p));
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
    const avKey = name + '|' + avatarThumb(room.avatarUrl) + '|' + group;
    let row = roomNodes.get(room.id);
    if (!row) {
      row = node('button',null,'room');
      row.dataset.id = String(room.id);
      const info = node('div',null,'grow');
      info.append(node('strong',''),node('small',''));
      const tail = node('div',null,'tail');
      tail.append(node('time',''));
      row.append(avatar(name,room.avatarUrl,group),info,tail);
      row._avKey = avKey;
      roomNodes.set(room.id, row);
    } else if (row._avKey !== avKey) {
      row.replaceChild(avatar(name,room.avatarUrl,group), row.firstChild);
      row._avKey = avKey;
    }
    row.classList.toggle('unread',room.unread > 0);
    const isSel = current?.id === room.id;
    row.classList.toggle('selected', isSel);
    if (isSel) row.setAttribute('aria-current','true');
    else row.removeAttribute('aria-current');
    const info = row.children[1];
    info.children[0].textContent = name;
    info.children[1].textContent = room.lastMessage || '暂无消息';
    const tail = row.children[2];
    tail.children[0].textContent = time(room.lastMessageAt,true);
    let badge = tail.querySelector('.badge');
    if (room.unread) {
      if (!badge) { badge = node('span','','badge'); tail.append(badge); }
      badge.textContent = room.unread > 99 ? '99+' : room.unread;
      badge.setAttribute('aria-label',room.unread + ' 条未读消息');
    } else if (badge) badge.remove();
    row.onclick = handle(()=>openRoom(room));
    visible.push(row);
  }
  for (const [id] of roomNodes) { if (!alive.has(id)) roomNodes.delete(id); }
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
      row.append(avatar(title, r?.avatarUrl || hit.message.senderAvatar, r?.type === 'group'), info, tail);
      row.onclick = handle(() => r ? openRoom(r, hit.message.id) : null);
      frag.append(row);
    }
  }
  container.replaceChildren(frag);
}
$('search').oninput = () => sideTab === 'rooms' ? renderRooms() : renderDirectory();
click('tabRooms', () => switchSideTab('rooms'));
click('tabContacts', () => switchSideTab('contacts'));
async function openRoom(room, highlightMessageId = null) {
  if (current) drafts.set(current.id,$('text').value);
  current = room;
  reading = 0;
  hasMore = false;
  setReplyTarget(null);
  closeThreadSearch();
  readCursors.clear();
  for (const m of (room.members || [])) {
    if (m.lastReadMessageId > 0) readCursors.set(m.pid, m.lastReadMessageId);
  }
  $('text').value = drafts.get(room.id) || '';
  $('roomName').textContent = room.displayName || '未命名会话';
  $('roomAvatar').replaceChildren(avatar(room.displayName,room.avatarUrl,room.type === 'group'));
  const peer = room.type === 'single' ? (room.members || []).find(m => m.pid !== user?.pid) : null;
  $('roomAvatar').classList.toggle('clickable', Boolean(peer));
  $('roomName').classList.toggle('clickable', Boolean(peer));
  $('roomAvatar').onclick = $('roomName').onclick = peer ? handle(() => openProfileCard(peer.pid, peer)) : null;
  $('members').textContent = room.type === 'single' ? '' :
    room.members.length + ' 位成员 · ' + room.members.map(m=>m.name).join('、');
  $('members').title = $('members').textContent;
  $('video').hidden = $('audio').hidden = room.type !== 'single';
  $('empty').hidden = $('older').hidden = $('latest').hidden = true;
  $('thread').hidden = false;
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
window.addEventListener('focus',markRead);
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
  for (const msg of Array.from(entries.values()).sort((a,b)=>a.id-b.id)) renderMessage(msg);
}
function append(msg) {
  if (current?.id !== msg.conversationId || entries.has(msg.id)) return;
  LocalStore.upsert(msg.conversationId, [msg]);
  const follow = bottom() || msg.senderPid === user.pid;
  entries.set(msg.id,msg);
  renderMessage(msg);
  if (follow) jump();
  else $('latest').hidden = false;
  if (!$('threadSearchBar').hidden) runThreadSearch(false);
}
function canRecallNow(m) {
  if (!m || m.recalled || !m.id || m.id <= 0 || m.senderPid !== user?.pid) return false;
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
    : (replyTarget.kind === 'file' ? '[文件] ' + replyTarget.content : replyTarget.content);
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
function renderMessage(m) {
  const list = $('messages');
  const last = list.lastElementChild;
  const prev = last && entries.get(Number(last.dataset.id));
  const date = new Date(m.createdAt);
  const before = new Date(prev?.createdAt);
  const minutes = Math.floor((date - before) / 60000);
  const divider = !prev || date.toDateString() !== before.toDateString() || minutes >= 5;
  if (divider && m.createdAt) list.append(node('div',time(m.createdAt),'divider'));

  const mine = m.senderPid === user.pid;
  if (m.recalled) {
    const recRow = node('div', null, 'recalledRow');
    recRow.dataset.id = m.id;
    recRow.append(node('span', mine ? '你撤回了一条消息' : (m.senderName || '对方') + ' 撤回了一条消息'));
    list.append(recRow);
    return;
  }

  const follow = !divider && prev && !prev.recalled && prev.senderPid === m.senderPid && minutes <= 3;
  if (follow && last?.classList.contains('entry')) last.classList.add('continues');
  const row = node('div',null,mine ? 'entry mine':'entry');
  row.dataset.id = m.id;
  row.title = (mine ? '我' : m.senderName) + ' · ' + time(m.createdAt);
  row.classList.toggle('follow',follow);
  const cluster = node('div',null,'cluster');
  if (!mine && current.type === 'group') {
    if (follow) row.append(node('span',null,'spacer'));
    else {
      const av = avatar(m.senderName,m.senderAvatar);
      av.classList.add('clickable');
      av.title = '查看 ' + m.senderName + ' 的资料';
      av.onclick = handle(() => openProfileCard(m.senderPid, { pid: m.senderPid, name: m.senderName, avatarUrl: m.senderAvatar }));
      row.append(av);
    }
    if (!follow) cluster.append(node('div',m.senderName,'meta'));
  }

  const bubbleRow = node('div', null, 'bubbleRow');
  let mainBubble;
  if (m.kind === 'file') {
    const btn = node('button',null,'bubble fileBubble');
    const label = node('span',m.content);
    label.append(node('small','另存为'));
    btn.append(icon('file'),label,icon('arrow'));
    btn.onclick = handle(async () => {
      btn.disabled = true;
      try {
        const blob = await chat('files/'+m.id,undefined,{binary:true});
        const link = node('a');
        link.download = m.content;
        link.href = URL.createObjectURL(blob);
        link.click();
        setTimeout(()=>URL.revokeObjectURL(link.href),60000);
      } finally { btn.disabled=false; }
    });
    mainBubble = btn;
  } else if (m.kind === 'image' && /^https:\/\//.test(m.imageUrl)) {
    const box = node('button',null,'bubble picture');
    const img = node('img');
    img.alt = '图片';
    img.referrerPolicy = 'no-referrer';
    img.src = m.imageUrl;
    box.append(img);
    box.onclick = ()=> { $('image').src = img.src; $('viewer').showModal(); };
    mainBubble = box;
  } else {
    mainBubble = node('div',m.content,'bubble');
  }

  if (m.replyTo) {
    const qBlock = node('div', null, 'quoteBlock' + (m.replyTo.recalled ? ' recalled' : ''));
    const qText = m.replyTo.recalled ? '原消息已撤回'
      : (m.replyTo.kind === 'image' ? '[图片]' : (m.replyTo.kind === 'file' ? '[文件] ' + (m.replyTo.content || '') : (m.replyTo.content || '')));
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

  const actions = node('div', null, 'msgActions');
  const replyBtn = node('button', null, 'msgActBtn');
  replyBtn.type = 'button';
  replyBtn.title = '引用回复';
  replyBtn.append(icon('reply'), node('span', '回复'));
  replyBtn.onclick = () => setReplyTarget(m);
  actions.append(replyBtn);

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
  row.append(cluster);
  list.append(row);
}
let sending = false;
function updateComposer() {
  const input = $('text');
  const follow = bottom();
  input.style.height = 'auto';
  input.style.height = input.scrollHeight + 'px';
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
function pick(photo) {
  $('file').value = '';
  $('file').accept = photo ? 'image/jpeg,image/png,image/webp,image/gif' : '';
  $('file').click();
}
click('attach',()=>pick(false));
click('photo',()=>pick(true));
$('file').onchange = handle(async ()=>{
  const file = $('file').files[0];
  if (!current || !file) return;
  if (!file.size || file.size > 20*1024*1024) throw Error('请选择 1 字节至 20 MB 的文件');
  const isPhoto = Boolean($('file').accept);
  let ready = file;
  if (isPhoto) {
    if (file.size > 4 * 1024 * 1024 || !/^image\/(jpeg|png|webp|gif)$/.test(file.type)) {
      ready = await shrinkImageFile(file, 1600, 0.84);
    }
    if (ready.size > 5 * 1024 * 1024) throw Error('图片不能超过 5 MB');
  }
  const body = new FormData();
  const replyId = replyTarget?.id || null;
  const meta = {conversationId:current.id,clientMsgId:crypto.randomUUID()};
  if (replyId) meta.replyToId = replyId;
  body.append('file',ready);
  $('attach').disabled = $('photo').disabled = true;
  $('transfer').textContent = '正在上传…';
  try {
    if (isPhoto) {
      const image = await chat('image',body);
      append(await chat('messages',{...meta,kind:'image',imageUrl:image.url}));
    } else {
      for (const [k,v] of Object.entries(meta)) body.append(k,v);
      append(await chat('files',body));
    }
    setReplyTarget(null);
    await refresh();
  } finally {
    $('transfer').textContent = '';
    $('attach').disabled = $('photo').disabled = false;
  }
});

for (const btn of document.querySelectorAll('[data-close]')) {
  btn.onclick = () => btn.closest('dialog').close();
}
for (const dialog of document.querySelectorAll('dialog')) dialog.addEventListener('close',markRead);
function selection() {
  $('picked').textContent = selected.size ? '已选 ' + selected.size + ' 人 · ' + [...selected.values()].join('、') : '选择一位联系人单聊，选择多人创建群聊';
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
      if (box.checked) selected.set(p.pid,p.name);
      else selected.delete(p.pid);
      selection();
    };
    label.append(avatar(p.name, p.avatarUrl),node('span',p.name),box);
    return label;
  });
  $('choices').replaceChildren(...(choices.length ? choices : [node('p','未找到可用联系人','hint')]));
}
$('person').oninput = ()=>{
  clearTimeout(queryTimer);
  queryTimer = setTimeout(handle(contacts),200);
};
for(const id of ['start','add']) click(id,async ()=>{
  selected.clear();
  selection();
  $('group').value = $('person').value = '';
  $('choices').replaceChildren();
  $('contacts').showModal();
  $('person').focus();
  await contacts();
});
click('create',async ()=>{
  const name = $('group').value.trim();
  if (selected.size > 1 && !name) throw Error('请填写群聊名称');
  const room = await chat('conversations',{type:name?'group':'single',name,memberPids:[...selected.keys()]});
  $('contacts').close();
  await refresh();
  await openRoom(room);
});
function paintProfileCard(p) {
  profileTarget = p;
  $('cardAvatarBtn').replaceChildren(avatar(p.name, p.avatarUrl));
  $('cardAvatarBtn').onclick = /^https:\/\//i.test(p.avatarUrl || '') ? () => {
    $('image').src = p.avatarUrl;
    $('viewer').showModal();
  } : null;
  $('cardName').textContent = p.name || '未命名用户';
  const g = genderText(p.gender);
  $('cardGender').textContent = g;
  $('cardGender').hidden = !g;
  const cid = p.chatId || chatIdOf(p.pid);
  $('cardChatId').textContent = cid ? '聊天号：' + cid : '';
  $('copyCardId').hidden = !cid;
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
    $('editFieldTitle').textContent = field === 'nickname' ? '名字' : (field === 'region' ? '地区' : '个性签名');
    $('editTextInput').hidden = isBio;
    $('editTextArea').hidden = !isBio;
    if (isBio) {
      $('editTextArea').maxLength = 120;
      $('editTextArea').placeholder = '个性签名';
      $('editTextArea').value = user?.bio || '';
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

async function shrinkImageFile(file, maxDim = 512, quality = 0.86) {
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
    const blob = await new Promise(res => canvas.toBlob(res, 'image/jpeg', quality));
    const standardType = /^image\/(jpeg|png|webp)$/.test(file.type);
    if (blob && blob.size > 0 && (blob.size < file.size || !standardType)) {
      return new File([blob], 'image.jpg', { type: 'image/jpeg' });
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
function lock() {
  $('secret').value = $('grantAccount').value = '';
  $('permissions').hidden = true;
  $('whitelist').replaceChildren();
}
$('settings').onclose = ()=>{
  $('management').open = false;
  $('avTest').open = false;
  stopAvTest();
  $('alerts').checked = localStorage.alerts !== 'off';
  lock();
};
$('management').ontoggle = ()=>{ if (!$('management').open) lock(); };
$('secret').oninput = ()=>{ $('permissions').hidden = true; };
async function manage(method = 'GET',value) {
  const admin = $('secret').value.trim();
  if (!admin) throw Error('请输入管理员令牌');
  const path = 'admin/whitelist' + (method === 'DELETE' ? '?pid=' + encodeURIComponent(value) : '');
  const result = await chat(path,method === 'POST' ? {account:value} : undefined,{method,admin});
  if (!$('settings').open || $('secret').value.trim() !== admin) return;
  if (method !== 'GET') {
    $('grantAccount').value = '';
    return manage();
  }
  $('policy').textContent = restricted ? '仅白名单成员可登录。移除后立即断开聊天。' :
    '所有注册用户均可聊天。移出白名单不会禁用账号。';
  $('permissions').hidden = false;
  $('whitelist').replaceChildren(...result.map(p=>{
    const row = node('div',null,'person');
    const info = node('div',p.name);
    info.append(node('small',p.pid));
    const revoke = node('button','移除','danger');
    revoke.onclick = handle(async ()=>{
      if (confirm('确定将「' + p.name + '」移出白名单？')) await manage('DELETE',p.pid);
    });
    row.append(info,revoke);
    return row;
  }));
}
click('verify',()=>manage());
click('grant',()=>manage('POST',$('grantAccount').value.trim()));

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
