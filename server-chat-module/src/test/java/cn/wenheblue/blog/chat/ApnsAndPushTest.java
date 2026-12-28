package cn.wenheblue.blog.chat;

import cn.wenheblue.blog.config.BlogProperties;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.Signature;
import java.security.spec.ECGenParameterSpec;
import java.time.Instant;
import java.util.Base64;
import java.util.Map;
import java.util.concurrent.atomic.AtomicReference;

import static org.assertj.core.api.Assertions.assertThat;

class ApnsAndPushTest {

    @TempDir
    Path tempDir;

    private BlogProperties configuredProps() throws Exception {
        KeyPairGenerator kpg = KeyPairGenerator.getInstance("EC");
        kpg.initialize(new ECGenParameterSpec("secp256r1"));
        KeyPair kp = kpg.generateKeyPair();
        String b64 = Base64.getMimeEncoder(64, "\n".getBytes(StandardCharsets.US_ASCII))
                .encodeToString(kp.getPrivate().getEncoded());
        Path keyFile = tempDir.resolve("AuthKey_TESTKEY123.p8");
        Files.writeString(keyFile,
                "-----BEGIN PRIVATE KEY-----\n" + b64 + "\n-----END PRIVATE KEY-----\n",
                StandardCharsets.US_ASCII);

        BlogProperties props = new BlogProperties();
        var apns = props.getChat().getApns();
        apns.setEnabled(true);
        apns.setTeamId("TEAM123456");
        apns.setKeyId("TESTKEY123");
        apns.setKeyPath(keyFile.toString());
        apns.setBundleId("com.wenheblue.chatApp");
        return props;
    }

    @Test
    void signsAndCachesValidEs256Jwt() throws Exception {
        KeyPairGenerator kpg = KeyPairGenerator.getInstance("EC");
        kpg.initialize(new ECGenParameterSpec("secp256r1"));
        KeyPair kp = kpg.generateKeyPair();
        String b64 = Base64.getMimeEncoder(64, "\n".getBytes(StandardCharsets.US_ASCII))
                .encodeToString(kp.getPrivate().getEncoded());
        Path keyFile = tempDir.resolve("key.p8");
        Files.writeString(keyFile,
                "-----BEGIN PRIVATE KEY-----\n" + b64 + "\n-----END PRIVATE KEY-----\n",
                StandardCharsets.US_ASCII);

        BlogProperties props = new BlogProperties();
        var apns = props.getChat().getApns();
        apns.setEnabled(true);
        apns.setTeamId("TEAM123456");
        apns.setKeyId("KID9876543");
        apns.setKeyPath(keyFile.toString());
        apns.setBundleId("com.wenheblue.chatApp");

        ObjectMapper mapper = new ObjectMapper();
        ApnsClient client = new ApnsClient(props, mapper, (uri, headers, body) -> new ApnsClient.PushResult(200, ""));

        String jwt1 = client.bearerJwt(apns);
        String jwt2 = client.bearerJwt(apns);
        assertThat(jwt2).isEqualTo(jwt1);

        String[] parts = jwt1.split("\\.");
        assertThat(parts).hasSize(3);
        Base64.Decoder urlDec = Base64.getUrlDecoder();
        Map<?, ?> header = mapper.readValue(urlDec.decode(parts[0]), Map.class);
        Map<?, ?> claims = mapper.readValue(urlDec.decode(parts[1]), Map.class);
        assertThat(header.get("alg")).isEqualTo("ES256");
        assertThat(header.get("kid")).isEqualTo("KID9876543");
        assertThat(claims.get("iss")).isEqualTo("TEAM123456");
        assertThat(((Number) claims.get("iat")).longValue())
                .isCloseTo(Instant.now().getEpochSecond(), org.assertj.core.data.Offset.offset(5L));

        byte[] sig = urlDec.decode(parts[2]);
        assertThat(sig).hasSize(64); // IEEE P1363 raw r||s format required by Apple APNs
        Signature verifier = Signature.getInstance("SHA256withECDSAinP1363Format");
        verifier.initVerify(kp.getPublic());
        verifier.update((parts[0] + "." + parts[1]).getBytes(StandardCharsets.US_ASCII));
        assertThat(verifier.verify(sig)).isTrue();
    }

    @Test
    void sendsAlertAndVoipWithExpectedTopicsAndInvalidTokenDetection() throws Exception {
        BlogProperties props = configuredProps();
        ObjectMapper mapper = new ObjectMapper();
        AtomicReference<URI> lastUri = new AtomicReference<>();
        AtomicReference<Map<String, String>> lastHeaders = new AtomicReference<>();

        ApnsClient client = new ApnsClient(props, mapper, (uri, headers, body) -> {
            lastUri.set(uri);
            lastHeaders.set(headers);
            return new ApnsClient.PushResult(410, "Unregistered");
        });

        String token = "0123456789abcdef0123456789abcdef";
        ApnsClient.PushResult alert = client.sendAlert(token, "sandbox",
                Map.of("aps", Map.of("alert", Map.of("title", "WenHeChat", "body", "Alice 发来一条消息"))));
        assertThat(lastUri.get().toString()).isEqualTo("https://api.sandbox.push.apple.com/3/device/" + token);
        assertThat(lastHeaders.get().get("apns-topic")).isEqualTo("com.wenheblue.chatApp");
        assertThat(lastHeaders.get().get("apns-push-type")).isEqualTo("alert");
        assertThat(lastHeaders.get().get("apns-priority")).isEqualTo("10");
        assertThat(lastHeaders.get().get("authorization")).startsWith("bearer ");
        assertThat(alert.isSuccess()).isFalse();
        assertThat(alert.isInvalidToken()).isTrue();

        long exp = Instant.now().getEpochSecond() + 55;
        client.sendVoip(token, "production", exp, Map.of("type", "call", "callId", "call-123456789"));
        assertThat(lastUri.get().toString()).isEqualTo("https://api.push.apple.com/3/device/" + token);
        assertThat(lastHeaders.get().get("apns-topic")).isEqualTo("com.wenheblue.chatApp.voip");
        assertThat(lastHeaders.get().get("apns-push-type")).isEqualTo("voip");
        assertThat(lastHeaders.get().get("apns-expiration")).isEqualTo(String.valueOf(exp));

        assertThat(new ApnsClient.PushResult(400, "BadDeviceToken").isInvalidToken()).isTrue();
        assertThat(new ApnsClient.PushResult(400, "DeviceTokenNotForTopic").isInvalidToken()).isTrue();
        assertThat(new ApnsClient.PushResult(500, "InternalServerError").isInvalidToken()).isFalse();
    }
}
