package cn.wenheblue.blog.chat;

import cn.wenheblue.blog.chat.domain.ChatConversation;
import cn.wenheblue.blog.chat.domain.ChatConversationMapper;
import cn.wenheblue.blog.chat.domain.ChatMember;
import cn.wenheblue.blog.chat.domain.ChatMemberMapper;
import cn.wenheblue.blog.chat.domain.ChatMessage;
import cn.wenheblue.blog.chat.domain.ChatMessageMapper;
import cn.wenheblue.blog.chat.domain.ChatWhitelist;
import cn.wenheblue.blog.chat.domain.ChatWhitelistMapper;
import cn.wenheblue.blog.chat.domain.ChatWsTicket;
import cn.wenheblue.blog.chat.domain.ChatWsTicketMapper;
import cn.wenheblue.blog.chat.dto.ChatViews;
import cn.wenheblue.blog.chat.event.ChatMessageCreatedEvent;
import cn.wenheblue.blog.chat.event.ChatMessageRecalledEvent;
import cn.wenheblue.blog.chat.event.ChatReadEvent;
import cn.wenheblue.blog.common.BizException;
import cn.wenheblue.blog.config.BlogProperties;
import cn.wenheblue.blog.domain.GameUser;
import cn.wenheblue.blog.domain.GameUserMapper;
import cn.wenheblue.blog.service.OssStorageService;
import cn.wenheblue.blog.service.RedisStateStore;
import cn.wenheblue.blog.service.SiteAuthService;
import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import org.springframework.context.ApplicationEventPublisher;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.multipart.MultipartFile;

import org.springframework.transaction.support.TransactionSynchronization;
import org.springframework.transaction.support.TransactionSynchronizationManager;
import com.baomidou.mybatisplus.core.conditions.update.LambdaUpdateWrapper;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.LocalDateTime;
import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Set;
import java.util.UUID;
import java.util.function.Function;
import java.util.stream.Collectors;

/** 内部聊天核心服务：白名单、会话、消息、未读与 WebSocket 票据。 */
@Service
public class ChatService {

    private final ChatConversationMapper conversationMapper;
    private final ChatMemberMapper memberMapper;
    private final ChatMessageMapper messageMapper;
    private final ChatWhitelistMapper whitelistMapper;
    private final ChatWsTicketMapper ticketMapper;
    private final GameUserMapper userMapper;
    private final SiteAuthService auth;
    private final OssStorageService storage;
    private final BlogProperties properties;
    private final ApplicationEventPublisher publisher;
    private final RedisStateStore redis;

    public ChatService(ChatConversationMapper conversationMapper, ChatMemberMapper memberMapper,
                       ChatMessageMapper messageMapper, ChatWhitelistMapper whitelistMapper,
                       ChatWsTicketMapper ticketMapper, GameUserMapper userMapper, SiteAuthService auth,
                       OssStorageService storage, BlogProperties properties, ApplicationEventPublisher publisher,
                       RedisStateStore redis) {
        this.conversationMapper = conversationMapper;
        this.memberMapper = memberMapper;
        this.messageMapper = messageMapper;
        this.whitelistMapper = whitelistMapper;
        this.ticketMapper = ticketMapper;
        this.userMapper = userMapper;
        this.auth = auth;
        this.storage = storage;
        this.properties = properties;
        this.publisher = publisher;
        this.redis = redis;
    }

    /* ---------- 白名单与票据 ---------- */

    /**
     * 聊天准入判定。
     * 默认所有站点注册用户（非游客、有密码）均可使用聊天，实现与网站账号完全互通；
     * 需要收紧为内部白名单时，将 blog.chat.require-whitelist 设为 true。
     */
    public boolean isWhitelisted(String pid) {
        if (pid == null || pid.isBlank()) return false;
        if (whitelistMapper.selectById(pid) != null) return true;
        if (properties.getChat().isRequireWhitelist()) return false;
        GameUser user = userMapper.selectById(pid);
        return user != null && !user.isGuest()
                && user.getPasswordHash() != null && !user.getPasswordHash().isBlank();
    }

    private void requireWhitelisted(String pid) {
        if (!isWhitelisted(pid)) {
            throw new BizException("你的账号未开通 WenHeChat 权限，请联系管理员");
        }
    }

    private void requireAdmin(String token) {
        String expected = properties.getChat().getAdminToken();
        if (expected == null || expected.isBlank() || !expected.equals(token == null ? "" : token)) {
            throw new BizException("管理令牌无效或未配置");
        }
    }

