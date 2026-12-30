package cn.wenheblue.blog.chat.event;

import java.util.Set;

/** 会话成员已读游标推进后发布，WebSocket 通道据此广播细粒度已读回执。 */
public record ChatReadEvent(
        Long conversationId,
        String readerPid,
        String readerName,
        Long lastReadMessageId,
        Set<String> memberPids) {
}
