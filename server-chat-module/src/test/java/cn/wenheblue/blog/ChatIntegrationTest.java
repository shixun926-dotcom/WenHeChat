package cn.wenheblue.blog;

import cn.wenheblue.blog.chat.ChatPushService;
import cn.wenheblue.blog.chat.ChatService;
import cn.wenheblue.blog.chat.domain.ChatMessage;
import cn.wenheblue.blog.chat.domain.ChatMessageMapper;
import cn.wenheblue.blog.chat.dto.ChatViews;
import cn.wenheblue.blog.common.BizException;
import cn.wenheblue.blog.config.BlogProperties;
import cn.wenheblue.blog.domain.GameUser;
import cn.wenheblue.blog.domain.GameUserMapper;
import cn.wenheblue.blog.service.SiteAuthService;
import com.baomidou.mybatisplus.core.conditions.update.LambdaUpdateWrapper;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.mock.web.MockMultipartFile;

import java.nio.file.Files;
import java.nio.file.Path;
import java.time.LocalDateTime;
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
    @Autowired ChatMessageMapper messageMapper;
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

    @Test void recallQuoteReplyAndDetailedReadReceipts() throws Exception {
        // 1. 引用回复与跨会话防护
        var origin = chat.sendMessage(a, new ChatViews.SendMessageRequest(room, "text", "明天上午十点开会", null, "q-1"));
        var reply = chat.sendMessage(b, new ChatViews.SendMessageRequest(room, "text", "收到，准时参加", null, "q-2", origin.id()));
        assertThat(reply.replyToId()).isEqualTo(origin.id());
        assertThat(reply.replyTo()).isNotNull();
        assertThat(reply.replyTo().senderName()).isEqualTo("Alice");
        assertThat(reply.replyTo().content()).isEqualTo("明天上午十点开会");
        assertThat(reply.replyTo().recalled()).isFalse();

        long otherRoom = chat.createConversation(a,
                new ChatViews.CreateConversationRequest("single", null, List.of(other.pid()))).id();
        assertThatThrownBy(() -> chat.sendMessage(a,
                new ChatViews.SendMessageRequest(otherRoom, "text", "跨会话引用", null, "q-bad", origin.id())))
                .isInstanceOf(BizException.class);

        // 2. 已读回执细化：单聊成员与 MessagePage.readCursors 同步暴露游标
        chat.markRead(b, room, reply.id());
        var pageForA = chat.listMessages(a, room, null, 50);
        assertThat(pageForA.readCursors().get(b.pid())).isEqualTo(reply.id());
        var convForA = chat.listConversations(a).stream().filter(c -> c.id().equals(room)).findFirst().orElseThrow();
        var bobMember = convForA.members().stream().filter(m -> m.pid().equals(b.pid())).findFirst().orElseThrow();
        assertThat(bobMember.lastReadMessageId()).isEqualTo(reply.id());

        // 3. 撤回消息：仅本人 2 分钟内可撤回；撤回后清空内容、引用处显示已撤回、附件被删、未读不计入
        assertThatThrownBy(() -> chat.recallMessage(b, origin.id())).isInstanceOf(BizException.class);
        var recalled = chat.recallMessage(a, origin.id());
        assertThat(recalled.recalled()).isTrue();
        assertThat(recalled.content()).isEmpty();
        assertThat(chat.recallMessage(a, origin.id()).recalled()).isTrue(); // 幂等

        var afterRecallPage = chat.listMessages(b, room, null, 50);
        var replyReloaded = afterRecallPage.messages().stream()
                .filter(m -> m.id().equals(reply.id())).findFirst().orElseThrow();
        assertThat(replyReloaded.replyTo()).isNotNull();
        assertThat(replyReloaded.replyTo().recalled()).isTrue();
        assertThat(replyReloaded.replyTo().content()).isEmpty();

        // 附件撤回后文件删除不可再下载，且不计入未读
        var fileMsg = chat.sendFile(a, room, "f-rec",
                new MockMultipartFile("file", "secret.txt", "text/plain", "hi".getBytes()), reply.id());
        assertThat(fileMsg.replyToId()).isEqualTo(reply.id());
        assertThat(chat.listConversations(b).stream().filter(c -> c.id().equals(room)).findFirst().orElseThrow().unread())
                .isEqualTo(1);
        chat.recallMessage(a, fileMsg.id());
        assertThat(chat.listConversations(b).stream().filter(c -> c.id().equals(room)).findFirst().orElseThrow().unread())
                .isZero();
        assertThatThrownBy(() -> chat.download(b, fileMsg.id())).isInstanceOf(BizException.class);
        assertThat(chat.listConversations(b).stream().filter(c -> c.id().equals(room)).findFirst().orElseThrow().lastMessage())
                .contains("撤回了一条消息");

        // 超过 2 分钟禁止撤回
        var expired = chat.sendMessage(a, new ChatViews.SendMessageRequest(room, "text", "旧消息", null, "q-old"));
        messageMapper.update(null, new LambdaUpdateWrapper<ChatMessage>()
                .eq(ChatMessage::getId, expired.id())
                .set(ChatMessage::getCreatedAt, LocalDateTime.now().minusMinutes(3)));
        assertThatThrownBy(() -> chat.recallMessage(a, expired.id())).isInstanceOf(BizException.class);
    }
}