    public ChatViews.Ticket issueTicket(SiteAuthService.AuthUser user) {
        requireWhitelisted(user.pid());
        int ttl = Math.max(10, Math.min(properties.getChat().getTicketTtlSeconds(), 300));
        String ticket = UUID.randomUUID().toString().replace("-", "")
                + UUID.randomUUID().toString().replace("-", "");
        if (redis.enabled()) {
            redis.put(RedisStateStore.key("chat:ticket", ticket), user.pid(), Duration.ofSeconds(ttl));
        } else {
            ticketMapper.delete(new LambdaQueryWrapper<ChatWsTicket>()
                    .lt(ChatWsTicket::getExpiresAt, LocalDateTime.now()));
            ChatWsTicket row = new ChatWsTicket();
            row.setTicket(ticket);
            row.setUserPid(user.pid());
            row.setCreatedAt(LocalDateTime.now());
            row.setExpiresAt(LocalDateTime.now().plusSeconds(ttl));
            ticketMapper.insert(row);
        }
        return new ChatViews.Ticket(ticket, ttl);
    }

    /** WebSocket 握手时一次性消费；失败返回 null，由 handler 主动关闭连接。 */
    public SiteAuthService.AuthUser consumeTicket(String ticket) {
        if (ticket == null || ticket.isBlank()) return null;
        String pid;
        if (redis.enabled()) {
            pid = redis.getAndDelete(RedisStateStore.key("chat:ticket", ticket.trim()));
            if (pid == null) return null;
        } else {
            ChatWsTicket row = ticketMapper.selectById(ticket.trim());
            if (row == null) return null;
            if (ticketMapper.deleteById(row.getTicket()) != 1) return null;
            if (row.getExpiresAt() == null || row.getExpiresAt().isBefore(LocalDateTime.now())) return null;
            pid = row.getUserPid();
        }
        if (!isWhitelisted(pid)) return null;
        try {
            userMapper.update(null, new LambdaUpdateWrapper<GameUser>()
                    .eq(GameUser::getPid, pid)
                    .set(GameUser::getLastSeenAt, LocalDateTime.now()));
        } catch (Exception ignored) {
            // 更新最近在线时间失败不阻塞 WebSocket 连接
        }
        return auth.userByPid(pid);
    }

    public void addWhitelist(String adminToken, String account) {
        requireAdmin(adminToken);
        String pid = auth.findPidByAccount(account);
        if (pid == null) throw new BizException("找不到该账号对应的站点用户");
        if (whitelistMapper.selectById(pid) != null) return;
        ChatWhitelist row = new ChatWhitelist();
        row.setUserPid(pid);
        row.setAddedBy("admin");
        row.setCreatedAt(LocalDateTime.now());
        whitelistMapper.insert(row);
    }

    public void removeWhitelist(String adminToken, String pid) {
        requireAdmin(adminToken);
        whitelistMapper.deleteById(pid);
        if (properties.getChat().isRequireWhitelist()) publisher.publishEvent(new Revoked(pid));
    }

    public record Revoked(String pid) { }

    public boolean restricted() { return properties.getChat().isRequireWhitelist(); }

    public long totalUnread(String pid) {
        if (pid == null || pid.isBlank()) return 0;
        List<ChatMember> mine = memberMapper.selectList(new LambdaQueryWrapper<ChatMember>()
                .eq(ChatMember::getUserPid, pid));
        long total = 0;
        for (ChatMember member : mine) {
            long lastRead = member.getLastReadMessageId() == null ? 0 : member.getLastReadMessageId();
            total += messageMapper.selectCount(new LambdaQueryWrapper<ChatMessage>()
                    .eq(ChatMessage::getConversationId, member.getConversationId())
                    .ne(ChatMessage::getSenderPid, pid)
                    .isNull(ChatMessage::getRecalledAt)
                    .gt(ChatMessage::getId, lastRead));
        }
        return total;
    }

    public void updateNickname(SiteAuthService.AuthUser user, String nickname) {
        updateProfile(user, new ChatViews.ProfileRequest(nickname, null, null, null));
    }

    public ChatViews.UserProfileView getProfile(SiteAuthService.AuthUser viewer, String targetPid) {
        requireWhitelisted(viewer.pid());
        String pid = (targetPid == null || targetPid.isBlank()) ? viewer.pid() : targetPid.trim();
        GameUser target = userMapper.selectById(pid);
        if (target == null || target.isGuest()) {
            throw new BizException("找不到该用户");
        }
        boolean self = pid.equals(viewer.pid());
        if (!self && restricted() && whitelistMapper.selectById(pid) == null) {
            throw new BizException("找不到该用户");
        }
        return toProfileView(target, self);
    }

