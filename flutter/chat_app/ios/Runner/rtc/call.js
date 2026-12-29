'use strict';
// Shared WebRTC media layer for Windows iframe, Android WebView, and iOS WKWebView.
// Native hosts carry signaling only and never inject a site token here.
const el = id => document.getElementById(id);
const label = id => el(id).querySelector('span');
const android = window.AndroidCall;
const ios = window.webkit?.messageHandlers?.iOSCall;
const isMobile = Boolean(android || ios);

function post(message) {
  if (android) android.postMessage(JSON.stringify(message));
  else if (ios) ios.postMessage(message);
  else parent.postMessage(message, location.origin);
}

function setSpeakerRoute(enabled) {
  if (android && typeof android.setSpeaker === 'function') {
    android.setSpeaker(Boolean(enabled));
  } else if (ios) {
    ios.postMessage({ type: 'speaker', enabled: Boolean(enabled) });
  }
}

let config, pc, stream, timer, disconnectTimer, closed = false, connectedAt = 0;
let facing = 'user', speakerOn = false, currentVideoId = '', videoDevices = [], hasVideoTrack = false;
const pending = [];
const state = text => { el('state').textContent = text; };
const hint = text => {
  const h = el('hint');
  h.textContent = text || '';
  h.hidden = !text;
};

function signal(action, fields = {}) {
  post({ type: 'call', action, callId: config.callId, ...fields });
}

function clearTimers() {
  clearTimeout(timer);
  clearTimeout(disconnectTimer);
  timer = disconnectTimer = null;
}

function finish(reason, tellPeer = true) {
  if (closed) return;
  closed = true;
  clearTimers();
  if (tellPeer && config) signal('end');
  if (pc) {
    try { pc.close(); } catch (_) {}
  }
  stream?.getTracks().forEach(track => track.stop());
  el('remote').srcObject = null;
  el('local').srcObject = null;
  state(reason || '通话已结束');
  hint('');
  el('end').parentElement.hidden = true;
  setTimeout(() => post({ type: 'closed' }), 1100);
}

function describeError(error) {
  const name = error?.name || '';
  if (name === 'NotAllowedError' || name === 'PermissionDeniedError') {
    return '请在系统设置中允许访问麦克风和摄像头';
  }
  if (name === 'NotFoundError' || name === 'DevicesNotFoundError') {
    return '未找到可用的麦克风或摄像头设备';
  }
  if (name === 'NotReadableError' || name === 'TrackStartError') {
    return '麦克风或摄像头正被其他程序占用';
  }
  if (name === 'OverconstrainedError') {
    return '当前设备不支持所选分辨率，请重试或切换设备';
  }
  if (name === 'SecurityError') {
    return '当前环境不允许调用音视频设备';
  }
  return '通话连接失败，请检查网络及设备权限';
}

function failed(error) {
  finish(describeError(error));
}

function audioConstraints(deviceId) {
  const base = {
    echoCancellation: true,
    noiseSuppression: true,
    autoGainControl: true,
  };
  if (deviceId) base.deviceId = { exact: deviceId };
  return base;
}

function videoConstraints(deviceId, mode) {
  if (deviceId) {
    return {
      deviceId: { exact: deviceId },
      width: { ideal: 720 },
      height: { ideal: 1280 },
    };
  }
  return {
    facingMode: { ideal: mode || 'user' },
    width: { ideal: 720 },
    height: { ideal: 1280 },
  };
}

