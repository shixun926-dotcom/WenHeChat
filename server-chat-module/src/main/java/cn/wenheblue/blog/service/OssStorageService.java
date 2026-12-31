package cn.wenheblue.blog.service;

import cn.wenheblue.blog.common.BizException;
import cn.wenheblue.blog.config.BlogProperties;
import com.aliyun.oss.OSS;
import com.aliyun.oss.OSSClientBuilder;
import com.aliyun.oss.model.CannedAccessControlList;
import com.aliyun.oss.model.ObjectMetadata;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Service;
import org.springframework.web.multipart.MultipartFile;

import java.io.ByteArrayInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.URI;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.time.LocalDate;
import java.time.format.DateTimeFormatter;
import java.util.UUID;

/**
 * 阿里云 OSS 对象存储服务：负责留言板图片等文件的上传。
 * 凭证来自 blog.oss.* 配置（建议用 OSS_ACCESS_KEY_ID / OSS_ACCESS_KEY_SECRET 环境变量注入）。
 */
@Service
public class OssStorageService {

    private static final Logger log = LoggerFactory.getLogger(OssStorageService.class);

    record ImageFormat(String contentType, String extension) {
    }

    private final BlogProperties properties;
    private volatile OSS client;
    private volatile OSS uploadClient;

    public OssStorageService(BlogProperties properties) {
        this.properties = properties;
    }

    /** 头像大小上限 2MB，比留言图片更严格，避免用户拿超大图当头像。 */
    private static final long AVATAR_MAX_BYTES = 2 * 1024 * 1024;
    /** 头像存放目录前缀，与留言图片隔离，便于单独设置生命周期/权限。 */
    private static final String AVATAR_DIRECTORY = "avatar";
    /** 内部聊天图片目录，与留言图片隔离，便于单独设置生命周期与审计。 */
    private static final String CHAT_DIRECTORY = "chat";

    public String uploadImage(MultipartFile file) {
        return upload(file, properties.getOss().getDirectory(), properties.getOss().getMaxBytes(), "图片不能超过 5MB");
    }

    /** 上传头像：独立目录 + 2MB 上限，返回可直接内嵌的公网地址。 */
    public String uploadAvatar(MultipartFile file) {
        return upload(file, AVATAR_DIRECTORY, AVATAR_MAX_BYTES, "头像不能超过 2MB");
    }

    /** 聊天图片大小上限 10MB，保留原图清晰度。 */
    private static final long CHAT_IMAGE_MAX_BYTES = 10 * 1024 * 1024;
    /** 聊天短视频大小上限 25MB（15 秒高清 MP4/WebM）。 */
    private static final long CHAT_VIDEO_MAX_BYTES = 25 * 1024 * 1024;
    /** 聊天语音大小上限 10MB（60 秒 M4A/WebM/OGG/MP3/WAV/AMR）。 */
    private static final long CHAT_VOICE_MAX_BYTES = 10 * 1024 * 1024;

    /** 上传聊天图片：独立目录 + 10MB 上限。 */
    public String uploadChatImage(MultipartFile file) {
        return upload(file, CHAT_DIRECTORY, CHAT_IMAGE_MAX_BYTES, "聊天图片不能超过 10MB");
    }

