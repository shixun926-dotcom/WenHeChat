package cn.wenheblue.blog.chat;

import cn.wenheblue.blog.config.BlogProperties;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.stereotype.Component;

import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.KeyFactory;
import java.security.PrivateKey;
import java.security.Signature;
import java.security.spec.PKCS8EncodedKeySpec;
import java.time.Duration;
import java.time.Instant;
import java.util.Base64;
import java.util.Map;

/**
 * 零第三方依赖的 Apple APNs HTTP/2 客户端（基于 JDK 21 HttpClient + ES256 P1363 JWT）。
 * 支持常规 alert 推送与 PushKit/CallKit VoIP 推送。
 */
@Component
public class ApnsClient {

    private static final Logger log = LoggerFactory.getLogger(ApnsClient.class);
    private static final Base64.Encoder BASE64_URL = Base64.getUrlEncoder().withoutPadding();
    private static final long JWT_CACHE_SECONDS = 50 * 60;

    private final BlogProperties properties;
    private final ObjectMapper mapper;
    private final Transport transport;

    private volatile CachedJwt cachedJwt;
    private volatile CachedKey cachedKey;

    @FunctionalInterface
    interface Transport {
        PushResult send(URI uri, Map<String, String> headers, String jsonBody) throws IOException, InterruptedException;
    }

    public record PushResult(int status, String reason) {
        public boolean isSuccess() {
            return status >= 200 && status < 300;
        }

        public boolean isInvalidToken() {
            return status == 410
                    || "BadDeviceToken".equals(reason)
                    || "DeviceTokenNotForTopic".equals(reason)
                    || "Unregistered".equals(reason);
        }
    }

    private record CachedKey(String path, PrivateKey key) { }

    private record CachedJwt(String fingerprint, long issuedAt, String token) { }

    @Autowired
    public ApnsClient(BlogProperties properties, ObjectMapper mapper) {
        this.properties = properties;
        this.mapper = mapper;
        HttpClient http = HttpClient.newBuilder()
                .version(HttpClient.Version.HTTP_2)
                .connectTimeout(Duration.ofSeconds(8))
                .build();
        this.transport = (uri, headers, jsonBody) -> {
            HttpRequest.Builder builder = HttpRequest.newBuilder(uri)
                    .timeout(Duration.ofSeconds(10))
                    .POST(HttpRequest.BodyPublishers.ofString(jsonBody, StandardCharsets.UTF_8));
            headers.forEach(builder::header);
            HttpResponse<String> response = http.send(builder.build(), HttpResponse.BodyHandlers.ofString(StandardCharsets.UTF_8));
            String reason = parseReason(response.body());
            return new PushResult(response.statusCode(), reason);
        };
    }

    /** 仅用于单元测试注入假传输层。 */
    ApnsClient(BlogProperties properties, ObjectMapper mapper, Transport transport) {
        this.properties = properties;
        this.mapper = mapper;
        this.transport = transport;
    }

    public boolean isConfigured() {
        return properties.getChat().getApns().isConfigured();
    }

    public PushResult sendAlert(String deviceToken, String environment, Map<String, Object> payload) {
        BlogProperties.Chat.Apns cfg = properties.getChat().getApns();
        return send(deviceToken, environment, cfg.getBundleId(), "alert", 10, 0, payload);
    }

    public PushResult sendVoip(String deviceToken, String environment, long expirationEpochSeconds, Map<String, Object> payload) {
        BlogProperties.Chat.Apns cfg = properties.getChat().getApns();
        return send(deviceToken, environment, cfg.getBundleId() + ".voip", "voip", 10, expirationEpochSeconds, payload);
    }

