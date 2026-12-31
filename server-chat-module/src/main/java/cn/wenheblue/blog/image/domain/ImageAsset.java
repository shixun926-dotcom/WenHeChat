package cn.wenheblue.blog.image.domain;

import com.baomidou.mybatisplus.annotation.IdType;
import com.baomidou.mybatisplus.annotation.TableId;
import com.baomidou.mybatisplus.annotation.TableName;

import java.time.LocalDateTime;

@TableName("image_asset")
public class ImageAsset {

    public static final String MODE_NORMAL = "NORMAL";
    public static final String MODE_ORIGINAL = "ORIGINAL";

    public static final String STATUS_PENDING = "PENDING";
    public static final String STATUS_PROCESSING = "PROCESSING";
    public static final String STATUS_READY = "READY";
    public static final String STATUS_FAILED = "FAILED";

    @TableId(type = IdType.INPUT)
    private String id;
    private String ownerId;
    private String clientRequestId;
    private String uploadMode;
    private String originalFilename;
    private String sourceMime;
    private Long sourceSizeBytes;
    private String sourceSha256;
    private Integer sourceWidth;
    private Integer sourceHeight;
    private String stagingKey;
    private String status;
    private String failureCode;
    private Integer attemptCount;
    private LocalDateTime nextRetryAt;
    private LocalDateTime leaseExpiresAt;
    private LocalDateTime deletedAt;
    private LocalDateTime createdAt;
    private LocalDateTime updatedAt;

    public String getId() { return id; }
    public void setId(String id) { this.id = id; }
    public String getOwnerId() { return ownerId; }
    public void setOwnerId(String ownerId) { this.ownerId = ownerId; }
    public String getClientRequestId() { return clientRequestId; }
    public void setClientRequestId(String clientRequestId) { this.clientRequestId = clientRequestId; }
    public String getUploadMode() { return uploadMode; }
    public void setUploadMode(String uploadMode) { this.uploadMode = uploadMode; }
    public String getOriginalFilename() { return originalFilename; }
    public void setOriginalFilename(String originalFilename) { this.originalFilename = originalFilename; }
    public String getSourceMime() { return sourceMime; }
    public void setSourceMime(String sourceMime) { this.sourceMime = sourceMime; }
    public Long getSourceSizeBytes() { return sourceSizeBytes; }
    public void setSourceSizeBytes(Long sourceSizeBytes) { this.sourceSizeBytes = sourceSizeBytes; }
    public String getSourceSha256() { return sourceSha256; }
    public void setSourceSha256(String sourceSha256) { this.sourceSha256 = sourceSha256; }
    public Integer getSourceWidth() { return sourceWidth; }
    public void setSourceWidth(Integer sourceWidth) { this.sourceWidth = sourceWidth; }
    public Integer getSourceHeight() { return sourceHeight; }
    public void setSourceHeight(Integer sourceHeight) { this.sourceHeight = sourceHeight; }
    public String getStagingKey() { return stagingKey; }
    public void setStagingKey(String stagingKey) { this.stagingKey = stagingKey; }
    public String getStatus() { return status; }
    public void setStatus(String status) { this.status = status; }
    public String getFailureCode() { return failureCode; }
    public void setFailureCode(String failureCode) { this.failureCode = failureCode; }
    public Integer getAttemptCount() { return attemptCount; }
    public void setAttemptCount(Integer attemptCount) { this.attemptCount = attemptCount; }
    public LocalDateTime getNextRetryAt() { return nextRetryAt; }
    public void setNextRetryAt(LocalDateTime nextRetryAt) { this.nextRetryAt = nextRetryAt; }
    public LocalDateTime getLeaseExpiresAt() { return leaseExpiresAt; }
    public void setLeaseExpiresAt(LocalDateTime leaseExpiresAt) { this.leaseExpiresAt = leaseExpiresAt; }
    public LocalDateTime getDeletedAt() { return deletedAt; }
    public void setDeletedAt(LocalDateTime deletedAt) { this.deletedAt = deletedAt; }
    public LocalDateTime getCreatedAt() { return createdAt; }
    public void setCreatedAt(LocalDateTime createdAt) { this.createdAt = createdAt; }
    public LocalDateTime getUpdatedAt() { return updatedAt; }
    public void setUpdatedAt(LocalDateTime updatedAt) { this.updatedAt = updatedAt; }
}
