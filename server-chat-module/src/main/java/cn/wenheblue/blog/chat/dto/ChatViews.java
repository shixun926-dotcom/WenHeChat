package cn.wenheblue.blog.chat.dto;

import cn.wenheblue.blog.image.ImageViews;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Size;

import java.time.LocalDateTime;
import java.util.List;
import java.util.Map;

/** 内部聊天接口的入参与出参，全部放在这里避免散落多个 DTO 文件。 */
public final class ChatViews {

    private ChatViews() { }

    public record ProfileRequest(
            @Size(max = 20, message = "昵称不能超过 20 字") String nickname,
            @Size(max = 120, message = "个性签名不能超过 120 字") String bio,
            @Size(max = 16, message = "性别值无效") String gender,
            @Size(max = 40, message = "地区不能超过 40 字") String region) {
        public ProfileRequest(String nickname) {
            this(nickname, null, null, null);
        }
    }

    public record UserProfileView(
            String pid,
            String name,
            String avatarUrl,
            String bio,
            String gender,
            String region,
            LocalDateTime createdAt,
            LocalDateTime lastSeenAt,
            String chatId,
            String accountHint,
            boolean self,
            Long groupId,
            String groupName) {
        public UserProfileView(String pid, String name, String avatarUrl, String bio, String gender,
                               String region, LocalDateTime createdAt, LocalDateTime lastSeenAt,
                               String chatId, String accountHint, boolean self) {
            this(pid, name, avatarUrl, bio, gender, region, createdAt, lastSeenAt, chatId, accountHint, self, null, null);
        }
    }

    public record Ticket(String ticket, int expiresInSeconds) { }

    public record MemberView(
            String pid,
            String name,
            String avatarUrl,
            String role,
            long lastReadMessageId,
            String groupNickname) {
        public MemberView(String pid, String name, String avatarUrl, String role, long lastReadMessageId) {
            this(pid, name, avatarUrl, role, lastReadMessageId, null);
        }
        public MemberView(String pid, String name, String avatarUrl, String role) {
            this(pid, name, avatarUrl, role, 0L, null);
        }
    }

    public record ConversationView(
            Long id,
            String type,
            String name,
            String displayName,
            String avatarUrl,
            String lastMessage,
            LocalDateTime lastMessageAt,
            long unread,
            List<MemberView> members,
            String ownerPid,
            String announcement,
            LocalDateTime announcementAt,
            String announcementBy,
            boolean inviteConfirm,
            String myRole,
            String myNicknameInGroup,
            String remark,
            boolean muted,
            boolean pinned,
            boolean savedToContacts,
            boolean showMemberNicknames) {
        public ConversationView(Long id, String type, String name, String displayName, String avatarUrl,
                                String lastMessage, LocalDateTime lastMessageAt, long unread,
                                List<MemberView> members) {
            this(id, type, name, displayName, avatarUrl, lastMessage, lastMessageAt, unread, members,
                    null, null, null, null, false, "member", null, null, false, false, false, true);
        }
    }

    public record StickerView(
            Long id,
            String name,
            String imageUrl,
            LocalDateTime createdAt) { }

    public record SaveStickerUrlRequest(
            @NotBlank(message = "图片地址不能为空")
            @Size(max = 512, message = "图片地址过长") String imageUrl,
            @Size(max = 60, message = "表情名称不能超过 60 字") String name) { }

    public record UpdateGroupRequest(
            @Size(max = 80, message = "群名称不能超过 80 字") String name,
            @Size(max = 500, message = "群公告不能超过 500 字") String announcement,
            Boolean inviteConfirm) { }

    public record UpdateMemberPrefsRequest(
            @Size(max = 32, message = "群内昵称不能超过 32 字") String nicknameInGroup,
            @Size(max = 60, message = "备注不能超过 60 字") String remark,
            Boolean muted,
            Boolean pinned,
            Boolean savedToContacts,
            Boolean showMemberNicknames) { }

    public record AddGroupMembersRequest(
            @Size(max = 50, message = "单次添加成员数量超出上限") List<String> memberPids) { }

    public record ReplyPreview(
            Long id,
            String senderPid,
            String senderName,
            String kind,
            String content,
            boolean recalled) { }

    public record MessageView(
            Long id,
            Long conversationId,
            String senderPid,
            String senderName,
            String senderAvatar,
            String kind,
            String content,
            String imageUrl,
            String clientMsgId,
            LocalDateTime createdAt,
            Long replyToId,
            ReplyPreview replyTo,
            boolean recalled,
            LocalDateTime recalledAt,
            ImageViews.ImageAssetSummary imageAsset) {
        public MessageView(Long id, Long conversationId, String senderPid, String senderName,
                           String senderAvatar, String kind, String content, String imageUrl,
                           String clientMsgId, LocalDateTime createdAt, Long replyToId,
                           ReplyPreview replyTo, boolean recalled, LocalDateTime recalledAt) {
            this(id, conversationId, senderPid, senderName, senderAvatar, kind, content, imageUrl,
                    clientMsgId, createdAt, replyToId, replyTo, recalled, recalledAt, null);
        }
    }