    public ChatViews.UserProfileView updateProfile(SiteAuthService.AuthUser user, ChatViews.ProfileRequest request) {
        requireWhitelisted(user.pid());
        if (request == null) throw new BizException("请提供要更新的资料");
        LambdaUpdateWrapper<GameUser> update = new LambdaUpdateWrapper<GameUser>()
                .eq(GameUser::getPid, user.pid());
        boolean changed = false;

        if (request.nickname() != null) {
            String name = request.nickname().trim();
            if (name.length() < 2 || name.length() > 20 || name.chars().anyMatch(Character::isISOControl)) {
                throw new BizException("昵称需 2–20 字，不能包含控制字符");
            }
            update.set(GameUser::getName, name);
            changed = true;
        }
        if (request.bio() != null) {
            String bio = request.bio().trim();
            if (bio.length() > 120 || bio.chars().anyMatch(Character::isISOControl)) {
                throw new BizException("个性签名不能超过 120 字，不能包含控制字符");
            }
            update.set(GameUser::getBio, bio.isEmpty() ? null : bio);
            changed = true;
        }
        if (request.gender() != null) {
            String gender = request.gender().trim().toLowerCase(Locale.ROOT);
            if (!gender.isEmpty() && !Set.of("male", "female", "other", "secret").contains(gender)) {
                throw new BizException("性别选项无效");
            }
            update.set(GameUser::getGender, gender.isEmpty() || "secret".equals(gender) ? null : gender);
            changed = true;
        }
        if (request.region() != null) {
            String region = request.region().trim();
            if (region.length() > 40 || region.chars().anyMatch(Character::isISOControl)) {
                throw new BizException("地区不能超过 40 字，不能包含控制字符");
            }
            update.set(GameUser::getRegion, region.isEmpty() ? null : region);
            changed = true;
        }
        if (changed) {
            userMapper.update(null, update);
        }
        GameUser updated = userMapper.selectById(user.pid());
        if (updated == null) throw new BizException("找不到该用户");
        return toProfileView(updated, true);
    }

    private ChatViews.UserProfileView toProfileView(GameUser u, boolean self) {
        String compact = u.getPid() == null ? "" : u.getPid().replace("-", "");
        String chatId = compact.isEmpty() ? "" : "WH-" + compact.substring(0, Math.min(8, compact.length())).toUpperCase(Locale.ROOT);
        String hint = self ? maskAccount(u.getUsername()) : null;
        return new ChatViews.UserProfileView(
                u.getPid(), u.getName(), storage.toInlineUrl(u.getAvatarUrl()),
                u.getBio(), u.getGender(), u.getRegion(),
                u.getCreatedAt(), u.getLastSeenAt(), chatId, hint, self);
    }

    private static String maskAccount(String raw) {
        if (raw == null || raw.isBlank()) return null;
        String s = raw.trim();
        int at = s.indexOf('@');
        if (at > 1) return s.substring(0, 1) + "***" + s.substring(at);
        if (s.length() >= 7) return s.substring(0, 3) + "****" + s.substring(s.length() - 4);
        return s;
    }

    public List<Map<String, String>> iceServers(String pid) {
        requireWhitelisted(pid);
        BlogProperties.Chat cfg = properties.getChat();
        List<Map<String, String>> result = new ArrayList<>();
        if (!cfg.getStunUrl().isBlank()) result.add(Map.of("urls", cfg.getStunUrl()));
        if (!cfg.getTurnUrl().isBlank()) {
            result.add(Map.of("urls", cfg.getTurnUrl(), "username", cfg.getTurnUser(),
                    "credential", cfg.getTurnPassword()));
        }
        return result;
    }

    public String callPeer(String pid, long conversationId) {
        requireWhitelisted(pid);
        ChatConversation conv = conversationMapper.selectById(conversationId);
        if (conv == null || !"single".equals(conv.getType()) || findMember(conversationId, pid) == null) {
            throw new BizException("只能在自己的单聊中发起通话");
        }
        ChatMember other = memberMapper.selectOne(new LambdaQueryWrapper<ChatMember>()
                .eq(ChatMember::getConversationId, conversationId).ne(ChatMember::getUserPid, pid));
        if (other == null) throw new BizException("找不到通话成员");
        requireWhitelisted(other.getUserPid());
        return other.getUserPid();
    }

    public List<ChatViews.WhitelistView> listWhitelist(String adminToken) {
        requireAdmin(adminToken);
        return whitelistMapper.selectList(null).stream()
                .map(row -> {
                    GameUser u = userMapper.selectById(row.getUserPid());
                    if (u == null || u.isGuest()) {
                        return new ChatViews.WhitelistView(row.getUserPid(), "已注销", row.getCreatedAt());
                    }
                    return new ChatViews.WhitelistView(u.getPid(), u.getName(), storage.toInlineAvatarThumb(u.getAvatarUrl()),
                            u.getBio(), u.getGender(), u.getRegion(), row.getCreatedAt(), u.getLastSeenAt());
                })
                .toList();
    }

