package cn.wenheblue.blog.chat;

import cn.wenheblue.blog.chat.domain.ChatConversation;
import cn.wenheblue.blog.chat.domain.ChatConversationMapper;
import cn.wenheblue.blog.chat.domain.ChatMember;
import cn.wenheblue.blog.chat.domain.ChatMemberMapper;
import cn.wenheblue.blog.chat.domain.ChatMessage;
import cn.wenheblue.blog.chat.domain.ChatMessageMapper;
import cn.wenheblue.blog.chat.domain.ChatOrgGroup;
import cn.wenheblue.blog.chat.domain.ChatOrgGroupMapper;
import cn.wenheblue.blog.chat.domain.ChatSticker;
import cn.wenheblue.blog.chat.domain.ChatStickerMapper;
import cn.wenheblue.blog.chat.domain.ChatWhitelist;
import cn.wenheblue.blog.chat.domain.ChatWhitelistMapper;
import cn.wenheblue.blog.chat.domain.ChatWsTicket;
import cn.wenheblue.blog.chat.domain.ChatWsTicketMapper;
import cn.wenheblue.blog.chat.dto.ChatViews;
import cn.wenheblue.blog.chat.event.ChatConversationUpdatedEvent;
import cn.wenheblue.blog.chat.event.ChatMessageCreatedEvent;
import cn.wenheblue.blog.chat.event.ChatMessageRecalledEvent;
import cn.wenheblue.blog.chat.event.ChatOrgChangedEvent;
import cn.wenheblue.blog.chat.event.ChatReadEvent;
import cn.wenheblue.blog.common.BizException;
import cn.wenheblue.blog.config.BlogProperties;
import cn.wenheblue.blog.domain.GameUser;
import cn.wenheblue.blog.domain.GameUserMapper;
import cn.wenheblue.blog.image.ImageService;
import cn.wenheblue.blog.image.ImageViews;
import cn.wenheblue.blog.image.domain.ImageAsset;
import cn.wenheblue.blog.image.domain.ImageReference;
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
import java.text.Collator;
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

    private static final int MAX_STICKERS_PER_USER = 100;

    private final ChatConversationMapper conversationMapper;
    private final ChatMemberMapper memberMapper;
    private final ChatMessageMapper messageMapper;
    private final ChatWhitelistMapper whitelistMapper;
    private final ChatOrgGroupMapper orgGroupMapper;
    private final ChatStickerMapper stickerMapper;
    private final ChatWsTicketMapper ticketMapper;
    private final GameUserMapper userMapper;
    private final SiteAuthService auth;
    private final OssStorageService storage;
    private final BlogProperties properties;
    private final ApplicationEventPublisher publisher;
    private final RedisStateStore redis;
    private final ImageService imageService;

    public ChatService(ChatConversationMapper conversationMapper, ChatMemberMapper memberMapper,
                       ChatMessageMapper messageMapper, ChatWhitelistMapper whitelistMapper,
                       ChatOrgGroupMapper orgGroupMapper, ChatStickerMapper stickerMapper,
                       ChatWsTicketMapper ticketMapper, GameUserMapper userMapper, SiteAuthService auth,
                       OssStorageService storage, BlogProperties properties, ApplicationEventPublisher publisher,
                       RedisStateStore redis, ImageService imageService) {
        this.conversationMapper = conversationMapper;
        this.memberMapper = memberMapper;
        this.messageMapper = messageMapper;
        this.whitelistMapper = whitelistMapper;
        this.orgGroupMapper = orgGroupMapper;
        this.stickerMapper = stickerMapper;
        this.ticketMapper = ticketMapper;
        this.userMapper = userMapper;
        this.auth = auth;
        this.storage = storage;
        this.properties = properties;
        this.publisher = publisher;
        this.redis = redis;
        this.imageService = imageService;
    }

    /* ---------- 白名单与票据 ---------- */

    /**
     * 聊天准入判定。
     * 默认所有站点注册用户（非游客、有密码）均可使用聊天，实现与网站账号完全互通；
     * 需要收紧为内部白名单时，将 blog.chat.require-whitelist 设为 true。
     */
    public boolean isWhitelisted(String pid) {
        if (pid == null || pid.isBlank()) return false;
        GameUser user = userMapper.selectById(pid);
        if (user == null || user.isGuest() || user.isDeactivated()) return false;
        if (whitelistMapper.selectById(pid) != null) return true;
        if (properties.getChat().isRequireWhitelist()) return false;
        return user.getPasswordHash() != null && !user.getPasswordHash().isBlank();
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
            long cleared = member.getClearedBeforeMsgId() == null ? 0 : member.getClearedBeforeMsgId();
            long floor = Math.max(lastRead, cleared);
            total += messageMapper.selectCount(new LambdaQueryWrapper<ChatMessage>()
                    .eq(ChatMessage::getConversationId, member.getConversationId())
                    .ne(ChatMessage::getSenderPid, pid)
                    .isNull(ChatMessage::getRecalledAt)
                    .gt(ChatMessage::getId, floor));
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
        if (target == null || target.isGuest() || target.isDeactivated()) {
            throw new BizException(target != null && target.isDeactivated() ? "该用户已注销" : "找不到该用户");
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
        Long gid = u.getOrgGroupId();
        String gName = null;
        if (gid != null) {
            ChatOrgGroup g = orgGroupMapper.selectById(gid);
            if (g != null) gName = g.getName();
            else gid = null;
        }
        return new ChatViews.UserProfileView(
                u.getPid(), u.getName(), storage.toInlineUrl(u.getAvatarUrl()),
                u.getBio(), u.getGender(), u.getRegion(),
                u.getCreatedAt(), u.getLastSeenAt(), chatId, hint, self, gid, gName);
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
        Map<Long, ChatOrgGroup> groups = loadOrgGroupMap();
        return whitelistMapper.selectList(null).stream()
                .map(row -> {
                    GameUser u = userMapper.selectById(row.getUserPid());
                    if (u == null || u.isGuest() || u.isDeactivated()) {
                        return new ChatViews.WhitelistView(row.getUserPid(), "已注销", row.getCreatedAt());
                    }
                    ChatOrgGroup g = u.getOrgGroupId() == null ? null : groups.get(u.getOrgGroupId());
                    return new ChatViews.WhitelistView(u.getPid(), u.getName(), storage.toInlineAvatarThumb(u.getAvatarUrl()),
                            u.getBio(), u.getGender(), u.getRegion(), row.getCreatedAt(), u.getLastSeenAt(),
                            g == null ? null : g.getId(), g == null ? null : g.getName(),
                            g == null || g.getSortOrder() == null ? Integer.MAX_VALUE : g.getSortOrder());
                })
                .toList();
    }

    /** 供 App 按账号、昵称、地区或分组名搜索联系人；按管理员分组顺序排序，过滤已注销与游客账号。 */
    public List<ChatViews.WhitelistView> listContacts(SiteAuthService.AuthUser user, String query) {
        requireWhitelisted(user.pid());
        String q = query == null ? "" : query.trim().toLowerCase(Locale.ROOT);
        List<ChatOrgGroup> orderedGroups = loadOrderedOrgGroups();
        Map<Long, ChatOrgGroup> groupById = new LinkedHashMap<>();
        Map<Long, Integer> groupRank = new LinkedHashMap<>();
        for (int i = 0; i < orderedGroups.size(); i++) {
            ChatOrgGroup g = orderedGroups.get(i);
            groupById.put(g.getId(), g);
            groupRank.put(g.getId(), i);
        }

        LambdaQueryWrapper<GameUser> wrapper = new LambdaQueryWrapper<GameUser>()
                .eq(GameUser::getIsGuest, 0)
                .isNull(GameUser::getDeactivatedAt)
                .isNotNull(GameUser::getPasswordHash)
                .ne(GameUser::getPasswordHash, "")
                .ne(GameUser::getPid, user.pid())
                .orderByAsc(GameUser::getName);
        if (restricted()) wrapper.inSql(GameUser::getPid, "SELECT user_pid FROM chat_whitelist");
        List<GameUser> all = userMapper.selectList(wrapper);

        return all.stream()
                .filter(u -> {
                    if (q.isEmpty()) return true;
                    ChatOrgGroup g = u.getOrgGroupId() == null ? null : groupById.get(u.getOrgGroupId());
                    String gName = g == null ? "" : g.getName();
                    return containsIgnoreCase(u.getName(), q)
                            || containsIgnoreCase(u.getUsername(), q)
                            || containsIgnoreCase(u.getRegion(), q)
                            || containsIgnoreCase(gName, q);
                })
                .map(u -> {
                    ChatOrgGroup g = u.getOrgGroupId() == null ? null : groupById.get(u.getOrgGroupId());
                    int rank = g == null ? Integer.MAX_VALUE : groupRank.getOrDefault(g.getId(), Integer.MAX_VALUE);
                    return new ChatViews.WhitelistView(
                            u.getPid(), u.getName(), storage.toInlineAvatarThumb(u.getAvatarUrl()),
                            u.getBio(), u.getGender(), u.getRegion(), u.getCreatedAt(), u.getLastSeenAt(),
                            g == null ? null : g.getId(), g == null ? null : g.getName(), rank);
                })
                .sorted((a, b) -> {
                    int cmp = Integer.compare(a.groupOrder(), b.groupOrder());
                    if (cmp != 0) return cmp;
                    return compareChinese(a.name(), b.name());
                })
                .limit(200)
                .toList();
    }

    public List<ChatViews.OrgGroupView> listOrgGroupsForUser(SiteAuthService.AuthUser user) {
        requireWhitelisted(user.pid());
        return buildOrgGroupViews();
    }

    /* ---------- 管理端：企业通讯录有序分组 & 员工管理（分组指派 / 注销用户） ---------- */

    public List<ChatViews.OrgGroupView> listOrgGroups(String adminToken) {
        requireAdmin(adminToken);
        return buildOrgGroupViews();
    }

    @Transactional
    public ChatViews.OrgGroupView createOrgGroup(String adminToken, String rawName) {
        requireAdmin(adminToken);
        String name = normalizeGroupName(rawName);
        if (orgGroupMapper.selectCount(new LambdaQueryWrapper<ChatOrgGroup>()
                .eq(ChatOrgGroup::getName, name)) > 0) {
            throw new BizException("分组名称已存在");
        }
        List<ChatOrgGroup> existing = loadOrderedOrgGroups();
        int nextOrder = existing.isEmpty() ? 1 : (existing.get(existing.size() - 1).getSortOrder() == null
                ? existing.size() + 1 : existing.get(existing.size() - 1).getSortOrder() + 1);
        ChatOrgGroup row = new ChatOrgGroup();
        row.setName(name);
        row.setSortOrder(nextOrder);
        LocalDateTime now = LocalDateTime.now();
        row.setCreatedAt(now);
        row.setUpdatedAt(now);
        orgGroupMapper.insert(row);
        publisher.publishEvent(new ChatOrgChangedEvent());
        return new ChatViews.OrgGroupView(row.getId(), row.getName(), row.getSortOrder(), 0L);
    }

    @Transactional
    public ChatViews.OrgGroupView renameOrgGroup(String adminToken, long groupId, String rawName) {
        requireAdmin(adminToken);
        ChatOrgGroup existing = orgGroupMapper.selectById(groupId);
        if (existing == null) throw new BizException("找不到该分组");
        String name = normalizeGroupName(rawName);
        if (orgGroupMapper.selectCount(new LambdaQueryWrapper<ChatOrgGroup>()
                .eq(ChatOrgGroup::getName, name)
                .ne(ChatOrgGroup::getId, groupId)) > 0) {
            throw new BizException("分组名称已存在");
        }
        existing.setName(name);
        existing.setUpdatedAt(LocalDateTime.now());
        orgGroupMapper.updateById(existing);
        publisher.publishEvent(new ChatOrgChangedEvent());
        long members = countActiveUsersInGroup(groupId);
        return new ChatViews.OrgGroupView(existing.getId(), existing.getName(),
                existing.getSortOrder() == null ? 0 : existing.getSortOrder(), members);
    }

    @Transactional
    public List<ChatViews.OrgGroupView> reorderOrgGroups(String adminToken, List<Long> groupIds) {
        requireAdmin(adminToken);
        List<ChatOrgGroup> all = loadOrderedOrgGroups();
        if (groupIds == null || groupIds.isEmpty()) {
            return buildOrgGroupViews();
        }
        Map<Long, ChatOrgGroup> byId = all.stream()
                .collect(Collectors.toMap(ChatOrgGroup::getId, Function.identity(), (a, b) -> a, LinkedHashMap::new));
        List<ChatOrgGroup> ordered = new ArrayList<>();
        Set<Long> seen = new LinkedHashSet<>();
        for (Long id : groupIds) {
            if (id != null && byId.containsKey(id) && seen.add(id)) {
                ordered.add(byId.get(id));
            }
        }
        for (ChatOrgGroup g : all) {
            if (seen.add(g.getId())) ordered.add(g);
        }
        LocalDateTime now = LocalDateTime.now();
        for (int i = 0; i < ordered.size(); i++) {
            ChatOrgGroup g = ordered.get(i);
            g.setSortOrder(i + 1);
            g.setUpdatedAt(now);
            orgGroupMapper.updateById(g);
        }
        publisher.publishEvent(new ChatOrgChangedEvent());
        return buildOrgGroupViews();
    }

    @Transactional
    public List<ChatViews.OrgGroupView> sortOrgGroupsByInitial(String adminToken) {
        requireAdmin(adminToken);
        List<ChatOrgGroup> all = new ArrayList<>(loadOrderedOrgGroups());
        all.sort((a, b) -> compareChinese(a.getName(), b.getName()));
        LocalDateTime now = LocalDateTime.now();
        for (int i = 0; i < all.size(); i++) {
            ChatOrgGroup g = all.get(i);
            g.setSortOrder(i + 1);
            g.setUpdatedAt(now);
            orgGroupMapper.updateById(g);
        }
        publisher.publishEvent(new ChatOrgChangedEvent());
        return buildOrgGroupViews();
    }

    @Transactional
    public void deleteOrgGroup(String adminToken, long groupId) {
        requireAdmin(adminToken);
        ChatOrgGroup existing = orgGroupMapper.selectById(groupId);
        if (existing == null) return;
        userMapper.update(null, new LambdaUpdateWrapper<GameUser>()
                .eq(GameUser::getOrgGroupId, groupId)
                .set(GameUser::getOrgGroupId, null));
        orgGroupMapper.deleteById(groupId);
        publisher.publishEvent(new ChatOrgChangedEvent());
    }

    public List<ChatViews.AdminUserView> listAdminUsers(String adminToken, String query) {
        requireAdmin(adminToken);
        String q = query == null ? "" : query.trim().toLowerCase(Locale.ROOT);
        List<ChatOrgGroup> orderedGroups = loadOrderedOrgGroups();
        Map<Long, ChatOrgGroup> groupById = new LinkedHashMap<>();
        Map<Long, Integer> groupRank = new LinkedHashMap<>();
        for (int i = 0; i < orderedGroups.size(); i++) {
            ChatOrgGroup g = orderedGroups.get(i);
            groupById.put(g.getId(), g);
            groupRank.put(g.getId(), i);
        }
        Set<String> whitePids = whitelistMapper.selectList(null).stream()
                .map(ChatWhitelist::getUserPid)
                .collect(Collectors.toSet());

        List<GameUser> users = userMapper.selectList(new LambdaQueryWrapper<GameUser>()
                .eq(GameUser::getIsGuest, 0)
                .isNull(GameUser::getDeactivatedAt)
                .isNotNull(GameUser::getPasswordHash)
                .ne(GameUser::getPasswordHash, "")
                .orderByAsc(GameUser::getName));

        return users.stream()
                .filter(u -> {
                    if (q.isEmpty()) return true;
                    ChatOrgGroup g = u.getOrgGroupId() == null ? null : groupById.get(u.getOrgGroupId());
                    String gName = g == null ? "" : g.getName();
                    return containsIgnoreCase(u.getName(), q)
                            || containsIgnoreCase(u.getUsername(), q)
                            || containsIgnoreCase(chatIdOf(u.getPid()), q)
                            || containsIgnoreCase(gName, q);
                })
                .map(u -> toAdminUserView(u, groupById, groupRank, whitePids.contains(u.getPid())))
                .sorted((a, b) -> {
                    int cmp = Integer.compare(a.groupOrder(), b.groupOrder());
                    if (cmp != 0) return cmp;
                    return compareChinese(a.name(), b.name());
                })
                .toList();
    }

    @Transactional
    public ChatViews.AdminUserView assignUserGroup(String adminToken, String pid, Long groupId) {
        requireAdmin(adminToken);
        if (pid == null || pid.isBlank()) throw new BizException("缺少员工标识");
        GameUser user = userMapper.selectById(pid.trim());
        if (user == null || user.isGuest() || user.isDeactivated()) {
            throw new BizException("找不到该员工或账号已注销");
        }
        if (groupId != null) {
            ChatOrgGroup g = orgGroupMapper.selectById(groupId);
            if (g == null) throw new BizException("目标分组不存在");
        }
        userMapper.update(null, new LambdaUpdateWrapper<GameUser>()
                .eq(GameUser::getPid, user.getPid())
                .set(GameUser::getOrgGroupId, groupId));
        user.setOrgGroupId(groupId);
        publisher.publishEvent(new ChatOrgChangedEvent());

        List<ChatOrgGroup> orderedGroups = loadOrderedOrgGroups();
        Map<Long, ChatOrgGroup> groupById = new LinkedHashMap<>();
        Map<Long, Integer> groupRank = new LinkedHashMap<>();
        for (int i = 0; i < orderedGroups.size(); i++) {
            ChatOrgGroup g = orderedGroups.get(i);
            groupById.put(g.getId(), g);
            groupRank.put(g.getId(), i);
        }
        boolean wl = whitelistMapper.selectById(user.getPid()) != null;
        return toAdminUserView(user, groupById, groupRank, wl);
    }

    /** 管理员注销员工账号：软注销并清空凭据与会话、清除白名单/推送/票据并立即踢下线，保留历史消息上下文。 */
    @Transactional
    public void deactivateUser(String adminToken, String pid) {
        requireAdmin(adminToken);
        if (pid == null || pid.isBlank()) throw new BizException("缺少员工标识");
        String targetPid = pid.trim();
        GameUser user = userMapper.selectById(targetPid);
        if (user == null || user.isGuest()) {
            throw new BizException("找不到该员工");
        }
        if (!user.isDeactivated()) {
            userMapper.update(null, new LambdaUpdateWrapper<GameUser>()
                    .eq(GameUser::getPid, targetPid)
                    .set(GameUser::getDeactivatedAt, LocalDateTime.now())
                    .set(GameUser::getPasswordHash, null)
                    .set(GameUser::getUsername, null)
                    .set(GameUser::getToken, null)
                    .set(GameUser::getOrgGroupId, null));
        }
        auth.revokeAllSessions(targetPid);
        whitelistMapper.deleteById(targetPid);
        ticketMapper.delete(new LambdaQueryWrapper<ChatWsTicket>().eq(ChatWsTicket::getUserPid, targetPid));
        if (TransactionSynchronizationManager.isSynchronizationActive()) {
            TransactionSynchronizationManager.registerSynchronization(new TransactionSynchronization() {
                @Override
                public void afterCommit() {
                    publisher.publishEvent(new Revoked(targetPid));
                }
            });
        } else {
            publisher.publishEvent(new Revoked(targetPid));
        }
        publisher.publishEvent(new ChatOrgChangedEvent());
    }

    private List<ChatOrgGroup> loadOrderedOrgGroups() {
        return orgGroupMapper.selectList(new LambdaQueryWrapper<ChatOrgGroup>()
                .orderByAsc(ChatOrgGroup::getSortOrder)
                .orderByAsc(ChatOrgGroup::getId));
    }

    private Map<Long, ChatOrgGroup> loadOrgGroupMap() {
        Map<Long, ChatOrgGroup> map = new LinkedHashMap<>();
        for (ChatOrgGroup g : loadOrderedOrgGroups()) {
            map.put(g.getId(), g);
        }
        return map;
    }

    private List<ChatViews.OrgGroupView> buildOrgGroupViews() {
        List<ChatOrgGroup> groups = loadOrderedOrgGroups();
        if (groups.isEmpty()) return List.of();
        List<GameUser> assigned = userMapper.selectList(new LambdaQueryWrapper<GameUser>()
                .eq(GameUser::getIsGuest, 0)
                .isNull(GameUser::getDeactivatedAt)
                .isNotNull(GameUser::getOrgGroupId));
        Map<Long, Long> counts = assigned.stream()
                .collect(Collectors.groupingBy(GameUser::getOrgGroupId, Collectors.counting()));
        List<ChatViews.OrgGroupView> out = new ArrayList<>(groups.size());
        for (int i = 0; i < groups.size(); i++) {
            ChatOrgGroup g = groups.get(i);
            out.add(new ChatViews.OrgGroupView(
                    g.getId(), g.getName(),
                    g.getSortOrder() == null ? (i + 1) : g.getSortOrder(),
                    counts.getOrDefault(g.getId(), 0L)));
        }
        return out;
    }

    private long countActiveUsersInGroup(long groupId) {
        return userMapper.selectCount(new LambdaQueryWrapper<GameUser>()
                .eq(GameUser::getIsGuest, 0)
                .isNull(GameUser::getDeactivatedAt)
                .eq(GameUser::getOrgGroupId, groupId));
    }

    private static String normalizeGroupName(String raw) {
        String name = raw == null ? "" : raw.trim();
        if (name.isEmpty() || name.length() > 40 || name.chars().anyMatch(Character::isISOControl)) {
            throw new BizException("分组名称需 1–40 字且不能包含控制字符");
        }
        return name;
    }

    private static int compareChinese(String a, String b) {
        String sa = a == null ? "" : a.trim();
        String sb = b == null ? "" : b.trim();
        Collator collator = Collator.getInstance(Locale.CHINA);
        int cmp = collator.compare(sa, sb);
        return cmp != 0 ? cmp : sa.compareToIgnoreCase(sb);
    }

    private static boolean containsIgnoreCase(String value, String lowerQuery) {
        return value != null && value.toLowerCase(Locale.ROOT).contains(lowerQuery);
    }

    private static String chatIdOf(String pid) {
        String compact = pid == null ? "" : pid.replace("-", "");
        return compact.isEmpty() ? "" : "WH-" + compact.substring(0, Math.min(8, compact.length())).toUpperCase(Locale.ROOT);
    }

    private ChatViews.AdminUserView toAdminUserView(GameUser u, Map<Long, ChatOrgGroup> groupById,
                                                    Map<Long, Integer> groupRank, boolean whitelisted) {
        ChatOrgGroup g = u.getOrgGroupId() == null ? null : groupById.get(u.getOrgGroupId());
        int rank = g == null ? Integer.MAX_VALUE : groupRank.getOrDefault(g.getId(), Integer.MAX_VALUE);
        return new ChatViews.AdminUserView(
                u.getPid(), u.getName(), storage.toInlineAvatarThumb(u.getAvatarUrl()),
                chatIdOf(u.getPid()), maskAccount(u.getUsername()),
                g == null ? null : g.getId(), g == null ? null : g.getName(), rank,
                whitelisted, u.getCreatedAt(), u.getLastSeenAt());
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
            int pinCmp = Boolean.compare(b.pinned(), a.pinned());
            if (pinCmp != 0) return pinCmp;
            if (a.lastMessageAt() == null && b.lastMessageAt() == null) return Long.compare(b.id(), a.id());
            if (a.lastMessageAt() == null) return 1;
            if (b.lastMessageAt() == null) return -1;
            return b.lastMessageAt().compareTo(a.lastMessageAt());
        });
        return views;
    }

    public ChatViews.ConversationView getConversation(SiteAuthService.AuthUser user, long conversationId) {
        requireWhitelisted(user.pid());
        ChatMember member = findMember(conversationId, user.pid());
        if (member == null) throw new BizException("你不在该会话中");
        ChatConversation conv = conversationMapper.selectById(conversationId);
        if (conv == null) throw new BizException("会话不存在");
        return conversationView(conv, user.pid(), member);
    }

    @Transactional
    public ChatViews.ConversationView updateGroup(SiteAuthService.AuthUser user, long conversationId,
                                                  ChatViews.UpdateGroupRequest request) {
        requireWhitelisted(user.pid());
        if (request == null) throw new BizException("请提供要修改的群信息");
        ChatMember me = findMember(conversationId, user.pid());
        if (me == null) throw new BizException("你不在该群聊中");
        ChatConversation conv = conversationMapper.selectById(conversationId);
        if (conv == null || !"group".equals(conv.getType())) throw new BizException("仅支持修改群聊信息");

        String actorName = displayMemberName(me, user.nickname());
        boolean changed = false;
        LocalDateTime now = LocalDateTime.now();

        if (request.name() != null) {
            String nextName = request.name().trim();
            if (nextName.isEmpty() || nextName.length() > 80 || nextName.chars().anyMatch(Character::isISOControl)) {
                throw new BizException("群聊名称需 1–80 字且不能包含控制字符");
            }
            if (!nextName.equals(conv.getName())) {
                conv.setName(nextName);
                conv.setUpdatedAt(now);
                conversationMapper.updateById(conv);
                insertSystemMessage(user, conv, actorName + " 修改群名为「" + nextName + "」");
                changed = true;
            }
        }

        if (request.announcement() != null) {
            String nextAnn = request.announcement().trim();
            if (nextAnn.length() > 500) {
                throw new BizException("群公告不能超过 500 字");
            }
            String prevAnn = conv.getAnnouncement() == null ? "" : conv.getAnnouncement().trim();
            if (!nextAnn.equals(prevAnn)) {
                conversationMapper.update(null, new LambdaUpdateWrapper<ChatConversation>()
                        .eq(ChatConversation::getId, conversationId)
                        .set(ChatConversation::getAnnouncement, nextAnn.isEmpty() ? null : nextAnn)
                        .set(ChatConversation::getAnnouncementAt, nextAnn.isEmpty() ? null : now)
                        .set(ChatConversation::getAnnouncementBy, nextAnn.isEmpty() ? null : actorName)
                        .set(ChatConversation::getUpdatedAt, now));
                conv.setAnnouncement(nextAnn.isEmpty() ? null : nextAnn);
                conv.setAnnouncementAt(nextAnn.isEmpty() ? null : now);
                conv.setAnnouncementBy(nextAnn.isEmpty() ? null : actorName);
                if (!nextAnn.isEmpty()) {
                    insertSystemMessage(user, conv, "【群公告】" + actorName + "：" + nextAnn);
                } else {
                    insertSystemMessage(user, conv, actorName + " 清空了群公告");
                }
                changed = true;
            }
        }

        if (request.inviteConfirm() != null) {
            if (!isGroupOwner(conv, me)) {
                throw new BizException("仅群主可修改进群确认设置");
            }
            int flag = Boolean.TRUE.equals(request.inviteConfirm()) ? 1 : 0;
            if (!Objects.equals(conv.getInviteConfirm(), flag)) {
                conversationMapper.update(null, new LambdaUpdateWrapper<ChatConversation>()
                        .eq(ChatConversation::getId, conversationId)
                        .set(ChatConversation::getInviteConfirm, flag)
                        .set(ChatConversation::getUpdatedAt, now));
                conv.setInviteConfirm(flag);
                insertSystemMessage(user, conv, flag == 1 ? actorName + " 开启了「进群需要群主确认」"
                        : actorName + " 关闭了「进群需要群主确认」");
                changed = true;
            }
        }

        if (changed) {
            broadcastConversationUpdated(conversationId, memberPidSet(conversationId), "group_updated");
        }
        ChatConversation fresh = conversationMapper.selectById(conversationId);
        return conversationView(fresh == null ? conv : fresh, user.pid(), findMember(conversationId, user.pid()));
    }

    @Transactional
    public ChatViews.ConversationView updateMemberPreferences(SiteAuthService.AuthUser user, long conversationId,
                                                              ChatViews.UpdateMemberPrefsRequest request) {
        requireWhitelisted(user.pid());
        if (request == null) throw new BizException("请提供要更新的设置");
        ChatMember me = findMember(conversationId, user.pid());
        if (me == null) throw new BizException("你不在该会话中");
        ChatConversation conv = conversationMapper.selectById(conversationId);
        if (conv == null) throw new BizException("会话不存在");

        LambdaUpdateWrapper<ChatMember> update = new LambdaUpdateWrapper<ChatMember>()
                .eq(ChatMember::getId, me.getId());
        boolean changed = false;
        boolean groupNickChanged = false;

        if (request.nicknameInGroup() != null) {
            String nick = request.nicknameInGroup().trim();
            if (nick.length() > 32 || nick.chars().anyMatch(Character::isISOControl)) {
                throw new BizException("本群昵称不能超过 32 字且不能包含控制字符");
            }
            update.set(ChatMember::getNicknameInGroup, nick.isEmpty() ? null : nick);
            changed = true;
            groupNickChanged = true;
        }
        if (request.remark() != null) {
            String remark = request.remark().trim();
            if (remark.length() > 60 || remark.chars().anyMatch(Character::isISOControl)) {
                throw new BizException("备注不能超过 60 字且不能包含控制字符");
            }
            update.set(ChatMember::getRemark, remark.isEmpty() ? null : remark);
            changed = true;
        }
        if (request.muted() != null) {
            update.set(ChatMember::getMuted, Boolean.TRUE.equals(request.muted()) ? 1 : 0);
            changed = true;
        }
        if (request.pinned() != null) {
            update.set(ChatMember::getPinned, Boolean.TRUE.equals(request.pinned()) ? 1 : 0);
            changed = true;
        }
        if (request.savedToContacts() != null) {
            update.set(ChatMember::getSavedToContacts, Boolean.TRUE.equals(request.savedToContacts()) ? 1 : 0);
            changed = true;
        }
        if (request.showMemberNicknames() != null) {
            update.set(ChatMember::getShowMemberNicknames, Boolean.TRUE.equals(request.showMemberNicknames()) ? 1 : 0);
            changed = true;
        }
        if (changed) {
            memberMapper.update(null, update);
            Set<String> targets = groupNickChanged ? memberPidSet(conversationId) : Set.of(user.pid());
            broadcastConversationUpdated(conversationId, targets, "prefs_updated");
        }
        return conversationView(conv, user.pid(), findMember(conversationId, user.pid()));
    }

    @Transactional
    public ChatViews.ConversationView addGroupMembers(SiteAuthService.AuthUser user, long conversationId,
                                                      List<String> rawPids) {
        requireWhitelisted(user.pid());
        ChatMember me = findMember(conversationId, user.pid());
        if (me == null) throw new BizException("你不在该群聊中");
        ChatConversation conv = conversationMapper.selectById(conversationId);
        if (conv == null || !"group".equals(conv.getType())) throw new BizException("仅群聊支持添加成员");
        if (conv.isInviteConfirmEnabled() && !isGroupOwner(conv, me)) {
            throw new BizException("已开启「进群需要群主确认」，请联系群主添加成员");
        }
        List<String> incoming = rawPids == null ? List.of()
                : rawPids.stream().filter(p -> p != null && !p.isBlank()).map(String::trim).distinct().toList();
        if (incoming.isEmpty()) throw new BizException("请选择要添加的成员");

        List<ChatMember> existingMembers = memberMapper.selectList(new LambdaQueryWrapper<ChatMember>()
                .eq(ChatMember::getConversationId, conversationId));
        Set<String> existingPids = existingMembers.stream().map(ChatMember::getUserPid).collect(Collectors.toSet());
        List<String> toAdd = incoming.stream().filter(p -> !existingPids.contains(p)).toList();
        if (toAdd.isEmpty()) {
            return conversationView(conv, user.pid(), me);
        }
        if (existingMembers.size() + toAdd.size() > properties.getChat().getMaxMembers()) {
            throw new BizException("群成员数量超出上限");
        }
        List<String> addedNames = new ArrayList<>();
        for (String pid : toAdd) {
            requireWhitelisted(pid);
            SiteAuthService.AuthUser u = auth.userByPid(pid);
            if (u == null) throw new BizException("成员账号不存在");
            addedNames.add(u.nickname());
        }
        long latestId = latestMessageId(conversationId);
        for (String pid : toAdd) {
            insertMember(conversationId, pid, "member", latestId);
        }
        String actorName = displayMemberName(me, user.nickname());
        insertSystemMessage(user, conv, actorName + " 邀请 " + String.join("、", addedNames) + " 加入群聊");
        broadcastConversationUpdated(conversationId, memberPidSet(conversationId), "members_added");
        ChatConversation fresh = conversationMapper.selectById(conversationId);
        return conversationView(fresh == null ? conv : fresh, user.pid(), findMember(conversationId, user.pid()));
    }

    @Transactional
    public ChatViews.ConversationView removeGroupMember(SiteAuthService.AuthUser user, long conversationId,
                                                        String targetPid) {
        requireWhitelisted(user.pid());
        ChatMember me = findMember(conversationId, user.pid());
        if (me == null) throw new BizException("你不在该群聊中");
        ChatConversation conv = conversationMapper.selectById(conversationId);
        if (conv == null || !"group".equals(conv.getType())) throw new BizException("仅群聊支持移出成员");
        if (!isGroupOwner(conv, me)) throw new BizException("仅群主可移出群成员");
        if (targetPid == null || targetPid.isBlank()) throw new BizException("缺少成员标识");
        if (user.pid().equals(targetPid)) throw new BizException("不能移出自己，请使用退出群聊");

        ChatMember target = findMember(conversationId, targetPid);
        if (target == null) throw new BizException("该成员不在群聊中");
        SiteAuthService.AuthUser targetUser = auth.userByPid(targetPid);
        String targetName = displayMemberName(target, targetUser == null ? "成员" : targetUser.nickname());

        Set<String> notifyPids = memberPidSet(conversationId);
        memberMapper.deleteById(target.getId());
        String actorName = displayMemberName(me, user.nickname());
        insertSystemMessage(user, conv, actorName + " 将 " + targetName + " 移出了群聊");
        broadcastConversationUpdated(conversationId, notifyPids, "member_removed");
        ChatConversation fresh = conversationMapper.selectById(conversationId);
        return conversationView(fresh == null ? conv : fresh, user.pid(), findMember(conversationId, user.pid()));
    }

    @Transactional
    public ChatViews.ConversationView clearConversationHistory(SiteAuthService.AuthUser user, long conversationId) {
        requireWhitelisted(user.pid());
        ChatMember me = findMember(conversationId, user.pid());
        if (me == null) throw new BizException("你不在该会话中");
        ChatConversation conv = conversationMapper.selectById(conversationId);
        if (conv == null) throw new BizException("会话不存在");
        long latestId = latestMessageId(conversationId);
        long prevCleared = me.getClearedBeforeMsgId() == null ? 0L : me.getClearedBeforeMsgId();
        long prevRead = me.getLastReadMessageId() == null ? 0L : me.getLastReadMessageId();
        long nextCleared = Math.max(prevCleared, latestId);
        long nextRead = Math.max(prevRead, latestId);
        memberMapper.update(null, new LambdaUpdateWrapper<ChatMember>()
                .eq(ChatMember::getId, me.getId())
                .set(ChatMember::getClearedBeforeMsgId, nextCleared)
                .set(ChatMember::getLastReadMessageId, nextRead));
        return conversationView(conv, user.pid(), findMember(conversationId, user.pid()));
    }

    @Transactional
    public void leaveGroup(SiteAuthService.AuthUser user, long conversationId) {
        requireWhitelisted(user.pid());
        ChatMember me = findMember(conversationId, user.pid());
        if (me == null) throw new BizException("你不在该群聊中");
        ChatConversation conv = conversationMapper.selectById(conversationId);
        if (conv == null || !"group".equals(conv.getType())) throw new BizException("仅群聊支持退出");

        String actorName = displayMemberName(me, user.nickname());
        boolean wasOwner = isGroupOwner(conv, me);
        Set<String> allBefore = memberPidSet(conversationId);
        memberMapper.deleteById(me.getId());

        List<ChatMember> remaining = memberMapper.selectList(new LambdaQueryWrapper<ChatMember>()
                .eq(ChatMember::getConversationId, conversationId)
                .orderByAsc(ChatMember::getJoinedAt)
                .orderByAsc(ChatMember::getId));
        if (remaining.isEmpty()) {
            messageMapper.delete(new LambdaQueryWrapper<ChatMessage>()
                    .eq(ChatMessage::getConversationId, conversationId));
            conversationMapper.deleteById(conversationId);
            broadcastConversationUpdated(conversationId, allBefore, "group_left");
            return;
        }
        if (wasOwner) {
            ChatMember nextOwner = remaining.get(0);
            memberMapper.update(null, new LambdaUpdateWrapper<ChatMember>()
                    .eq(ChatMember::getId, nextOwner.getId())
                    .set(ChatMember::getRole, "owner"));
            conversationMapper.update(null, new LambdaUpdateWrapper<ChatConversation>()
                    .eq(ChatConversation::getId, conversationId)
                    .set(ChatConversation::getOwnerPid, nextOwner.getUserPid())
                    .set(ChatConversation::getUpdatedAt, LocalDateTime.now()));
            conv.setOwnerPid(nextOwner.getUserPid());
        }
        insertSystemMessage(user, conv, actorName + " 退出了群聊");
        broadcastConversationUpdated(conversationId, allBefore, "group_left");
    }

    /* ---------- 自定义表情包 ---------- */

    public List<ChatViews.StickerView> listStickers(SiteAuthService.AuthUser user) {
        requireWhitelisted(user.pid());
        return stickerMapper.selectList(new LambdaQueryWrapper<ChatSticker>()
                .eq(ChatSticker::getUserPid, user.pid())
                .orderByDesc(ChatSticker::getId))
                .stream()
                .map(s -> new ChatViews.StickerView(
                        s.getId(), s.getName(), storage.toInlineUrl(s.getImageUrl()), s.getCreatedAt()))
                .toList();
    }

    @Transactional
    public ChatViews.StickerView uploadSticker(SiteAuthService.AuthUser user, MultipartFile file, String rawName) {
        requireWhitelisted(user.pid());
        long count = stickerMapper.selectCount(new LambdaQueryWrapper<ChatSticker>()
                .eq(ChatSticker::getUserPid, user.pid()));
        if (count >= MAX_STICKERS_PER_USER) {
            throw new BizException("自定义表情包数量已达上限（" + MAX_STICKERS_PER_USER + " 个）");
        }
        String url = storage.toInlineUrl(storage.uploadChatImage(file));
        String name = normalizeStickerName(rawName, file == null ? null : file.getOriginalFilename());
        ChatSticker row = new ChatSticker();
        row.setUserPid(user.pid());
        row.setName(name);
        row.setImageUrl(url);
        row.setCreatedAt(LocalDateTime.now());
        stickerMapper.insert(row);
        return new ChatViews.StickerView(row.getId(), row.getName(), storage.toInlineUrl(row.getImageUrl()), row.getCreatedAt());
    }

    @Transactional
    public ChatViews.StickerView saveStickerFromUrl(SiteAuthService.AuthUser user, String rawUrl, String rawName) {
        requireWhitelisted(user.pid());
        String trimmed = rawUrl == null ? "" : rawUrl.trim();
        if (trimmed.isEmpty() || !storage.isManagedChatImageUrl(trimmed)) {
            throw new BizException("仅支持收藏本站聊天图片作为表情包");
        }
        String inline = storage.toInlineUrl(trimmed);
        ChatSticker existing = stickerMapper.selectOne(new LambdaQueryWrapper<ChatSticker>()
                .eq(ChatSticker::getUserPid, user.pid())
                .eq(ChatSticker::getImageUrl, inline)
                .last("LIMIT 1"));
        if (existing != null) {
            return new ChatViews.StickerView(existing.getId(), existing.getName(),
                    storage.toInlineUrl(existing.getImageUrl()), existing.getCreatedAt());
        }
        long count = stickerMapper.selectCount(new LambdaQueryWrapper<ChatSticker>()
                .eq(ChatSticker::getUserPid, user.pid()));
        if (count >= MAX_STICKERS_PER_USER) {
            throw new BizException("自定义表情包数量已达上限（" + MAX_STICKERS_PER_USER + " 个）");
        }
        ChatSticker row = new ChatSticker();
        row.setUserPid(user.pid());
        row.setName(normalizeStickerName(rawName, null));
        row.setImageUrl(inline);
        row.setCreatedAt(LocalDateTime.now());
        stickerMapper.insert(row);
        return new ChatViews.StickerView(row.getId(), row.getName(), storage.toInlineUrl(row.getImageUrl()), row.getCreatedAt());
    }

    @Transactional
    public void deleteSticker(SiteAuthService.AuthUser user, long stickerId) {
        requireWhitelisted(user.pid());
        ChatSticker existing = stickerMapper.selectById(stickerId);
        if (existing == null || !user.pid().equals(existing.getUserPid())) {
            throw new BizException("找不到该表情包");
        }
        stickerMapper.deleteById(stickerId);
    }

    private static String normalizeStickerName(String rawName, String originalFilename) {
        String candidate = rawName == null ? "" : rawName.trim();
        if (candidate.isEmpty() && originalFilename != null) {
            String base = originalFilename.replace('\\', '/');
            base = base.substring(base.lastIndexOf('/') + 1);
            int dot = base.lastIndexOf('.');
            if (dot > 0) base = base.substring(0, dot);
            candidate = base.trim();
        }
        candidate = candidate.replaceAll("\\p{Cntrl}", "");
        if (candidate.length() > 60) candidate = candidate.substring(0, 60);
        return candidate.isEmpty() ? null : candidate;
    }

    private boolean isGroupOwner(ChatConversation conv, ChatMember member) {
        return member != null && ("owner".equals(member.getRole()) || Objects.equals(conv.getOwnerPid(), member.getUserPid()));
    }

    private static String displayMemberName(ChatMember member, String fallback) {
        if (member != null && member.getNicknameInGroup() != null && !member.getNicknameInGroup().isBlank()) {
            return member.getNicknameInGroup().trim();
        }
        return fallback == null ? "" : fallback;
    }

    private long latestMessageId(long conversationId) {
        ChatMessage latest = messageMapper.selectOne(new LambdaQueryWrapper<ChatMessage>()
                .eq(ChatMessage::getConversationId, conversationId)
                .orderByDesc(ChatMessage::getId)
                .last("LIMIT 1"));
        return latest == null || latest.getId() == null ? 0L : latest.getId();
    }

    private Set<String> memberPidSet(long conversationId) {
        return new LinkedHashSet<>(memberMapper.selectList(new LambdaQueryWrapper<ChatMember>()
                .eq(ChatMember::getConversationId, conversationId)).stream()
                .map(ChatMember::getUserPid).toList());
    }

    private void broadcastConversationUpdated(long conversationId, Set<String> pids, String reason) {
        if (pids == null || pids.isEmpty()) return;
        publisher.publishEvent(new ChatConversationUpdatedEvent(conversationId, pids, reason));
    }

    private void insertSystemMessage(SiteAuthService.AuthUser actor, ChatConversation conv, String text) {
        String content = text == null ? "" : text.trim();
        if (content.isEmpty()) return;
        if (content.length() > 500) content = content.substring(0, 499) + "…";
        ChatMessage message = new ChatMessage();
        message.setConversationId(conv.getId());
        message.setSenderPid(actor.pid());
        message.setSenderName(actor.nickname());
        message.setSenderAvatar(actor.avatarUrl());
        message.setKind("system");
        message.setContent(content);
        message.setClientMsgId("sys-" + UUID.randomUUID().toString().replace("-", ""));
        LocalDateTime now = LocalDateTime.now();
        message.setCreatedAt(now);
        messageMapper.insert(message);

        String preview = content.length() > 200 ? content.substring(0, 199) + "…" : content;
        conversationMapper.update(null, new LambdaUpdateWrapper<ChatConversation>()
                .eq(ChatConversation::getId, conv.getId())
                .set(ChatConversation::getLastMessage, preview)
                .set(ChatConversation::getLastMessageAt, now)
                .set(ChatConversation::getUpdatedAt, now));
        conv.setLastMessage(preview);
        conv.setLastMessageAt(now);

        ChatViews.MessageView view = toView(message, Map.of(), Map.of(), Map.of());
        publisher.publishEvent(new ChatMessageCreatedEvent(view, memberPidSet(conv.getId())));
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
        insertMember(conversationId, pid, role, 0L);
    }

    private void insertMember(Long conversationId, String pid, String role, long initialReadId) {
        ChatMember member = new ChatMember();
        member.setConversationId(conversationId);
        member.setUserPid(pid);
        member.setRole(role);
        member.setMuted(0);
        member.setPinned(0);
        member.setSavedToContacts(0);
        member.setShowMemberNicknames(1);
        member.setClearedBeforeMsgId(0L);
        member.setLastReadMessageId(initialReadId);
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
                .eq(ChatMember::getConversationId, conversation.getId())
                .orderByAsc(ChatMember::getJoinedAt)
                .orderByAsc(ChatMember::getId));
        List<ChatViews.MemberView> memberViews = new ArrayList<>();
        for (ChatMember member : members) {
            SiteAuthService.AuthUser u = auth.userByPid(member.getUserPid());
            if (u != null) {
                long readId = member.getLastReadMessageId() == null ? 0L : member.getLastReadMessageId();
                String gNick = (member.getNicknameInGroup() == null || member.getNicknameInGroup().isBlank())
                        ? null : member.getNicknameInGroup().trim();
                memberViews.add(new ChatViews.MemberView(u.pid(), u.nickname(),
                        storage.toInlineAvatarThumb(u.avatarUrl()), member.getRole(), readId, gNick));
            }
        }
        String remark = (viewerMember == null || viewerMember.getRemark() == null || viewerMember.getRemark().isBlank())
                ? null : viewerMember.getRemark().trim();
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
        if (remark != null) {
            displayName = remark;
        }
        long unread = 0;
        String lastMessage = conversation.getLastMessage();
        LocalDateTime lastMessageAt = conversation.getLastMessageAt();
        if (viewerMember != null) {
            long lastRead = viewerMember.getLastReadMessageId() == null ? 0L : viewerMember.getLastReadMessageId();
            long cleared = viewerMember.getClearedBeforeMsgId() == null ? 0L : viewerMember.getClearedBeforeMsgId();
            long floor = Math.max(lastRead, cleared);
            unread = messageMapper.selectCount(new LambdaQueryWrapper<ChatMessage>()
                    .eq(ChatMessage::getConversationId, conversation.getId())
                    .ne(ChatMessage::getSenderPid, viewerPid)
                    .isNull(ChatMessage::getRecalledAt)
                    .gt(ChatMessage::getId, floor));
            if (cleared > 0) {
                ChatMessage visibleLatest = messageMapper.selectOne(new LambdaQueryWrapper<ChatMessage>()
                        .eq(ChatMessage::getConversationId, conversation.getId())
                        .gt(ChatMessage::getId, cleared)
                        .orderByDesc(ChatMessage::getId)
                        .last("LIMIT 1"));
                if (visibleLatest == null) {
                    lastMessage = null;
                }
            }
        }
        String myRole = viewerMember == null || viewerMember.getRole() == null ? "member" : viewerMember.getRole();
        String myNickInGroup = (viewerMember == null || viewerMember.getNicknameInGroup() == null
                || viewerMember.getNicknameInGroup().isBlank()) ? null : viewerMember.getNicknameInGroup().trim();
        return new ChatViews.ConversationView(
                conversation.getId(), conversation.getType(), conversation.getName(),
                displayName, avatarUrl, lastMessage, lastMessageAt, unread, memberViews,
                conversation.getOwnerPid(), conversation.getAnnouncement(),
                conversation.getAnnouncementAt(), conversation.getAnnouncementBy(),
                conversation.isInviteConfirmEnabled(), myRole, myNickInGroup, remark,
                viewerMember != null && viewerMember.mutedFlag(),
                viewerMember != null && viewerMember.pinnedFlag(),
                viewerMember != null && viewerMember.savedToContactsFlag(),
                viewerMember == null || viewerMember.showMemberNicknamesFlag());
    }

    private static String pairKey(String a, String b) {
        return a.compareTo(b) < 0 ? a + "|" + b : b + "|" + a;
    }

    /* ---------- 消息 ---------- */

    public ChatViews.MessagePage listMessages(SiteAuthService.AuthUser user, Long conversationId,
                                               Long beforeId, Integer size) {
        requireWhitelisted(user.pid());
        if (conversationId == null) throw new BizException("缺少会话 ID");
        ChatMember me = findMember(conversationId, user.pid());
        if (me == null) throw new BizException("你不在该会话中");
        long clearedBefore = me.getClearedBeforeMsgId() == null ? 0L : me.getClearedBeforeMsgId();
        int limit = size == null ? properties.getChat().getHistoryLimit() : Math.max(1, Math.min(size, 100));
        LambdaQueryWrapper<ChatMessage> query = new LambdaQueryWrapper<ChatMessage>()
                .eq(ChatMessage::getConversationId, conversationId)
                .orderByDesc(ChatMessage::getId)
                .last("LIMIT " + (limit + 1));
        if (beforeId != null && beforeId > 0) query.lt(ChatMessage::getId, beforeId);
        if (clearedBefore > 0) query.gt(ChatMessage::getId, clearedBefore);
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
        Map<String, String> groupNickMap = new LinkedHashMap<>();
        ChatConversation conv = conversationMapper.selectById(conversationId);
        boolean isGroup = conv != null && "group".equals(conv.getType());
        for (ChatMember m : memberMapper.selectList(new LambdaQueryWrapper<ChatMember>()
                .eq(ChatMember::getConversationId, conversationId))) {
            readCursors.put(m.getUserPid(), m.getLastReadMessageId() == null ? 0L : m.getLastReadMessageId());
            if (isGroup && m.getNicknameInGroup() != null && !m.getNicknameInGroup().isBlank()) {
                groupNickMap.put(m.getUserPid(), m.getNicknameInGroup().trim());
            }
        }
        Map<String, ImageViews.ImageAssetSummary> imageSummaries = imageService.summarizeBatch(
                rows.stream().map(ChatMessage::getImageAssetId).filter(Objects::nonNull).toList());
        return new ChatViews.MessagePage(
                rows.stream().map(m -> toView(m, liveAvatars, replyMap, groupNickMap, imageSummaries)).toList(),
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
        String imageAssetId = request.imageAssetId() == null ? null : request.imageAssetId().trim();
        if (imageAssetId != null && imageAssetId.isEmpty()) imageAssetId = null;
        String clientMsgId = request.clientMsgId() == null ? "" : request.clientMsgId().trim();
        if (clientMsgId.isEmpty()) throw new BizException("缺少客户端消息 ID");

        if ("text".equals(kind)) {
            if (content.isEmpty()) throw new BizException("消息内容不能为空");
        } else if ("image".equals(kind)) {
            if (imageAssetId != null) {
                ImageAsset asset = imageService.requireReadyForReference(user.pid(), imageAssetId);
                imageAssetId = asset.getId();
                imageUrl = "/api/images/" + asset.getId() + "/preview";
            } else if (imageUrl.isEmpty() || !storage.isManagedChatImageUrl(imageUrl)) {
                throw new BizException("图片地址不合法");
            }
            content = content.length() > 200 ? content.substring(0, 200) : content;
        } else if ("sticker".equals(kind)) {
            imageAssetId = null;
            if (imageUrl.isEmpty() || !storage.isManagedChatImageUrl(imageUrl)) {
                throw new BizException("图片地址不合法");
            }
            content = content.length() > 200 ? content.substring(0, 200) : content;
        } else if ("video".equals(kind)) {
            imageAssetId = null;
            if (imageUrl.isEmpty() || !storage.isManagedChatMediaUrl(imageUrl)) {
                throw new BizException("视频地址不合法");
            }
            content = content.length() > 60 ? content.substring(0, 60) : content;
        } else if ("voice".equals(kind)) {
            imageAssetId = null;
            if (imageUrl.isEmpty() || !storage.isManagedChatMediaUrl(imageUrl)) {
                throw new BizException("语音地址不合法");
            }
            content = content.length() > 20 ? content.substring(0, 20) : content;
        } else {
            throw new BizException("不支持的消息类型");
        }

        return persist(user, request.conversationId(), clientMsgId, kind, content, imageUrl, imageAssetId, null, request.replyToId());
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
        return persist(user, conversationId, clientId.trim(), "file", name, null, null, file, replyToId);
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
        if ("system".equals(msg.getKind())) {
            throw new BizException("系统通知消息不支持撤回");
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

        String prevImageAssetId = msg.getImageAssetId();
        messageMapper.update(null, new LambdaUpdateWrapper<ChatMessage>()
                .eq(ChatMessage::getId, msg.getId())
                .set(ChatMessage::getRecalledAt, now)
                .set(ChatMessage::getContent, "")
                .set(ChatMessage::getImageUrl, null)
                .set(ChatMessage::getImageAssetId, null));
        msg.setRecalledAt(now);
        msg.setContent("");
        msg.setImageUrl(null);
        msg.setImageAssetId(null);

        if (prevImageAssetId != null && !prevImageAssetId.isBlank()) {
            imageService.softDeleteReference(prevImageAssetId, ImageReference.REF_CHAT_MESSAGE, String.valueOf(msg.getId()));
            imageService.softDeleteAssetIfUnreferenced(prevImageAssetId);
        }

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
                                          String kind, String content, String imageUrl, String imageAssetId,
                                          MultipartFile file, Long replyToId) {
        ChatMessage existing = messageMapper.selectOne(new LambdaQueryWrapper<ChatMessage>()
                .eq(ChatMessage::getConversationId, convId)
                .eq(ChatMessage::getClientMsgId, clientMsgId));
        if (existing != null) {
            if (!existing.getSenderPid().equals(user.pid()) || !existing.getKind().equals(kind)) {
                throw new BizException("消息 ID 冲突");
            }
            Map<String, ImageViews.ImageAssetSummary> existingSummary = existing.getImageAssetId() == null
                    ? Map.of() : imageService.summarizeBatch(List.of(existing.getImageAssetId()));
            return toView(existing, Map.of(), loadReplyMap(List.of(existing)), Map.of(), existingSummary);
        }

        ChatMessage replyTarget = null;
        if (replyToId != null && replyToId > 0) {
            replyTarget = messageMapper.selectById(replyToId);
            if (replyTarget == null || !convId.equals(replyTarget.getConversationId())) {
                throw new BizException("引用的原消息不存在");
            }
        }

        ChatConversation conversation = conversationMapper.selectById(convId);
        ChatMember senderMember = findMember(convId, user.pid());
        boolean isGroup = conversation != null && "group".equals(conversation.getType());
        String effectiveSenderName = isGroup ? displayMemberName(senderMember, user.nickname()) : user.nickname();
        boolean isImageOrSticker = "image".equals(kind) || "sticker".equals(kind);
        boolean isMediaUrlKind = isImageOrSticker || "video".equals(kind) || "voice".equals(kind);

        ChatMessage message = new ChatMessage();
        message.setConversationId(convId);
        message.setSenderPid(user.pid());
        message.setSenderName(effectiveSenderName);
        message.setSenderAvatar(user.avatarUrl());
        message.setKind(kind);
        message.setContent(isImageOrSticker ? "" : content);
        message.setImageUrl(isMediaUrlKind ? imageUrl : null);
        message.setImageAssetId("image".equals(kind) ? imageAssetId : null);
        message.setReplyToId(replyTarget == null ? null : replyTarget.getId());
        message.setClientMsgId(clientMsgId);
        message.setCreatedAt(LocalDateTime.now());
        messageMapper.insert(message);
        if ("image".equals(kind) && imageAssetId != null) {
            imageService.addReference(imageAssetId, ImageReference.REF_CHAT_MESSAGE,
                    String.valueOf(message.getId()), String.valueOf(convId));
        }
        if (file != null) storeFile(message.getId(), file);

        if (conversation != null) {
            String preview = switch (kind) {
                case "image" -> "[图片]";
                case "sticker" -> "[动画表情]";
                case "video" -> "[视频]";
                case "voice" -> "[语音]";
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
        Map<String, String> nickMap = isGroup && senderMember != null && senderMember.getNicknameInGroup() != null
                && !senderMember.getNicknameInGroup().isBlank()
                ? Map.of(user.pid(), senderMember.getNicknameInGroup().trim()) : Map.of();
        Map<String, ImageViews.ImageAssetSummary> imgSummary = message.getImageAssetId() == null
                ? Map.of() : imageService.summarizeBatch(List.of(message.getImageAssetId()));
        ChatViews.MessageView view = toView(message, Map.of(), replyMap, nickMap, imgSummary);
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

    public String uploadVideo(SiteAuthService.AuthUser user, MultipartFile file) {
        requireWhitelisted(user.pid());
        return storage.toInlineUrl(storage.uploadChatVideo(file));
    }

    public String uploadVoice(SiteAuthService.AuthUser user, MultipartFile file) {
        requireWhitelisted(user.pid());
        return storage.toInlineUrl(storage.uploadChatVoice(file));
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
                case "sticker" -> "[动画表情]";
                case "video" -> "[视频]";
                case "voice" -> "[语音]";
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
        return toView(message, liveAvatars, replyMap, Map.of(), Map.of());
    }

    private ChatViews.MessageView toView(ChatMessage message, Map<String, String> liveAvatars,
                                         Map<Long, ChatMessage> replyMap, Map<String, String> groupNickMap) {
        return toView(message, liveAvatars, replyMap, groupNickMap, Map.of());
    }

    private ChatViews.MessageView toView(ChatMessage message, Map<String, String> liveAvatars,
                                         Map<Long, ChatMessage> replyMap, Map<String, String> groupNickMap,
                                         Map<String, ImageViews.ImageAssetSummary> imageSummaries) {
        String rawAvatar = liveAvatars.getOrDefault(message.getSenderPid(), message.getSenderAvatar());
        boolean recalled = message.getRecalledAt() != null;
        ChatViews.ReplyPreview reply = message.getReplyToId() == null ? null
                : toReplyPreview(replyMap.get(message.getReplyToId()));
        String senderName = "system".equals(message.getKind())
                ? message.getSenderName()
                : groupNickMap.getOrDefault(message.getSenderPid(), message.getSenderName());
        ImageViews.ImageAssetSummary imgAsset = (!recalled && message.getImageAssetId() != null)
                ? imageSummaries.get(message.getImageAssetId()) : null;
        return new ChatViews.MessageView(
                message.getId(), message.getConversationId(), message.getSenderPid(),
                senderName, storage.toInlineAvatarThumb(rawAvatar), message.getKind(),
                recalled ? "" : message.getContent(),
                recalled ? null : storage.toInlineUrl(message.getImageUrl()),
                message.getClientMsgId(), message.getCreatedAt(),
                message.getReplyToId(), reply, recalled, message.getRecalledAt(), imgAsset);
    }
}
