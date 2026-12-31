package cn.wenheblue.blog.image;

import cn.wenheblue.blog.common.ImageApiException;
import cn.wenheblue.blog.config.BlogProperties;
import cn.wenheblue.blog.image.domain.ImageAsset;
import cn.wenheblue.blog.image.domain.ImageAssetMapper;
import cn.wenheblue.blog.image.domain.ImageReference;
import cn.wenheblue.blog.image.domain.ImageReferenceMapper;
import cn.wenheblue.blog.image.domain.ImageVariant;
import cn.wenheblue.blog.image.domain.ImageVariantMapper;
import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.baomidou.mybatisplus.core.conditions.update.LambdaUpdateWrapper;
import jakarta.annotation.PreDestroy;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.context.event.ApplicationReadyEvent;
import org.springframework.context.event.EventListener;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Service;
import org.springframework.transaction.support.TransactionTemplate;

import java.awt.image.BufferedImage;
import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.time.LocalDateTime;
import java.util.List;
import java.util.Set;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.stream.Collectors;

/**
 * 异步衍生图生成工作池与持久化任务恢复引擎：
 * - 有界线程池隔离图片解码/缩放，避免高并发大图耗尽业务线程或内存
 * - 数据库租约防重复消费；服务重启后自动恢复 PENDING 与租约过期的 PROCESSING 任务
 * - 失败按指数退避重试至 maxProcessingAttempts 后置为 FAILED，绝不伪造 READY 或覆盖原图
 * - 普通模式完成后自动删除原始暂存对象；定期回收孤儿与过期软删除对象
 */
@Service
public class ImageProcessingService {

    private static final Logger log = LoggerFactory.getLogger(ImageProcessingService.class);

    private final BlogProperties properties;
    private final ImageAssetMapper assetMapper;
    private final ImageVariantMapper variantMapper;
    private final ImageReferenceMapper referenceMapper;
    private final ImageObjectStore objectStore;
    private final ImageProcessor processor;
    private final TransactionTemplate txTemplate;
    private final ThreadPoolExecutor executor;

    public ImageProcessingService(BlogProperties properties,
                                  ImageAssetMapper assetMapper,
                                  ImageVariantMapper variantMapper,
                                  ImageReferenceMapper referenceMapper,
                                  ImageObjectStore objectStore,
                                  ImageProcessor processor,
                                  TransactionTemplate txTemplate) {
        this.properties = properties;
        this.assetMapper = assetMapper;
        this.variantMapper = variantMapper;
        this.referenceMapper = referenceMapper;
        this.objectStore = objectStore;
        this.processor = processor;
        this.txTemplate = txTemplate;

        BlogProperties.Images cfg = properties.getImages();
        int threads = Math.max(1, cfg.getWorkerThreads());
        int cap = Math.max(4, cfg.getQueueCapacity());
        AtomicInteger seq = new AtomicInteger(1);
        this.executor = new ThreadPoolExecutor(
                threads, threads, 60L, TimeUnit.SECONDS,
                new ArrayBlockingQueue<>(cap),
                r -> {
                    Thread t = new Thread(r, "image-worker-" + seq.getAndIncrement());
                    t.setDaemon(true);
                    return t;
                }
        );
    }

    @PreDestroy
    public void shutdown() {
        executor.shutdownNow();
    }

    /** 将待处理资源提交到有界工作池；若队列满则保持 DB PENDING，由定时扫描器接管。 */
    public void enqueue(String imageId) {
        if (imageId == null || imageId.isBlank()) return;
        try {
            executor.execute(() -> processAsset(imageId));
        } catch (RejectedExecutionException full) {
            log.warn("Image worker queue full, asset={} will be picked up by scheduled recovery", imageId);
        }
    }

    /** 启动后恢复重启前未完成或租约过期的任务。 */
    @EventListener(ApplicationReadyEvent.class)
    public void onReadyRecover() {
        recoverPendingTasks();
    }

