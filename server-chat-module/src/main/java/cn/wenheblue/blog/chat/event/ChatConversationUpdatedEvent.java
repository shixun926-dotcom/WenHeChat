package cn.wenheblue.blog.chat.event;

import java.util.Set;

/** 群名称、群公告、群成员或群设置变更后触发，通知相关在线客户端即时刷新会话与群资料。 */
public record ChatConversationUpdatedEvent(Long conversationId, Set<String> memberPids, String reason) { }
