package cn.wenheblue.blog.config;

import org.springframework.boot.context.properties.ConfigurationProperties;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

@ConfigurationProperties(prefix = "blog")
public class BlogProperties {

    private final Comment comment = new Comment();
    private final Oss oss = new Oss();
    private final WebSocketProps webSocket = new WebSocketProps();
    private final Badges badges = new Badges();
    private final Chat chat = new Chat();
    private final Images images = new Images();

    public Comment getComment() {
        return comment;
    }

    public Oss getOss() {
        return oss;
    }

    public WebSocketProps getWebSocket() {
        return webSocket;
    }

    public Badges getBadges() {
        return badges;
    }

    public Chat getChat() {
        return chat;
    }

    public Images getImages() {
        return images;
    }

    /** 高清图片传输与分层衍生图配置（集中配置，支持环境变量覆盖）。 */
    public static class Images {
        /** 存储后端类型：local（默认私有本地目录）或 oss（阿里云 OSS 私有对象） */
        private String storageType = "local";
        private String localDir = "./data/images";
        private long maxUploadBytes = 20L * 1024 * 1024;
        private long maxDecodedPixels = 40_000_000L;
        private int maxDimension = 12_000;
        private int thumbnailMaxEdge = 360;
        private int previewMaxEdge = 2048;
        private int thumbnailQuality = 75;
        private int previewQuality = 88;
        private String preferredDerivativeFormat = "webp";
        private int signedUrlTtlSeconds = 300;
        private String signingSecret = "";
        private int maxProcessingAttempts = 3;
        private int workerThreads = 2;
        private int queueCapacity = 32;
        private int rateLimitPerMinute = 60;
        private int maxConcurrentUploadsPerUser = 4;
        private int leaseSeconds = 120;
        private int orphanRetentionMinutes = 60;

        public String getStorageType() { return storageType; }
        public void setStorageType(String storageType) { this.storageType = storageType; }
        public String getLocalDir() { return localDir; }
        public void setLocalDir(String localDir) { this.localDir = localDir; }
        public long getMaxUploadBytes() { return maxUploadBytes; }
        public void setMaxUploadBytes(long maxUploadBytes) { this.maxUploadBytes = maxUploadBytes; }
        public long getMaxDecodedPixels() { return maxDecodedPixels; }
        public void setMaxDecodedPixels(long maxDecodedPixels) { this.maxDecodedPixels = maxDecodedPixels; }
        public int getMaxDimension() { return maxDimension; }
        public void setMaxDimension(int maxDimension) { this.maxDimension = maxDimension; }
        public int getThumbnailMaxEdge() { return thumbnailMaxEdge; }
        public void setThumbnailMaxEdge(int thumbnailMaxEdge) { this.thumbnailMaxEdge = thumbnailMaxEdge; }
        public int getPreviewMaxEdge() { return previewMaxEdge; }
        public void setPreviewMaxEdge(int previewMaxEdge) { this.previewMaxEdge = previewMaxEdge; }
        public int getThumbnailQuality() { return thumbnailQuality; }
        public void setThumbnailQuality(int thumbnailQuality) { this.thumbnailQuality = thumbnailQuality; }
        public int getPreviewQuality() { return previewQuality; }
        public void setPreviewQuality(int previewQuality) { this.previewQuality = previewQuality; }
        public String getPreferredDerivativeFormat() { return preferredDerivativeFormat; }
        public void setPreferredDerivativeFormat(String preferredDerivativeFormat) { this.preferredDerivativeFormat = preferredDerivativeFormat; }
        public int getSignedUrlTtlSeconds() { return signedUrlTtlSeconds; }
        public void setSignedUrlTtlSeconds(int signedUrlTtlSeconds) { this.signedUrlTtlSeconds = signedUrlTtlSeconds; }
        public String getSigningSecret() { return signingSecret; }
        public void setSigningSecret(String signingSecret) { this.signingSecret = signingSecret; }
        public int getMaxProcessingAttempts() { return maxProcessingAttempts; }
        public void setMaxProcessingAttempts(int maxProcessingAttempts) { this.maxProcessingAttempts = maxProcessingAttempts; }
        public int getWorkerThreads() { return workerThreads; }
        public void setWorkerThreads(int workerThreads) { this.workerThreads = workerThreads; }
        public int getQueueCapacity() { return queueCapacity; }
        public void setQueueCapacity(int queueCapacity) { this.queueCapacity = queueCapacity; }
        public int getRateLimitPerMinute() { return rateLimitPerMinute; }
        public void setRateLimitPerMinute(int rateLimitPerMinute) { this.rateLimitPerMinute = rateLimitPerMinute; }
        public int getMaxConcurrentUploadsPerUser() { return maxConcurrentUploadsPerUser; }
        public void setMaxConcurrentUploadsPerUser(int maxConcurrentUploadsPerUser) { this.maxConcurrentUploadsPerUser = maxConcurrentUploadsPerUser; }
        public int getLeaseSeconds() { return leaseSeconds; }
        public void setLeaseSeconds(int leaseSeconds) { this.leaseSeconds = leaseSeconds; }
        public int getOrphanRetentionMinutes() { return orphanRetentionMinutes; }
        public void setOrphanRetentionMinutes(int orphanRetentionMinutes) { this.orphanRetentionMinutes = orphanRetentionMinutes; }
    }

