package cn.wenheblue.blog.image;

import cn.wenheblue.blog.config.BlogProperties;
import com.aliyun.oss.OSS;
import com.aliyun.oss.OSSClientBuilder;
import com.aliyun.oss.model.CannedAccessControlList;
import com.aliyun.oss.model.ListObjectsV2Request;
import com.aliyun.oss.model.ListObjectsV2Result;
import com.aliyun.oss.model.OSSObjectSummary;
import com.aliyun.oss.model.ObjectMetadata;
import jakarta.annotation.PreDestroy;

import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.DigestInputStream;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.List;

/**
 * 阿里云 OSS 私有对象存储实现（可选，通过 blog.images.storage-type=oss 启用）：
 * - 所有原始对象与衍生图均显式设置 Private ACL，绝不公开匿名访问
 * - 优先复用内网 Endpoint 加速读写
 */
public class OssPrivateImageObjectStore implements ImageObjectStore {

    private final BlogProperties properties;
    private volatile OSS client;

    public OssPrivateImageObjectStore(BlogProperties properties) {
        this.properties = properties;
    }

    private OSS oss() {
        if (client == null) {
            synchronized (this) {
                if (client == null) {
                    BlogProperties.Oss cfg = properties.getOss();
                    String ep = (cfg.getInternalEndpoint() != null && !cfg.getInternalEndpoint().isBlank())
                            ? cfg.getInternalEndpoint().trim()
                            : cfg.getEndpoint();
                    client = new OSSClientBuilder().build(ep, cfg.getAccessKeyId(), cfg.getAccessKeySecret());
                }
            }
        }
        return client;
    }

    @PreDestroy
    public void close() {
        if (client != null) {
            try { client.shutdown(); } catch (Exception ignored) {}
        }
    }

    @Override
    public StoredObject put(String objectKey, InputStream data, long contentLength, String contentType) throws IOException {
        Path tmp = Files.createTempFile("wenhe-oss-img-", ".bin");
        try {
            MessageDigest sha = MessageDigest.getInstance("SHA-256");
            long total = 0L;
            try (DigestInputStream din = new DigestInputStream(data, sha);
                 var out = Files.newOutputStream(tmp)) {
                byte[] buf = new byte[65536];
                int n;
                while ((n = din.read(buf)) >= 0) {
                    if (n > 0) {
                        out.write(buf, 0, n);
                        total += n;
                    }
                }
            }
            String hex = HexFormat.of().formatHex(sha.digest());
            ObjectMetadata meta = new ObjectMetadata();
            meta.setContentLength(total);
            if (contentType != null && !contentType.isBlank()) meta.setContentType(contentType);
            meta.setObjectAcl(CannedAccessControlList.Private);
            try (InputStream in = Files.newInputStream(tmp)) {
                oss().putObject(properties.getOss().getBucket(), objectKey, in, meta);
            }
            return new StoredObject(total, hex);
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        } finally {
            Files.deleteIfExists(tmp);
        }
    }

    @Override
    public StoredObject putFile(String objectKey, Path file, String contentType) throws IOException {
        long len = Files.size(file);
        try (InputStream in = Files.newInputStream(file)) {
            return put(objectKey, in, len, contentType);
        }
    }

    @Override
    public InputStream openStream(String objectKey) throws IOException {
        try {
            return oss().getObject(properties.getOss().getBucket(), objectKey).getObjectContent();
        } catch (Exception e) {
            throw new IOException("无法读取私有 OSS 对象", e);
        }
    }

    @Override
    public boolean exists(String objectKey) {
        try {
            return oss().doesObjectExist(properties.getOss().getBucket(), objectKey);
        } catch (Exception e) {
            return false;
        }
    }

    @Override
    public void delete(String objectKey) {
        if (objectKey == null || objectKey.isBlank()) return;
        try {
            oss().deleteObject(properties.getOss().getBucket(), objectKey);
        } catch (Exception ignored) {
        }
    }

    @Override
    public List<String> listKeys(String prefix) {
        List<String> keys = new ArrayList<>();
        String token = null;
        do {
            ListObjectsV2Request req = new ListObjectsV2Request(properties.getOss().getBucket())
                    .withPrefix(prefix)
                    .withContinuationToken(token)
                    .withMaxKeys(500);
            ListObjectsV2Result res = oss().listObjectsV2(req);
            for (OSSObjectSummary s : res.getObjectSummaries()) {
                keys.add(s.getKey());
            }
            token = res.isTruncated() ? res.getNextContinuationToken() : null;
        } while (token != null);
        return keys;
    }
}
