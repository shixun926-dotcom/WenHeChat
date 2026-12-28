package cn.wenheblue.blog.ws;

import cn.wenheblue.blog.chat.ChatService;
import org.junit.jupiter.api.Test;
import org.springframework.web.socket.WebSocketSession;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.mockito.Mockito.*;

class ChatCallsTest {
    private final ChatService chat = mock(ChatService.class);
    private final List<String> delivered = new ArrayList<>();
    private final ChatCalls calls = new ChatCalls(chat, (session, frame) ->
            delivered.add(session.getId() + ":" + frame.get("action")));
    private final String id = "call-123456789";
    private final Map<String, Object> invite = Map.of("callId",id,"action","invite","conversationId",4);

    private WebSocketSession ready(String pid, String device) {
        var session = mock(WebSocketSession.class);
        when(session.getId()).thenReturn(device);
        when(session.isOpen()).thenReturn(true);
        calls.handle(session,pid,pid,Map.of("action","ready"));
        return session;
    }

    @Test void firstAcceptanceWinsAndOnlyParticipantsCanSignal() {
        when(chat.callPeer("a",4)).thenReturn("b");
        var a = ready("a","pc");
        var b = ready("b","phone");
        var tablet = ready("b","tablet");
        var c = ready("c","third");
        calls.handle(a,"a","A",invite);
        assertThat(delivered).containsExactlyInAnyOrder("phone:invite","tablet:invite");
        delivered.clear();
        var accept = Map.<String,Object>of("callId",id,"action","accept");
        calls.handle(c,"c","C",accept);
        calls.handle(b,"b","B",accept);
        calls.handle(tablet,"b","B",accept);
        calls.handle(c,"c","C",Map.of("callId",id,"action","end"));
        calls.handle(a,"a","A",Map.of("callId",id,"action","offer","sdp","test"));
        calls.handle(b,"b","B",Map.of("callId",id,"action","answer","sdp","test"));
        calls.handle(a,"a","A",Map.of("callId",id,"action","ice","candidate",Map.of("candidate","test")));
        calls.disconnect(b);
        assertThat(delivered).containsExactly("tablet:end","pc:accept","phone:offer","pc:answer","phone:ice","pc:end");
    }

    @Test void offlineAndTimeoutReleaseBusyState() {
        when(chat.callPeer("a",4)).thenReturn("b");
        var a = ready("a","pc");
        calls.handle(a,"a","A",invite);
        ready("b","phone");
        calls.handle(a,"a","A",invite);
        calls.expire(System.currentTimeMillis()+61000);
        calls.handle(a,"a","A",invite);
        assertThat(delivered).containsExactly("pc:end","phone:invite","pc:end","phone:end","phone:invite");
    }

    @Test void offlineIosWakeupReplaysInviteMarksBusyAndSupportsSync() {
        when(chat.callPeer("a", 4)).thenReturn("b");
        when(chat.callPeer("c", 5)).thenReturn("b");
        List<String> woken = new ArrayList<>();
        List<String> events = new ArrayList<>();
        ChatCalls pushCalls = new ChatCalls(chat,
                (session, frame) -> events.add(session.getId() + ":" + frame.get("action")),
                (peer, callId, convId, name, video) -> {
                    woken.add(peer + ":" + callId + ":" + video);
                    return "b".equals(peer);
                });

        var a = mock(WebSocketSession.class);
        when(a.getId()).thenReturn("pc-a");
        when(a.isOpen()).thenReturn(true);
        pushCalls.handle(a, "a", "Alice", Map.of("action", "ready", "platform", "windows"));

        var c = mock(WebSocketSession.class);
        when(c.getId()).thenReturn("pc-c");
        when(c.isOpen()).thenReturn(true);
        pushCalls.handle(c, "c", "Carol", Map.of("action", "ready", "platform", "windows"));

        pushCalls.handle(a, "a", "Alice", Map.of("callId", id, "action", "invite", "conversationId", 4, "video", true));
        assertThat(woken).containsExactly("b:" + id + ":true");
        assertThat(events).isEmpty();

        // 唤醒振铃期间，另一主叫呼叫同一用户应提示忙线
        pushCalls.handle(c, "c", "Carol", Map.of("callId", "call-987654321", "action", "invite", "conversationId", 5));
        assertThat(events).containsExactly("pc-c:end");
        events.clear();

        // 被叫 iPhone 被 VoIP 唤醒并上线，立即补收 invite，且接听后正常透传信令
        var bIos = mock(WebSocketSession.class);
        when(bIos.getId()).thenReturn("ios-b");
        when(bIos.isOpen()).thenReturn(true);
        pushCalls.handle(bIos, "b", "Bob", Map.of("action", "ready", "platform", "ios"));
        assertThat(events).containsExactly("ios-b:invite");
        events.clear();

        pushCalls.handle(bIos, "b", "Bob", Map.of("callId", id, "action", "accept"));
        pushCalls.handle(a, "a", "Alice", Map.of("callId", id, "action", "end"));
        pushCalls.handle(bIos, "b", "Bob", Map.of("callId", id, "action", "sync"));
        assertThat(events).containsExactly("pc-a:accept", "pc-a:end", "ios-b:end", "ios-b:end");
    }

    @Test void onlineIosSkipsDuplicateVoipWakeupAndUnansweredWokenCallSurvivesOtherDeviceDrop() {
        when(chat.callPeer("a", 4)).thenReturn("b");
        List<String> woken = new ArrayList<>();
        List<String> events = new ArrayList<>();
        ChatCalls pushCalls = new ChatCalls(chat,
                (session, frame) -> events.add(session.getId() + ":" + frame.get("action")),
                (peer, callId, convId, name, video) -> {
                    woken.add(peer);
                    return true;
                });

        var a = mock(WebSocketSession.class);
        when(a.getId()).thenReturn("pc-a");
        when(a.isOpen()).thenReturn(true);
        pushCalls.handle(a, "a", "Alice", Map.of("action", "ready", "platform", "windows"));

        var bPc = mock(WebSocketSession.class);
        when(bPc.getId()).thenReturn("pc-b");
        when(bPc.isOpen()).thenReturn(true);
        pushCalls.handle(bPc, "b", "Bob", Map.of("action", "ready", "platform", "windows"));

        // 被叫 PC 在线但无 iOS 会话：既投递 PC，也唤醒 iOS；PC 断开时保持待接状态等待 iPhone
        pushCalls.handle(a, "a", "Alice", Map.of("callId", id, "action", "invite", "conversationId", 4));
        assertThat(woken).containsExactly("b");
        assertThat(events).containsExactly("pc-b:invite");
        woken.clear();
        events.clear();

        pushCalls.disconnect(bPc);
        assertThat(events).isEmpty();
        pushCalls.expire(System.currentTimeMillis() + 61000);
        assertThat(events).containsExactly("pc-a:end");
        events.clear();

        // 被叫 iOS 在线：仅走 WebSocket 直投，不再发送 VoIP 推送
        var bIos = mock(WebSocketSession.class);
        when(bIos.getId()).thenReturn("ios-b");
        when(bIos.isOpen()).thenReturn(true);
        pushCalls.handle(bIos, "b", "Bob", Map.of("action", "ready", "platform", "ios"));
        pushCalls.handle(a, "a", "Alice", Map.of("callId", "call-ios-online-1", "action", "invite", "conversationId", 4));
        assertThat(woken).isEmpty();
        assertThat(events).containsExactly("ios-b:invite");
    }
}