    /** 上传聊天语音（M4A/WebM/OGG/MP3/WAV/AMR）：独立目录 + 10MB 上限。 */
    public String uploadChatVoice(MultipartFile file) {
        BlogProperties.Oss cfg = properties.getOss();
        if (file == null || file.isEmpty()) {
            throw new BizException("请录制或选择语音");
        }
        if (file.getSize() > CHAT_VOICE_MAX_BYTES) {
            throw new BizException("语音文件不能超过 10MB");
        }
        byte[] bytes;
        try {
            bytes = file.getBytes();
        } catch (IOException e) {
            log.error("Failed to read uploaded voice bytes", e);
            throw new BizException("语音读取失败，请重试");
        }
        if (bytes.length == 0) {
            throw new BizException("语音内容为空");
        }
        if (bytes.length > CHAT_VOICE_MAX_BYTES) {
            throw new BizException("语音文件不能超过 10MB");
        }
        ImageFormat format = detectAudioFormat(bytes);
        if (format == null) {
            throw new BizException("仅支持 M4A / WebM / OGG / MP3 / WAV / AMR 格式语音");
        }
        String key = buildKey(CHAT_DIRECTORY, format.extension());
        try (InputStream in = new ByteArrayInputStream(bytes)) {
            ObjectMetadata meta = new ObjectMetadata();
            meta.setContentType(format.contentType());
            meta.setCacheControl("public, max-age=31536000, immutable");
            meta.setObjectAcl(CannedAccessControlList.PublicRead);
            meta.setContentLength(bytes.length);
            ossUpload().putObject(cfg.getBucket(), key, in, meta);
        } catch (BizException e) {
            throw e;
        } catch (Exception e) {
            log.error("OSS voice upload failed: bucket={}, key={}, size={}", cfg.getBucket(), key, bytes.length, e);
            throw new BizException("语音上传失败，请稍后重试");
        }
        return publicUrl(cfg, key);
    }

    /** 上传聊天短视频（MP4/WebM）：独立目录 + 25MB 上限。 */
    public String uploadChatVideo(MultipartFile file) {
        BlogProperties.Oss cfg = properties.getOss();
        if (file == null || file.isEmpty()) {
            throw new BizException("请选择要上传的视频");
        }
        if (file.getSize() > CHAT_VIDEO_MAX_BYTES) {
            throw new BizException("视频不能超过 25MB");
        }
        byte[] bytes;
        try {
            bytes = file.getBytes();
        } catch (IOException e) {
            log.error("Failed to read uploaded video bytes", e);
            throw new BizException("视频读取失败，请重试");
        }
        if (bytes.length == 0) {
            throw new BizException("请选择要上传的视频");
        }
        if (bytes.length > CHAT_VIDEO_MAX_BYTES) {
            throw new BizException("视频不能超过 25MB");
        }
        ImageFormat format = detectVideoFormat(bytes);
        if (format == null) {
            throw new BizException("仅支持 MP4 / MOV / WebM 格式视频");
        }
        String key = buildKey(CHAT_DIRECTORY, format.extension());
        try (InputStream in = new ByteArrayInputStream(bytes)) {
            ObjectMetadata meta = new ObjectMetadata();
            meta.setContentType(format.contentType());
            meta.setCacheControl("public, max-age=31536000, immutable");
            meta.setObjectAcl(CannedAccessControlList.PublicRead);
            meta.setContentLength(bytes.length);
            ossUpload().putObject(cfg.getBucket(), key, in, meta);
        } catch (BizException e) {
            throw e;
        } catch (Exception e) {
            log.error("OSS video upload failed: bucket={}, key={}, size={}", cfg.getBucket(), key, bytes.length, e);
            throw new BizException("视频上传失败，请稍后重试");
        }
        return publicUrl(cfg, key);
    }

    /** 站点内联图片反代前缀（避开 OSS 默认域名强制 attachment 与代理握手失败）。 */
    private static final String INLINE_PROXY_BASE = "https://wenheblue.cn/oss-img/";
    private static final String AVATAR_THUMB_QUERY = "?x-oss-process=image/resize,m_fill,w_256,h_256/quality,q_82";

    /** 将本站 OSS 头像或聊天图片地址转为同源内联反代地址；其他地址原样返回。 */
    public String toInlineUrl(String url) {
        if (url == null || url.isBlank()) return url;
        BlogProperties.Oss cfg = properties.getOss();
        String trimmed = url.trim();
        for (String dir : new String[]{AVATAR_DIRECTORY, CHAT_DIRECTORY}) {
            String prefix = publicUrl(cfg, dir) + "/";
            if (trimmed.startsWith(prefix)) {
                return INLINE_PROXY_BASE + dir + "/" + trimmed.substring(prefix.length());
            }
        }
        return trimmed;
    }

