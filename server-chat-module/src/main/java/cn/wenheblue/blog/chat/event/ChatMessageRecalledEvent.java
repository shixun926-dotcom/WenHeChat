package cn.wenheblue.blog.chat.event;

import java.time.LocalDateTime;
import java.util.Set;

/** 消息撤回成功后发布，WebSocket 通道据此向会话成员实时广播撤回状态。 */
public record ChatMessageRecalledEvent(
        Long conversationId,
        Long messageId,
        String recalledByPid,
        String recalledByName,
        LocalDateTime recalledAt,
        String lastMessage,
        Set<String> memberPids) {
}