    @Scheduled(fixedDelay = 15_000)
    public void recoverPendingTasks() {
        LocalDateTime now = LocalDateTime.now();
        List<ImageAsset> pending = assetMapper.selectList(new LambdaQueryWrapper<ImageAsset>()
                .isNull(ImageAsset::getDeletedAt)
                .and(w -> w.eq(ImageAsset::getStatus, ImageAsset.STATUS_PENDING)
                        .and(n -> n.isNull(ImageAsset::getNextRetryAt).or().le(ImageAsset::getNextRetryAt, now))
                        .or(p -> p.eq(ImageAsset::getStatus, ImageAsset.STATUS_PROCESSING)
                                .lt(ImageAsset::getLeaseExpiresAt, now)))
                .orderByAsc(ImageAsset::getCreatedAt)
                .last("LIMIT 20"));
        for (ImageAsset asset : pending) {
            enqueue(asset.getId());
        }
    }

    /** 定时清理失败暂存文件与已软删除且无任何有效引用的孤儿资源。 */
    @Scheduled(fixedDelay = 300_000)
    public int cleanupExpiredAndOrphans() {
        int cleaned = 0;
        LocalDateTime cutoff = LocalDateTime.now()
                .minusMinutes(Math.max(1, properties.getImages().getOrphanRetentionMinutes()));

        // 1. 清理 FAILED 资源的暂存输入
        List<ImageAsset> failedWithStaging = assetMapper.selectList(new LambdaQueryWrapper<ImageAsset>()
                .eq(ImageAsset::getStatus, ImageAsset.STATUS_FAILED)
                .isNotNull(ImageAsset::getStagingKey));
        for (ImageAsset asset : failedWithStaging) {
            objectStore.delete(asset.getStagingKey());
            assetMapper.update(null, new LambdaUpdateWrapper<ImageAsset>()
                    .eq(ImageAsset::getId, asset.getId())
                    .set(ImageAsset::getStagingKey, null));
            cleaned++;
        }

        // 2. 清理已软删除且无任何有效业务引用的资源（保护仍被其他会话引用的共享文件）
        List<ImageAsset> softDeleted = assetMapper.selectList(new LambdaQueryWrapper<ImageAsset>()
                .isNotNull(ImageAsset::getDeletedAt)
                .le(ImageAsset::getDeletedAt, cutoff)
                .last("LIMIT 50"));
        for (ImageAsset asset : softDeleted) {
            long activeRefs = referenceMapper.selectCount(new LambdaQueryWrapper<ImageReference>()
                    .eq(ImageReference::getImageId, asset.getId())
                    .isNull(ImageReference::getDeletedAt));
            if (activeRefs > 0) continue;
            List<ImageVariant> variants = variantMapper.selectList(new LambdaQueryWrapper<ImageVariant>()
                    .eq(ImageVariant::getImageId, asset.getId()));
            for (ImageVariant v : variants) {
                objectStore.delete(v.getObjectKey());
            }
            if (asset.getStagingKey() != null) {
                objectStore.delete(asset.getStagingKey());
            }
            variantMapper.delete(new LambdaQueryWrapper<ImageVariant>()
                    .eq(ImageVariant::getImageId, asset.getId()));
            referenceMapper.delete(new LambdaQueryWrapper<ImageReference>()
                    .eq(ImageReference::getImageId, asset.getId()));
            assetMapper.deleteById(asset.getId());
            cleaned++;
        }
        return cleaned;
    }