    /** 供 App 按账号或昵称搜索联系人；返回站点注册用户，不暴露游客账号及手机号/邮箱。 */
    public List<ChatViews.WhitelistView> listContacts(SiteAuthService.AuthUser user, String query) {
        requireWhitelisted(user.pid());
        String q = query == null ? "" : query.trim();
        LambdaQueryWrapper<GameUser> wrapper = new LambdaQueryWrapper<GameUser>()
                .eq(GameUser::getIsGuest, 0)
                .isNotNull(GameUser::getPasswordHash)
                .ne(GameUser::getPasswordHash, "")
                .orderByAsc(GameUser::getName)
                .last("LIMIT 200");
        wrapper.ne(GameUser::getPid, user.pid());
        if (restricted()) wrapper.inSql(GameUser::getPid, "SELECT user_pid FROM chat_whitelist");
        if (!q.isEmpty()) {
            wrapper.and(w -> w.like(GameUser::getUsername, q).or().like(GameUser::getName, q)
                    .or().like(GameUser::getRegion, q));
        }
        return userMapper.selectList(wrapper).stream()
                .map(u -> new ChatViews.WhitelistView(u.getPid(), u.getName(), storage.toInlineAvatarThumb(u.getAvatarUrl()),
                        u.getBio(), u.getGender(), u.getRegion(), u.getCreatedAt(), u.getLastSeenAt()))
                .toList();
    }

    /* ---------- 会话 ---------- */

    public List<ChatViews.ConversationView> listConversations(SiteAuthService.AuthUser user) {
        requireWhitelisted(user.pid());
        List<ChatMember> mine = memberMapper.selectList(new LambdaQueryWrapper<ChatMember>()
                .eq(ChatMember::getUserPid, user.pid()));
        if (mine.isEmpty()) return List.of();
        Map<Long, ChatMember> myByConv = mine.stream()
                .collect(Collectors.toMap(ChatMember::getConversationId, Function.identity(), (a, b) -> a));
        List<Long> ids = new ArrayList<>(myByConv.keySet());
        List<ChatViews.ConversationView> views = conversationMapper.selectBatchIds(ids).stream()
                .map(c -> conversationView(c, user.pid(), myByConv.get(c.getId())))
                .collect(Collectors.toCollection(ArrayList::new));
        views.sort((a, b) -> {
            if (a.lastMessageAt() == null && b.lastMessageAt() == null) return Long.compare(b.id(), a.id());
            if (a.lastMessageAt() == null) return 1;
            if (b.lastMessageAt() == null) return -1;
            return b.lastMessageAt().compareTo(a.lastMessageAt());
        });
        return views;
    }

    @Transactional
    public ChatViews.ConversationView createConversation(SiteAuthService.AuthUser user,
                                                          ChatViews.CreateConversationRequest request) {
        requireWhitelisted(user.pid());
        String type = request.type() == null ? "" : request.type().trim().toLowerCase(Locale.ROOT);
        List<String> pids = request.memberPids() == null ? List.of()
                : request.memberPids().stream()
                    .filter(p -> p != null && !p.isBlank())
                    .distinct()
                    .toList();

        ChatConversation conversation = new ChatConversation();
        conversation.setOwnerPid(user.pid());
        conversation.setCreatedAt(LocalDateTime.now());
        conversation.setUpdatedAt(LocalDateTime.now());

        if ("single".equals(type)) {
            if (pids.size() != 1) throw new BizException("单聊需要且只能选择一位成员");
            String other = pids.get(0);
            if (other.equals(user.pid())) throw new BizException("不能和自己单聊");
            requireWhitelisted(other);
            if (auth.userByPid(other) == null) throw new BizException("成员账号不存在");
            String pairKey = pairKey(user.pid(), other);
            ChatConversation existing = conversationMapper.selectOne(new LambdaQueryWrapper<ChatConversation>()
                    .eq(ChatConversation::getPairKey, pairKey));
            if (existing != null) {
                return conversationView(existing, user.pid(), findMember(existing.getId(), user.pid()));
            }
            conversation.setType("single");
            conversation.setPairKey(pairKey);
            insert(conversation);
            insertMember(conversation.getId(), user.pid(), "owner");
            insertMember(conversation.getId(), other, "member");
            return conversationView(conversation, user.pid(), findMember(conversation.getId(), user.pid()));
        }

        if ("group".equals(type)) {
            String name = request.name() == null ? "" : request.name().trim();
            if (name.isEmpty()) throw new BizException("群聊需要填写名称");
            List<String> others = pids.stream().filter(p -> !p.equals(user.pid())).toList();
            if (others.size() + 1 > properties.getChat().getMaxMembers()) {
                throw new BizException("群成员数量超出上限");
            }
            for (String pid : others) {
                requireWhitelisted(pid);
                if (auth.userByPid(pid) == null) throw new BizException("成员账号不存在：" + pid);
            }
            conversation.setType("group");
            conversation.setName(name);
            insert(conversation);
            insertMember(conversation.getId(), user.pid(), "owner");
            for (String pid : others) insertMember(conversation.getId(), pid, "member");
            return conversationView(conversation, user.pid(), findMember(conversation.getId(), user.pid()));
        }

        throw new BizException("不支持的会话类型");
    }

