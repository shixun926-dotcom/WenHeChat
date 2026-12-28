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
}