    /** 同步执行一次认领与处理（供工作线程和恢复测试直接调用）。 */
    public boolean processAsset(String imageId) {
        ImageAsset claimed = claimLease(imageId);
        if (claimed == null) return false;

        BlogProperties.Images cfg = properties.getImages();
        Path localCopy = null;
        ImageProcessor.RenderedDerivative thumb = null;
        ImageProcessor.RenderedDerivative preview = null;
        String sourceKey = resolveSourceKey(claimed);
        if (sourceKey == null) {
            markAttemptFailed(claimed, "SOURCE_MISSING", true);
            return false;
        }

        try {
            localCopy = Files.createTempFile("wenhe-img-src-", ".bin");
            try (InputStream in = objectStore.openStream(sourceKey)) {
                Files.copy(in, localCopy, StandardCopyOption.REPLACE_EXISTING);
            }

            ImageProcessor.ProbeResult probe = processor.probe(localCopy, cfg.getMaxDimension(), cfg.getMaxDecodedPixels(), false);
            BufferedImage normalized = processor.decodeAndNormalize(localCopy, probe, cfg.getMaxDimension(), cfg.getMaxDecodedPixels());

            thumb = processor.encodeDerivative(normalized, cfg.getThumbnailMaxEdge(),
                    cfg.getThumbnailQuality(), cfg.getPreferredDerivativeFormat());
            preview = processor.encodeDerivative(normalized, cfg.getPreviewMaxEdge(),
                    cfg.getPreviewQuality(), cfg.getPreferredDerivativeFormat());

            String thumbKey = "images/" + claimed.getId() + "/thumbnail-v1." + thumb.extension();
            String previewKey = "images/" + claimed.getId() + "/preview-v1." + preview.extension();

            ImageObjectStore.StoredObject storedThumb = objectStore.putFile(thumbKey, thumb.file(), thumb.mimeType());
            ImageObjectStore.StoredObject storedPreview = objectStore.putFile(previewKey, preview.file(), preview.mimeType());

            final ImageProcessor.RenderedDerivative finalThumb = thumb;
            final ImageProcessor.RenderedDerivative finalPreview = preview;
            final String stagingToClean = ImageAsset.MODE_NORMAL.equals(claimed.getUploadMode())
                    ? claimed.getStagingKey() : null;

            txTemplate.executeWithoutResult(status -> {
                upsertVariant(claimed.getId(), ImageVariant.KIND_THUMBNAIL, 1, thumbKey,
                        finalThumb.mimeType(), finalThumb.width(), finalThumb.height(),
                        storedThumb.sizeBytes(), storedThumb.sha256());
                upsertVariant(claimed.getId(), ImageVariant.KIND_PREVIEW, 1, previewKey,
                        finalPreview.mimeType(), finalPreview.width(), finalPreview.height(),
                        storedPreview.sizeBytes(), storedPreview.sha256());
                LocalDateTime now = LocalDateTime.now();
                assetMapper.update(null, new LambdaUpdateWrapper<ImageAsset>()
                        .eq(ImageAsset::getId, claimed.getId())
                        .set(ImageAsset::getStatus, ImageAsset.STATUS_READY)
                        .set(ImageAsset::getFailureCode, null)
                        .set(ImageAsset::getLeaseExpiresAt, null)
                        .set(ImageAsset::getNextRetryAt, null)
                        .set(ImageAsset::getStagingKey, null)
                        .set(ImageAsset::getUpdatedAt, now));
            });

            // 普通模式在数据库事务提交 READY 后删除原始暂存对象
            if (stagingToClean != null && !stagingToClean.isBlank()) {
                objectStore.delete(stagingToClean);
            }
            return true;
        } catch (ImageApiException e) {
            boolean terminal = e.getStatus().is4xxClientError();
            log.warn("Image processing rejected asset={} code={} attempt={}",
                    claimed.getId(), e.getFailureCode(), claimed.getAttemptCount());
            markAttemptFailed(claimed, e.getFailureCode(), terminal);
            return false;
        } catch (Exception e) {
            log.warn("Image processing error asset={} attempt={} type={}",
                    claimed.getId(), claimed.getAttemptCount(), e.getClass().getSimpleName());
            markAttemptFailed(claimed, "PROCESSING_ERROR", false);
            return false;
        } finally {
            deleteQuietly(localCopy);
            if (thumb != null) deleteQuietly(thumb.file());
            if (preview != null) deleteQuietly(preview.file());
        }
    }

    private ImageAsset claimLease(String imageId) {
        LocalDateTime now = LocalDateTime.now();
        LocalDateTime leaseUntil = now.plusSeconds(Math.max(15, properties.getImages().getLeaseSeconds()));
        int updated = assetMapper.update(null, new LambdaUpdateWrapper<ImageAsset>()
                .eq(ImageAsset::getId, imageId)
                .isNull(ImageAsset::getDeletedAt)
                .and(w -> w.eq(ImageAsset::getStatus, ImageAsset.STATUS_PENDING)
                        .or(p -> p.eq(ImageAsset::getStatus, ImageAsset.STATUS_PROCESSING)
                                .lt(ImageAsset::getLeaseExpiresAt, now)))
                .set(ImageAsset::getStatus, ImageAsset.STATUS_PROCESSING)
                .set(ImageAsset::getLeaseExpiresAt, leaseUntil)
                .set(ImageAsset::getUpdatedAt, now)
                .setSql("attempt_count = attempt_count + 1"));
        if (updated <= 0) return null;
        return assetMapper.selectById(imageId);
    }

