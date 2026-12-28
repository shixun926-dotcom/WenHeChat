package cn.wenheblue.blog.ws;

import cn.wenheblue.blog.chat.ChatService;
import cn.wenheblue.blog.common.BizException;
import org.springframework.web.socket.WebSocketSession;

import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;
import java.util.function.BiConsumer;

/** 单节点信令。支持在线 WebSocket 直投 + 离线 PushKit/CallKit 唤醒重放，先接听的终端独占通话。 */
final class ChatCalls {

    @FunctionalInterface
    interface Wakeup {
        boolean wake(String peerPid, String callId, long conversationId, String callerName, boolean video);
    }

    private final Map<WebSocketSession, String> ready = new HashMap<>();
    private final Map<WebSocketSession, String> platforms = new HashMap<>();
    private final Map<String, Call> calls = new HashMap<>();
    private final ChatService chat;
    private final BiConsumer<WebSocketSession, Map<String, Object>> send;
    private final Wakeup wakeup;

    ChatCalls(ChatService chat, BiConsumer<WebSocketSession, Map<String, Object>> send) {
        this(chat, send, (peerPid, callId, conversationId, callerName, video) -> false);
    }

    ChatCalls(ChatService chat, BiConsumer<WebSocketSession, Map<String, Object>> send, Wakeup wakeup) {
        this.chat = chat;
        this.send = send;
        this.wakeup = wakeup;
    }

    private static final class Call {
        final String id;
        final WebSocketSession caller;
        final String peerPid;
        final long conversationId;
        final String callerName;
        final boolean video;
        final Set<WebSocketSession> receivers = new HashSet<>();
        final long created = System.currentTimeMillis();
        boolean woken;
        WebSocketSession callee;
        boolean offered;
        boolean answered;

        Call(String id, WebSocketSession caller, String peerPid, long conversationId,
             String callerName, boolean video) {
            this.id = id;
            this.caller = caller;
            this.peerPid = peerPid;
            this.conversationId = conversationId;
            this.callerName = callerName;
            this.video = video;
        }
    }

    private Map<String, Object> frame(String id, String action) {
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("type", "call");
        out.put("callId", id);
        out.put("action", action);
        return out;
    }

    private Map<String, Object> inviteFrame(Call call) {
        var out = frame(call.id, "invite");
        out.put("name", call.callerName);
        out.put("conversationId", call.conversationId);
        out.put("video", call.video);
        return out;
    }

    private void end(WebSocketSession session, String id, String reason) {
        var out = frame(id, "end");
        out.put("reason", reason);
        send.accept(session, out);
    }