    private void insert(ChatConversation conversation) {
        conversationMapper.insert(conversation);
    }

    private void insertMember(Long conversationId, String pid, String role) {
        ChatMember member = new ChatMember();
        member.setConversationId(conversationId);
        member.setUserPid(pid);
        member.setRole(role);
        member.setLastReadMessageId(0L);
        member.setJoinedAt(LocalDateTime.now());
        memberMapper.insert(member);
    }

    private ChatMember findMember(Long conversationId, String pid) {
        if (conversationId == null) return null;
        return memberMapper.selectOne(new LambdaQueryWrapper<ChatMember>()
                .eq(ChatMember::getConversationId, conversationId)
                .eq(ChatMember::getUserPid, pid));
    }

    private ChatViews.ConversationView conversationView(ChatConversation conversation, String viewerPid,
                                                         ChatMember viewerMember) {
        List<ChatMember> members = memberMapper.selectList(new LambdaQueryWrapper<ChatMember>()
                .eq(ChatMember::getConversationId, conversation.getId()));
        List<ChatViews.MemberView> memberViews = new ArrayList<>();
        for (ChatMember member : members) {
            SiteAuthService.AuthUser u = auth.userByPid(member.getUserPid());
            if (u != null) {
                long readId = member.getLastReadMessageId() == null ? 0L : member.getLastReadMessageId();
                memberViews.add(new ChatViews.MemberView(u.pid(), u.nickname(),
                        storage.toInlineAvatarThumb(u.avatarUrl()), member.getRole(), readId));
            }
        }
        String displayName = conversation.getName();
        String avatarUrl = null;
        if ("single".equals(conversation.getType())) {
            ChatViews.MemberView other = memberViews.stream()
                    .filter(m -> !m.pid().equals(viewerPid)).findFirst().orElse(null);
            if (other != null) {
                displayName = other.name();
                avatarUrl = other.avatarUrl();
            }
        }
        long unread = 0;
        if (viewerMember != null) {
            long lastRead = viewerMember.getLastReadMessageId() == null ? 0 : viewerMember.getLastReadMessageId();
            unread = messageMapper.selectCount(new LambdaQueryWrapper<ChatMessage>()
                    .eq(ChatMessage::getConversationId, conversation.getId())
                    .ne(ChatMessage::getSenderPid, viewerPid)
                    .isNull(ChatMessage::getRecalledAt)
                    .gt(ChatMessage::getId, lastRead));
        }
        return new ChatViews.ConversationView(conversation.getId(), conversation.getType(), conversation.getName(),
                displayName, avatarUrl, conversation.getLastMessage(), conversation.getLastMessageAt(),
                unread, memberViews);
    }

    private static String pairKey(String a, String b) {
        return a.compareTo(b) < 0 ? a + "|" + b : b + "|" + a;
    }

    /* ---------- 消息 ---------- */

    public ChatViews.MessagePage listMessages(SiteAuthService.AuthUser user, Long conversationId,
                                               Long beforeId, Integer size) {
        requireWhitelisted(user.pid());
        if (conversationId == null) throw new BizException("缺少会话 ID");
        if (findMember(conversationId, user.pid()) == null) throw new BizException("你不在该会话中");
        int limit = size == null ? properties.getChat().getHistoryLimit() : Math.max(1, Math.min(size, 100));
        LambdaQueryWrapper<ChatMessage> query = new LambdaQueryWrapper<ChatMessage>()
                .eq(ChatMessage::getConversationId, conversationId)
                .orderByDesc(ChatMessage::getId)
                .last("LIMIT " + (limit + 1));
        if (beforeId != null && beforeId > 0) query.lt(ChatMessage::getId, beforeId);
        List<ChatMessage> rows = messageMapper.selectList(query);
        boolean hasMore = rows.size() > limit;
        if (hasMore) rows = new ArrayList<>(rows.subList(0, limit));
        Collections.reverse(rows);
        Set<String> senderPids = rows.stream()
                .map(ChatMessage::getSenderPid)
                .filter(p -> p != null && !p.isBlank())
                .collect(Collectors.toSet());
        Map<String, String> liveAvatars = senderPids.isEmpty() ? Map.of()
                : userMapper.selectBatchIds(senderPids).stream()
                    .filter(u -> u.getAvatarUrl() != null && !u.getAvatarUrl().isBlank())
                    .collect(Collectors.toMap(GameUser::getPid, GameUser::getAvatarUrl, (a, b) -> a));
        Map<Long, ChatMessage> replyMap = loadReplyMap(rows);
        Map<String, Long> readCursors = new LinkedHashMap<>();
        for (ChatMember m : memberMapper.selectList(new LambdaQueryWrapper<ChatMember>()
                .eq(ChatMember::getConversationId, conversationId))) {
            readCursors.put(m.getUserPid(), m.getLastReadMessageId() == null ? 0L : m.getLastReadMessageId());
        }
        return new ChatViews.MessagePage(
                rows.stream().map(m -> toView(m, liveAvatars, replyMap)).toList(),
                hasMore,
                readCursors);
    }

