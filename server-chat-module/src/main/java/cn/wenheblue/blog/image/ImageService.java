package cn.wenheblue.blog.image;

import cn.wenheblue.blog.common.ImageApiException;
import cn.wenheblue.blog.config.BlogProperties;
import cn.wenheblue.blog.image.domain.ImageAsset;
import cn.wenheblue.blog.image.domain.ImageAssetMapper;
import cn.wenheblue.blog.image.domain.ImageReference;
import cn.wenheblue.blog.image.domain.ImageReferenceMapper;
import cn.wenheblue.blog.image.domain.ImageVariant;
import cn.wenheblue.blog.image.domain.ImageVariantMapper;
import cn.wenheblue.blog.service.SiteAuthService;
import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.baomidou.mybatisplus.core.conditions.update.LambdaUpdateWrapper;
import org.springframework.dao.DuplicateKeyException;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.transaction.support.TransactionTemplate;
import org.springframework.web.multipart.MultipartFile;

import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.time.Instant;
import java.time.LocalDateTime;
import java.util.ArrayDeque;
import java.util.Base64;
import java.util.Collection;
import java.util.Deque;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.stream.Collectors;

/**
 * 高清图片业务主服务：负责流式上传、幂等校验、权限验证、短时签名与版本读取。
 */
@Service
public class ImageService {

    private final BlogProperties properties;
    private final ImageAssetMapper assetMapper;
    private final ImageVariantMapper variantMapper;
    private final ImageReferenceMapper referenceMapper;
    private final ImageObjectStore objectStore;
    private final ImageProcessor processor;
    private final ImageAccessPolicy accessPolicy;
    private final ImageProcessingService processingService;
    private final TransactionTemplate txTemplate;

    private final ConcurrentHashMap<String, Deque<Long>> rateWindows = new ConcurrentHashMap<>();
    private final ConcurrentHashMap<String, AtomicInteger> activeUploads = new ConcurrentHashMap<>();
    private final byte[] fallbackSigningKey;

    public ImageService(BlogProperties properties,
                        ImageAssetMapper assetMapper,
                        ImageVariantMapper variantMapper,
                        ImageReferenceMapper referenceMapper,
                        ImageObjectStore objectStore,
                        ImageProcessor processor,
                        ImageAccessPolicy accessPolicy,
                        ImageProcessingService processingService,
                        TransactionTemplate txTemplate) {
        this.properties = properties;
        this.assetMapper = assetMapper;
        this.variantMapper = variantMapper;
        this.referenceMapper = referenceMapper;
        this.objectStore = objectStore;
        this.processor = processor;
        this.accessPolicy = accessPolicy;
        this.processingService = processingService;
        this.txTemplate = txTemplate;
        byte[] rnd = new byte[32];
        new SecureRandom().nextBytes(rnd);
        this.fallbackSigningKey = rnd;
    }

    public record OpenedVariant(
            ImageAsset asset,
            ImageVariant variant,
            boolean attachment,
            Path localFile,
            ImageObjectStore objectStore
    ) { }

