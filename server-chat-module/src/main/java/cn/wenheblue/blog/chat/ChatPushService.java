package cn.wenheblue.blog.chat;

import cn.wenheblue.blog.chat.domain.ChatPushDevice;
import cn.wenheblue.blog.chat.domain.ChatPushDeviceMapper;
import cn.wenheblue.blog.chat.dto.ChatViews;
import cn.wenheblue.blog.chat.event.ChatMessageCreatedEvent;
import cn.wenheblue.blog.common.BizException;
import cn.wenheblue.blog.config.BlogProperties;
import cn.wenheblue.blog.service.SiteAuthService;
import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import jakarta.annotation.PreDestroy;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.context.event.EventListener;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.transaction.event.TransactionalEventListener;

import java.time.Instant;
import java.time.LocalDateTime;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.regex.Pattern;

/**
 * 聊天离线推送服务：管理 iOS APNs / PushKit VoIP 设备令牌，并异步投递隐私安全的提醒与来电唤醒。
 */
@Service
public class ChatPushService {

    private static final Logger log = LoggerFactory.getLogger(ChatPushService.class);
    private static final Pattern HEX_TOKEN = Pattern.compile("^[0-9a-f]{32,256}$");

    private final ChatPushDeviceMapper deviceMapper;
    private final ChatService chat;
    private final ApnsClient apns;
    private final BlogProperties properties;
    private final ExecutorService executor;

    public ChatPushService(ChatPushDeviceMapper deviceMapper, ChatService chat,
                           ApnsClient apns, BlogProperties properties) {
        this.deviceMapper = deviceMapper;
        this.chat = chat;
        this.apns = apns;
        this.properties = properties;
        AtomicInteger idx = new AtomicInteger(1);
        this.executor = Executors.newFixedThreadPool(2, r -> {
            Thread t = new Thread(r, "chat-apns-" + idx.getAndIncrement());
            t.setDaemon(true);
            return t;
        });
    }

    @Transactional
    public void registerDevice(SiteAuthService.AuthUser user, ChatViews.PushDeviceRequest request) {
        if (!chat.isWhitelisted(user.pid())) {
            throw new BizException("你的账号未开通 WenHeChat 权限，请联系管理员");
        }
        String platform = normalize(request.platform());
        if (!"ios".equals(platform)) {
            throw new BizException("目前仅支持注册 iOS APNs / VoIP 设备令牌");
        }
        String kind = normalize(request.tokenKind());
        if (!"apns".equals(kind) && !"voip".equals(kind)) {
            throw new BizException("不支持的推送令牌类型");
        }
        String token = normalize(request.deviceToken());
        if (!HEX_TOKEN.matcher(token).matches()) {
            throw new BizException("设备令牌格式无效");
        }
        String defaultEnv = normalize(properties.getChat().getApns().getDefaultEnv());
        String env = (request.environment() == null || request.environment().isBlank())
                ? ("sandbox".equals(defaultEnv) ? "sandbox" : "production")
                : normalize(request.environment());
        if (!"sandbox".equals(env) && !"production".equals(env)) {
            throw new BizException("推送环境仅支持 sandbox 或 production");
        }

        ChatPushDevice existing = deviceMapper.selectOne(new LambdaQueryWrapper<ChatPushDevice>()
                .eq(ChatPushDevice::getTokenKind, kind)
                .eq(ChatPushDevice::getDeviceToken, token));
        if (existing != null) {
            existing.setUserPid(user.pid());
            existing.setPlatform(platform);
            existing.setEnvironment(env);
            existing.setUpdatedAt(LocalDateTime.now());
            deviceMapper.updateById(existing);
            return;
        }
        ChatPushDevice row = new ChatPushDevice();
        row.setUserPid(user.pid());
        row.setPlatform(platform);
        row.setTokenKind(kind);
        row.setDeviceToken(token);
        row.setEnvironment(env);
        row.setUpdatedAt(LocalDateTime.now());
        deviceMapper.insert(row);
    }