    @Transactional
    public ChatViews.MessageView sendMessage(SiteAuthService.AuthUser user, ChatViews.SendMessageRequest request) {
        requireWhitelisted(user.pid());
        if (request.conversationId() == null) throw new BizException("缺少会话 ID");
        if (findMember(request.conversationId(), user.pid()) == null) throw new BizException("你不在该会话中");

        String kind = request.kind() == null ? "" : request.kind().trim().toLowerCase(Locale.ROOT);
        String content = request.content() == null ? "" : request.content().trim();
        String imageUrl = request.imageUrl() == null ? "" : request.imageUrl().trim();
        String clientMsgId = request.clientMsgId() == null ? "" : request.clientMsgId().trim();
        if (clientMsgId.isEmpty()) throw new BizException("缺少客户端消息 ID");

        if ("text".equals(kind)) {
            if (content.isEmpty()) throw new BizException("消息内容不能为空");
        } else if ("image".equals(kind)) {
            if (imageUrl.isEmpty() || !storage.isManagedChatImageUrl(imageUrl)) {
                throw new BizException("图片地址不合法");
            }
            content = content.length() > 200 ? content.substring(0, 200) : content;
        } else {
            throw new BizException("不支持的消息类型");
        }

        return persist(user, request.conversationId(), clientMsgId, kind, content, imageUrl, null, request.replyToId());
    }

    @Transactional
    public ChatViews.MessageView sendFile(SiteAuthService.AuthUser user, long conversationId,
                                          String clientId, MultipartFile file) {
        return sendFile(user, conversationId, clientId, file, null);
    }

    @Transactional
    public ChatViews.MessageView sendFile(SiteAuthService.AuthUser user, long conversationId,
                                          String clientId, MultipartFile file, Long replyToId) {
        requireWhitelisted(user.pid());
        if (findMember(conversationId, user.pid()) == null) throw new BizException("你不在该会话中");
        if (file.isEmpty() || file.getSize() > 20L * 1024 * 1024) throw new BizException("请选择 1 字节至 20 MB 的文件");
        if (clientId.isBlank() || clientId.length() > 64) throw new BizException("无效的客户端消息 ID");
        String raw = file.getOriginalFilename();
        String name = raw == null ? "" : raw.replace('\\', '/');
        name = name.substring(name.lastIndexOf('/') + 1).trim();
        if (name.isBlank() || name.length() > 180 || name.equals(".") || name.equals("..")
                || name.codePoints().anyMatch(c -> Character.isISOControl(c) || Character.getType(c) == Character.FORMAT
                        || "<>:\"|?*".indexOf(c) >= 0)) throw new BizException("文件名不合法或过长");
        return persist(user, conversationId, clientId.trim(), "file", name, null, file, replyToId);
    }

    private Path filePath(long id) {
        return Path.of(properties.getChat().getFileDir()).toAbsolutePath().resolve(id + ".bin");
    }

    private void storeFile(long id, MultipartFile file) {
        Path path = filePath(id);
        try {
            Files.createDirectories(path.getParent());
            Files.createFile(path);
            TransactionSynchronizationManager.registerSynchronization(new TransactionSynchronization() {
                @Override
                public void afterCompletion(int status) {
                    if (status == STATUS_ROLLED_BACK) {
                        try { Files.deleteIfExists(path); }
                        catch (IOException e) { throw new IllegalStateException("附件回滚失败", e); }
                    }
                }
            });
            try (var in = file.getInputStream(); var out = Files.newOutputStream(path)) {
                in.transferTo(out);
            }
        } catch (IOException e) {
            throw new BizException("附件保存失败，请联系管理员检查存储空间");
        }
    }

    public record Attachment(String name, Path path) { }

    public Attachment download(SiteAuthService.AuthUser user, long id) {
        requireWhitelisted(user.pid());
        ChatMessage msg = messageMapper.selectById(id);
        if (msg == null || msg.getRecalledAt() != null || !"file".equals(msg.getKind())
                || findMember(msg.getConversationId(), user.pid()) == null
                || !Files.isRegularFile(filePath(id))) throw new BizException("文件不存在或无权查看");
        return new Attachment(msg.getContent(), filePath(id));
    }

