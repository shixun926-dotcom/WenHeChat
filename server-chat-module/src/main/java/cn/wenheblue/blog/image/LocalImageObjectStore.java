package cn.wenheblue.blog.image;

import cn.wenheblue.blog.config.BlogProperties;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.security.DigestInputStream;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.List;
import java.util.UUID;
import java.util.stream.Stream;

/**
 * 私有本地文件对象存储实现：
 * - 严格限制对象键仅包含安全字符且规范路径位于根目录内（杜绝路径穿越）
 * - 先写入同目录临时文件并计算 SHA-256，再原子替换目标对象，防止读到半写文件
 */
public class LocalImageObjectStore implements ImageObjectStore {

    private final BlogProperties properties;

    public LocalImageObjectStore(BlogProperties properties) {
        this.properties = properties;
    }

    private Path rootDir() throws IOException {
        Path root = Path.of(properties.getImages().getLocalDir()).toAbsolutePath().normalize();
        Files.createDirectories(root);
        return root;
    }

    private Path safePath(String objectKey) throws IOException {
        if (objectKey == null || objectKey.isBlank()
                || objectKey.startsWith("/") || objectKey.contains("\\") || objectKey.contains("..")) {
            throw new IOException("非法对象键");
        }
        Path root = rootDir();
        Path target = root.resolve(objectKey).normalize();
        if (!target.startsWith(root) || target.equals(root)) {
            throw new IOException("对象键越界");
        }
        return target;
    }

    @Override
    public StoredObject put(String objectKey, InputStream data, long contentLength, String contentType) throws IOException {
        Path target = safePath(objectKey);
        Files.createDirectories(target.getParent());
        Path tmp = target.getParent().resolve(".tmp-" + UUID.randomUUID());
        MessageDigest sha = sha256();
        long total = 0L;
        try (DigestInputStream din = new DigestInputStream(data, sha);
             OutputStream out = Files.newOutputStream(tmp)) {
            byte[] buf = new byte[65536];
            int n;
            while ((n = din.read(buf)) >= 0) {
                if (n > 0) {
                    out.write(buf, 0, n);
                    total += n;
                }
            }
        } catch (IOException ex) {
            Files.deleteIfExists(tmp);
            throw ex;
        }
        try {
            Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        } catch (IOException atomicUnsupported) {
            Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING);
        }
        return new StoredObject(total, HexFormat.of().formatHex(sha.digest()));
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
        return Files.newInputStream(safePath(objectKey));
    }

    @Override
    public Path resolveLocalFile(String objectKey) {
        try {
            Path p = safePath(objectKey);
            return Files.isRegularFile(p) ? p : null;
        } catch (IOException e) {
            return null;
        }
    }

    @Override
    public boolean exists(String objectKey) {
        try {
            return Files.isRegularFile(safePath(objectKey));
        } catch (IOException e) {
            return false;
        }
    }

    @Override
    public void delete(String objectKey) {
        if (objectKey == null || objectKey.isBlank()) return;
        try {
            Path p = safePath(objectKey);
            Files.deleteIfExists(p);
        } catch (IOException ignored) {
        }
    }

    @Override
    public List<String> listKeys(String prefix) throws IOException {
        Path root = rootDir();
        Path base = (prefix == null || prefix.isBlank()) ? root : safePath(prefix.replaceAll("/+$", ""));
        if (!Files.exists(base)) return List.of();
        List<String> keys = new ArrayList<>();
        try (Stream<Path> stream = Files.walk(base)) {
            stream.filter(Files::isRegularFile).forEach(p -> {
                String name = p.getFileName().toString();
                if (!name.startsWith(".tmp-")) {
                    keys.add(root.relativize(p).toString().replace('\\', '/'));
                }
            });
        }
        return keys;
    }

    private static MessageDigest sha256() {
        try {
            return MessageDigest.getInstance("SHA-256");
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }
}