    /** 流式上传图片，校验大小/魔数/像素上限与幂等键，返回 PROCESSING 句柄并派发异步衍生图任务。 */
    public ImageViews.UploadResponse upload(SiteAuthService.AuthUser user, MultipartFile file,
                                            String rawMode, String rawClientRequestId) {
        if (!accessPolicy.isUserActiveForImages(user.pid())) {
            throw new ImageApiException(HttpStatus.FORBIDDEN, "ACCESS_DENIED", "当前账号无图片上传权限");
        }
        String mode = normalizeMode(rawMode);
        String clientReqId = normalizeClientRequestId(rawClientRequestId);
        if (file == null || file.isEmpty()) {
            throw new ImageApiException(HttpStatus.BAD_REQUEST, "EMPTY_FILE", "请选择要上传的图片");
        }

        BlogProperties.Images cfg = properties.getImages();
        checkRateLimit(user.pid(), cfg.getRateLimitPerMinute());
        AtomicInteger concurrent = activeUploads.computeIfAbsent(user.pid(), k -> new AtomicInteger(0));
        if (concurrent.incrementAndGet() > Math.max(1, cfg.getMaxConcurrentUploadsPerUser())) {
            concurrent.decrementAndGet();
            throw new ImageApiException(HttpStatus.TOO_MANY_REQUESTS, "CONCURRENCY_LIMIT_EXCEEDED",
                    "并发上传过多，请稍后重试");
        }

        Path tmpFile = null;
        try {
            tmpFile = Files.createTempFile("wenhe-upload-", ".tmp");
            StreamedSource streamed = streamToTempWithSha256(file, tmpFile, cfg.getMaxUploadBytes());
            ImageProcessor.ProbeResult probe = processor.probe(tmpFile, cfg.getMaxDimension(), cfg.getMaxDecodedPixels());

            // 幂等检查（仅在当前上传者命名空间内）
            if (clientReqId != null) {
                ImageAsset existing = findByOwnerAndClientRequestId(user.pid(), clientReqId);
                if (existing != null) {
                    return handleIdempotentExisting(existing, mode, streamed.sha256());
                }
            }

            String imageId = UUID.randomUUID().toString();
            String safeName = ImageProcessor.sanitizeFilename(file.getOriginalFilename(), probe.extension());
            String originalKey = null;
            String stagingKey = null;

            if (ImageAsset.MODE_ORIGINAL.equals(mode)) {
                originalKey = "images/" + imageId + "/original";
                ImageObjectStore.StoredObject stored;
                try {
                    stored = objectStore.putFile(originalKey, tmpFile, probe.mimeType());
                } catch (IOException e) {
                    throw new ImageApiException(HttpStatus.SERVICE_UNAVAILABLE, "STORAGE_UNAVAILABLE",
                            "对象存储写入失败，请稍后重试");
                }
                if (stored.sizeBytes() != streamed.sizeBytes() || !streamed.sha256().equals(stored.sha256())) {
                    objectStore.delete(originalKey);
                    throw new ImageApiException(HttpStatus.INTERNAL_SERVER_ERROR, "INTEGRITY_MISMATCH",
                            "原图完整性校验未通过，请重新上传");
                }
            } else {
                stagingKey = "images/_staging/" + imageId + ".src";
                try {
                    objectStore.putFile(stagingKey, tmpFile, probe.mimeType());
                } catch (IOException e) {
                    throw new ImageApiException(HttpStatus.SERVICE_UNAVAILABLE, "STORAGE_UNAVAILABLE",
                            "暂存存储写入失败，请稍后重试");
                }
            }

            LocalDateTime now = LocalDateTime.now();
            ImageAsset asset = new ImageAsset();
            asset.setId(imageId);
            asset.setOwnerId(user.pid());
            asset.setClientRequestId(clientReqId);
            asset.setUploadMode(mode);
            asset.setOriginalFilename(safeName);
            asset.setSourceMime(probe.mimeType());
            asset.setSourceSizeBytes(streamed.sizeBytes());
            asset.setSourceSha256(streamed.sha256());
            asset.setSourceWidth(probe.orientedWidth());
            asset.setSourceHeight(probe.orientedHeight());
            asset.setStagingKey(stagingKey);
            asset.setStatus(ImageAsset.STATUS_PENDING);
            asset.setAttemptCount(0);
            asset.setCreatedAt(now);
            asset.setUpdatedAt(now);

            final String finalOrigKey = originalKey;
            try {
                txTemplate.executeWithoutResult(status -> {
                    assetMapper.insert(asset);
                    if (finalOrigKey != null) {
                        ImageVariant origVar = new ImageVariant();
                        origVar.setImageId(imageId);
                        origVar.setKind(ImageVariant.KIND_ORIGINAL);
                        origVar.setVersion(1);
                        origVar.setObjectKey(finalOrigKey);
                        origVar.setMimeType(probe.mimeType());
                        origVar.setWidth(probe.rawWidth());
                        origVar.setHeight(probe.rawHeight());
                        origVar.setSizeBytes(streamed.sizeBytes());
                        origVar.setSha256(streamed.sha256());
                        origVar.setStatus(ImageVariant.STATUS_READY);
                        origVar.setCreatedAt(now);
                        variantMapper.insert(origVar);
                    }
                });
            } catch (DuplicateKeyException dup) {
                if (originalKey != null) objectStore.delete(originalKey);
                if (stagingKey != null) objectStore.delete(stagingKey);
                if (clientReqId != null) {
                    ImageAsset existing = findByOwnerAndClientRequestId(user.pid(), clientReqId);
                    if (existing != null) {
                        return handleIdempotentExisting(existing, mode, streamed.sha256());
                    }
                }
                throw new ImageApiException(HttpStatus.CONFLICT, "IDEMPOTENCY_CONFLICT", "重复请求冲突");
            } catch (RuntimeException ex) {
                if (originalKey != null) objectStore.delete(originalKey);
                if (stagingKey != null) objectStore.delete(stagingKey);
                throw ex;
            }

            processingService.enqueue(imageId);
            return new ImageViews.UploadResponse(
                    imageId, ImageAsset.STATUS_PROCESSING, mode,
                    probe.orientedWidth(), probe.orientedHeight(),
                    streamed.sizeBytes(), streamed.sha256()
            );
        } catch (IOException e) {
            throw new ImageApiException(HttpStatus.BAD_REQUEST, "UPLOAD_IO_ERROR", "读取上传图片失败");
        } finally {
            concurrent.decrementAndGet();
            if (tmpFile != null) {
                try { Files.deleteIfExists(tmpFile); } catch (IOException ignored) {}
            }
        }
    }

