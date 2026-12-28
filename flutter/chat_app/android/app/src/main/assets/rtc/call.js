'use strict';
// Native Android and the desktop frame carry signaling only. Media stays in WebRTC.
const el = id => document.getElementById(id);
const native = window.AndroidCall;
function post(message) {
  if (native) native.postMessage(JSON.stringify(message));
  else parent.postMessage(message, location.origin);
}
let config, pc, stream, timer, closed = false, connectedAt = 0;
const pending = [];
const state = text => { el('state').textContent = text; };
function signal(action, fields = {}) {
  post({ type: 'call', action, callId: config.callId, ...fields });
}
function finish(reason, tellPeer = true) {
  if (closed) return;
  closed = true;
  clearTimeout(timer);
  if (tellPeer && config) signal('end');
  if (pc) pc.close();
  stream?.getTracks().forEach(track => track.stop());
  state(reason || '通话已结束');
  el('end').parentElement.hidden = true;
  setTimeout(() => post({ type: 'closed' }), 1300);
}
function failed(error) {
  finish(error.name === 'NotAllowedError' ? '请允许使用麦克风和摄像头' :
    error.name === 'NotFoundError' ? '未找到麦克风或摄像头' : '通话连接失败，请检查网络及设备权限');
}
async function prepare() {
  el('accept').hidden = true;
  state('正在打开设备…');
  const media = await navigator.mediaDevices.getUserMedia({
    audio: { echoCancellation: true, noiseSuppression: true },
    video: config.video ? { facingMode: 'user', width: { ideal: 720 } } : false
  });
  if (closed) { media.getTracks().forEach(t => t.stop()); return; }
  stream = media;
  el('mute').hidden = false;
  if (config.video) {
    el('camera').hidden = el('local').hidden = false;
    el('local').srcObject = stream;
  }
  pc = new RTCPeerConnection({ iceServers: config.iceServers });
  pc.onicecandidate = e => {
    if (e.candidate && !closed) signal('ice', { candidate: e.candidate.toJSON() });
  };
  pc.ontrack = e => {
    el('remote').srcObject = e.streams[0] || new MediaStream(pc.getReceivers().map(r => r.track));
    el('remote').play().catch(() => state('点击画面开启声音'));
  };
  pc.onconnectionstatechange = () => {
    if (closed) return;
    if (pc.connectionState === 'failed') return finish('无法建立媒体连接，请检查网络及中继配置');
    if (pc.connectionState !== 'connected' || connectedAt) return;
    clearTimeout(timer);
    connectedAt = Date.now();
    const tick = () => {
      const seconds = Math.floor((Date.now() - connectedAt) / 1000);
      state(pc.connectionState === 'disconnected' ? '网络不稳定…' :
        [Math.floor(seconds / 60), seconds % 60].map(n => String(n).padStart(2, '0')).join(':'));
      timer = setTimeout(tick, 1000);
    };
    tick();
  };
  media.getTracks().forEach(track => pc.addTrack(track, media));
  if (config.incoming) {
    signal('accept');
    state('正在连接…');
  } else {
    signal('invite', { conversationId: config.conversationId, video: config.video });
    state('等待对方接听…');
  }
}
async function receive(data) {
  if (closed) return;
  if (data.type === 'start' && !config) {
    config = data;
    el('mode').textContent = data.video ? '视频通话' : '语音通话';
    el('name').textContent = data.name;
    timer = setTimeout(() => finish('呼叫超时'), 55000);
    if (data.incoming) {
      state('邀请你通话');
      el('accept').hidden = false;
      el('end').textContent = '拒绝';
    } else await prepare();
    return;
  }
  if (!config || data.callId !== config.callId) return;
  if (data.action === 'end') return finish(data.reason, false);
  if (data.action === 'accept') {
    state('正在连接…');
    await pc.setLocalDescription(await pc.createOffer());
    signal('offer', { sdp: pc.localDescription.sdp });
  }
  if (data.action === 'offer' || data.action === 'answer') {
    await pc.setRemoteDescription({ type: data.action, sdp: data.sdp });
    for (const ice of pending.splice(0)) await pc.addIceCandidate(ice);
    if (data.action === 'offer') {
      await pc.setLocalDescription(await pc.createAnswer());
      signal('answer', { sdp: pc.localDescription.sdp });
    }
  }
  if (data.action === 'ice') {
    if (pc.remoteDescription) await pc.addIceCandidate(data.candidate);
    else pending.push(data.candidate);
  }
}
window.receiveCall = data => receive(data).catch(failed);
if (!native) window.addEventListener('message', e => {
  if (e.source === parent && e.origin === location.origin) window.receiveCall(e.data);
});
el('accept').onclick = () => {
  el('end').textContent = '挂断';
  prepare().catch(failed);
};
el('end').onclick = () => finish('通话已结束');
el('remote').onclick = () => el('remote').play();
function toggle(track, button, on, off) {
  track.enabled = !track.enabled;
  button.textContent = track.enabled ? on : off;
}
el('mute').onclick = () => toggle(stream.getAudioTracks()[0], el('mute'), '静音', '解除静音');
el('camera').onclick = () => toggle(stream.getVideoTracks()[0], el('camera'), '关摄像头', '开摄像头');
post({ type: 'ready' });