    /** 内部聊天配置：白名单管理与 WebSocket 票据。 */
    public static class Chat {
        /** 留空则关闭白名单管理接口；生产用 CHAT_ADMIN_TOKEN 注入。 */
        private String adminToken = "";
        /** 是否要求管理员显式加入白名单。默认 false：所有站点注册用户均可使用聊天。 */
        private boolean requireWhitelist = false;
        private String fileDir = "./data/chat-files";
        private String stunUrl = "";
        private String turnUrl = "";
        private String turnUser = "";
        private String turnPassword = "";
        private final Apns apns = new Apns();
        private final Update update = new Update();

        public Apns getApns() { return apns; }
        public Update getUpdate() { return update; }

        /** 客户端应用内更新配置（读取外部 JSON 清单，无需重启服务端即可发版）。 */
        public static class Update {
            private String manifestPath = "./data/chat-updates.json";

            public String getManifestPath() { return manifestPath; }
            public void setManifestPath(String manifestPath) { this.manifestPath = manifestPath; }
        }

        public String getFileDir() { return fileDir; }
        public void setFileDir(String value) { fileDir = value; }
        public String getStunUrl() { return stunUrl; }
        public void setStunUrl(String value) { stunUrl = value; }
        public String getTurnUrl() { return turnUrl; }
        public void setTurnUrl(String value) { turnUrl = value; }
        public String getTurnUser() { return turnUser; }
        public void setTurnUser(String value) { turnUser = value; }
        public String getTurnPassword() { return turnPassword; }
        public void setTurnPassword(String value) { turnPassword = value; }

        /** Apple APNs（常规消息推送 + PushKit/CallKit VoIP 来电唤醒）配置。 */
        public static class Apns {
            private boolean enabled = false;
            private String teamId = "";
            private String keyId = "";
            private String keyPath = "";
            private String bundleId = "com.wenheblue.chatApp";
            private String defaultEnv = "production";
            private String sandboxUrl = "https://api.sandbox.push.apple.com";
            private String productionUrl = "https://api.push.apple.com";

