package cn.wenheblue.blog.image;

import java.util.Map;

/** 高清图片接口 DTO。 */
public final class ImageViews {

    private ImageViews() { }

    public record UploadResponse(
            String imageId,
            String status,
            String mode,
            int width,
            int height,
            long sourceSizeBytes,
            String sourceSha256
    ) { }

    public record VariantView(
            int width,
            int height,
            long sizeBytes,
            String mimeType,
            String sha256,
            String url,
            String downloadUrl
    ) { }

    public record ImageStatusResponse(
            String imageId,
            String status,
            String mode,
            String originalFilename,
            int width,
            int height,
            String failureCode,
            boolean originalAvailable,
            Map<String, VariantView> variants
    ) { }

    public record SignedUrlResponse(
            String imageId,
            String variant,
            String url,
            long expiresAt
    ) { }

    /** 嵌入聊天消息中的紧凑分层图片摘要，前端无需为每条消息发起额外元数据请求。 */
    public record ImageAssetSummary(
            String imageId,
            String status,
            String mode,
            int width,
            int height,
            boolean originalAvailable,
            String thumbnailUrl,
            Integer thumbnailWidth,
            Integer thumbnailHeight,
            String previewUrl,
            Integer previewWidth,
            Integer previewHeight,
            Long previewSizeBytes,
            String originalUrl,
            Long originalSizeBytes,
            String originalSha256,
            String originalFilename
    ) { }
}
