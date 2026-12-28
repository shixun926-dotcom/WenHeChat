'use strict';
const $ = id => document.getElementById(id);
const host = window.chrome?.webview;
const frame = $('call').querySelector('iframe');
const selected = new Map(), drafts = new Map(), entries = new Map();
let server, token, user, restricted, ws, retry, alertTimer, queryTimer, pendingCall;
let rooms = [], current, generation = 0, loadId = 0, roomRequest = 0;
let hasMore = false, reading = 0, reconnects = 0, looking = 0;

function node(tag, text, className) {
  const el = document.createElement(tag);
  if (text != null) el.textContent = text;
  if (className) el.className = className;
  return el;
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
  const today = d.toDateString() === new Date().toDateString();
  const day = d.toLocaleDateString('zh-CN');
  const clock = d.toLocaleTimeString('zh-CN',{hour:'2-digit', minute:'2-digit',hour12:false});
  return today ? clock : short ? day : day + ' ' + clock;
}
async function api(path, body, options = {}) {
  const { method = body ? 'POST' : 'GET', admin, binary } = options;
  const headers = {};
  const form = body instanceof FormData;
  if (token && !admin) headers.Authorization = token;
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
      if (reason === 'cors') throw Error('服务端版本过低或未放行桌面端来源，请先升级服务端到 0.3.0 及以上');
      throw Error('连接失败，请检查代理、网络或服务器地址');
    }
    throw err;
  }
  if (gen !== generation) throw Error('会话已结束');
  if (res.status === 401) {
    logout(false);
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
click('applyProxy', () => {
  const value = $('proxy').value.trim();
  if (value && (!/^[a-z0-9.-]+:[0-9]{1,5}$/i.test(value) || +value.split(':')[1] < 1 || +value.split(':')[1] > 65535))
    throw Error('代理格式应为 主机:端口');
  if (!host) throw Error('请使用 Windows 客户端配置代理');
  host.postMessage('proxy:' + value);
});
$('login').onsubmit = handle(async e => {
  e.preventDefault();
  if ($('proxy').value.trim() !== (window.chatProxy || '')) throw Error('请先点击应用代理');
  let url;
  try { url = new URL($('server').value.trim()); } catch { throw Error('服务器地址无效'); }
  if ((url.protocol !== 'https:' && !['http://localhost','http://127.0.0.1'].includes(url.protocol+'//'+url.hostname))
      || url.username || url.password || url.pathname !== '/' || url.search || url.hash) throw Error('请使用 HTTPS 服务器地址');
  server = url.origin;
  const account = $('account').value.trim();
  $('submit').disabled = true;
  try {
    const result = await api('auth/login',{ account, password:$('password').value });
    token = result.token;
    user = result.user;
    const access = await chat('access');
    if (!access.enabled) throw Error('请联系管理员开通聊天权限');
    restricted = Boolean(access.restricted);
    localStorage.account = account;
    localStorage.server = server;
    $('password').value = '';
    $('me').textContent = user.nickname;
    $('welcome').hidden = true;
    $('app').hidden = false;
    await refresh();
    connect();
    const count = rooms.reduce((total,r)=>total+r.unread,0);
    if (count) toast('你有 ' + count + ' 条未读消息');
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
  token = user = current = ws = null;
  rooms = [];
  entries.clear();
  drafts.clear();
  selected.clear();
  for (const dialog of document.querySelectorAll('dialog[open]')) dialog.close();
  for (const id of ['rooms','messages','choices','whitelist']) $(id).replaceChildren();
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
        const active = current?.id === msg.conversationId;
        if (msg.senderPid !== user.pid && (!active || !document.hasFocus()))
          notify(msg.senderName + ' 发来一条消息');
        if (active) append(msg);
        await refresh();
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
  if (JSON.stringify(rooms) !== JSON.stringify(data) || !$('rooms').childElementCount) {
    rooms = data;
    renderRooms();
  }
}
function renderRooms() {
  const q = $('search').value.trim().toLowerCase();
  const nodes = [];
  for (const room of rooms) {
    if (q && ![room.displayName, room.lastMessage, ...room.members.map(m=>m.name)]
      .some(v => v?.toLowerCase().includes(q))) continue;
    const name = room.displayName || '未命名会话';
    const row = node('button',null,'room' + (current?.id === room.id ? ' selected' : ''));
    const info = node('div',null,'grow');
    info.append(node('strong',name),node('small',room.lastMessage || '暂无消息'));
    const tail = node('div');
    tail.append(node('time',time(room.lastMessageAt,true)));
    if (room.unread) tail.append(node('span',Math.min(room.unread,99) + (room.unread>99?'+':''),'badge'));
    const group = room.type === 'group';
    row.append(node('span',group ? '群' : Array.from(name)[0],group ? 'avatar group':'avatar'),info,tail);
    row.onclick = handle(()=>openRoom(room));
    nodes.push(row);
  }
  $('rooms').replaceChildren(...(nodes.length ? nodes : [node('p', q ? '没有匹配的会话':'还没有会话','hint')]));
}
$('search').oninput = renderRooms;
async function openRoom(room) {
  if (current) drafts.set(current.id,$('text').value);
  current = room;
  reading = 0;
  hasMore = false;
  $('text').value = drafts.get(room.id) || '';
  $('roomName').textContent = room.displayName;
  $('members').textContent = room.type === 'single' ? '单聊' :
    room.members.length + ' 位成员 · ' + room.members.map(m=>m.name).join('、');
  $('members').title = $('members').textContent;
  $('video').hidden = $('audio').hidden = room.type !== 'single';
  $('empty').hidden = $('older').hidden = $('latest').hidden = true;
  $('thread').hidden = false;
  $('messages').replaceChildren();
  entries.clear();
  renderRooms();
  $('text').focus();
  await historyPage();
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
async function historyPage(older = false) {
  const id = current.id;
  const seq = ++loadId;
  $('older').disabled = true;
  try {
    const before = older && entries.size ? '&beforeId=' + Math.min(...entries.keys()) : '';
    const page = await chat('messages?conversationId=' + id + before);
    if (seq !== loadId || current?.id !== id) return;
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
    $('messages').replaceChildren(...Array.from(entries.values()).sort((a,b)=>a.id-b.id).map(bubble));
    if (older) history.scrollTop = y + history.scrollHeight-height;
    else jump();
  } finally { if(seq === loadId) $('older').disabled = false; }
}
function append(msg) {
  if (current?.id !== msg.conversationId || entries.has(msg.id)) return;
  const follow = bottom() || msg.senderPid === user.pid;
  entries.set(msg.id,msg);
  $('messages').append(bubble(msg));
  if (follow) jump();
  else $('latest').hidden = false;
}
function bubble(m) {
  const mine = m.senderPid === user.pid;
  const row = node('div',null,mine ? 'entry mine':'entry');
  row.append(node('div',(mine ? '我':m.senderName) + '　' + time(m.createdAt),'meta'));
  if (m.kind === 'file') {
    const btn = node('button','↓  ' + m.content,'bubble');
    btn.title = '另存为';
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
    row.append(btn);
  } else if (m.kind === 'image' && /^https:\/\//.test(m.imageUrl)) {
    const box = node('button',null,'bubble');
    const img = node('img');
    img.alt = '图片';
    img.referrerPolicy = 'no-referrer';
    img.src = m.imageUrl;
    box.append(img);
    box.onclick = ()=> { $('image').src = img.src; $('viewer').showModal(); };
    row.append(box);
  } else row.append(node('div',m.content,'bubble'));
  return row;
}
click('send', async ()=>{
  const content = $('text').value.trim();
  if (!current || !content) return;
  const id = current.id;
  const original = $('text').value;
  $('send').disabled = true;
  try {
    const msg = await chat('messages',{conversationId:id,kind:'text',content,clientMsgId:crypto.randomUUID()});
    if (current?.id === id && $('text').value === original) $('text').value = '';
    if (drafts.get(id) === original) drafts.delete(id);
    append(msg);
    await refresh();
  } finally { $('send').disabled = false; }
});
$('text').onkeydown = e => {
  if (!e.isComposing && e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); $('send').click(); }
};
function pick(photo) {
  $('file').value = '';
  $('file').accept = photo ? 'image/jpeg,image/png,image/webp' : '';
  $('file').click();
}
click('attach',()=>pick(false));
click('photo',()=>pick(true));
$('file').onchange = handle(async ()=>{
  const file = $('file').files[0];
  if (!current || !file) return;
  if (!file.size || file.size > 20*1024*1024) throw Error('请选择 1 字节至 20 MB 的文件');
  const body = new FormData();
  const meta = {conversationId:current.id,clientMsgId:crypto.randomUUID()};
  body.append('file',file);
  $('attach').disabled = $('photo').disabled = true;
  $('transfer').textContent = '正在上传…';
  try {
    if ($('file').accept) {
      const image = await chat('image',body);
      append(await chat('messages',{...meta,kind:'image',imageUrl:image.url}));
    } else {
      for (const [k,v] of Object.entries(meta)) body.append(k,v);
      append(await chat('files',body));
    }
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
    label.append(box,node('span',p.name));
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
click('settingsBtn',()=>{
  $('nickname').value = user.nickname;
  $('address').textContent = server + '  ·  ' + (window.chatProxy || '系统代理');
  $('settings').showModal();
});
click('save',async ()=>{
  const nickname = $('nickname').value.trim();
  if (nickname !== user.nickname) {
    if (nickname.length < 2 || nickname.length > 20) throw Error('昵称需 2–20 字');
    await chat('profile',{nickname});
    user.nickname = nickname;
    $('me').textContent = nickname;
  }
  localStorage.alerts = $('alerts').checked ? 'on' : 'off';
  $('settings').close();
  toast('设置已保存');
});
function lock() {
  $('secret').value = $('grantAccount').value = '';
  $('permissions').hidden = true;
  $('whitelist').replaceChildren();
}
$('settings').onclose = ()=>{
  $('management').open = false;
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
    const revoke = node('button','移除');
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
    video:invite?.video ?? video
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