    @Transactional
    public void unregisterDevice(SiteAuthService.AuthUser user, String tokenKind, String deviceToken) {
        LambdaQueryWrapper<ChatPushDevice> query = new LambdaQueryWrapper<ChatPushDevice>()
                .eq(ChatPushDevice::getUserPid, user.pid());
        if (tokenKind != null && !tokenKind.isBlank()) {
            query.eq(ChatPushDevice::getTokenKind, normalize(tokenKind));
        }
        if (deviceToken != null && !deviceToken.isBlank()) {
            query.eq(ChatPushDevice::getDeviceToken, normalize(deviceToken));
        }
        deviceMapper.delete(query);
    }

    @EventListener
    public void onRevoked(ChatService.Revoked revoked) {
        deviceMapper.delete(new LambdaQueryWrapper<ChatPushDevice>()
                .eq(ChatPushDevice::getUserPid, revoked.pid()));
    }

    @TransactionalEventListener
    public void onMessageCreated(ChatMessageCreatedEvent event) {
        if (!apns.isConfigured()) return;
        ChatViews.MessageView msg = event.message();
        String senderName = (msg.senderName() == null || msg.senderName().isBlank()) ? "新联系人" : msg.senderName();
        for (String memberPid : event.memberPids()) {
            if (memberPid.equals(msg.senderPid())) continue;
            if (!chat.isWhitelisted(memberPid)) continue;
            List<ChatPushDevice> devices = findDevices(memberPid, "apns");
            if (devices.isEmpty()) continue;
            long badge = chat.totalUnread(memberPid);
            Map<String, Object> aps = new LinkedHashMap<>();
            // 隐私策略：推送通知不携带消息正文，仅提示发送者与角标
            aps.put("alert", Map.of("title", "WenHeChat", "body", senderName + " 发来一条消息"));
            aps.put("sound", "default");
            aps.put("badge", badge);
            aps.put("thread-id", "conv-" + msg.conversationId());
            Map<String, Object> payload = new LinkedHashMap<>();
            payload.put("aps", aps);
            payload.put("type", "message");
            payload.put("conversationId", msg.conversationId());
            for (ChatPushDevice device : devices) {
                executor.execute(() -> deliver(device, false, 0, payload));
            }
        }
    }

    /**
     * 尝试通过 PushKit VoIP 唤醒被叫用户的 iOS 设备。
     * 返回 true 表示 APNs 已配置且被叫至少存在一台已注册的 VoIP 设备。
     */
    public boolean notifyIncomingCall(String peerPid, String callId, long conversationId,
                                      String callerName, boolean video) {
        if (!apns.isConfigured() || !chat.isWhitelisted(peerPid)) return false;
        List<ChatPushDevice> devices = findDevices(peerPid, "voip");
        if (devices.isEmpty()) return false;
        long expiresEpochSec = Instant.now().getEpochSecond() + 55;
        Map<String, Object> payload = new LinkedHashMap<>();
        payload.put("type", "call");
        payload.put("callId", callId);
        payload.put("conversationId", conversationId);
        payload.put("name", callerName == null ? "未知联系人" : callerName);
        payload.put("video", video);
        payload.put("expiresAt", expiresEpochSec * 1000);
        for (ChatPushDevice device : devices) {
            executor.execute(() -> deliver(device, true, expiresEpochSec, payload));
        }
        return true;
    }

    private void deliver(ChatPushDevice device, boolean voip, long expirationSec, Map<String, Object> payload) {
        ApnsClient.PushResult result = voip
                ? apns.sendVoip(device.getDeviceToken(), device.getEnvironment(), expirationSec, payload)
                : apns.sendAlert(device.getDeviceToken(), device.getEnvironment(), payload);
        if (!result.isSuccess()) {
            log.warn("apns delivery failed kind={} status={} reason={} token=***{}",
                    device.getTokenKind(), result.status(), result.reason(), ApnsClient.tail(device.getDeviceToken()));
            if (result.isInvalidToken()) {
                deviceMapper.deleteById(device.getId());
            }
        }
    }

    private List<ChatPushDevice> findDevices(String pid, String kind) {
        return deviceMapper.selectList(new LambdaQueryWrapper<ChatPushDevice>()
                .eq(ChatPushDevice::getUserPid, pid)
                .eq(ChatPushDevice::getTokenKind, kind));
    }

    private static String normalize(String value) {
        return value == null ? "" : value.trim().toLowerCase(Locale.ROOT);
    }

    @PreDestroy
    public void shutdown() {
        executor.shutdownNow();
    }
}