    private PushResult send(String deviceToken, String environment, String topic, String pushType,
                            int priority, long expirationEpochSeconds, Map<String, Object> payload) {
        BlogProperties.Chat.Apns cfg = properties.getChat().getApns();
        if (!cfg.isConfigured()) {
            return new PushResult(0, "Disabled");
        }
        try {
            String base = "sandbox".equalsIgnoreCase(environment) ? cfg.getSandboxUrl() : cfg.getProductionUrl();
            String cleanBase = base.endsWith("/") ? base.substring(0, base.length() - 1) : base;
            URI uri = URI.create(cleanBase + "/3/device/" + deviceToken);
            String jwt = bearerJwt(cfg);
            String json = mapper.writeValueAsString(payload);
            Map<String, String> headers = new java.util.LinkedHashMap<>();
            headers.put("authorization", "bearer " + jwt);
            headers.put("apns-topic", topic);
            headers.put("apns-push-type", pushType);
            headers.put("apns-priority", String.valueOf(priority));
            headers.put("apns-expiration", String.valueOf(Math.max(0, expirationEpochSeconds)));
            headers.put("content-type", "application/json");
            return transport.send(uri, headers, json);
        } catch (Exception e) {
            log.warn("apns send failed type={} token=***{} error={}",
                    pushType, tail(deviceToken), e.getMessage());
            return new PushResult(0, e.getClass().getSimpleName());
        }
    }

    String bearerJwt(BlogProperties.Chat.Apns cfg) throws Exception {
        long now = Instant.now().getEpochSecond();
        String fingerprint = cfg.getTeamId() + "|" + cfg.getKeyId() + "|" + cfg.getKeyPath();
        CachedJwt existing = cachedJwt;
        if (existing != null && existing.fingerprint.equals(fingerprint)
                && now - existing.issuedAt < JWT_CACHE_SECONDS) {
            return existing.token;
        }
        synchronized (this) {
            existing = cachedJwt;
            now = Instant.now().getEpochSecond();
            if (existing != null && existing.fingerprint.equals(fingerprint)
                    && now - existing.issuedAt < JWT_CACHE_SECONDS) {
                return existing.token;
            }
            PrivateKey key = loadKey(cfg.getKeyPath());
            String header = BASE64_URL.encodeToString(
                    mapper.writeValueAsBytes(Map.of("alg", "ES256", "kid", cfg.getKeyId())));
            String claims = BASE64_URL.encodeToString(
                    mapper.writeValueAsBytes(Map.of("iss", cfg.getTeamId(), "iat", now)));
            String signingInput = header + "." + claims;
            Signature signer = Signature.getInstance("SHA256withECDSAinP1363Format");
            signer.initSign(key);
            signer.update(signingInput.getBytes(StandardCharsets.US_ASCII));
            String jwt = signingInput + "." + BASE64_URL.encodeToString(signer.sign());
            cachedJwt = new CachedJwt(fingerprint, now, jwt);
            return jwt;
        }
    }

    private PrivateKey loadKey(String keyPath) throws Exception {
        CachedKey existing = cachedKey;
        if (existing != null && existing.path.equals(keyPath)) {
            return existing.key;
        }
        String pem = Files.readString(Path.of(keyPath), StandardCharsets.UTF_8);
        String body = pem
                .replace("-----BEGIN PRIVATE KEY-----", "")
                .replace("-----END PRIVATE KEY-----", "")
                .replaceAll("\\s+", "");
        byte[] der = Base64.getDecoder().decode(body);
        PrivateKey key = KeyFactory.getInstance("EC").generatePrivate(new PKCS8EncodedKeySpec(der));
        cachedKey = new CachedKey(keyPath, key);
        return key;
    }

    private String parseReason(String body) {
        if (body == null || body.isBlank()) return "";
        try {
            JsonNode node = mapper.readTree(body);
            JsonNode reason = node.get("reason");
            return reason == null ? "" : reason.asText("");
        } catch (Exception ignored) {
            return "";
        }
    }

    static String tail(String token) {
        if (token == null || token.length() <= 6) return "******";
        return token.substring(token.length() - 6);
    }
}
