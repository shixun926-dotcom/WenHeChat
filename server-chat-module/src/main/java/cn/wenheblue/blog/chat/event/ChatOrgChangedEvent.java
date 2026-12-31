package cn.wenheblue.blog.chat.event;

/** 管理员调整通讯录分组、成员归属或注销账号后触发，通知各在线客户端刷新通讯录。 */
public record ChatOrgChangedEvent() { }
