package cn.wenheblue.blog.chat.event;

import cn.wenheblue.blog.chat.dto.ChatViews;

public record ChatUpdateEvent(ChatViews.ReleaseInfo release) {
}
