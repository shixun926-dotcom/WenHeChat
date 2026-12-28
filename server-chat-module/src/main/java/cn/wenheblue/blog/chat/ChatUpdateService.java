package cn.wenheblue.blog.chat;

import cn.wenheblue.blog.chat.dto.ChatViews;
import cn.wenheblue.blog.chat.event.ChatUpdateEvent;
import cn.wenheblue.blog.common.BizException;
import cn.wenheblue.blog.config.BlogProperties;
import com.fasterxml.jackson.core.type.TypeReference;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.context.ApplicationEventPublisher;
import org.springframework.stereotype.Service;

import java.io.IOException;
import java.net.URI;
import java.nio.file.AtomicMoveNotSupportedException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.regex.Pattern;

/**
 * 客户端应用内更新清单服务：支持按平台检查更新、管理员无重启发版以及 WebSocket 实时推送提醒。
 */
@Service
public class ChatUpdateService {

    private static final Set<String> PLATFORMS = Set.of("windows", "android", "ios");
    private static final Pattern SEMVER = Pattern.compile("^(\\d+)\\.(\\d+)\\.(\\d+)(?:[-+][0-9A-Za-z.-]+)?$");
    private static final Pattern SHA256 = Pattern.compile("^[0-9a-f]{64}$");

    private final BlogProperties properties;
    private final ObjectMapper mapper;
    private final ApplicationEventPublisher publisher;

    private volatile long cachedMtime = Long.MIN_VALUE;
    private volatile Map<String, ChatViews.ReleaseInfo> cachedReleases = Map.of();

    public ChatUpdateService(BlogProperties properties, ObjectMapper mapper,
                             ApplicationEventPublisher publisher) {
        this.properties = properties;
        this.mapper = mapper;
        this.publisher = publisher;
    }

    public ChatViews.UpdateCheck check(String rawPlatform, String currentVersion, Integer currentBuild) {
        String platform = normalize(rawPlatform);
        if (!PLATFORMS.contains(platform)) {
            throw new BizException("不支持的平台类型");
        }
        ChatViews.ReleaseInfo info = load().get(platform);
        if (info == null) {
            return new ChatViews.UpdateCheck(false, platform, "", 0, false, "", "", "", "", 0, "");
        }
        boolean hasUpdate = isNewer(info.latestVersion(), info.latestBuild(), currentVersion, currentBuild);
        return new ChatViews.UpdateCheck(
                hasUpdate,
                info.platform(),
                info.latestVersion(),
                info.latestBuild(),
                info.force(),
                info.releaseNotes(),
                info.downloadUrl(),
                info.mirrorUrl(),
                info.sha256(),
                info.sizeBytes(),
                info.publishedAt());
    }

    public synchronized ChatViews.ReleaseInfo publish(String adminToken, ChatViews.PublishReleaseRequest req) {
        String expected = properties.getChat().getAdminToken();
        if (expected == null || expected.isBlank() || !expected.equals(adminToken == null ? "" : adminToken)) {
            throw new BizException("管理令牌无效或未配置");
        }
        String platform = normalize(req.platform());
        if (!PLATFORMS.contains(platform)) {
            throw new BizException("平台仅支持 windows / android / ios");
        }
        String version = req.latestVersion() == null ? "" : req.latestVersion().trim();
        if (!SEMVER.matcher(version).matches()) {
            throw new BizException("版本号格式应为 x.y.z");
        }
        if (req.latestBuild() < 1) {
            throw new BizException("构建号必须大于 0");
        }
        String downloadUrl = requireHttpsUrl(req.downloadUrl(), "下载地址");
        String mirrorUrl = (req.mirrorUrl() == null || req.mirrorUrl().isBlank())
                ? "" : requireHttpsUrl(req.mirrorUrl(), "备用镜像地址");
        String sha256 = req.sha256() == null ? "" : req.sha256().trim().toLowerCase(Locale.ROOT);
        if (!"ios".equals(platform) || !sha256.isEmpty()) {
            if (!SHA256.matcher(sha256).matches()) {
                throw new BizException("SHA-256 校验值必须为 64 位十六进制");
            }
        }
        long size = Math.max(0, req.sizeBytes());
        String notes = req.releaseNotes() == null ? "" : req.releaseNotes().trim();

        ChatViews.ReleaseInfo release = new ChatViews.ReleaseInfo(
                platform, version, req.latestBuild(), req.force(),
                notes, downloadUrl, mirrorUrl, sha256, size, Instant.now().toString());

        Map<String, ChatViews.ReleaseInfo> next = new LinkedHashMap<>(load());
        next.put(platform, release);
        save(next);
        publisher.publishEvent(new ChatUpdateEvent(release));
        return release;
    }

