package cn.wenheblue.blog.chat.domain;

import com.baomidou.mybatisplus.annotation.IdType;
import com.baomidou.mybatisplus.annotation.TableId;
import com.baomidou.mybatisplus.annotation.TableName;

import java.time.LocalDateTime;

@TableName("chat_member")
public class ChatMember {

    @TableId(type = IdType.AUTO)
    private Long id;
    private Long conversationId;
    private String userPid;
    private String role;
    private String nicknameInGroup;
    private String remark;
    private Integer muted;
    private Integer pinned;
    private Integer savedToContacts;
    private Integer showMemberNicknames;
    private Long clearedBeforeMsgId;
    private Long lastReadMessageId;
    private LocalDateTime joinedAt;

    public Long getId() { return id; }
    public void setId(Long id) { this.id = id; }
    public Long getConversationId() { return conversationId; }
    public void setConversationId(Long conversationId) { this.conversationId = conversationId; }
    public String getUserPid() { return userPid; }
    public void setUserPid(String userPid) { this.userPid = userPid; }
    public String getRole() { return role; }
    public void setRole(String role) { this.role = role; }
    public String getNicknameInGroup() { return nicknameInGroup; }
    public void setNicknameInGroup(String nicknameInGroup) { this.nicknameInGroup = nicknameInGroup; }
    public String getRemark() { return remark; }
    public void setRemark(String remark) { this.remark = remark; }
    public Integer getMuted() { return muted; }
    public void setMuted(Integer muted) { this.muted = muted; }
    public boolean mutedFlag() { return muted != null && muted != 0; }
    public Integer getPinned() { return pinned; }
    public void setPinned(Integer pinned) { this.pinned = pinned; }
    public boolean pinnedFlag() { return pinned != null && pinned != 0; }
    public Integer getSavedToContacts() { return savedToContacts; }
    public void setSavedToContacts(Integer savedToContacts) { this.savedToContacts = savedToContacts; }
    public boolean savedToContactsFlag() { return savedToContacts != null && savedToContacts != 0; }
    public Integer getShowMemberNicknames() { return showMemberNicknames; }
    public void setShowMemberNicknames(Integer showMemberNicknames) { this.showMemberNicknames = showMemberNicknames; }
    public boolean showMemberNicknamesFlag() { return showMemberNicknames == null || showMemberNicknames != 0; }
    public Long getClearedBeforeMsgId() { return clearedBeforeMsgId; }
    public void setClearedBeforeMsgId(Long clearedBeforeMsgId) { this.clearedBeforeMsgId = clearedBeforeMsgId; }
    public Long getLastReadMessageId() { return lastReadMessageId; }
    public void setLastReadMessageId(Long lastReadMessageId) { this.lastReadMessageId = lastReadMessageId; }
    public LocalDateTime getJoinedAt() { return joinedAt; }
    public void setJoinedAt(LocalDateTime joinedAt) { this.joinedAt = joinedAt; }
}