    /** 2 分钟内允许发送者撤回自己的消息，清除正文/附件并实时广播。 */
    @Transactional
    public ChatViews.MessageView recallMessage(SiteAuthService.AuthUser user, Long messageId) {
        requireWhitelisted(user.pid());
        if (messageId == null || messageId <= 0) throw new BizException("消息不存在");
        ChatMessage msg = messageMapper.selectById(messageId);
        if (msg == null || findMember(msg.getConversationId(), user.pid()) == null) {
            throw new BizException("消息不存在或无权操作");
        }
        if (!user.pid().equals(msg.getSenderPid())) {
            throw new BizException("只能撤回自己发送的消息");
        }
        if (msg.getRecalledAt() != null) {
            return toView(msg, Map.of(), loadReplyMap(List.of(msg)));
        }
        LocalDateTime now = LocalDateTime.now();
        if (msg.getCreatedAt() != null && msg.getCreatedAt().plusMinutes(2).isBefore(now)) {
            throw new BizException("发送超过 2 分钟的消息无法撤回");
        }

        messageMapper.update(null, new LambdaUpdateWrapper<ChatMessage>()
                .eq(ChatMessage::getId, msg.getId())
                .set(ChatMessage::getRecalledAt, now)
                .set(ChatMessage::getContent, "")
                .set(ChatMessage::getImageUrl, null));
        msg.setRecalledAt(now);
        msg.setContent("");
        msg.setImageUrl(null);

        if ("file".equals(msg.getKind())) {
            Path path = filePath(msg.getId());
            TransactionSynchronizationManager.registerSynchronization(new TransactionSynchronization() {
                @Override
                public void afterCommit() {
                    try { Files.deleteIfExists(path); } catch (IOException ignored) { }
                }
            });
        }

        String lastMessagePreview = null;
        ChatMessage latest = messageMapper.selectOne(new LambdaQueryWrapper<ChatMessage>()
                .eq(ChatMessage::getConversationId, msg.getConversationId())
                .orderByDesc(ChatMessage::getId)
                .last("LIMIT 1"));
        if (latest != null && Objects.equals(latest.getId(), msg.getId())) {
            lastMessagePreview = user.nickname() + " 撤回了一条消息";
            conversationMapper.update(null, new LambdaUpdateWrapper<ChatConversation>()
                    .eq(ChatConversation::getId, msg.getConversationId())
                    .set(ChatConversation::getLastMessage, lastMessagePreview)
                    .set(ChatConversation::getUpdatedAt, now));
        }

        Set<String> pids = new LinkedHashSet<>(memberMapper.selectList(new LambdaQueryWrapper<ChatMember>()
                .eq(ChatMember::getConversationId, msg.getConversationId())).stream()
                .map(ChatMember::getUserPid).toList());
        publisher.publishEvent(new ChatMessageRecalledEvent(
                msg.getConversationId(), msg.getId(), user.pid(), user.nickname(), now, lastMessagePreview, pids));
        return toView(msg, Map.of(), loadReplyMap(List.of(msg)));
    }

    private ChatViews.MessageView persist(SiteAuthService.AuthUser user, Long convId, String clientMsgId,
                                          String kind, String content, String imageUrl, MultipartFile file,
                                          Long replyToId) {
        ChatMessage existing = messageMapper.selectOne(new LambdaQueryWrapper<ChatMessage>()
                .eq(ChatMessage::getConversationId, convId)
                .eq(ChatMessage::getClientMsgId, clientMsgId));
        if (existing != null) {
            if (!existing.getSenderPid().equals(user.pid()) || !existing.getKind().equals(kind)) {
                throw new BizException("消息 ID 冲突");
            }
            return toView(existing, Map.of(), loadReplyMap(List.of(existing)));
        }

        ChatMessage replyTarget = null;
        if (replyToId != null && replyToId > 0) {
            replyTarget = messageMapper.selectById(replyToId);
            if (replyTarget == null || !convId.equals(replyTarget.getConversationId())) {
                throw new BizException("引用的原消息不存在");
            }
        }

        ChatMessage message = new ChatMessage();
        message.setConversationId(convId);
        message.setSenderPid(user.pid());
        message.setSenderName(user.nickname());
        message.setSenderAvatar(user.avatarUrl());
        message.setKind(kind);
        message.setContent("image".equals(kind) ? "" : content);
        message.setImageUrl("image".equals(kind) ? imageUrl : null);
        message.setReplyToId(replyTarget == null ? null : replyTarget.getId());
        message.setClientMsgId(clientMsgId);
        message.setCreatedAt(LocalDateTime.now());
        messageMapper.insert(message);
        if (file != null) storeFile(message.getId(), file);

        ChatConversation conversation = conversationMapper.selectById(convId);
        if (conversation != null) {
            String preview = switch (kind) {
                case "image" -> "[图片]";
                case "file" -> "[文件] " + content;
                default -> content;
            };
            if (preview.length() > 200) {
                int end = Character.isHighSurrogate(preview.charAt(198)) ? 198 : 199;
                preview = preview.substring(0, end) + "…";
            }
            conversation.setLastMessage(preview);
            conversation.setLastMessageAt(message.getCreatedAt());
            conversation.setUpdatedAt(message.getCreatedAt());
            conversationMapper.updateById(conversation);
        }

        Map<Long, ChatMessage> replyMap = replyTarget == null ? Map.of() : Map.of(replyTarget.getId(), replyTarget);
        ChatViews.MessageView view = toView(message, Map.of(), replyMap);
        Set<String> pids = new LinkedHashSet<>(memberMapper.selectList(new LambdaQueryWrapper<ChatMember>()
                .eq(ChatMember::getConversationId, convId)).stream()
                .map(ChatMember::getUserPid).toList());
        publisher.publishEvent(new ChatMessageCreatedEvent(view, pids));
        return view;
    }