            public boolean isEnabled() { return enabled; }
            public void setEnabled(boolean enabled) { this.enabled = enabled; }
            public String getTeamId() { return teamId; }
            public void setTeamId(String teamId) { this.teamId = teamId; }
            public String getKeyId() { return keyId; }
            public void setKeyId(String keyId) { this.keyId = keyId; }
            public String getKeyPath() { return keyPath; }
            public void setKeyPath(String keyPath) { this.keyPath = keyPath; }
            public String getBundleId() { return bundleId; }
            public void setBundleId(String bundleId) { this.bundleId = bundleId; }
            public String getDefaultEnv() { return defaultEnv; }
            public void setDefaultEnv(String defaultEnv) { this.defaultEnv = defaultEnv; }
            public String getSandboxUrl() { return sandboxUrl; }
            public void setSandboxUrl(String sandboxUrl) { this.sandboxUrl = sandboxUrl; }
            public String getProductionUrl() { return productionUrl; }
            public void setProductionUrl(String productionUrl) { this.productionUrl = productionUrl; }

            public boolean isConfigured() {
                return enabled && !isBlank(teamId) && !isBlank(keyId)
                        && !isBlank(keyPath) && !isBlank(bundleId);
            }

            private static boolean isBlank(String value) {
                return value == null || value.isBlank();
            }
        }

        private int ticketTtlSeconds = 60;
        private int maxMembers = 50;
        private int historyLimit = 50;
        private List<String> allowedOrigins = new ArrayList<>(Arrays.asList(
                "https://wenheblue.cn", "https://www.wenheblue.cn",
                "http://localhost:5173", "http://127.0.0.1:5173"));

        public String getAdminToken() { return adminToken; }
        public void setAdminToken(String adminToken) { this.adminToken = adminToken; }
        public boolean isRequireWhitelist() { return requireWhitelist; }
        public void setRequireWhitelist(boolean requireWhitelist) { this.requireWhitelist = requireWhitelist; }
        public int getTicketTtlSeconds() { return ticketTtlSeconds; }
        public void setTicketTtlSeconds(int ticketTtlSeconds) { this.ticketTtlSeconds = ticketTtlSeconds; }
        public int getMaxMembers() { return maxMembers; }
        public void setMaxMembers(int maxMembers) { this.maxMembers = maxMembers; }
        public int getHistoryLimit() { return historyLimit; }
        public void setHistoryLimit(int historyLimit) { this.historyLimit = historyLimit; }
        public List<String> getAllowedOrigins() { return allowedOrigins; }
        public void setAllowedOrigins(List<String> allowedOrigins) { this.allowedOrigins = allowedOrigins; }
    }

    /** 徽章配置：人工授予接口的管理令牌。 */
    public static class Badges {
        /** 留空则关闭人工授予接口；生产环境用 BADGE_ADMIN_TOKEN 注入。 */
        private String adminToken = "";

        public String getAdminToken() { return adminToken; }
        public void setAdminToken(String adminToken) { this.adminToken = adminToken; }
    }

    /** 留言实时通道配置；限时用于清理失联会话，避免长连接无限累积。 */
    public static class WebSocketProps {
        private List<String> allowedOrigins = new ArrayList<>(Arrays.asList(
                "http://localhost:5173", "http://127.0.0.1:5173",
                "http://localhost:4173", "http://127.0.0.1:4173",
                "https://wenheblue.cn", "https://www.wenheblue.cn",
                "http://123.57.251.139", "https://123.57.251.139"));
        private long heartbeatIntervalMs = 30_000;
        private long heartbeatTimeoutMs = 90_000;
        private int maxSubscriptions = 20;

        public List<String> getAllowedOrigins() { return allowedOrigins; }
        public void setAllowedOrigins(List<String> allowedOrigins) { this.allowedOrigins = allowedOrigins; }
        public long getHeartbeatIntervalMs() { return heartbeatIntervalMs; }
        public void setHeartbeatIntervalMs(long heartbeatIntervalMs) { this.heartbeatIntervalMs = heartbeatIntervalMs; }
        public long getHeartbeatTimeoutMs() { return heartbeatTimeoutMs; }
        public void setHeartbeatTimeoutMs(long heartbeatTimeoutMs) { this.heartbeatTimeoutMs = heartbeatTimeoutMs; }
        public int getMaxSubscriptions() { return maxSubscriptions; }
        public void setMaxSubscriptions(int maxSubscriptions) { this.maxSubscriptions = maxSubscriptions; }
    }