    static boolean isNewer(String latestVersion, int latestBuild, String currentVersion, Integer currentBuild) {
        if (currentBuild != null && currentBuild > 0 && latestBuild > 0) {
            return latestBuild > currentBuild;
        }
        return compareSemver(latestVersion, currentVersion) > 0;
    }

    static int compareSemver(String a, String b) {
        int[] pa = parseSemver(a);
        int[] pb = parseSemver(b);
        for (int i = 0; i < 3; i++) {
            if (pa[i] != pb[i]) return Integer.compare(pa[i], pb[i]);
        }
        return 0;
    }

    private static int[] parseSemver(String raw) {
        if (raw == null) return new int[]{0, 0, 0};
        var matcher = SEMVER.matcher(raw.trim());
        if (!matcher.matches()) return new int[]{0, 0, 0};
        return new int[]{
                Integer.parseInt(matcher.group(1)),
                Integer.parseInt(matcher.group(2)),
                Integer.parseInt(matcher.group(3))
        };
    }

    private static String requireHttpsUrl(String raw, String label) {
        String trimmed = raw == null ? "" : raw.trim();
        URI uri;
        try {
            uri = URI.create(trimmed);
        } catch (Exception e) {
            throw new BizException(label + "无效");
        }
        if (!"https".equalsIgnoreCase(uri.getScheme()) || uri.getHost() == null || uri.getUserInfo() != null) {
            throw new BizException(label + "必须为无认证信息的 HTTPS 地址");
        }
        return trimmed;
    }

    private Path manifestPath() {
        return Path.of(properties.getChat().getUpdate().getManifestPath()).toAbsolutePath();
    }

    private Map<String, ChatViews.ReleaseInfo> load() {
        Path path = manifestPath();
        if (!Files.isRegularFile(path)) {
            return Map.of();
        }
        try {
            long mtime = Files.getLastModifiedTime(path).toMillis();
            if (mtime == cachedMtime) return cachedReleases;
            Map<String, ChatViews.ReleaseInfo> parsed = mapper.readValue(
                    Files.readString(path),
                    new TypeReference<>() { });
            Map<String, ChatViews.ReleaseInfo> normalized = parsed == null ? Map.of() : Map.copyOf(parsed);
            cachedReleases = normalized;
            cachedMtime = mtime;
            return normalized;
        } catch (IOException e) {
            return cachedReleases;
        }
    }

    private void save(Map<String, ChatViews.ReleaseInfo> data) {
        Path path = manifestPath();
        try {
            Files.createDirectories(path.getParent());
            Path tmp = path.resolveSibling(path.getFileName() + ".tmp");
            Files.writeString(tmp, mapper.writerWithDefaultPrettyPrinter().writeValueAsString(data));
            try {
                Files.move(tmp, path, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
            } catch (AtomicMoveNotSupportedException ignored) {
                Files.move(tmp, path, StandardCopyOption.REPLACE_EXISTING);
            }
            cachedReleases = Map.copyOf(data);
            cachedMtime = Files.getLastModifiedTime(path).toMillis();
        } catch (IOException e) {
            throw new BizException("保存版本清单失败，请检查服务端目录权限");
        }
    }

    private static String normalize(String value) {
        return value == null ? "" : value.trim().toLowerCase(Locale.ROOT);
    }
}