    /** 查询图片处理状态及当前用户有权访问的版本元数据。 */
    public ImageViews.ImageStatusResponse getStatus(SiteAuthService.AuthUser user, String imageId) {
        ImageAsset asset = requireAccessibleAsset(user.pid(), imageId);
        List<ImageVariant> readyVariants = variantMapper.selectList(new LambdaQueryWrapper<ImageVariant>()
                .eq(ImageVariant::getImageId, asset.getId())
                .eq(ImageVariant::getStatus, ImageVariant.STATUS_READY)
                .orderByDesc(ImageVariant::getVersion));

        Map<String, ImageVariant> latestByKind = new LinkedHashMap<>();
        for (ImageVariant v : readyVariants) {
            latestByKind.putIfAbsent(v.getKind(), v);
        }

        Map<String, ImageViews.VariantView> variants = new LinkedHashMap<>();
        if (ImageAsset.STATUS_READY.equals(asset.getStatus())) {
            ImageVariant thumb = latestByKind.get(ImageVariant.KIND_THUMBNAIL);
            if (thumb != null) {
                variants.put("thumbnail", new ImageViews.VariantView(
                        thumb.getWidth(), thumb.getHeight(), thumb.getSizeBytes(),
                        thumb.getMimeType(), thumb.getSha256(),
                        "/api/images/" + asset.getId() + "/thumbnail", null));
            }
            ImageVariant preview = latestByKind.get(ImageVariant.KIND_PREVIEW);
            if (preview != null) {
                variants.put("preview", new ImageViews.VariantView(
                        preview.getWidth(), preview.getHeight(), preview.getSizeBytes(),
                        preview.getMimeType(), preview.getSha256(),
                        "/api/images/" + asset.getId() + "/preview", null));
            }
        }

        boolean origAvailable = ImageAsset.MODE_ORIGINAL.equals(asset.getUploadMode())
                && latestByKind.containsKey(ImageVariant.KIND_ORIGINAL);
        if (origAvailable) {
            ImageVariant orig = latestByKind.get(ImageVariant.KIND_ORIGINAL);
            variants.put("original", new ImageViews.VariantView(
                    orig.getWidth(), orig.getHeight(), orig.getSizeBytes(),
                    orig.getMimeType(), orig.getSha256(),
                    "/api/images/" + asset.getId() + "/original",
                    "/api/images/" + asset.getId() + "/original"));
        }

        String visibleStatus = ImageAsset.STATUS_PENDING.equals(asset.getStatus())
                ? ImageAsset.STATUS_PROCESSING : asset.getStatus();
        return new ImageViews.ImageStatusResponse(
                asset.getId(), visibleStatus, asset.getUploadMode(), asset.getOriginalFilename(),
                asset.getSourceWidth(), asset.getSourceHeight(), asset.getFailureCode(),
                origAvailable, variants);
    }