    @Transactional
    public void markRead(SiteAuthService.AuthUser user, Long conversationId, Long messageId) {
        requireWhitelisted(user.pid());
        ChatMember member = findMember(conversationId, user.pid());
        if (member == null) throw new BizException("你不在该会话中");
        if (messageId == null) return;
        ChatMessage message = messageMapper.selectById(messageId);
        if (message == null || !message.getConversationId().equals(conversationId)) {
            throw new BizException("消息不属于该会话");
        }
        long current = member.getLastReadMessageId() == null ? 0 : member.getLastReadMessageId();
        if (messageId > current) {
            int updated = memberMapper.update(null, new LambdaUpdateWrapper<ChatMember>()
                    .eq(ChatMember::getId, member.getId()).lt(ChatMember::getLastReadMessageId, messageId)
                    .set(ChatMember::getLastReadMessageId, messageId));
            if (updated > 0) {
                Set<String> pids = new LinkedHashSet<>(memberMapper.selectList(new LambdaQueryWrapper<ChatMember>()
                        .eq(ChatMember::getConversationId, conversationId)).stream()
                        .map(ChatMember::getUserPid).toList());
                publisher.publishEvent(new ChatReadEvent(conversationId, user.pid(), user.nickname(), messageId, pids));
            }
        }
    }

    public String uploadImage(SiteAuthService.AuthUser user, MultipartFile file) {
        requireWhitelisted(user.pid());
        return storage.toInlineUrl(storage.uploadChatImage(file));
    }

    private Map<Long, ChatMessage> loadReplyMap(List<ChatMessage> rows) {
        Set<Long> ids = rows.stream()
                .map(ChatMessage::getReplyToId)
                .filter(id -> id != null && id > 0)
                .collect(Collectors.toSet());
        if (ids.isEmpty()) return Map.of();
        return messageMapper.selectBatchIds(ids).stream()
                .collect(Collectors.toMap(ChatMessage::getId, Function.identity(), (a, b) -> a));
    }

    private ChatViews.ReplyPreview toReplyPreview(ChatMessage target) {
        if (target == null) return null;
        boolean recalled = target.getRecalledAt() != null;
        String text = "";
        if (!recalled) {
            text = switch (target.getKind() == null ? "text" : target.getKind()) {
                case "image" -> "[图片]";
                case "file" -> "[文件] " + (target.getContent() == null ? "" : target.getContent());
                default -> target.getContent() == null ? "" : target.getContent();
            };
            if (text.length() > 120) {
                int end = Character.isHighSurrogate(text.charAt(118)) ? 118 : 119;
                text = text.substring(0, end) + "…";
            }
        }
        return new ChatViews.ReplyPreview(
                target.getId(), target.getSenderPid(), target.getSenderName(),
                target.getKind(), text, recalled);
    }

    private ChatViews.MessageView toView(ChatMessage message, Map<String, String> liveAvatars,
                                         Map<Long, ChatMessage> replyMap) {
        String rawAvatar = liveAvatars.getOrDefault(message.getSenderPid(), message.getSenderAvatar());
        boolean recalled = message.getRecalledAt() != null;
        ChatViews.ReplyPreview reply = message.getReplyToId() == null ? null
                : toReplyPreview(replyMap.get(message.getReplyToId()));
        return new ChatViews.MessageView(
                message.getId(), message.getConversationId(), message.getSenderPid(),
                message.getSenderName(), storage.toInlineAvatarThumb(rawAvatar), message.getKind(),
                recalled ? "" : message.getContent(),
                recalled ? null : storage.toInlineUrl(message.getImageUrl()),
                message.getClientMsgId(), message.getCreatedAt(),
                message.getReplyToId(), reply, recalled, message.getRecalledAt());
    }
}