async function acquireMedia() {
  const wantVideo = Boolean(config.video);
  const audioOpt = audioConstraints(config.audioDeviceId);
  const tryAudioOnly = async reasonText => {
    let audioStream;
    try {
      audioStream = await navigator.mediaDevices.getUserMedia({ audio: audioOpt, video: false });
    } catch (e) {
      if (e.name === 'OverconstrainedError' && config.audioDeviceId) {
        audioStream = await navigator.mediaDevices.getUserMedia({ audio: audioConstraints(''), video: false });
      } else {
        throw e;
      }
    }
    if (reasonText) hint(reasonText);
    return { media: audioStream, gotVideo: false };
  };

  if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
    throw Object.assign(new Error('No mediaDevices'), { name: 'SecurityError' });
  }

  if (!wantVideo) return tryAudioOnly('');

  const videoOpt = videoConstraints(config.videoDeviceId, facing);
  try {
    const media = await navigator.mediaDevices.getUserMedia({ audio: audioOpt, video: videoOpt });
    currentVideoId = media.getVideoTracks()[0]?.getSettings?.()?.deviceId || config.videoDeviceId || '';
    return { media, gotVideo: true };
  } catch (err) {
    if (err.name === 'OverconstrainedError') {
      try {
        const media = await navigator.mediaDevices.getUserMedia({ audio: audioConstraints(''), video: true });
        hint('已自动适配默认摄像头参数');
        currentVideoId = media.getVideoTracks()[0]?.getSettings?.()?.deviceId || '';
        return { media, gotVideo: true };
      } catch (_) {}
    }
    if (err.name === 'NotFoundError' || err.name === 'NotReadableError' || err.name === 'NotAllowedError') {
      // 摄像头缺失/占用/被拒时尝试降级为语音通话，确保通话不中断
      try {
        const reason = err.name === 'NotAllowedError'
          ? '未获摄像头权限，已降级为语音通话'
          : err.name === 'NotReadableError'
            ? '摄像头被占用，已降级为语音通话'
            : '未检测到摄像头，已降级为语音通话';
        return await tryAudioOnly(reason);
      } catch (_) {
        throw err;
      }
    }
    throw err;
  }
}

async function refreshVideoDevices() {
  if (!navigator.mediaDevices?.enumerateDevices) return;
  try {
    const list = await navigator.mediaDevices.enumerateDevices();
    videoDevices = list.filter(d => d.kind === 'videoinput');
    if (hasVideoTrack && (isMobile || videoDevices.length > 1)) {
      el('flip').hidden = false;
    }
  } catch (_) {}
}

function updateMirror() {
  if (isMobile) {
    el('local').classList.toggle('mirror', facing === 'user');
  } else {
    el('local').classList.add('mirror');
  }
}

function updateSpeakerButton() {
  if (!isMobile) return;
  el('speaker').hidden = false;
  label('speaker').textContent = speakerOn ? '免提中' : '扬声器';
  el('speaker').classList.toggle('active', speakerOn);
}

function startDurationTicker() {
  clearTimeout(timer);
  const tick = () => {
    if (closed) return;
    if (pc.connectionState === 'disconnected') {
      state('网络不稳定，正在恢复…');
    } else {
      const seconds = Math.floor((Date.now() - connectedAt) / 1000);
      state([Math.floor(seconds / 60), seconds % 60].map(n => String(n).padStart(2, '0')).join(':'));
    }
    timer = setTimeout(tick, 1000);
  };
  tick();
}