    /** 头像列表与气泡使用 256px 内联缩略图（~11KB），原图预览仍走 toInlineUrl。 */
    public String toInlineAvatarThumb(String url) {
        String inline = toInlineUrl(url);
        if (inline == null || inline.isBlank()) return inline;
        if (inline.startsWith(INLINE_PROXY_BASE + AVATAR_DIRECTORY + "/") && !inline.contains("?")) {
            return inline + AVATAR_THUMB_QUERY;
        }
        return inline;
    }

    /** 校验聊天图片地址是否来自本站 bucket 或同源 /oss-img/chat/ 反代，防止把任意外链写进消息。 */
    public boolean isManagedChatImageUrl(String url) {
        if (url == null || url.isBlank()) return false;
        String trimmed = url.trim();
        return trimmed.startsWith(publicUrl(properties.getOss(), CHAT_DIRECTORY) + "/")
                || trimmed.startsWith(INLINE_PROXY_BASE + CHAT_DIRECTORY + "/");
    }

    /** 校验聊天媒体地址（图片/表情/视频）是否来自本站 bucket 或同源 /oss-img/chat/ 反代。 */
    public boolean isManagedChatMediaUrl(String url) {
        return isManagedChatImageUrl(url);
    }

    /** 通过文件头魔数识别真实音频格式（M4A/MP4、WebM/Opus、OGG、WAV、MP3、AMR）。 */
    static ImageFormat detectAudioFormat(byte[] bytes) {
        if (bytes == null || bytes.length < 4) return null;
        // ISO Base Media (M4A / MP4 / 3GP): bytes[4..7] == "ftyp"
        if (bytes.length >= 12 && bytes[4] == 'f' && bytes[5] == 't' && bytes[6] == 'y' && bytes[7] == 'p') {
            return new ImageFormat("audio/mp4", "m4a");
        }
        // WebM / Matroska EBML header: 1A 45 DF A3
        if ((bytes[0] & 0xFF) == 0x1A && (bytes[1] & 0xFF) == 0x45
                && (bytes[2] & 0xFF) == 0xDF && (bytes[3] & 0xFF) == 0xA3) {
            return new ImageFormat("audio/webm", "webm");
        }
        // Ogg / Opus: OggS
        if (bytes[0] == 'O' && bytes[1] == 'g' && bytes[2] == 'g' && bytes[3] == 'S') {
            return new ImageFormat("audio/ogg", "ogg");
        }
        // WAV: RIFF....WAVE
        if (bytes.length >= 12 && bytes[0] == 'R' && bytes[1] == 'I' && bytes[2] == 'F' && bytes[3] == 'F'
                && bytes[8] == 'W' && bytes[9] == 'A' && bytes[10] == 'V' && bytes[11] == 'E') {
            return new ImageFormat("audio/wav", "wav");
        }
        // MP3: ID3 or MPEG frame sync FF Fx
        if ((bytes[0] == 'I' && bytes[1] == 'D' && bytes[2] == '3')
                || ((bytes[0] & 0xFF) == 0xFF && ((bytes[1] & 0xE0) == 0xE0))) {
            return new ImageFormat("audio/mpeg", "mp3");
        }
        // AMR: #!AMR
        if (bytes.length >= 6 && bytes[0] == '#' && bytes[1] == '!' && bytes[2] == 'A'
                && bytes[3] == 'M' && bytes[4] == 'R') {
            return new ImageFormat("audio/amr", "amr");
        }
        return null;
    }

    /** 通过文件头魔数识别真实视频格式（MP4/MOV ftyp、WebM EBML）。 */
    static ImageFormat detectVideoFormat(byte[] bytes) {
        if (bytes == null || bytes.length < 12) return null;
        // ISO Base Media (MP4 / MOV / 3GP): bytes[4..7] == "ftyp"
        if (bytes[4] == 'f' && bytes[5] == 't' && bytes[6] == 'y' && bytes[7] == 'p') {
            return new ImageFormat("video/mp4", "mp4");
        }
        // WebM / Matroska EBML header: 1A 45 DF A3
        if ((bytes[0] & 0xFF) == 0x1A && (bytes[1] & 0xFF) == 0x45
                && (bytes[2] & 0xFF) == 0xDF && (bytes[3] & 0xFF) == 0xA3) {
            return new ImageFormat("video/webm", "webm");
        }
        return null;
    }