    synchronized void handle(WebSocketSession session, String pid, String name, Map<String, Object> msg) {
        String action = String.valueOf(msg.get("action"));
        if ("ready".equals(action)) {
            ready.put(session, pid);
            String platform = msg.get("platform") instanceof String p ? p.trim().toLowerCase() : "";
            platforms.put(session, platform);
            // 若该账号有被 VoIP 唤醒、仍在振铃的待接通话，新上线设备立即补收邀请
            for (Call call : calls.values()) {
                if (call.callee == null && pid.equals(call.peerPid) && session.isOpen()
                        && call.receivers.add(session)) {
                    send.accept(session, inviteFrame(call));
                }
            }
            return;
        }
        if (!(msg.get("callId") instanceof String id) || !id.matches("[a-zA-Z0-9_-]{12,64}")) return;
        if ("sync".equals(action)) {
            Call call = calls.get(id);
            if (call == null || (call.callee != null && call.callee != session)) {
                end(session, id, "通话已结束");
            } else if (pid.equals(call.peerPid) && session.isOpen() && call.receivers.add(session)) {
                send.accept(session, inviteFrame(call));
            }
            return;
        }
        if ("invite".equals(action)) {
            if (!ready.containsKey(session) || !(msg.get("conversationId") instanceof Number conversation)) return;
            String peer;
            try {
                peer = chat.callPeer(pid, conversation.longValue());
            } catch (BizException ex) {
                end(session, id, ex.getMessage());
                return;
            }
            if (calls.containsKey(id) || busy(pid) || busy(peer)) {
                end(session, id, "线路忙，请稍后再试");
                return;
            }
            boolean video = Boolean.TRUE.equals(msg.get("video"));
            Call call = new Call(id, session, peer, conversation.longValue(), name, video);
            boolean hasIosOnline = false;
            for (var entry : ready.entrySet()) {
                WebSocketSession target = entry.getKey();
                if (peer.equals(entry.getValue()) && target.isOpen()) {
                    call.receivers.add(target);
                    if ("ios".equals(platforms.get(target))) hasIosOnline = true;
                }
            }
            // 仅在被叫没有在线 iOS 会话时触发 PushKit VoIP 唤醒，避免与前台 WS 重复振铃
            boolean woke = !hasIosOnline && wakeup.wake(peer, id, conversation.longValue(), name, video);
            call.woken = woke;
            if (call.receivers.isEmpty() && !woke) {
                end(session, id, "对方不在线或客户端版本过低");
                return;
            }
            calls.put(id, call);
            var out = inviteFrame(call);
            call.receivers.forEach(target -> send.accept(target, out));
            return;
        }

        Call call = calls.get(id);
        if (call == null) {
            if ("accept".equals(action)) end(session, id, "通话已结束");
            return;
        }
        // 允许刚由 VoIP 唤醒上线的被叫会话直接接听
        if ("accept".equals(action) && call.callee == null && pid.equals(call.peerPid)) {
            call.receivers.add(session);
        }
        if (call.caller != session && !call.receivers.contains(session)) return;
        if ("end".equals(action)) {
            finish(call, "对方已挂断");
            return;
        }
        if ("accept".equals(action) && call.callee == null && call.receivers.contains(session)) {
            call.callee = session;
            call.receivers.removeIf(other -> {
                if (other == session) return false;
                end(other, id, "已在其他设备接听");
                return true;
            });
            send.accept(call.caller, frame(id, "accept"));
            return;
        }
        if (call.callee == null) return;
        var out = frame(id, action);
        if ("ice".equals(action)) {
            if (!(msg.get("candidate") instanceof Map<?, ?> ice) || !(ice.get("candidate") instanceof String)) return;
            out.put("candidate", ice);
        } else if ("offer".equals(action) && session == call.caller && !call.offered
                && msg.get("sdp") instanceof String sdp) {
            call.offered = true;
            out.put("sdp", sdp);
        } else if ("answer".equals(action) && session == call.callee && call.offered && !call.answered
                && msg.get("sdp") instanceof String sdp) {
            call.answered = true;
            out.put("sdp", sdp);
        } else return;
        send.accept(session == call.caller ? call.callee : call.caller, out);
    }

    private boolean busy(String pid) {
        return calls.values().stream().anyMatch(c -> pid.equals(ready.get(c.caller))
                || pid.equals(c.peerPid)
                || c.receivers.stream().anyMatch(s -> pid.equals(ready.get(s))));
    }

    private void finish(Call call, String reason) {
        calls.remove(call.id);
        end(call.caller, call.id, reason);
        call.receivers.forEach(s -> end(s, call.id, reason));
    }

    synchronized void disconnect(WebSocketSession s) {
        ready.remove(s);
        platforms.remove(s);
        for (Call c : Set.copyOf(calls.values())) {
            boolean removed = c.receivers.remove(s);
            if (c.caller == s || c.callee == s) {
                finish(c, "通话连接已断开");
            } else if (removed && c.receivers.isEmpty() && !c.woken) {
                finish(c, "通话连接已断开");
            }
        }
    }

    synchronized void expire(long now) {
        for (Call c : Set.copyOf(calls.values())) {
            if (!c.answered && now - c.created > 60000) finish(c, "通话超时");
        }
    }
}
