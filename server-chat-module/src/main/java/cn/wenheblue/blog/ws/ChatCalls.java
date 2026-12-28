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

/** 单节点信令。接受来电的终端独占通话，未接听的其他终端不接收媒体协商数据。 */
final class ChatCalls {
    private final Map<WebSocketSession, String> ready = new HashMap<>();
    private final Map<String, Call> calls = new HashMap<>();
    private final ChatService chat;
    private final BiConsumer<WebSocketSession, Map<String, Object>> send;

    ChatCalls(ChatService chat, BiConsumer<WebSocketSession, Map<String, Object>> send) {
        this.chat = chat;
        this.send = send;
    }

    private static final class Call {
        final String id;
        final WebSocketSession caller;
        final Set<WebSocketSession> receivers = new HashSet<>();
        final long created = System.currentTimeMillis();
        WebSocketSession callee;
        boolean offered;
        boolean answered;

        Call(String id, WebSocketSession caller) {
            this.id = id;
            this.caller = caller;
        }
    }

    private Map<String, Object> frame(String id, String action) {
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("type", "call");
        out.put("callId", id);
        out.put("action", action);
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
            return;
        }
        if (!(msg.get("callId") instanceof String id) || !id.matches("[a-zA-Z0-9_-]{12,64}")) return;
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
            Call call = new Call(id, session);
            ready.forEach((target, user) -> {
                if (peer.equals(user) && target.isOpen()) call.receivers.add(target);
            });
            if (call.receivers.isEmpty()) {
                end(session, id, "对方不在线或客户端版本过低");
                return;
            }
            calls.put(id, call);
            var out = frame(id, "invite");
            out.put("name", name);
            out.put("conversationId", conversation.longValue());
            out.put("video", Boolean.TRUE.equals(msg.get("video")));
            call.receivers.forEach(target -> send.accept(target, out));
            return;
        }

        Call call = calls.get(id);
        if (call == null || (call.caller != session && !call.receivers.contains(session))) return;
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
                || c.receivers.stream().anyMatch(s -> pid.equals(ready.get(s))));
    }

    private void finish(Call call, String reason) {
        calls.remove(call.id);
        end(call.caller, call.id, reason);
        call.receivers.forEach(s -> end(s, call.id, reason));
    }

    synchronized void disconnect(WebSocketSession s) {
        ready.remove(s);
        for (Call c : Set.copyOf(calls.values())) {
            if (c.caller == s || (c.receivers.remove(s) && c.receivers.isEmpty())) finish(c, "通话连接已断开");
        }
    }

    synchronized void expire(long now) {
        for (Call c : Set.copyOf(calls.values())) {
            if (!c.answered && now - c.created > 60000) finish(c, "通话超时");
        }
    }
}