    /** 通过文件头魔数识别真实图片格式，兼容未携带正确 Content-Type 的客户端并防止伪造扩展名。 */
    static ImageFormat detectImageFormat(byte[] bytes) {
        if (bytes == null || bytes.length < 4) return null;
        // JPEG: FF D8 FF
        if ((bytes[0] & 0xFF) == 0xFF && (bytes[1] & 0xFF) == 0xD8 && (bytes[2] & 0xFF) == 0xFF) {
            return new ImageFormat("image/jpeg", "jpg");
        }
        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if (bytes.length >= 8
                && (bytes[0] & 0xFF) == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47
                && bytes[4] == 0x0D && bytes[5] == 0x0A && bytes[6] == 0x1A && bytes[7] == 0x0A) {
            return new ImageFormat("image/png", "png");
        }
        // GIF: GIF87a / GIF89a
        if (bytes.length >= 6
                && bytes[0] == 'G' && bytes[1] == 'I' && bytes[2] == 'F' && bytes[3] == '8'
                && (bytes[4] == '7' || bytes[4] == '9') && bytes[5] == 'a') {
            return new ImageFormat("image/gif", "gif");
        }
        // WebP: RIFF....WEBP
        if (bytes.length >= 12
                && bytes[0] == 'R' && bytes[1] == 'I' && bytes[2] == 'F' && bytes[3] == 'F'
                && bytes[8] == 'W' && bytes[9] == 'E' && bytes[10] == 'B' && bytes[11] == 'P') {
            return new ImageFormat("image/webp", "webp");
        }
        return null;
    }

    private String upload(MultipartFile file, String directory, long maxBytes, String sizeError) {
        BlogProperties.Oss cfg = properties.getOss();

        if (file == null || file.isEmpty()) {
            throw new BizException("请选择要上传的图片");
        }
        if (file.getSize() > maxBytes) {
            throw new BizException(sizeError);
        }
        byte[] bytes;
        try {
            bytes = file.getBytes();
        } catch (IOException e) {
            log.error("Failed to read uploaded image bytes", e);
            throw new BizException("图片读取失败，请重试");
        }
        if (bytes.length == 0) {
            throw new BizException("请选择要上传的图片");
        }
        if (bytes.length > maxBytes) {
            throw new BizException(sizeError);
        }
        ImageFormat format = detectImageFormat(bytes);
        if (format == null) {
            throw new BizException("仅支持 JPG / PNG / GIF / WebP 图片");
        }

        String key = buildKey(directory, format.extension());
        try (InputStream in = new ByteArrayInputStream(bytes)) {
            // bucket 保持私有，只把这一张图设为公共读：前台可直接内嵌显示，
            // 同时避免把整个 bucket 暴露出去。
            ObjectMetadata meta = new ObjectMetadata();
            meta.setContentType(format.contentType());
            meta.setCacheControl("public, max-age=31536000, immutable");
            meta.setObjectAcl(CannedAccessControlList.PublicRead);
            meta.setContentLength(bytes.length);
            ossUpload().putObject(cfg.getBucket(), key, in, meta);
        } catch (BizException e) {
            throw e;
        } catch (Exception e) {
            log.error("OSS image upload failed: bucket={}, key={}, size={}", cfg.getBucket(), key, bytes.length, e);
            throw new BizException("图片上传失败，请稍后重试");
        }
        return publicUrl(cfg, key);
    }

