package cn.wenheblue.blog.controller;

import cn.wenheblue.blog.chat.ChatPushService;
import cn.wenheblue.blog.chat.ChatService;
import cn.wenheblue.blog.chat.ChatUpdateService;
import cn.wenheblue.blog.chat.dto.ChatViews;
import cn.wenheblue.blog.common.ApiResponse;
import cn.wenheblue.blog.service.SiteAuthService;
import jakarta.validation.Valid;
import org.springframework.web.bind.annotation.DeleteMapping;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.PutMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestHeader;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.multipart.MultipartFile;

import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.core.io.FileSystemResource;
import org.springframework.http.CacheControl;
import org.springframework.http.ContentDisposition;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.Map;

/** 内部聊天 REST 接口。所有业务接口都需要站点登录 + 白名单。 */
@RestController
@RequestMapping("/api/chat")
public class ChatController {

    private static final String ADMIN_HEADER = "X-Chat-Admin-Token";

    private final ChatService chat;
    private final ChatPushService push;
    private final ChatUpdateService updates;
    private final SiteAuthService auth;

    public ChatController(ChatService chat, ChatPushService push, ChatUpdateService updates,
                          SiteAuthService auth) {
        this.chat = chat;
        this.push = push;
        this.updates = updates;
        this.auth = auth;
    }

