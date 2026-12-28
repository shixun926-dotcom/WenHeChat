package cn.wenheblue.blog.chat.domain;

import com.baomidou.mybatisplus.annotation.IdType;
import com.baomidou.mybatisplus.annotation.TableId;
import com.baomidou.mybatisplus.annotation.TableName;

import java.time.LocalDateTime;

@TableName("chat_push_device")
public class ChatPushDevice {
    @TableId(type = IdType.AUTO)
    private Long id;
    private String userPid;
    private String platform;
    private String tokenKind;
    private String deviceToken;
    private String environment;
    private LocalDateTime updatedAt;

    public Long getId() { return id; }
    public void setId(Long id) { this.id = id; }
    public String getUserPid() { return userPid; }
    public void setUserPid(String userPid) { this.userPid = userPid; }
    public String getPlatform() { return platform; }
    public void setPlatform(String platform) { this.platform = platform; }
    public String getTokenKind() { return tokenKind; }
    public void setTokenKind(String tokenKind) { this.tokenKind = tokenKind; }
    public String getDeviceToken() { return deviceToken; }
    public void setDeviceToken(String deviceToken) { this.deviceToken = deviceToken; }
    public String getEnvironment() { return environment; }
    public void setEnvironment(String environment) { this.environment = environment; }
    public LocalDateTime getUpdatedAt() { return updatedAt; }
    public void setUpdatedAt(LocalDateTime updatedAt) { this.updatedAt = updatedAt; }
}