    public static class Oss {
        private String endpoint = "https://oss-cn-beijing.aliyuncs.com";
        /** 可选内网上传端点（如 https://oss-cn-beijing-internal.aliyuncs.com），仅用于服务端直传 OSS 加速，不影响外网 URL */
        private String internalEndpoint = "";
        private String bucket = "myweb-wenhe";
        private String accessKeyId = "";
        private String accessKeySecret = "";
        /** 公网访问前缀，留空则用 https://{bucket}.{endpoint域名} 拼接 */
        private String publicBaseUrl = "";
        /** 自定义下载域名/CDN 前缀（需 CNAME 绑定本 bucket），用于 APK 等 OSS 默认域名禁止分发的资源；留空则用默认域名签名 */
        private String downloadBaseUrl = "";
        /** 留言图片存放目录前缀 */
        private String directory = "guestbook";
        private long maxBytes = 5 * 1024 * 1024;

        public String getEndpoint() { return endpoint; }
        public void setEndpoint(String endpoint) { this.endpoint = endpoint; }
        public String getInternalEndpoint() { return internalEndpoint; }
        public void setInternalEndpoint(String internalEndpoint) { this.internalEndpoint = internalEndpoint; }
        public String getBucket() { return bucket; }
        public void setBucket(String bucket) { this.bucket = bucket; }
        public String getAccessKeyId() { return accessKeyId; }
        public void setAccessKeyId(String accessKeyId) { this.accessKeyId = accessKeyId; }
        public String getAccessKeySecret() { return accessKeySecret; }
        public void setAccessKeySecret(String accessKeySecret) { this.accessKeySecret = accessKeySecret; }
        public String getPublicBaseUrl() { return publicBaseUrl; }
        public void setPublicBaseUrl(String publicBaseUrl) { this.publicBaseUrl = publicBaseUrl; }
        public String getDownloadBaseUrl() { return downloadBaseUrl; }
        public void setDownloadBaseUrl(String downloadBaseUrl) { this.downloadBaseUrl = downloadBaseUrl; }
        public String getDirectory() { return directory; }
        public void setDirectory(String directory) { this.directory = directory; }
        public long getMaxBytes() { return maxBytes; }
        public void setMaxBytes(long maxBytes) { this.maxBytes = maxBytes; }
    }

    public static class Comment {
        private int pageSizeDefault = 20;
        private int pageSizeMax = 50;
        private long minElapsedMs = 3000;
        private int ipWindowMinutes = 10;
        private int ipLimit = 3;
        private int siteHourLimit = 30;
        private int maxLinks = 2;

        public int getPageSizeDefault() { return pageSizeDefault; }
        public void setPageSizeDefault(int pageSizeDefault) { this.pageSizeDefault = pageSizeDefault; }
        public int getPageSizeMax() { return pageSizeMax; }
        public void setPageSizeMax(int pageSizeMax) { this.pageSizeMax = pageSizeMax; }
        public long getMinElapsedMs() { return minElapsedMs; }
        public void setMinElapsedMs(long minElapsedMs) { this.minElapsedMs = minElapsedMs; }
        public int getIpWindowMinutes() { return ipWindowMinutes; }
        public void setIpWindowMinutes(int ipWindowMinutes) { this.ipWindowMinutes = ipWindowMinutes; }
        public int getIpLimit() { return ipLimit; }
        public void setIpLimit(int ipLimit) { this.ipLimit = ipLimit; }
        public int getSiteHourLimit() { return siteHourLimit; }
        public void setSiteHourLimit(int siteHourLimit) { this.siteHourLimit = siteHourLimit; }
        public int getMaxLinks() { return maxLinks; }
        public void setMaxLinks(int maxLinks) { this.maxLinks = maxLinks; }
    }
}
