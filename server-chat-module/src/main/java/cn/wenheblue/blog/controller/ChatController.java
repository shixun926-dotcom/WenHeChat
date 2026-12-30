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

    /** 搜索可发起会话的白名单联系人。 */
    @GetMapping("/contacts")
    public ApiResponse<List<ChatViews.WhitelistView>> contacts(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @RequestParam(required = false) String q) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(chat.listContacts(user, q));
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
}