    private String resolveSourceKey(ImageAsset asset) {
        if (ImageAsset.MODE_ORIGINAL.equals(asset.getUploadMode())) {
            ImageVariant orig = variantMapper.selectOne(new LambdaQueryWrapper<ImageVariant>()
                    .eq(ImageVariant::getImageId, asset.getId())
                    .eq(ImageVariant::getKind, ImageVariant.KIND_ORIGINAL)
                    .eq(ImageVariant::getStatus, ImageVariant.STATUS_READY)
                    .orderByDesc(ImageVariant::getVersion)
                    .last("LIMIT 1"));
            return orig == null ? null : orig.getObjectKey();
        }
        return asset.getStagingKey();
    }

    private void upsertVariant(String imageId, String kind, int version, String objectKey,
                               String mimeType, int width, int height, long sizeBytes, String sha256) {
        ImageVariant existing = variantMapper.selectOne(new LambdaQueryWrapper<ImageVariant>()
                .eq(ImageVariant::getImageId, imageId)
                .eq(ImageVariant::getKind, kind)
                .eq(ImageVariant::getVersion, version));
        LocalDateTime now = LocalDateTime.now();
        if (existing != null) {
            variantMapper.update(null, new LambdaUpdateWrapper<ImageVariant>()
                    .eq(ImageVariant::getId, existing.getId())
                    .set(ImageVariant::getObjectKey, objectKey)
                    .set(ImageVariant::getMimeType, mimeType)
                    .set(ImageVariant::getWidth, width)
                    .set(ImageVariant::getHeight, height)
                    .set(ImageVariant::getSizeBytes, sizeBytes)
                    .set(ImageVariant::getSha256, sha256)
                    .set(ImageVariant::getStatus, ImageVariant.STATUS_READY));
            return;
        }
        ImageVariant row = new ImageVariant();
        row.setImageId(imageId);
        row.setKind(kind);
        row.setVersion(version);
        row.setObjectKey(objectKey);
        row.setMimeType(mimeType);
        row.setWidth(width);
        row.setHeight(height);
        row.setSizeBytes(sizeBytes);
        row.setSha256(sha256);
        row.setStatus(ImageVariant.STATUS_READY);
        row.setCreatedAt(now);
        variantMapper.insert(row);
    }

    private void markAttemptFailed(ImageAsset claimed, String failureCode, boolean terminal) {
        int maxAttempts = Math.max(1, properties.getImages().getMaxProcessingAttempts());
        int attempts = claimed.getAttemptCount() == null ? 1 : claimed.getAttemptCount();
        LocalDateTime now = LocalDateTime.now();
        boolean giveUp = terminal || attempts >= maxAttempts;
        if (giveUp) {
            assetMapper.update(null, new LambdaUpdateWrapper<ImageAsset>()
                    .eq(ImageAsset::getId, claimed.getId())
                    .set(ImageAsset::getStatus, ImageAsset.STATUS_FAILED)
                    .set(ImageAsset::getFailureCode, failureCode)
                    .set(ImageAsset::getLeaseExpiresAt, null)
                    .set(ImageAsset::getNextRetryAt, null)
                    .set(ImageAsset::getUpdatedAt, now));
        } else {
            long backoffSec = Math.min(60L, 2L * attempts);
            assetMapper.update(null, new LambdaUpdateWrapper<ImageAsset>()
                    .eq(ImageAsset::getId, claimed.getId())
                    .set(ImageAsset::getStatus, ImageAsset.STATUS_PENDING)
                    .set(ImageAsset::getFailureCode, failureCode)
                    .set(ImageAsset::getLeaseExpiresAt, null)
                    .set(ImageAsset::getNextRetryAt, now.plusSeconds(backoffSec))
                    .set(ImageAsset::getUpdatedAt, now));
        }
    }

    public int getActiveWorkerCount() {
        return executor.getActiveCount();
    }

    public int getMaxPoolSize() {
        return executor.getMaximumPoolSize();
    }

    public Set<String> findKnownObjectKeys() {
        Set<String> keys = variantMapper.selectList(null).stream()
                .map(ImageVariant::getObjectKey)
                .collect(Collectors.toSet());
        for (ImageAsset a : assetMapper.selectList(new LambdaQueryWrapper<ImageAsset>()
                .isNotNull(ImageAsset::getStagingKey))) {
            if (a.getStagingKey() != null) keys.add(a.getStagingKey());
        }
        return keys;
    }

    private static void deleteQuietly(Path p) {
        if (p == null) return;
        try { Files.deleteIfExists(p); } catch (IOException ignored) {}
    }
}