    /** 签发短时效授权访问链接（受 TTL 限制且访问时仍复核实时权限）。 */
    public ImageViews.SignedUrlResponse signVariant(SiteAuthService.AuthUser user, String imageId, String rawVariant) {
        String kind = normalizeVariantKind(rawVariant);
        ImageAsset asset = requireAccessibleAsset(user.pid(), imageId);
        if (ImageVariant.KIND_ORIGINAL.equals(kind) && !ImageAsset.MODE_ORIGINAL.equals(asset.getUploadMode())) {
            throw new ImageApiException(HttpStatus.NOT_FOUND, "ORIGINAL_NOT_AVAILABLE", "该图片未保留原图");
        }
        int ttl = Math.max(1, properties.getImages().getSignedUrlTtlSeconds());
        long exp = Instant.now().getEpochSecond() + ttl;
        String sig = computeSignature(asset.getId(), kind, user.pid(), exp);
        String pathKind = kind.toLowerCase(Locale.ROOT);
        String url = "/api/images/" + asset.getId() + "/" + pathKind
                + "?uid=" + urlEncode(user.pid()) + "&exp=" + exp + "&sig=" + sig;
        return new ImageViews.SignedUrlResponse(asset.getId(), pathKind, url, exp);
    }

    /** 校验授权后打开指定版本资源。 */
    public OpenedVariant openVariant(String userPid, String imageId, String rawVariant) {
        String kind = normalizeVariantKind(rawVariant);
        ImageAsset asset = requireAccessibleAsset(userPid, imageId);
        if (ImageVariant.KIND_ORIGINAL.equals(kind)) {
            if (!ImageAsset.MODE_ORIGINAL.equals(asset.getUploadMode())) {
                throw new ImageApiException(HttpStatus.NOT_FOUND, "ORIGINAL_NOT_AVAILABLE", "普通模式图片不提供原图下载");
            }
        } else {
            if (ImageAsset.STATUS_PENDING.equals(asset.getStatus())
                    || ImageAsset.STATUS_PROCESSING.equals(asset.getStatus())) {
                throw new ImageApiException(HttpStatus.CONFLICT, "VARIANT_NOT_READY", "图片正在处理中，请稍后重试");
            }
            if (ImageAsset.STATUS_FAILED.equals(asset.getStatus())) {
                throw new ImageApiException(HttpStatus.NOT_FOUND, "VARIANT_FAILED", "该图片衍生版本生成失败");
            }
        }

        ImageVariant variant = variantMapper.selectOne(new LambdaQueryWrapper<ImageVariant>()
                .eq(ImageVariant::getImageId, asset.getId())
                .eq(ImageVariant::getKind, kind)
                .eq(ImageVariant::getStatus, ImageVariant.STATUS_READY)
                .orderByDesc(ImageVariant::getVersion)
                .last("LIMIT 1"));
        if (variant == null || !objectStore.exists(variant.getObjectKey())) {
            throw new ImageApiException(HttpStatus.NOT_FOUND, "VARIANT_NOT_FOUND", "图片版本不存在");
        }
        return new OpenedVariant(
                asset,
                variant,
                ImageVariant.KIND_ORIGINAL.equals(kind),
                objectStore.resolveLocalFile(variant.getObjectKey()),
                objectStore
        );
    }

    /** 校验短时签名 URL 并执行实时权限复核。 */
    public String verifySignedUser(String imageId, String rawVariant, String uid, Long exp, String sig) {
        if (uid == null || uid.isBlank() || exp == null || sig == null || sig.isBlank()) {
            throw new ImageApiException(HttpStatus.UNAUTHORIZED, "UNAUTHORIZED", "缺少有效访问凭证");
        }
        if (Instant.now().getEpochSecond() > exp) {
            throw new ImageApiException(HttpStatus.FORBIDDEN, "SIGNED_URL_EXPIRED", "图片访问链接已过期，请刷新后重试");
        }
        String kind = normalizeVariantKind(rawVariant);
        String expected = computeSignature(imageId, kind, uid, exp);
        if (!MessageDigest.isEqual(expected.getBytes(StandardCharsets.UTF_8), sig.getBytes(StandardCharsets.UTF_8))) {
            throw new ImageApiException(HttpStatus.FORBIDDEN, "INVALID_SIGNATURE", "图片访问签名无效");
        }
        return uid;
    }