async function prepare() {
  el('accept').hidden = true;
  state('正在打开设备…');
  const { media, gotVideo } = await acquireMedia();
  if (closed) {
    media.getTracks().forEach(t => t.stop());
    return;
  }
  stream = media;
  hasVideoTrack = gotVideo;
  speakerOn = gotVideo;
  setSpeakerRoute(speakerOn);
  updateSpeakerButton();
  el('mute').hidden = false;
  if (gotVideo) {
    el('avatar').hidden = true;
    el('camera').hidden = el('local').hidden = false;
    el('local').srcObject = stream;
    updateMirror();
    await refreshVideoDevices();
  }
  pc = new RTCPeerConnection({ iceServers: config.iceServers || [] });
  pc.onicecandidate = e => {
    if (e.candidate && !closed) signal('ice', { candidate: e.candidate.toJSON() });
  };
  pc.ontrack = e => {
    el('remote').srcObject = e.streams[0] || new MediaStream(pc.getReceivers().map(r => r.track));
    el('remote').play().catch(() => hint('轻点画面开启对方声音'));
  };
  pc.onconnectionstatechange = () => {
    if (closed) return;
    if (pc.connectionState === 'failed') {
      return finish('无法建立媒体连接，请检查网络或 TURN 中继配置');
    }
    if (pc.connectionState === 'disconnected') {
      if (!disconnectTimer) {
        disconnectTimer = setTimeout(() => {
          if (!closed && pc.connectionState === 'disconnected') {
            finish('媒体连接已中断');
          }
        }, 8000);
      }
      return;
    }
    if (pc.connectionState === 'connected') {
      clearTimeout(disconnectTimer);
      disconnectTimer = null;
      if (!connectedAt) {
        connectedAt = Date.now();
        startDurationTicker();
      }
    }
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

async function flipCamera() {
  if (!hasVideoTrack || !stream || closed) return;
  const oldTrack = stream.getVideoTracks()[0];
  if (!oldTrack) return;

  let nextConstraints;
  if (isMobile) {
    const nextFacing = facing === 'user' ? 'environment' : 'user';
    nextConstraints = {
      video: { facingMode: { ideal: nextFacing }, width: { ideal: 720 }, height: { ideal: 1280 } },
      audio: false,
    };
    try {
      const next = await navigator.mediaDevices.getUserMedia(nextConstraints);
      const newTrack = next.getVideoTracks()[0];
      await swapVideoTrack(oldTrack, newTrack);
      facing = nextFacing;
      updateMirror();
    } catch (_) {
      hint('当前设备无法切换摄像头');
    }
    return;
  }

  await refreshVideoDevices();
  if (videoDevices.length < 2) return;
  const idx = videoDevices.findIndex(d => d.deviceId === currentVideoId);
  const target = videoDevices[(idx + 1) % videoDevices.length];
  try {
    const next = await navigator.mediaDevices.getUserMedia({
      video: { deviceId: { exact: target.deviceId }, width: { ideal: 720 }, height: { ideal: 1280 } },
      audio: false,
    });
    const newTrack = next.getVideoTracks()[0];
    await swapVideoTrack(oldTrack, newTrack);
    currentVideoId = target.deviceId;
  } catch (_) {
    hint('切换摄像头失败');
  }
}

async function swapVideoTrack(oldTrack, newTrack) {
  newTrack.enabled = oldTrack.enabled;
  const sender = pc?.getSenders?.().find(s => s.track && s.track.kind === 'video');
  if (sender) await sender.replaceTrack(newTrack);
  stream.removeTrack(oldTrack);
  oldTrack.stop();
  stream.addTrack(newTrack);
  el('local').srcObject = stream;
}

function setMuted(muted) {
  const track = stream?.getAudioTracks?.()[0];
  if (!track) return;
  track.enabled = !muted;
  label('mute').textContent = track.enabled ? '静音' : '解除静音';
  el('mute').classList.toggle('active', !track.enabled);
}

async function receive(data) {
  if (closed) return;
  if (data.type === 'start' && !config) {
    config = data;
    el('mode').textContent = data.video ? '视频通话' : '语音通话';
    el('name').textContent = data.name || '联系人';
    el('avatar').textContent = Array.from(el('name').textContent.trim())[0] || '?';
    timer = setTimeout(() => finish('呼叫超时'), 55000);
    if (data.incoming) {
      if (data.autoAccept) {
        label('end').textContent = '挂断';
        await prepare();
      } else {
        state('邀请你通话');
        el('accept').hidden = false;
        label('end').textContent = '拒绝';
      }
    } else {
      await prepare();
    }
    return;
  }
  if (data.type === 'setMuted') {
    setMuted(Boolean(data.muted));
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
    if (pc?.remoteDescription) await pc.addIceCandidate(data.candidate);
    else pending.push(data.candidate);
  }
}

window.receiveCall = data => receive(data).catch(failed);
if (!android && !ios) {
  window.addEventListener('message', e => {
    if (e.source === parent && e.origin === location.origin) window.receiveCall(e.data);
  });
}

el('accept').onclick = () => {
  label('end').textContent = '挂断';
  prepare().catch(failed);
};
el('end').onclick = () => finish('通话已结束');
el('remote').onclick = () => el('remote').play().catch(() => {});
el('mute').onclick = () => {
  const track = stream?.getAudioTracks?.()[0];
  if (!track) return;
  const muted = track.enabled;
  setMuted(muted);
  post({ type: 'mute', callId: config?.callId || '', muted });
};
el('camera').onclick = () => {
  const track = stream?.getVideoTracks?.()[0];
  if (!track) return;
  track.enabled = !track.enabled;
  label('camera').textContent = track.enabled ? '关摄像头' : '开摄像头';
  el('camera').classList.toggle('active', !track.enabled);
};
el('flip').onclick = () => flipCamera();
el('speaker').onclick = () => {
  speakerOn = !speakerOn;
  setSpeakerRoute(speakerOn);
  updateSpeakerButton();
};

post({ type: 'ready' });