    /**
     * 给本站 bucket 的对象生成短时效签名地址。未配置凭证或地址不属于本 bucket（含自定义下载域名）时原样返回，
     * 保证下载链路在未配置 OSS 密钥的开发环境下仍可用。
     *
     * OSS 默认域名禁止公网分发 .apk；OSS V1 签名的 StringToSign 不含 Host，
     * 因此先按默认域名生成短签，再把 Host 换成已绑定的 downloadBaseUrl，签名对 CNAME/CDN 域名同样有效。
     */
    public String signedUrl(String objectUrl, int seconds) {
        if (objectUrl == null || objectUrl.isBlank()) return objectUrl;
        try {
            BlogProperties.Oss cfg = properties.getOss();
            if (cfg.getAccessKeyId().isBlank() || cfg.getAccessKeySecret().isBlank()) return objectUrl;
            URI uri = URI.create(objectUrl);
            String scheme = uri.getScheme();
            if (!"https".equalsIgnoreCase(scheme) && !"http".equalsIgnoreCase(scheme)) return objectUrl;
            String defaultHost = cfg.getBucket() + "." + URI.create(cfg.getEndpoint()).getHost();
            URI downloadBase = parseDownloadBase(cfg.getDownloadBaseUrl());
            boolean isDefaultHost = defaultHost.equalsIgnoreCase(uri.getHost());
            boolean isDownloadHost = downloadBase != null
                    && downloadBase.getHost().equalsIgnoreCase(uri.getHost());
            if (!isDefaultHost && !isDownloadHost) return objectUrl;
            String key = URLDecoder.decode(uri.getPath().replaceFirst("^/+", ""), StandardCharsets.UTF_8);
            if (key.isBlank()) return objectUrl;
            java.util.Date expiry = new java.util.Date(System.currentTimeMillis() + seconds * 1000L);
            String signed = oss().generatePresignedUrl(cfg.getBucket(), key, expiry).toString();
            return downloadBase == null ? signed : rewriteHost(signed, downloadBase);
        } catch (Exception e) {
            return objectUrl;
        }
    }

    private static URI parseDownloadBase(String baseUrl) {
        if (baseUrl == null || baseUrl.isBlank()) return null;
        URI uri = URI.create(baseUrl.trim());
        String scheme = uri.getScheme();
        if ((!"https".equalsIgnoreCase(scheme) && !"http".equalsIgnoreCase(scheme)) || uri.getHost() == null) {
            return null;
        }
        return uri;
    }

    /** 仅替换短签的 scheme+authority，保留编码后的路径与签名查询串。 */
    static String rewriteHost(String signedUrl, URI downloadBase) {
        URI signed = URI.create(signedUrl);
        String base = downloadBase.toString().replaceAll("/+$", "");
        String query = signed.getRawQuery();
        return base + signed.getRawPath() + (query == null || query.isEmpty() ? "" : "?" + query);
    }

    /** 校验图片 URL 是否来自本 bucket，防止把任意外链写进留言 */
    public boolean isManagedImageUrl(String url) {
        if (url == null || url.isBlank()) {
            return false;
        }
        BlogProperties.Oss cfg = properties.getOss();
        return url.startsWith(publicUrl(cfg, cfg.getDirectory()));
    }

    private String buildKey(String directory, String ext) {
        String month = LocalDate.now().format(DateTimeFormatter.ofPattern("yyyy/MM"));
        String name = UUID.randomUUID().toString().replace("-", "");
        return String.format("%s/%s/%s.%s", directory, month, name, ext);
    }

    private String publicUrl(BlogProperties.Oss cfg, String key) {
        String base = cfg.getPublicBaseUrl();
        if (base == null || base.isBlank()) {
            String host = cfg.getEndpoint().replaceFirst("^https?://", "");
            base = "https://" + cfg.getBucket() + "." + host;
        }
        return base.replaceAll("/+$", "") + "/" + key.replaceAll("^/+", "");
    }

    private OSS ossUpload() {
        BlogProperties.Oss cfg = properties.getOss();
        String internal = cfg.getInternalEndpoint();
        if (internal == null || internal.isBlank()) return oss();
        if (uploadClient == null) {
            synchronized (this) {
                if (uploadClient == null) {
                    uploadClient = new OSSClientBuilder().build(internal.trim(), cfg.getAccessKeyId(), cfg.getAccessKeySecret());
                }
            }
        }
        return uploadClient;
    }

    private OSS oss() {
        BlogProperties.Oss cfg = properties.getOss();
        if (client == null) {
            synchronized (this) {
                if (client == null) {
                    client = new OSSClientBuilder().build(cfg.getEndpoint(), cfg.getAccessKeyId(), cfg.getAccessKeySecret());
                }
            }
        }
        return client;
    }
}