    /** 供聊天消息引用前校验：必须是当前用户可访问且已就绪的资源。 */
    public ImageAsset requireReadyForReference(String userPid, String imageId) {
        ImageAsset asset = requireAccessibleAsset(userPid, imageId);
        if (ImageAsset.STATUS_PENDING.equals(asset.getStatus())
                || ImageAsset.STATUS_PROCESSING.equals(asset.getStatus())) {
            throw new ImageApiException(HttpStatus.CONFLICT, "VARIANT_NOT_READY", "图片仍在处理中，请稍后再发送");
        }
        if (!ImageAsset.STATUS_READY.equals(asset.getStatus())) {
            throw new ImageApiException(HttpStatus.BAD_REQUEST, "IMAGE_NOT_READY", "图片处理失败，无法发送");
        }
        return asset;
    }

    @Transactional
    public void addReference(String imageId, String refType, String refId, String scopeId) {
        ImageReference existing = referenceMapper.selectOne(new LambdaQueryWrapper<ImageReference>()
                .eq(ImageReference::getImageId, imageId)
                .eq(ImageReference::getRefType, refType)
                .eq(ImageReference::getRefId, refId));
        if (existing != null) {
            if (existing.getDeletedAt() != null) {
                referenceMapper.update(null, new LambdaUpdateWrapper<ImageReference>()
                        .eq(ImageReference::getId, existing.getId())
                        .set(ImageReference::getDeletedAt, null));
            }
            return;
        }
        ImageReference row = new ImageReference();
        row.setImageId(imageId);
        row.setRefType(refType);
        row.setRefId(refId);
        row.setScopeId(scopeId);
        row.setCreatedAt(LocalDateTime.now());
        referenceMapper.insert(row);
    }

    @Transactional
    public void softDeleteReference(String imageId, String refType, String refId) {
        if (imageId == null || imageId.isBlank()) return;
        LocalDateTime now = LocalDateTime.now();
        referenceMapper.update(null, new LambdaUpdateWrapper<ImageReference>()
                .eq(ImageReference::getImageId, imageId)
                .eq(ImageReference::getRefType, refType)
                .eq(ImageReference::getRefId, refId)
                .isNull(ImageReference::getDeletedAt)
                .set(ImageReference::getDeletedAt, now));
    }

    @Transactional
    public void softDeleteAssetIfUnreferenced(String imageId) {
        long active = referenceMapper.selectCount(new LambdaQueryWrapper<ImageReference>()
                .eq(ImageReference::getImageId, imageId)
                .isNull(ImageReference::getDeletedAt));
        if (active == 0) {
            assetMapper.update(null, new LambdaUpdateWrapper<ImageAsset>()
                    .eq(ImageAsset::getId, imageId)
                    .isNull(ImageAsset::getDeletedAt)
                    .set(ImageAsset::getDeletedAt, LocalDateTime.now()));
        }
    }

