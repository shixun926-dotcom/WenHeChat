package cn.wenheblue.blog;

import cn.wenheblue.blog.chat.ChatPushService;
import cn.wenheblue.blog.chat.ChatService;
import cn.wenheblue.blog.chat.domain.ChatMessage;
import cn.wenheblue.blog.chat.domain.ChatMessageMapper;
import cn.wenheblue.blog.chat.dto.ChatViews;
import cn.wenheblue.blog.common.BizException;
import cn.wenheblue.blog.common.UnauthorizedException;
import cn.wenheblue.blog.config.BlogProperties;
import cn.wenheblue.blog.domain.GameUser;
import cn.wenheblue.blog.domain.GameUserMapper;
import cn.wenheblue.blog.domain.SiteSession;
import cn.wenheblue.blog.domain.SiteSessionMapper;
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
    @Autowired SiteSessionMapper sessions;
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

    @Test void adminOrgGroupsOrderingAndUserDeactivation() {
        // 1. 非法管理员令牌全部拒绝
        assertThatThrownBy(() -> chat.listOrgGroups("bad")).isInstanceOf(BizException.class);
        assertThatThrownBy(() -> chat.createOrgGroup("bad", "管理层")).isInstanceOf(BizException.class);
        assertThatThrownBy(() -> chat.listAdminUsers("bad", null)).isInstanceOf(BizException.class);
        assertThatThrownBy(() -> chat.deactivateUser("bad", other.pid())).isInstanceOf(BizException.class);

        // 2. 创建、重名拦截、重命名、顺序重排（扁平有序）
        var gExec = chat.createOrgGroup("test-admin", "管理层");
        var gDev = chat.createOrgGroup("test-admin", "研发部");
        var gOps = chat.createOrgGroup("test-admin", "市场部");
        assertThatThrownBy(() -> chat.createOrgGroup("test-admin", " 研发部 ")).isInstanceOf(BizException.class);

        var renamed = chat.renameOrgGroup("test-admin", gOps.id(), "运营部");
        assertThat(renamed.name()).isEqualTo("运营部");

        // 重排顺序：运营部 -> 管理层 -> 研发部
        var reordered = chat.reorderOrgGroups("test-admin", List.of(gOps.id(), gExec.id(), gDev.id()));
        assertThat(reordered).extracting(ChatViews.OrgGroupView::name)
                .containsSubsequence("运营部", "管理层", "研发部");

        // 一键按拼音首字母排序：管理层 (G) -> 研发部 (Y) -> 运营部 (Y-un)
        var alpha = chat.sortOrgGroupsByInitial("test-admin");
        assertThat(alpha).extracting(ChatViews.OrgGroupView::name)
                .containsSubsequence("管理层", "研发部", "运营部");
        // 再切回测试序验证联系人按 sortOrder 排序
        chat.reorderOrgGroups("test-admin", List.of(gOps.id(), gExec.id(), gDev.id()));

        // 3. 分配员工分组，通讯录严格按管理员分组顺序排序并支持按分组名搜索
        chat.assignUserGroup("test-admin", b.pid(), gDev.id());
        chat.assignUserGroup("test-admin", other.pid(), gOps.id());
        assertThat(chat.getProfile(a, b.pid()).groupName()).isEqualTo("研发部");
        assertThat(chat.getProfile(b, null).groupId()).isEqualTo(gDev.id());

        var contacts = chat.listContacts(a, null);
        int idxOther = -1, idxBob = -1;
        for (int i = 0; i < contacts.size(); i++) {
            if (contacts.get(i).pid().equals(other.pid())) idxOther = i;
            if (contacts.get(i).pid().equals(b.pid())) idxBob = i;
        }
        assertThat(idxOther).isGreaterThanOrEqualTo(0);
        assertThat(idxBob).isGreaterThan(idxOther); // 运营部排在研发部之前
        assertThat(chat.listContacts(a, "研发部")).extracting(ChatViews.WhitelistView::pid).contains(b.pid());

        // 4. 删除分组仅把成员移回未分组，不删除员工
        chat.deleteOrgGroup("test-admin", gDev.id());
        assertThat(chat.getProfile(a, b.pid()).groupId()).isNull();
        assertThat(chat.getProfile(a, b.pid()).groupName()).isNull();

        // 5. 管理员注销用户：立即失效登录态、移除白名单与通讯录，但保留既有消息历史
        chat.sendMessage(other, new ChatViews.SendMessageRequest(
                chat.createConversation(a, new ChatViews.CreateConversationRequest("single", null, List.of(other.pid()))).id(),
                "text", "离职交接说明", null, "handover-1"));

        SiteSession sess = new SiteSession();
        sess.setToken("tok-deactivate-" + UUID.randomUUID().toString().replace("-", ""));
        sess.setUserPid(other.pid());
        sess.setCreatedAt(LocalDateTime.now());
        sess.setExpiresAt(LocalDateTime.now().plusDays(1));
        sessions.insert(sess);
        assertThat(auth.requireUser(sess.getToken()).pid()).isEqualTo(other.pid());

        chat.deactivateUser("test-admin", other.pid());

        assertThatThrownBy(() -> auth.requireUser(sess.getToken())).isInstanceOf(UnauthorizedException.class);
        assertThat(auth.userByPid(other.pid())).isNull();
        assertThat(chat.isWhitelisted(other.pid())).isFalse();
        assertThat(chat.listContacts(a, null)).extracting(ChatViews.WhitelistView::pid).doesNotContain(other.pid());
        assertThat(chat.listAdminUsers("test-admin", null)).extracting(ChatViews.AdminUserView::pid).doesNotContain(other.pid());
        assertThatThrownBy(() -> chat.getProfile(a, other.pid())).isInstanceOf(BizException.class);
    }

    @Test void customStickersAndGroupManagementFeatures() {
        // 1. 自定义表情包收藏、去重、发 sticker 消息与删除
        String managedUrl = "https://wenheblue.cn/oss-img/chat/2026/12/cat-helmet.png";
        assertThatThrownBy(() -> chat.saveStickerFromUrl(a, "https://evil.example/x.png", "bad"))
                .isInstanceOf(BizException.class);
        var s1 = chat.saveStickerFromUrl(a, managedUrl, "外卖猫");
        var sDup = chat.saveStickerFromUrl(a, managedUrl, "重复收藏");
        assertThat(sDup.id()).isEqualTo(s1.id());
        assertThat(chat.listStickers(a)).hasSize(1);
        assertThat(chat.listStickers(a).getFirst().name()).isEqualTo("外卖猫");

        var stickerMsg = chat.sendMessage(a, new ChatViews.SendMessageRequest(room, "sticker", "", managedUrl, "stk-1"));
        assertThat(stickerMsg.kind()).isEqualTo("sticker");
        assertThat(stickerMsg.imageUrl()).isEqualTo(managedUrl);
        assertThat(chat.listConversations(b).stream().filter(c -> c.id().equals(room)).findFirst().orElseThrow().lastMessage())
                .isEqualTo("[动画表情]");

        assertThatThrownBy(() -> chat.deleteSticker(b, s1.id())).isInstanceOf(BizException.class);
        chat.deleteSticker(a, s1.id());
        assertThat(chat.listStickers(a)).isEmpty();

        // 2. 群聊完整能力：改名、群公告、进群确认、成员增删、个人偏好、置顶排序、清空聊天记录、退群与群主移交
        var fourth = user("Dave");
        var group = chat.createConversation(a,
                new ChatViews.CreateConversationRequest("group", "初始群", List.of(b.pid())));
        long gid = group.id();
        assertThat(group.ownerPid()).isEqualTo(a.pid());
        assertThat(group.myRole()).isEqualTo("owner");
        assertThat(group.showMemberNicknames()).isTrue();

        var updated = chat.updateGroup(a, gid, new ChatViews.UpdateGroupRequest("研发讨论群", "明天下午两点同步进度", true));
        assertThat(updated.name()).isEqualTo("研发讨论群");
        assertThat(updated.announcement()).isEqualTo("明天下午两点同步进度");
        assertThat(updated.inviteConfirm()).isTrue();

        // 普通成员不可修改进群确认，且开启进群确认后普通成员不可直接加人
        assertThatThrownBy(() -> chat.updateGroup(b, gid, new ChatViews.UpdateGroupRequest(null, null, false)))
                .isInstanceOf(BizException.class);
        assertThatThrownBy(() -> chat.addGroupMembers(b, gid, List.of(other.pid())))
                .isInstanceOf(BizException.class);

        // 群主添加成员成功；普通成员不可移出他人，群主可以移出
        var afterAdd = chat.addGroupMembers(a, gid, List.of(other.pid(), fourth.pid()));
        assertThat(afterAdd.members()).hasSize(4);
        assertThatThrownBy(() -> chat.removeGroupMember(b, gid, fourth.pid())).isInstanceOf(BizException.class);
        var afterKick = chat.removeGroupMember(a, gid, fourth.pid());
        assertThat(afterKick.members()).hasSize(3);
        assertThat(chat.listConversations(fourth)).extracting(ChatViews.ConversationView::id).doesNotContain(gid);

        // 个人偏好：群内昵称、备注、免打扰、置顶、保存通讯录、关闭显示群成员昵称
        var prefs = chat.updateMemberPreferences(b, gid,
                new ChatViews.UpdateMemberPrefsRequest("后端小王", "核心项目群", true, true, true, false));
        assertThat(prefs.myNicknameInGroup()).isEqualTo("后端小王");
        assertThat(prefs.remark()).isEqualTo("核心项目群");
        assertThat(prefs.displayName()).isEqualTo("核心项目群"); // 备注仅自己可见
        assertThat(prefs.muted()).isTrue();
        assertThat(prefs.pinned()).isTrue();
        assertThat(prefs.savedToContacts()).isTrue();
        assertThat(prefs.showMemberNicknames()).isFalse();
        // 置顶会话排在会话列表最前
        assertThat(chat.listConversations(b).getFirst().id()).isEqualTo(gid);
        // 群内发消息时自动显示本群昵称
        var bMsg = chat.sendMessage(b, new ChatViews.SendMessageRequest(gid, "text", "收到公告", null, "g-nick-1"));
        assertThat(bMsg.senderName()).isEqualTo("后端小王");

        // 清空聊天记录仅隐藏自己之前的消息，不影响其他成员
        chat.clearConversationHistory(b, gid);
        assertThat(chat.listMessages(b, gid, null, 50).messages()).isEmpty();
        assertThat(chat.listMessages(a, gid, null, 50).messages()).isNotEmpty();

        // 群主退出群聊后自动移交群主给下一位成员
        chat.leaveGroup(a, gid);
        assertThat(chat.listConversations(a)).extracting(ChatViews.ConversationView::id).doesNotContain(gid);
        var detailForB = chat.getConversation(b, gid);
        assertThat(detailForB.ownerPid()).isEqualTo(b.pid());
        assertThat(detailForB.myRole()).isEqualTo("owner");
    }
}