    public record MessagePage(
            List<MessageView> messages,
            boolean hasMore,
            Map<String, Long> readCursors) {
        public MessagePage(List<MessageView> messages, boolean hasMore) {
            this(messages, hasMore, Map.of());
        }
    }

    public record WhitelistView(
            String pid,
            String name,
            String avatarUrl,
            String bio,
            String gender,
            String region,
            LocalDateTime createdAt,
            LocalDateTime lastSeenAt,
            Long groupId,
            String groupName,
            int groupOrder) {
        public WhitelistView(String pid, String name, String avatarUrl, String bio, String gender,
                             String region, LocalDateTime createdAt, LocalDateTime lastSeenAt) {
            this(pid, name, avatarUrl, bio, gender, region, createdAt, lastSeenAt, null, null, Integer.MAX_VALUE);
        }
        public WhitelistView(String pid, String name, LocalDateTime createdAt) {
            this(pid, name, null, null, null, null, createdAt, null, null, null, Integer.MAX_VALUE);
        }
    }

    public record OrgGroupView(
            Long id,
            String name,
            int sortOrder,
            long memberCount) { }

    public record OrgGroupRequest(
            @NotBlank(message = "分组名称不能为空")
            @Size(max = 40, message = "分组名称不能超过 40 字") String name) { }

    public record ReorderOrgGroupsRequest(List<Long> groupIds) { }

    public record AssignUserGroupRequest(Long groupId) { }

    public record AdminUserView(
            String pid,
            String name,
            String avatarUrl,
            String chatId,
            String accountHint,
            Long groupId,
            String groupName,
            int groupOrder,
            boolean whitelisted,
            LocalDateTime createdAt,
            LocalDateTime lastSeenAt) { }

    public record CreateConversationRequest(
            @NotBlank(message = "会话类型不能为空") String type,
            @Size(max = 80, message = "群名称不能超过 80 字") String name,
            @Size(max = 50, message = "成员数量超出上限") List<String> memberPids) { }

    public record SendMessageRequest(
            Long conversationId,
            @NotBlank(message = "消息类型不能为空") String kind,
            @Size(max = 2000, message = "消息内容过长") String content,
            @Size(max = 512, message = "图片地址过长") String imageUrl,
            @NotBlank(message = "缺少客户端消息 ID") @Size(max = 64) String clientMsgId,
            Long replyToId,
            @Size(max = 36, message = "图片资源 ID 过长") String imageAssetId) {
        public SendMessageRequest(Long conversationId, String kind, String content,
                                  String imageUrl, String clientMsgId) {
            this(conversationId, kind, content, imageUrl, clientMsgId, null, null);
        }
        public SendMessageRequest(Long conversationId, String kind, String content,
                                  String imageUrl, String clientMsgId, Long replyToId) {
            this(conversationId, kind, content, imageUrl, clientMsgId, replyToId, null);
        }
    }

    public record MarkReadRequest(Long conversationId, Long messageId) { }

    public record WhitelistRequest(@NotBlank(message = "账号不能为空") String account) { }

    public record PushDeviceRequest(
            @NotBlank(message = "缺少平台标识") String platform,
            @NotBlank(message = "缺少令牌类型") String tokenKind,
            @NotBlank(message = "缺少设备令牌") @Size(min = 32, max = 256, message = "设备令牌长度无效") String deviceToken,
            String environment) { }

    public record ReleaseInfo(
            String platform,
            String latestVersion,
            int latestBuild,
            boolean force,
            String releaseNotes,
            String downloadUrl,
            String mirrorUrl,
            String sha256,
            long sizeBytes,
            String publishedAt) { }

    public record UpdateCheck(
            boolean hasUpdate,
            String platform,
            String latestVersion,
            int latestBuild,
            boolean force,
            String releaseNotes,
            String downloadUrl,
            String mirrorUrl,
            String sha256,
            long sizeBytes,
            String publishedAt) { }

    public record PublishReleaseRequest(
            @NotBlank(message = "缺少平台标识") String platform,
            @NotBlank(message = "缺少版本号") String latestVersion,
            int latestBuild,
            boolean force,
            @Size(max = 4000, message = "更新说明过长") String releaseNotes,
            @NotBlank(message = "缺少下载地址") String downloadUrl,
            String mirrorUrl,
            String sha256,
            long sizeBytes) { }
}