    /** 批量构建聊天消息所需的分层图片摘要（2 次查询，无 N+1）。 */
    public Map<String, ImageViews.ImageAssetSummary> summarizeBatch(Collection<String> imageIds) {
        if (imageIds == null || imageIds.isEmpty()) return Map.of();
        List<String> ids = imageIds.stream().filter(s -> s != null && !s.isBlank()).distinct().toList();
        if (ids.isEmpty()) return Map.of();
        List<ImageAsset> assets = assetMapper.selectBatchIds(ids);
        if (assets.isEmpty()) return Map.of();
        List<ImageVariant> variants = variantMapper.selectList(new LambdaQueryWrapper<ImageVariant>()
                .in(ImageVariant::getImageId, ids)
                .eq(ImageVariant::getStatus, ImageVariant.STATUS_READY)
                .orderByDesc(ImageVariant::getVersion));
        Map<String, Map<String, ImageVariant>> byAsset = new LinkedHashMap<>();
        for (ImageVariant v : variants) {
            byAsset.computeIfAbsent(v.getImageId(), k -> new LinkedHashMap<>())
                    .putIfAbsent(v.getKind(), v);
        }
        Map<String, ImageViews.ImageAssetSummary> result = new LinkedHashMap<>();
        for (ImageAsset a : assets) {
            if (a.getDeletedAt() != null) continue;
            Map<String, ImageVariant> vmap = byAsset.getOrDefault(a.getId(), Map.of());
            ImageVariant thumb = vmap.get(ImageVariant.KIND_THUMBNAIL);
            ImageVariant preview = vmap.get(ImageVariant.KIND_PREVIEW);
            ImageVariant orig = vmap.get(ImageVariant.KIND_ORIGINAL);
            boolean origAvail = ImageAsset.MODE_ORIGINAL.equals(a.getUploadMode()) && orig != null;
            result.put(a.getId(), new ImageViews.ImageAssetSummary(
                    a.getId(), a.getStatus(), a.getUploadMode(),
                    a.getSourceWidth(), a.getSourceHeight(),
                    origAvail,
                    thumb != null ? "/api/images/" + a.getId() + "/thumbnail" : null,
                    thumb != null ? thumb.getWidth() : null,
                    thumb != null ? thumb.getHeight() : null,
                    preview != null ? "/api/images/" + a.getId() + "/preview" : null,
                    preview != null ? preview.getWidth() : null,
                    preview != null ? preview.getHeight() : null,
                    preview != null ? preview.getSizeBytes() : null,
                    origAvail ? "/api/images/" + a.getId() + "/original" : null,
                    origAvail ? orig.getSizeBytes() : null,
                    origAvail ? orig.getSha256() : null,
                    a.getOriginalFilename()
            ));
        }
        return result;
    }

    private ImageAsset requireAccessibleAsset(String userPid, String imageId) {
        if (imageId == null || imageId.isBlank() || imageId.length() > 36) {
            throw new ImageApiException(HttpStatus.NOT_FOUND, "IMAGE_NOT_FOUND", "图片资源不存在");
        }
        ImageAsset asset = assetMapper.selectById(imageId.trim());
        if (asset == null || asset.getDeletedAt() != null) {
            throw new ImageApiException(HttpStatus.NOT_FOUND, "IMAGE_NOT_FOUND", "图片资源不存在");
        }
        if (!accessPolicy.canAccess(userPid, asset)) {
            throw new ImageApiException(HttpStatus.FORBIDDEN, "ACCESS_DENIED", "无权访问该图片资源");
        }
        return asset;
    }

    private ImageAsset findByOwnerAndClientRequestId(String ownerId, String clientRequestId) {
        return assetMapper.selectOne(new LambdaQueryWrapper<ImageAsset>()
                .eq(ImageAsset::getOwnerId, ownerId)
                .eq(ImageAsset::getClientRequestId, clientRequestId)
                .isNull(ImageAsset::getDeletedAt)
                .last("LIMIT 1"));
    }

    private ImageViews.UploadResponse handleIdempotentExisting(ImageAsset existing, String mode, String sha256) {
        if (!Objects.equals(existing.getUploadMode(), mode)
                || !Objects.equals(existing.getSourceSha256(), sha256)) {
            throw new ImageApiException(HttpStatus.CONFLICT, "IDEMPOTENCY_CONFLICT",
                    "相同的幂等键已绑定不同图片内容或上传模式");
        }
        String visibleStatus = ImageAsset.STATUS_PENDING.equals(existing.getStatus())
                ? ImageAsset.STATUS_PROCESSING : existing.getStatus();
        return new ImageViews.UploadResponse(
                existing.getId(), visibleStatus, existing.getUploadMode(),
                existing.getSourceWidth(), existing.getSourceHeight(),
                existing.getSourceSizeBytes(), existing.getSourceSha256()
        );
    }

    private void checkRateLimit(String userPid, int maxPerMin) {
        if (maxPerMin <= 0) return;
        long now = System.currentTimeMillis();
        long windowStart = now - 60_000L;
        Deque<Long> q = rateWindows.computeIfAbsent(userPid, k -> new ArrayDeque<>());
        synchronized (q) {
            while (!q.isEmpty() && q.peekFirst() < windowStart) {
                q.pollFirst();
            }
            if (q.size() >= maxPerMin) {
                throw new ImageApiException(HttpStatus.TOO_MANY_REQUESTS, "RATE_LIMIT_EXCEEDED",
                        "图片上传过于频繁，请稍后再试");
            }
            q.addLast(now);
        }
    }

