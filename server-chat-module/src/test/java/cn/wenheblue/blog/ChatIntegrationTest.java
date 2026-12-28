package cn.wenheblue.blog;

import cn.wenheblue.blog.chat.ChatPushService;
import cn.wenheblue.blog.chat.ChatService;
import cn.wenheblue.blog.chat.dto.ChatViews;
import cn.wenheblue.blog.common.BizException;
import cn.wenheblue.blog.config.BlogProperties;
import cn.wenheblue.blog.domain.GameUser;
import cn.wenheblue.blog.domain.GameUserMapper;
import cn.wenheblue.blog.service.SiteAuthService;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.mock.web.MockMultipartFile;

import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.UUID;

import static org.assertj.core.api.Assertions.*;

@SpringBootTest(properties = {
        "spring.datasource.url=jdbc:h2:mem:chat-integration;MODE=MySQL;DATABASE_TO_LOWER=TRUE;DB_CLOSE_DELAY=-1",
        "blog.chat.require-whitelist=true", "blog.chat.admin-token=test-admin", "blog.redis.enabled=false"
})
class ChatIntegrationTest {
    @Autowired ChatService chat;
    @Autowired ChatPushService push;
    @Autowired BlogProperties properties;
    @Autowired GameUserMapper users;
    @Autowired SiteAuthService auth;
    @TempDir Path directory;
    private SiteAuthService.AuthUser a, b, other;
    private long room;

    private SiteAuthService.AuthUser user(String tag) {
        GameUser row = new GameUser();
        row.setPid(UUID.randomUUID().toString());
        row.setUsername(tag.toLowerCase(java.util.Locale.ROOT) + row.getPid().substring(0, 8) + "@example.com");
        row.setName(tag);
        row.setPasswordHash("unused");
        row.setIsGuest(0);
        users.insert(row);
        chat.addWhitelist("test-admin", row.getUsername());
        return auth.userByPid(row.getPid());
    }

    @BeforeEach void setup() {
        properties.getChat().setFileDir(directory.toString());
        a = user("Alice");
        b = user("Bob");
        other = user("Colleague");
        room = chat.createConversation(a,
                new ChatViews.CreateConversationRequest("single", null, List.of(b.pid()))).id();
    }

    @Test void historyAndReadCursors() {
        String longText = "甲".repeat(198) + "🚀" + "乙".repeat(300);
        var first = chat.sendMessage(a, new ChatViews.SendMessageRequest(room, "text", longText, null, "one"));
        chat.sendMessage(a, new ChatViews.SendMessageRequest(room, "text", "二", null, "two"));
        assertThat(chat.listConversations(a).getFirst().unread()).isZero();
        assertThat(chat.listConversations(b).getFirst().unread()).isEqualTo(2);
        var last = chat.listMessages(b, room, null, 1);
        assertThat(last.hasMore()).isTrue();
        long id = last.messages().getFirst().id();
        assertThat(chat.listMessages(b, room, id, 5).messages().getFirst().content()).isEqualTo(longText);
        chat.markRead(b, room, id);
        chat.markRead(b, room, first.id());
        assertThat(chat.listConversations(b).getFirst().unread()).isZero();
        assertThatThrownBy(() -> chat.listMessages(other, room, null, 50)).isInstanceOf(BizException.class);
    }

    @Test void attachmentIsPrivateAndRepeatedUploadIsIdempotent() throws Exception {
        byte[] bytes = new byte[]{0,4,5,6};
        var file = new MockMultipartFile("file","../目录/说明.pdf","application/pdf",bytes);
        var saved = chat.sendFile(a,room,"file1",file);
        assertThat(chat.sendFile(a,room,"file1",file).id()).isEqualTo(saved.id());
        assertThat(saved.content()).isEqualTo("说明.pdf");
        var download = chat.download(b,saved.id());
        assertThat(download.path().getParent()).isEqualTo(directory);
        assertThat(Files.readAllBytes(download.path())).isEqualTo(bytes);
        assertThatThrownBy(() -> chat.download(other,saved.id())).isInstanceOf(BizException.class);
        assertThatThrownBy(() -> chat.sendFile(other,room,"file2",file)).isInstanceOf(BizException.class);
        assertThatThrownBy(() -> chat.sendFile(a,room,"file2",new MockMultipartFile("file",new byte[0])))
                .isInstanceOf(BizException.class);
        chat.removeWhitelist("test-admin",b.pid());
        assertThatThrownBy(() -> chat.download(b,saved.id())).isInstanceOf(BizException.class);
    }

    @Test void authorizationAndTickets() {
        assertThat(chat.callPeer(b.pid(),room)).isEqualTo(a.pid());
        assertThatThrownBy(() -> chat.callPeer(other.pid(),room)).isInstanceOf(BizException.class);
        long group = chat.createConversation(a,
                new ChatViews.CreateConversationRequest("group", "会议", List.of(b.pid(),other.pid()))).id();
        assertThatThrownBy(() -> chat.callPeer(a.pid(),group)).isInstanceOf(BizException.class);
        assertThatThrownBy(() -> chat.removeWhitelist("wrong",b.pid())).isInstanceOf(BizException.class);
        var ticket = chat.issueTicket(b);
        assertThat(chat.consumeTicket(ticket.ticket())).isEqualTo(b);
        assertThat(chat.consumeTicket(ticket.ticket())).isNull();
        var unused = chat.issueTicket(b);
        chat.removeWhitelist("test-admin",b.pid());
        assertThat(chat.listContacts(a, b.username())).isEmpty();
        assertThat(chat.consumeTicket(unused.ticket())).isNull();
        assertThatThrownBy(() -> chat.callPeer(a.pid(),room)).isInstanceOf(BizException.class);
        chat.updateNickname(a,"产品部");
        assertThat(auth.userByPid(a.pid()).nickname()).isEqualTo("产品部");
    }

    @Test void pushDeviceRegistrationReassignmentAndUnreadCount() {
        String token = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
        push.registerDevice(a, new ChatViews.PushDeviceRequest("ios", "apns", token.toUpperCase(), "sandbox"));
        push.registerDevice(a, new ChatViews.PushDeviceRequest("ios", "voip", token, "production"));
        // 切换账号登录同一台设备时应覆盖归属而非报错
        push.registerDevice(b, new ChatViews.PushDeviceRequest("ios", "voip", token, "sandbox"));

        assertThatThrownBy(() -> push.registerDevice(a,
                new ChatViews.PushDeviceRequest("android", "apns", token, "production")))
                .isInstanceOf(BizException.class);
        assertThatThrownBy(() -> push.registerDevice(a,
                new ChatViews.PushDeviceRequest("ios", "apns", "not-hex-token", "production")))
                .isInstanceOf(BizException.class);

        chat.sendMessage(a, new ChatViews.SendMessageRequest(room, "text", "测试未读角标", null, "badge-1"));
        assertThat(chat.totalUnread(b.pid())).isEqualTo(1);
        assertThat(chat.totalUnread(a.pid())).isZero();

        // 默认未启用 APNs 凭证时返回 false，保持现有离线判定行为
        assertThat(push.notifyIncomingCall(b.pid(), "call-test-0001", room, "Alice", false)).isFalse();

        push.unregisterDevice(b, "voip", token);
        push.unregisterDevice(a, null, null);
    }
}