    /** 供 App 启动后判断是否展示聊天入口。 */
    @GetMapping("/access")
    public ApiResponse<Map<String, Boolean>> access(
            @RequestHeader(value = "Authorization", required = false) String authorization) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(Map.of("enabled", chat.isWhitelisted(user.pid()), "restricted", chat.restricted()));
    }

    @GetMapping("/profile")
    public ApiResponse<ChatViews.UserProfileView> myProfile(
            @RequestHeader(value = "Authorization", required = false) String authorization) {
        return ApiResponse.ok(chat.getProfile(auth.requireUser(SiteAuthService.parseToken(authorization)), null));
    }

    @GetMapping("/profile/{pid}")
    public ApiResponse<ChatViews.UserProfileView> userProfile(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @PathVariable String pid) {
        return ApiResponse.ok(chat.getProfile(auth.requireUser(SiteAuthService.parseToken(authorization)), pid));
    }

    @PostMapping("/profile")
    public ApiResponse<ChatViews.UserProfileView> profile(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @Valid @RequestBody ChatViews.ProfileRequest request) {
        return ApiResponse.ok(chat.updateProfile(
                auth.requireUser(SiteAuthService.parseToken(authorization)), request));
    }

    /** 注册/更新 iOS APNs 或 PushKit VoIP 设备令牌。 */
    @PostMapping("/push/devices")
    public ApiResponse<Void> registerPushDevice(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @Valid @RequestBody ChatViews.PushDeviceRequest request) {
        push.registerDevice(auth.requireUser(SiteAuthService.parseToken(authorization)), request);
        return ApiResponse.ok(null);
    }

    /** 登出或关闭通知时注销推送令牌；不传 deviceToken 则移除当前用户全部设备令牌。 */
    @DeleteMapping("/push/devices")
    public ApiResponse<Void> unregisterPushDevice(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @RequestParam(required = false) String tokenKind,
            @RequestParam(required = false) String deviceToken) {
        push.unregisterDevice(auth.requireUser(SiteAuthService.parseToken(authorization)), tokenKind, deviceToken);
        return ApiResponse.ok(null);
    }

    @GetMapping("/rtc")
    public ApiResponse<List<Map<String, String>>> rtc(
            @RequestHeader(value = "Authorization", required = false) String authorization) {
        return ApiResponse.ok(chat.iceServers(auth.requireUser(SiteAuthService.parseToken(authorization)).pid()));
    }

    @PostMapping(value = "/files", consumes = "multipart/form-data")
    public ApiResponse<ChatViews.MessageView> sendFile(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @RequestParam long conversationId, @RequestParam String clientMsgId,
            @RequestParam(required = false) Long replyToId,
            @RequestParam("file") MultipartFile file) {
        return ApiResponse.ok(chat.sendFile(auth.requireUser(SiteAuthService.parseToken(authorization)),
                conversationId, clientMsgId, file, replyToId));
    }

    @GetMapping("/files/{id}")
    public ResponseEntity<FileSystemResource> download(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @PathVariable long id) {
        var file = chat.download(auth.requireUser(SiteAuthService.parseToken(authorization)), id);
        return ResponseEntity.ok().cacheControl(CacheControl.noStore())
                .header("X-Content-Type-Options", "nosniff")
                .header(HttpHeaders.CONTENT_DISPOSITION, ContentDisposition.attachment()
                        .filename(file.name(), StandardCharsets.UTF_8).build().toString())
                .contentType(MediaType.APPLICATION_OCTET_STREAM)
                .body(new FileSystemResource(file.path()));
    }

    /** 搜索可发起会话的联系人（按管理员分组顺序排序）。 */
    @GetMapping("/contacts")
    public ApiResponse<List<ChatViews.WhitelistView>> contacts(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @RequestParam(required = false) String q) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.listContacts(user, q));
    }

    /** 获取管理员配置的通讯录有序分组列表（所有员工只读）。 */
    @GetMapping("/org-groups")
    public ApiResponse<List<ChatViews.OrgGroupView>> orgGroups(
            @RequestHeader(value = "Authorization", required = false) String authorization) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.listOrgGroupsForUser(user));
    }

    /** 换取 WebSocket 一次性票据。 */
    @PostMapping("/ws-ticket")
    public ApiResponse<ChatViews.Ticket> ticket(
            @RequestHeader(value = "Authorization", required = false) String authorization) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.issueTicket(user));
    }

    @GetMapping("/conversations")
    public ApiResponse<List<ChatViews.ConversationView>> conversations(
            @RequestHeader(value = "Authorization", required = false) String authorization) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.listConversations(user));
    }

    @PostMapping("/conversations")
    public ApiResponse<ChatViews.ConversationView> createConversation(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @Valid @RequestBody ChatViews.CreateConversationRequest request) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.createConversation(user, request));
    }

    @GetMapping("/conversations/{id}")
    public ApiResponse<ChatViews.ConversationView> conversationDetail(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @PathVariable long id) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.getConversation(user, id));
    }

    @PutMapping("/conversations/{id}/group")
    public ApiResponse<ChatViews.ConversationView> updateGroup(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @PathVariable long id,
            @Valid @RequestBody ChatViews.UpdateGroupRequest request) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.updateGroup(user, id, request));
    }

    @PutMapping("/conversations/{id}/preferences")
    public ApiResponse<ChatViews.ConversationView> updateConversationPreferences(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @PathVariable long id,
            @Valid @RequestBody ChatViews.UpdateMemberPrefsRequest request) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.updateMemberPreferences(user, id, request));
    }

    @PostMapping("/conversations/{id}/members")
    public ApiResponse<ChatViews.ConversationView> addGroupMembers(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @PathVariable long id,
            @Valid @RequestBody ChatViews.AddGroupMembersRequest request) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.addGroupMembers(user, id, request.memberPids()));
    }

    @DeleteMapping("/conversations/{id}/members/{pid}")
    public ApiResponse<ChatViews.ConversationView> removeGroupMember(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @PathVariable long id,
            @PathVariable String pid) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.removeGroupMember(user, id, pid));
    }

    @PostMapping("/conversations/{id}/clear")
    public ApiResponse<ChatViews.ConversationView> clearConversationHistory(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @PathVariable long id) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.clearConversationHistory(user, id));
    }

    @PostMapping("/conversations/{id}/leave")
    public ApiResponse<Void> leaveGroup(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @PathVariable long id) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        chat.leaveGroup(user, id);
        return ApiResponse.ok(null);
    }

    /* ---------- 用户自定义表情包 ---------- */

    @GetMapping("/stickers")
    public ApiResponse<List<ChatViews.StickerView>> listStickers(
            @RequestHeader(value = "Authorization", required = false) String authorization) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.listStickers(user));
    }

    @PostMapping(value = "/stickers", consumes = "multipart/form-data")
    public ApiResponse<ChatViews.StickerView> uploadSticker(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @RequestParam("file") MultipartFile file,
            @RequestParam(required = false) String name) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.uploadSticker(user, file, name));
    }

    @PostMapping("/stickers/from-url")
    public ApiResponse<ChatViews.StickerView> saveStickerFromUrl(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @Valid @RequestBody ChatViews.SaveStickerUrlRequest request) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.saveStickerFromUrl(user, request.imageUrl(), request.name()));
    }

    @DeleteMapping("/stickers/{id}")
    public ApiResponse<Void> deleteSticker(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @PathVariable long id) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        chat.deleteSticker(user, id);
        return ApiResponse.ok(null);
    }

    @GetMapping("/messages")
    public ApiResponse<ChatViews.MessagePage> messages(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @RequestParam Long conversationId,
            @RequestParam(required = false) Long beforeId,
            @RequestParam(required = false) Integer size) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.listMessages(user, conversationId, beforeId, size));
    }

    @PostMapping("/messages")
    public ApiResponse<ChatViews.MessageView> send(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @Valid @RequestBody ChatViews.SendMessageRequest request) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.sendMessage(user, request));
    }

    @PostMapping("/messages/{id}/recall")
    public ApiResponse<ChatViews.MessageView> recall(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @PathVariable long id) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.recallMessage(user, id));
    }

    @PostMapping("/read")
    public ApiResponse<Void> read(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @Valid @RequestBody ChatViews.MarkReadRequest request) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        chat.markRead(user, request.conversationId(), request.messageId());
        return ApiResponse.ok(null);
    }

    @PostMapping(value = "/image", consumes = "multipart/form-data")
    public ApiResponse<Map<String, String>> image(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @RequestParam("file") MultipartFile file) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(Map.of("url", chat.uploadImage(user, file)));
    }

    @PostMapping(value = "/video", consumes = "multipart/form-data")
    public ApiResponse<Map<String, String>> video(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @RequestParam("file") MultipartFile file) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(Map.of("url", chat.uploadVideo(user, file)));
    }

    @PostMapping(value = "/voice", consumes = "multipart/form-data")
    public ApiResponse<Map<String, String>> voice(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @RequestParam("file") MultipartFile file) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(Map.of("url", chat.uploadVoice(user, file)));
    }

    /** 检查客户端最新版本（公开只读接口，登录前亦可提示更新）。 */
    @GetMapping("/update")
    public ApiResponse<ChatViews.UpdateCheck> checkUpdate(
            @RequestParam String platform,
            @RequestParam(required = false) String currentVersion,
            @RequestParam(required = false) Integer build) {
        return ApiResponse.ok(updates.check(platform, currentVersion, build));
    }

    /** 管理员发布新客户端版本并向在线客户端实时广播提醒。 */
    @PostMapping("/admin/release")
    public ApiResponse<ChatViews.ReleaseInfo> publishRelease(
            @RequestHeader(value = ADMIN_HEADER, required = false) String adminToken,
            @Valid @RequestBody ChatViews.PublishReleaseRequest request) {
        return ApiResponse.ok(updates.publish(adminToken, request));
    }

    /* ---------- 管理端：令牌来自 CHAT_ADMIN_TOKEN，不复用站点登录 ---------- */

    @PostMapping("/admin/whitelist")
    public ApiResponse<Void> addWhitelist(
            @RequestHeader(value = ADMIN_HEADER, required = false) String adminToken,
            @Valid @RequestBody ChatViews.WhitelistRequest request) {
        chat.addWhitelist(adminToken, request.account());
        return ApiResponse.ok(null);
    }

    @DeleteMapping("/admin/whitelist")
    public ApiResponse<Void> removeWhitelist(
            @RequestHeader(value = ADMIN_HEADER, required = false) String adminToken,
            @RequestParam String pid) {
        chat.removeWhitelist(adminToken, pid);
        return ApiResponse.ok(null);
    }

    @GetMapping("/admin/whitelist")
    public ApiResponse<List<ChatViews.WhitelistView>> listWhitelist(
            @RequestHeader(value = ADMIN_HEADER, required = false) String adminToken) {
        return ApiResponse.ok(chat.listWhitelist(adminToken));
    }

    /* ---------- 管理端：企业通讯录有序分组 & 员工管理（分组指派 / 注销用户） ---------- */

    @GetMapping("/admin/org-groups")
    public ApiResponse<List<ChatViews.OrgGroupView>> adminListOrgGroups(
            @RequestHeader(value = ADMIN_HEADER, required = false) String adminToken) {
        return ApiResponse.ok(chat.listOrgGroups(adminToken));
    }

    @PostMapping("/admin/org-groups")
    public ApiResponse<ChatViews.OrgGroupView> adminCreateOrgGroup(
            @RequestHeader(value = ADMIN_HEADER, required = false) String adminToken,
            @Valid @RequestBody ChatViews.OrgGroupRequest request) {
        return ApiResponse.ok(chat.createOrgGroup(adminToken, request.name()));
    }

    @PutMapping("/admin/org-groups/reorder")
    public ApiResponse<List<ChatViews.OrgGroupView>> adminReorderOrgGroups(
            @RequestHeader(value = ADMIN_HEADER, required = false) String adminToken,
            @RequestBody ChatViews.ReorderOrgGroupsRequest request) {
        return ApiResponse.ok(chat.reorderOrgGroups(adminToken, request == null ? null : request.groupIds()));
    }

    @PostMapping("/admin/org-groups/sort-alpha")
    public ApiResponse<List<ChatViews.OrgGroupView>> adminSortOrgGroupsByInitial(
            @RequestHeader(value = ADMIN_HEADER, required = false) String adminToken) {
        return ApiResponse.ok(chat.sortOrgGroupsByInitial(adminToken));
    }

    @PutMapping("/admin/org-groups/{id}")
    public ApiResponse<ChatViews.OrgGroupView> adminRenameOrgGroup(
            @RequestHeader(value = ADMIN_HEADER, required = false) String adminToken,
            @PathVariable long id,
            @Valid @RequestBody ChatViews.OrgGroupRequest request) {
        return ApiResponse.ok(chat.renameOrgGroup(adminToken, id, request.name()));
    }

    @DeleteMapping("/admin/org-groups/{id}")
    public ApiResponse<Void> adminDeleteOrgGroup(
            @RequestHeader(value = ADMIN_HEADER, required = false) String adminToken,
            @PathVariable long id) {
        chat.deleteOrgGroup(adminToken, id);
        return ApiResponse.ok(null);
    }

    @GetMapping("/admin/users")
    public ApiResponse<List<ChatViews.AdminUserView>> adminListUsers(
            @RequestHeader(value = ADMIN_HEADER, required = false) String adminToken,
            @RequestParam(required = false) String q) {
        return ApiResponse.ok(chat.listAdminUsers(adminToken, q));
    }

    @PutMapping("/admin/users/{pid}/group")
    public ApiResponse<ChatViews.AdminUserView> adminAssignUserGroup(
            @RequestHeader(value = ADMIN_HEADER, required = false) String adminToken,
            @PathVariable String pid,
            @RequestBody(required = false) ChatViews.AssignUserGroupRequest request) {
        return ApiResponse.ok(chat.assignUserGroup(adminToken, pid, request == null ? null : request.groupId()));
    }

    @DeleteMapping("/admin/users/{pid}")
    public ApiResponse<Void> adminDeactivateUser(
            @RequestHeader(value = ADMIN_HEADER, required = false) String adminToken,
            @PathVariable String pid) {
        chat.deactivateUser(adminToken, pid);
        return ApiResponse.ok(null);
    }
}