    private record StreamedSource(long sizeBytes, String sha256) { }

    private static StreamedSource streamToTempWithSha256(MultipartFile file, Path target, long maxBytes) throws IOException {
        MessageDigest sha;
        try {
            sha = MessageDigest.getInstance("SHA-256");
        } catch (Exception e) {
            throw new IllegalStateException(e);
        }
        long total = 0L;
        try (InputStream in = file.getInputStream();
             OutputStream out = Files.newOutputStream(target)) {
            byte[] buf = new byte[65536];
            int n;
            while ((n = in.read(buf)) >= 0) {
                if (n == 0) continue;
                total += n;
                if (total > maxBytes) {
                    throw new ImageApiException(HttpStatus.PAYLOAD_TOO_LARGE, "FILE_TOO_LARGE",
                            "图片大小超过限制（最大 " + (maxBytes / (1024 * 1024)) + " MiB）");
                }
                sha.update(buf, 0, n);
                out.write(buf, 0, n);
            }
        }
        if (total <= 0) {
            throw new ImageApiException(HttpStatus.BAD_REQUEST, "EMPTY_FILE", "图片内容为空");
        }
        return new StreamedSource(total, HexFormat.of().formatHex(sha.digest()));
    }

    private static String normalizeMode(String raw) {
        if (raw == null || raw.isBlank()) return ImageAsset.MODE_NORMAL;
        String upper = raw.trim().toUpperCase(Locale.ROOT);
        if (ImageAsset.MODE_NORMAL.equals(upper) || ImageAsset.MODE_ORIGINAL.equals(upper)) {
            return upper;
        }
        throw new ImageApiException(HttpStatus.BAD_REQUEST, "INVALID_MODE", "上传模式仅支持 NORMAL 或 ORIGINAL");
    }

    private static String normalizeClientRequestId(String raw) {
        if (raw == null || raw.isBlank()) return null;
        String trimmed = raw.trim();
        if (trimmed.length() > 64 || trimmed.chars().anyMatch(Character::isISOControl)) {
            throw new ImageApiException(HttpStatus.BAD_REQUEST, "INVALID_CLIENT_REQUEST_ID", "幂等键格式不合法");
        }
        return trimmed;
    }

    public static String normalizeVariantKind(String raw) {
        if (raw == null) throw new ImageApiException(HttpStatus.BAD_REQUEST, "INVALID_VARIANT", "无效的图片版本");
        return switch (raw.trim().toLowerCase(Locale.ROOT)) {
            case "thumbnail" -> ImageVariant.KIND_THUMBNAIL;
            case "preview" -> ImageVariant.KIND_PREVIEW;
            case "original" -> ImageVariant.KIND_ORIGINAL;
            default -> throw new ImageApiException(HttpStatus.BAD_REQUEST, "INVALID_VARIANT", "无效的图片版本");
        };
    }

    private String computeSignature(String imageId, String kind, String userPid, long exp) {
        try {
            String configured = properties.getImages().getSigningSecret();
            byte[] keyBytes;
            if (configured != null && !configured.isBlank()) {
                keyBytes = configured.getBytes(StandardCharsets.UTF_8);
            } else if (properties.getChat().getAdminToken() != null && !properties.getChat().getAdminToken().isBlank()) {
                keyBytes = ("img-sign:" + properties.getChat().getAdminToken()).getBytes(StandardCharsets.UTF_8);
            } else {
                keyBytes = fallbackSigningKey;
            }
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(new SecretKeySpec(keyBytes, "HmacSHA256"));
            String payload = imageId + "|" + kind + "|" + userPid + "|" + exp;
            byte[] raw = mac.doFinal(payload.getBytes(StandardCharsets.UTF_8));
            return Base64.getUrlEncoder().withoutPadding().encodeToString(raw);
        } catch (Exception e) {
            throw new IllegalStateException(e);
        }
    }

    private static String urlEncode(String s) {
        return java.net.URLEncoder.encode(s, StandardCharsets.UTF_8);
    }
}
