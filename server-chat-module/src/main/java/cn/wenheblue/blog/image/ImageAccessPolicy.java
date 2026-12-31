package cn.wenheblue.blog.image;

import cn.wenheblue.blog.chat.domain.ChatMember;
import cn.wenheblue.blog.chat.domain.ChatMemberMapper;
import cn.wenheblue.blog.chat.domain.ChatWhitelistMapper;
import cn.wenheblue.blog.config.BlogProperties;
import cn.wenheblue.blog.image.domain.ImageAsset;
import cn.wenheblue.blog.image.domain.ImageReference;
import cn.wenheblue.blog.image.domain.ImageReferenceMapper;
import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import org.springframework.stereotype.Component;

import java.util.List;
import java.util.Objects;
import java.util.Set;
import java.util.stream.Collectors;

/**
 * 图片访问授权策略：
 * - 上传者本人有权访问自己上传且未软删除的图片
 * - 聊天会话成员继承有效 CHAT_MESSAGE 引用的读取权限（白名单移除或退出群聊后即时失效）
 */
@Component
public class ImageAccessPolicy {

    private final BlogProperties properties;
    private final ChatWhitelistMapper whitelistMapper;
    private final ChatMemberMapper memberMapper;
    private final ImageReferenceMapper referenceMapper;

    public ImageAccessPolicy(BlogProperties properties,
                             ChatWhitelistMapper whitelistMapper,
                             ChatMemberMapper memberMapper,
                             ImageReferenceMapper referenceMapper) {
        this.properties = properties;
        this.whitelistMapper = whitelistMapper;
        this.memberMapper = memberMapper;
        this.referenceMapper = referenceMapper;
    }

    public boolean isUserActiveForImages(String userPid) {
        if (userPid == null || userPid.isBlank()) return false;
        if (properties.getChat().isRequireWhitelist()) {
            return whitelistMapper.selectById(userPid) != null;
        }
        return true;
    }

    public boolean canAccess(String userPid, ImageAsset asset) {
        if (asset == null || asset.getDeletedAt() != null || !isUserActiveForImages(userPid)) {
            return false;
        }
        if (Objects.equals(userPid, asset.getOwnerId())) {
            return true;
        }
        List<ImageReference> refs = referenceMapper.selectList(new LambdaQueryWrapper<ImageReference>()
                .eq(ImageReference::getImageId, asset.getId())
                .eq(ImageReference::getRefType, ImageReference.REF_CHAT_MESSAGE)
                .isNull(ImageReference::getDeletedAt));
        if (refs.isEmpty()) return false;

        Set<Long> convIds = refs.stream()
                .map(ImageReference::getScopeId)
                .filter(Objects::nonNull)
                .map(s -> {
                    try { return Long.parseLong(s); } catch (NumberFormatException e) { return null; }
                })
                .filter(Objects::nonNull)
                .collect(Collectors.toSet());
        if (convIds.isEmpty()) return false;

        return memberMapper.selectCount(new LambdaQueryWrapper<ChatMember>()
                .eq(ChatMember::getUserPid, userPid)
                .in(ChatMember::getConversationId, convIds)) > 0;
    }
}
