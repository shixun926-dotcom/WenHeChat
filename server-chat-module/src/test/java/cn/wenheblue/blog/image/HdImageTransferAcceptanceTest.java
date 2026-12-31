package cn.wenheblue.blog.image;

import cn.wenheblue.blog.chat.ChatService;
import cn.wenheblue.blog.chat.dto.ChatViews;
import cn.wenheblue.blog.config.BlogProperties;
import cn.wenheblue.blog.domain.GameUser;
import cn.wenheblue.blog.domain.GameUserMapper;
import cn.wenheblue.blog.domain.SiteSession;
import cn.wenheblue.blog.domain.SiteSessionMapper;
import cn.wenheblue.blog.image.domain.ImageAsset;
import cn.wenheblue.blog.image.domain.ImageAssetMapper;
import cn.wenheblue.blog.image.domain.ImageVariant;
import cn.wenheblue.blog.image.domain.ImageVariantMapper;
import cn.wenheblue.blog.service.SiteAuthService;
import com.baomidou.mybatisplus.core.conditions.query.LambdaQueryWrapper;
import com.baomidou.mybatisplus.core.conditions.update.LambdaUpdateWrapper;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Primary;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;
import org.springframework.mock.web.MockMultipartFile;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.MvcResult;

import javax.imageio.ImageIO;
import java.awt.Color;
import java.awt.Graphics2D;
import java.awt.image.BufferedImage;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.time.LocalDateTime;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.List;
import java.util.Locale;
import java.util.UUID;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.function.Predicate;
import java.util.zip.CRC32;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.multipart;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.header;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

/**
 * 高清图片传输功能全量验收测试（覆盖规格文档 AC-01 至 AC-16）。
 */
@SpringBootTest(properties = {
        "spring.datasource.url=jdbc:h2:mem:hd-image-ac;MODE=MySQL;DATABASE_TO_LOWER=TRUE;DB_CLOSE_DELAY=-1",
        "blog.chat.require-whitelist=true",
        "blog.chat.admin-token=ac-admin",
        "blog.redis.enabled=false",
        "blog.images.storage-type=local",
        "blog.images.worker-threads=2",
        "blog.images.queue-capacity=32",
        "blog.images.max-processing-attempts=3",
        "blog.images.rate-limit-per-minute=120",
        "blog.images.max-concurrent-uploads-per-user=8",
        "blog.images.signing-secret=test-signing-secret-for-ac15"
})
@AutoConfigureMockMvc
class HdImageTransferAcceptanceTest {

    @TestConfiguration
    static class FaultInjectableStoreConfig {
        @Bean
        @Primary
        FaultInjectableObjectStore faultInjectableObjectStore(BlogProperties properties) {
            return new FaultInjectableObjectStore(new LocalImageObjectStore(properties));
        }
    }

    static class FaultInjectableObjectStore implements ImageObjectStore {
        private final ImageObjectStore delegate;
        volatile Predicate<String> failOnPutKey;

        FaultInjectableObjectStore(ImageObjectStore delegate) {
            this.delegate = delegate;
        }

        @Override
        public StoredObject put(String objectKey, InputStream data, long contentLength, String contentType) throws IOException {
            Predicate<String> pred = failOnPutKey;
            if (pred != null && pred.test(objectKey)) {
                throw new IOException("Simulated storage write failure for " + objectKey);
            }
            return delegate.put(objectKey, data, contentLength, contentType);
        }

        @Override
        public StoredObject putFile(String objectKey, Path file, String contentType) throws IOException {
            Predicate<String> pred = failOnPutKey;
            if (pred != null && pred.test(objectKey)) {
                throw new IOException("Simulated storage write failure for " + objectKey);
            }
            return delegate.putFile(objectKey, file, contentType);
        }

        @Override
        public InputStream openStream(String objectKey) throws IOException {
            return delegate.openStream(objectKey);
        }

        @Override
        public Path resolveLocalFile(String objectKey) {
            return delegate.resolveLocalFile(objectKey);
        }

        @Override
        public boolean exists(String objectKey) {
            return delegate.exists(objectKey);
        }

        @Override
        public void delete(String objectKey) {
            delegate.delete(objectKey);
        }

        @Override
        public List<String> listKeys(String prefix) throws IOException {
            return delegate.listKeys(prefix);
        }
    }

    @Autowired MockMvc mvc;
    @Autowired ObjectMapper om;
    @Autowired BlogProperties properties;
    @Autowired ChatService chat;
    @Autowired SiteAuthService auth;
    @Autowired GameUserMapper userMapper;
    @Autowired SiteSessionMapper sessionMapper;
    @Autowired ImageAssetMapper assetMapper;
    @Autowired ImageVariantMapper variantMapper;
    @Autowired ImageProcessingService processingService;
    @Autowired FaultInjectableObjectStore objectStore;

    @TempDir static Path imageRootDir;

    record TestActor(SiteAuthService.AuthUser user, String token) {
        String bearer() { return "Bearer " + token; }
    }

    private TestActor alice, bob, charlie;

    @BeforeEach
    void setUp() {
        objectStore.failOnPutKey = null;
        properties.getImages().setLocalDir(imageRootDir.toString());
        properties.getImages().setMaxUploadBytes(20L * 1024 * 1024);
        properties.getImages().setRateLimitPerMinute(120);
        properties.getImages().setMaxConcurrentUploadsPerUser(8);
        properties.getImages().setSignedUrlTtlSeconds(300);
        properties.getImages().setMaxProcessingAttempts(3);
        alice = createActor("Alice");
        bob = createActor("Bob");
        charlie = createActor("Charlie");
    }

    private TestActor createActor(String tag) {
        String pid = UUID.randomUUID().toString();
        GameUser u = new GameUser();
        u.setPid(pid);
        u.setUsername(tag.toLowerCase(Locale.ROOT) + "_" + pid.substring(0, 8) + "@example.com");
        u.setName(tag);
        u.setPasswordHash("unused");
        u.setIsGuest(0);
        userMapper.insert(u);
        chat.addWhitelist("ac-admin", u.getUsername());
        String token = "tok-" + UUID.randomUUID();
        SiteSession s = new SiteSession();
        s.setToken(token);
        s.setUserPid(pid);
        s.setCreatedAt(LocalDateTime.now());
        s.setExpiresAt(LocalDateTime.now().plusDays(1));
        sessionMapper.insert(s);
        return new TestActor(auth.userByPid(pid), token);
    }

    /* ---------------- AC-01: ORIGINAL JPEG & PNG 字节级无损往返 ---------------- */
    @Test
    void ac01_originalJpegAndPngAreByteIdentical() throws Exception {
        byte[] srcJpg = createOpaqueImageBytes(800, 600, "jpg");
        String jpgSha = sha256(srcJpg);
        String jpgId = uploadImage(alice, "photo.jpg", "image/jpeg", srcJpg, "ORIGINAL", null);
        JsonNode jpgStatus = waitForTerminalStatus(alice, jpgId);
        assertThat(jpgStatus.path("status").asText()).isEqualTo("READY");
        assertThat(jpgStatus.path("originalAvailable").asBoolean()).isTrue();

        MvcResult jpgDl = mvc.perform(get("/api/images/" + jpgId + "/original")
                        .header(HttpHeaders.AUTHORIZATION, alice.bearer()))
                .andExpect(status().isOk())
                .andExpect(header().string("X-Image-Sha256", jpgSha))
                .andExpect(header().string("X-Content-Type-Options", "nosniff"))
                .andExpect(header().string(HttpHeaders.CONTENT_DISPOSITION, org.hamcrest.Matchers.containsString("attachment")))
                .andExpect(header().string(HttpHeaders.CACHE_CONTROL, org.hamcrest.Matchers.containsString("private")))
                .andReturn();
        byte[] dlJpg = jpgDl.getResponse().getContentAsByteArray();
        assertThat(dlJpg).hasSize(srcJpg.length);
        assertThat(sha256(dlJpg)).isEqualTo(jpgSha);
        assertThat(dlJpg).isEqualTo(srcJpg);

        byte[] srcPng = createOpaqueImageBytes(640, 480, "png");
        String pngSha = sha256(srcPng);
        String pngId = uploadImage(alice, "截图 测试.png", "image/png", srcPng, "ORIGINAL", null);
        waitForTerminalStatus(alice, pngId);
        byte[] dlPng = mvc.perform(get("/api/images/" + pngId + "/original")
                        .header(HttpHeaders.AUTHORIZATION, alice.bearer()))
                .andExpect(status().isOk())
                .andExpect(header().string("X-Image-Sha256", pngSha))
                .andReturn().getResponse().getContentAsByteArray();
        assertThat(dlPng).hasSize(srcPng.length);
        assertThat(sha256(dlPng)).isEqualTo(pngSha);
        assertThat(dlPng).isEqualTo(srcPng);

        System.out.printf("[AC-01] JPEG len=%d sha256=%s MATCH | PNG len=%d sha256=%s MATCH%n",
                srcJpg.length, jpgSha, srcPng.length, pngSha);
    }

    /* ---------------- AC-02: 4000x3000 等比衍生尺寸验证 ---------------- */
    @Test
    void ac02_landscape4000x3000DerivativeDimensions() throws Exception {
        byte[] src4k = createOpaqueImageBytes(4000, 3000, "jpg");
        String sha = sha256(src4k);
        String id = uploadImage(alice, "4k_landscape.jpg", "image/jpeg", src4k, "ORIGINAL", null);
        JsonNode st = waitForTerminalStatus(alice, id);
        assertThat(st.path("status").asText()).isEqualTo("READY");
        assertThat(st.path("width").asInt()).isEqualTo(4000);
        assertThat(st.path("height").asInt()).isEqualTo(3000);
        assertThat(st.path("variants").path("thumbnail").path("width").asInt()).isEqualTo(360);
        assertThat(st.path("variants").path("thumbnail").path("height").asInt()).isEqualTo(270);
        assertThat(st.path("variants").path("preview").path("width").asInt()).isEqualTo(2048);
        assertThat(st.path("variants").path("preview").path("height").asInt()).isEqualTo(1536);

        BufferedImage thumbImg = decodeBytes(downloadVariant(alice, id, "thumbnail"));
        BufferedImage previewImg = decodeBytes(downloadVariant(alice, id, "preview"));
        byte[] origBytes = downloadVariant(alice, id, "original");
        BufferedImage origImg = decodeBytes(origBytes);

        assertThat(thumbImg.getWidth()).isEqualTo(360);
        assertThat(thumbImg.getHeight()).isEqualTo(270);
        assertThat(previewImg.getWidth()).isEqualTo(2048);
        assertThat(previewImg.getHeight()).isEqualTo(1536);
        assertThat(origImg.getWidth()).isEqualTo(4000);
        assertThat(origImg.getHeight()).isEqualTo(3000);
        assertThat(sha256(origBytes)).isEqualTo(sha);

        System.out.printf("[AC-02] 4000x3000 -> thumb=%dx%d preview=%dx%d orig=%dx%d sha256=%s%n",
                thumbImg.getWidth(), thumbImg.getHeight(),
                previewImg.getWidth(), previewImg.getHeight(),
                origImg.getWidth(), origImg.getHeight(), sha);
    }

    /* ---------------- AC-03: 200x100 小图不放大不变形 ---------------- */
    @Test
    void ac03_smallImage200x100NotUpscaled() throws Exception {
        byte[] small = createOpaqueImageBytes(200, 100, "png");
        String id = uploadImage(alice, "small.png", "image/png", small, "NORMAL", null);
        JsonNode st = waitForTerminalStatus(alice, id);
        assertThat(st.path("status").asText()).isEqualTo("READY");
        assertThat(st.path("variants").path("thumbnail").path("width").asInt()).isEqualTo(200);
        assertThat(st.path("variants").path("thumbnail").path("height").asInt()).isEqualTo(100);
        assertThat(st.path("variants").path("preview").path("width").asInt()).isEqualTo(200);
        assertThat(st.path("variants").path("preview").path("height").asInt()).isEqualTo(100);

        BufferedImage thumbImg = decodeBytes(downloadVariant(alice, id, "thumbnail"));
        BufferedImage prevImg = decodeBytes(downloadVariant(alice, id, "preview"));
        assertThat(thumbImg.getWidth()).isEqualTo(200);
        assertThat(thumbImg.getHeight()).isEqualTo(100);
        assertThat(prevImg.getWidth()).isEqualTo(200);
        assertThat(prevImg.getHeight()).isEqualTo(100);
    }

    /* ---------------- AC-04: EXIF Orientation=6 旋转摆正 + GPS 剥离 + 原图原样 ---------------- */
    @Test
    void ac04_exifRotationAndGpsStrippingOnDerivativesWhileOriginalPreserved() throws Exception {
        String gpsMarker = "GPS_SECRET_39.9042N_116.4074E";
        byte[] exifJpg = createExifOriented6JpegWithGps(600, 400, gpsMarker);
        String origSha = sha256(exifJpg);
        assertThat(new String(exifJpg, StandardCharsets.ISO_8859_1)).contains(gpsMarker);

        String id = uploadImage(alice, "camera_gps.jpg", "image/jpeg", exifJpg, "ORIGINAL", null);
        JsonNode st = waitForTerminalStatus(alice, id);
        assertThat(st.path("status").asText()).isEqualTo("READY");
        // 旋转 90° CW 后，600x400 变为 400x600 竖图
        assertThat(st.path("width").asInt()).isEqualTo(400);
        assertThat(st.path("height").asInt()).isEqualTo(600);
        assertThat(st.path("variants").path("thumbnail").path("width").asInt()).isEqualTo(240);
        assertThat(st.path("variants").path("thumbnail").path("height").asInt()).isEqualTo(360);
        assertThat(st.path("variants").path("preview").path("width").asInt()).isEqualTo(400);
        assertThat(st.path("variants").path("preview").path("height").asInt()).isEqualTo(600);

        byte[] thumbBytes = downloadVariant(alice, id, "thumbnail");
        byte[] prevBytes = downloadVariant(alice, id, "preview");
        byte[] origBytes = downloadVariant(alice, id, "original");

        // 衍生图完全不含 GPS / EXIF 敏感信息
        assertThat(new String(thumbBytes, StandardCharsets.ISO_8859_1)).doesNotContain(gpsMarker).doesNotContain("Exif");
        assertThat(new String(prevBytes, StandardCharsets.ISO_8859_1)).doesNotContain(gpsMarker).doesNotContain("Exif");

        // 旋转方向像素验证：原图左上角红色在顺时针旋转 90° 后位于右上角
        BufferedImage prevImg = decodeBytes(prevBytes);
        assertThat(prevImg.getWidth()).isEqualTo(400);
        assertThat(prevImg.getHeight()).isEqualTo(600);
        Color topRight = new Color(prevImg.getRGB(380, 20));
        Color bottomLeft = new Color(prevImg.getRGB(20, 580));
        assertThat(topRight.getRed()).isGreaterThan(180);
        assertThat(topRight.getBlue()).isLessThan(80);
        assertThat(bottomLeft.getBlue()).isGreaterThan(180);
        assertThat(bottomLeft.getRed()).isLessThan(80);

        // 原图字节与 SHA-256 与上传完全一致（未被剥离或重写）
        assertThat(origBytes).isEqualTo(exifJpg);
        assertThat(sha256(origBytes)).isEqualTo(origSha);
        assertThat(new String(origBytes, StandardCharsets.ISO_8859_1)).contains(gpsMarker);
    }

    /* ---------------- AC-05: 透明 PNG 保留 Alpha 通道 ---------------- */
    @Test
    void ac05_transparentPngPreservesAlphaChannel() throws Exception {
        BufferedImage img = new BufferedImage(500, 300, BufferedImage.TYPE_INT_ARGB);
        Graphics2D g = img.createGraphics();
        // 左半部分完全透明 (alpha=0)，右半部分不透明绿色
        g.setColor(new Color(0, 200, 80, 255));
        g.fillRect(250, 0, 250, 300);
        g.dispose();
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        ImageIO.write(img, "png", bos);
        byte[] transparentPng = bos.toByteArray();

        String id = uploadImage(alice, "logo_alpha.png", "image/png", transparentPng, "NORMAL", null);
        JsonNode st = waitForTerminalStatus(alice, id);
        assertThat(st.path("status").asText()).isEqualTo("READY");
        assertThat(st.path("variants").path("preview").path("mimeType").asText())
                .isIn("image/png", "image/webp");

        BufferedImage prevImg = decodeBytes(downloadVariant(alice, id, "preview"));
        assertThat(prevImg.getColorModel().hasAlpha()).isTrue();
        int leftAlpha = (prevImg.getRGB(20, 150) >>> 24) & 0xFF;
        int rightAlpha = (prevImg.getRGB(450, 150) >>> 24) & 0xFF;
        assertThat(leftAlpha).isZero();
        assertThat(rightAlpha).isEqualTo(255);
    }

    /* ---------------- AC-06: NORMAL 模式不提供原图且清理暂存对象 ---------------- */
    @Test
    void ac06_normalModeDeletesStagingAndBlocksOriginalEndpoint() throws Exception {
        byte[] src = createOpaqueImageBytes(900, 600, "jpg");
        String id = uploadImage(alice, "normal_only.jpg", "image/jpeg", src, "NORMAL", null);
        JsonNode st = waitForTerminalStatus(alice, id);
        assertThat(st.path("status").asText()).isEqualTo("READY");
        assertThat(st.path("originalAvailable").asBoolean()).isFalse();
        assertThat(st.path("variants").has("original")).isFalse();
        assertThat(st.path("variants").has("thumbnail")).isTrue();
        assertThat(st.path("variants").has("preview")).isTrue();

        // /thumbnail 与 /preview 可正常读取
        mvc.perform(get("/api/images/" + id + "/thumbnail").header(HttpHeaders.AUTHORIZATION, alice.bearer()))
                .andExpect(status().isOk())
                .andExpect(header().string(HttpHeaders.CONTENT_DISPOSITION, "inline"));
        mvc.perform(get("/api/images/" + id + "/preview").header(HttpHeaders.AUTHORIZATION, alice.bearer()))
                .andExpect(status().isOk());

        // /original 必须返回 404
        mvc.perform(get("/api/images/" + id + "/original").header(HttpHeaders.AUTHORIZATION, alice.bearer()))
                .andExpect(status().isNotFound())
                .andExpect(jsonPath("$.data.failureCode").value("ORIGINAL_NOT_AVAILABLE"));

        // 暂存对象必须已清理
        assertThat(objectStore.exists("images/_staging/" + id + ".src")).isFalse();
        assertThat(objectStore.exists("images/" + id + "/original")).isFalse();
        ImageAsset row = assetMapper.selectById(id);
        assertThat(row.getStagingKey()).isNull();
    }

    /* ---------------- AC-07 & AC-08: 聊天接收方按需分级读取 + ETag 304 + Range 206/416 ---------------- */
    @Test
    void ac07AndAc08_chatRecipientReadsThumbnailPreviewAndOriginalWithEtagAndRange() throws Exception {
        long roomId = chat.createConversation(alice.user(),
                new ChatViews.CreateConversationRequest("single", null, List.of(bob.user().pid()))).id();
        byte[] src = createOpaqueImageBytes(1200, 900, "jpg");
        String srcSha = sha256(src);
        String imgId = uploadImage(alice, "chat_hd.jpg", "image/jpeg", src, "ORIGINAL", null);
        waitForTerminalStatus(alice, imgId);

        // Alice 在聊天会话中引用该高清图片发送消息
        ChatViews.MessageView sent = chat.sendMessage(alice.user(),
                new ChatViews.SendMessageRequest(roomId, "image", "", null, "hd-msg-1", null, imgId));
        assertThat(sent.imageAsset()).isNotNull();
        assertThat(sent.imageAsset().imageId()).isEqualTo(imgId);
        assertThat(sent.imageAsset().originalAvailable()).isTrue();
        assertThat(sent.imageAsset().thumbnailUrl()).isEqualTo("/api/images/" + imgId + "/thumbnail");
        assertThat(sent.imageAsset().previewUrl()).isEqualTo("/api/images/" + imgId + "/preview");
        assertThat(sent.imageAsset().originalUrl()).isEqualTo("/api/images/" + imgId + "/original");
        assertThat(sent.imageAsset().originalSha256()).isEqualTo(srcSha);

        // Bob 拉取聊天记录并分级访问
        ChatViews.MessagePage page = chat.listMessages(bob.user(), roomId, null, 20);
        assertThat(page.messages()).hasSize(1);
        assertThat(page.messages().get(0).imageAsset().thumbnailUrl()).isEqualTo("/api/images/" + imgId + "/thumbnail");

        // 1. 缩略图 + ETag / 304 条件请求
        MvcResult thumbRes = mvc.perform(get("/api/images/" + imgId + "/thumbnail")
                        .header(HttpHeaders.AUTHORIZATION, bob.bearer()))
                .andExpect(status().isOk())
                .andReturn();
        String thumbEtag = thumbRes.getResponse().getHeader(HttpHeaders.ETAG);
        assertThat(thumbEtag).isNotBlank();
        mvc.perform(get("/api/images/" + imgId + "/thumbnail")
                        .header(HttpHeaders.AUTHORIZATION, bob.bearer())
                        .header(HttpHeaders.IF_NONE_MATCH, thumbEtag))
                .andExpect(status().isNotModified());

        // 2. 高清预览
        byte[] prevBytes = downloadVariant(bob, imgId, "preview");
        assertThat(decodeBytes(prevBytes).getWidth()).isEqualTo(1200);

        // 3. 原图按需下载 + SHA-256 完整匹配
        byte[] origBytes = downloadVariant(bob, imgId, "original");
        assertThat(origBytes).isEqualTo(src);
        assertThat(sha256(origBytes)).isEqualTo(srcSha);

        // 4. Range / 206 与非法范围 416
        MvcResult partial = mvc.perform(get("/api/images/" + imgId + "/original")
                        .header(HttpHeaders.AUTHORIZATION, bob.bearer())
                        .header(HttpHeaders.RANGE, "bytes=0-1023"))
                .andExpect(status().isPartialContent())
                .andExpect(header().string(HttpHeaders.CONTENT_RANGE, "bytes 0-1023/" + src.length))
                .andReturn();
        assertThat(partial.getResponse().getContentAsByteArray())
                .isEqualTo(Arrays.copyOfRange(src, 0, 1024));

        mvc.perform(get("/api/images/" + imgId + "/original")
                        .header(HttpHeaders.AUTHORIZATION, bob.bearer())
                        .header(HttpHeaders.RANGE, "bytes=" + (src.length + 100) + "-" + (src.length + 200)))
                .andExpect(status().isRequestedRangeNotSatisfiable())
                .andExpect(header().string(HttpHeaders.CONTENT_RANGE, "bytes */" + src.length));
    }

    /* ---------------- AC-09: 非授权用户被拒绝且不泄露内部对象键 ---------------- */
    @Test
    void ac09_unauthorizedUserRejectedWithoutLeakingObjectKeys() throws Exception {
        long roomId = chat.createConversation(alice.user(),
                new ChatViews.CreateConversationRequest("single", null, List.of(bob.user().pid()))).id();
        byte[] src = createOpaqueImageBytes(400, 300, "jpg");
        String imgId = uploadImage(alice, "private.jpg", "image/jpeg", src, "ORIGINAL", null);
        waitForTerminalStatus(alice, imgId);
        chat.sendMessage(alice.user(),
                new ChatViews.SendMessageRequest(roomId, "image", "", null, "priv-msg-1", null, imgId));

        // 未登录 -> 401
        mvc.perform(get("/api/images/" + imgId + "/thumbnail")).andExpect(status().isUnauthorized());

        // 非会话成员 Charlie -> 403 且无内部路径/对象键泄露
        for (String path : List.of(
                "/api/images/" + imgId,
                "/api/images/" + imgId + "/thumbnail",
                "/api/images/" + imgId + "/preview",
                "/api/images/" + imgId + "/original")) {
            String body = mvc.perform(get(path).header(HttpHeaders.AUTHORIZATION, charlie.bearer()))
                    .andExpect(status().isForbidden())
                    .andReturn().getResponse().getContentAsString(StandardCharsets.UTF_8);
            assertThat(body).doesNotContain("images/" + imgId)
                    .doesNotContain("objectKey")
                    .doesNotContain(imageRootDir.toString());
        }
        mvc.perform(post("/api/images/" + imgId + "/sign?variant=original")
                        .header(HttpHeaders.AUTHORIZATION, charlie.bearer()))
                .andExpect(status().isForbidden());
    }

    /* ---------------- AC-10: 伪造后缀、损坏图片、压缩炸弹、超限字节均被拒绝且无残留 ---------------- */
    @Test
    void ac10_maliciousCorruptedOversizedAndBombInputsRejectedCleanly() throws Exception {
        long initialAssets = assetMapper.selectCount(null);
        List<String> initialKeys = objectStore.listKeys("images");

        // 1. 伪造 .jpg 的 SVG / HTML
        byte[] fakeSvg = "<svg xmlns='http://www.w3.org/2000/svg'><script>alert(1)</script></svg>"
                .getBytes(StandardCharsets.UTF_8);
        mvc.perform(multipart("/api/images")
                        .file(new MockMultipartFile("file", "evil.jpg", "image/jpeg", fakeSvg))
                        .param("mode", "ORIGINAL")
                        .header(HttpHeaders.AUTHORIZATION, alice.bearer()))
                .andExpect(status().isUnsupportedMediaType())
                .andExpect(jsonPath("$.data.failureCode").value("UNSUPPORTED_IMAGE_FORMAT"));

        // 2. 截断/损坏 JPEG（保留有效 SOF 头但截断码流）
        byte[] validJpg = createOpaqueImageBytes(500, 400, "jpg");
        byte[] truncatedJpg = Arrays.copyOf(validJpg, Math.min(validJpg.length / 3, 600));
        mvc.perform(multipart("/api/images")
                        .file(new MockMultipartFile("file", "broken.jpg", "image/jpeg", truncatedJpg))
                        .param("mode", "NORMAL")
                        .header(HttpHeaders.AUTHORIZATION, alice.bearer()))
                .andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.data.failureCode").value("CORRUPTED_IMAGE"));

        // 3. 解压炸弹 PNG（IHDR 声明 20000x20000 > maxDimension=12000，仅几十字节）
        byte[] dimBomb = createHeaderOnlyPngBomb(20000, 20000);
        mvc.perform(multipart("/api/images")
                        .file(new MockMultipartFile("file", "dim_bomb.png", "image/png", dimBomb))
                        .param("mode", "NORMAL")
                        .header(HttpHeaders.AUTHORIZATION, alice.bearer()))
                .andExpect(status().isPayloadTooLarge())
                .andExpect(jsonPath("$.data.failureCode").value("DIMENSIONS_EXCEEDED"));

        // 4. 总像素超限 PNG（7000x7000 = 49M > 40M，单边未超 12000）
        byte[] pxBomb = createHeaderOnlyPngBomb(7000, 7000);
        mvc.perform(multipart("/api/images")
                        .file(new MockMultipartFile("file", "px_bomb.png", "image/png", pxBomb))
                        .param("mode", "NORMAL")
                        .header(HttpHeaders.AUTHORIZATION, alice.bearer()))
                .andExpect(status().isPayloadTooLarge())
                .andExpect(jsonPath("$.data.failureCode").value("PIXELS_EXCEEDED"));

        // 5. 文件字节数超限
        long savedLimit = properties.getImages().getMaxUploadBytes();
        try {
            properties.getImages().setMaxUploadBytes(4096L);
            byte[] oversized = createOpaqueImageBytes(600, 400, "jpg");
            assertThat(oversized.length).isGreaterThan(4096);
            mvc.perform(multipart("/api/images")
                            .file(new MockMultipartFile("file", "huge.jpg", "image/jpeg", oversized))
                            .param("mode", "ORIGINAL")
                            .header(HttpHeaders.AUTHORIZATION, alice.bearer()))
                    .andExpect(status().isPayloadTooLarge())
                    .andExpect(jsonPath("$.data.failureCode").value("FILE_TOO_LARGE"));
        } finally {
            properties.getImages().setMaxUploadBytes(savedLimit);
        }

        // 无新增资产、无残留存储对象
        assertThat(assetMapper.selectCount(null)).isEqualTo(initialAssets);
        assertThat(objectStore.listKeys("images")).isEqualTo(initialKeys);
    }

    /* ---------------- AC-11: 存储故障重试受限 -> FAILED，绝不假 READY 或破坏原图 ---------------- */
    @Test
    void ac11_storageFailureExhaustsRetriesAndPreservesOriginal() throws Exception {
        byte[] src = createOpaqueImageBytes(600, 400, "jpg");
        String srcSha = sha256(src);
        // 仅拦截衍生图写入，放行 original 写入
        objectStore.failOnPutKey = key -> key.contains("/thumbnail-") || key.contains("/preview-");
        try {
            String id = uploadImage(alice, "fail_deriv.jpg", "image/jpeg", src, "ORIGINAL", null);

            // 等待异步第 1 次尝试完成（应变为 PENDING 且 attempt_count >= 1）
            long deadline = System.currentTimeMillis() + 5000;
            ImageAsset afterFirst = null;
            while (System.currentTimeMillis() < deadline) {
                afterFirst = assetMapper.selectById(id);
                if (afterFirst != null && afterFirst.getAttemptCount() != null && afterFirst.getAttemptCount() >= 1
                        && !ImageAsset.STATUS_PROCESSING.equals(afterFirst.getStatus())) {
                    break;
                }
                Thread.sleep(50);
            }
            assertThat(afterFirst).isNotNull();
            assertThat(afterFirst.getStatus()).isEqualTo(ImageAsset.STATUS_PENDING);
            assertThat(afterFirst.getFailureCode()).isEqualTo("PROCESSING_ERROR");

            // 手动触发第 2 次、第 3 次重试直至达到 maxProcessingAttempts(3)
            for (int i = 0; i < 4; i++) {
                ImageAsset cur = assetMapper.selectById(id);
                if (ImageAsset.STATUS_FAILED.equals(cur.getStatus())) break;
                assetMapper.update(null, new LambdaUpdateWrapper<ImageAsset>()
                        .eq(ImageAsset::getId, id)
                        .set(ImageAsset::getNextRetryAt, LocalDateTime.now().minusSeconds(1)));
                processingService.processAsset(id);
            }

            ImageAsset terminal = assetMapper.selectById(id);
            assertThat(terminal.getStatus()).isEqualTo(ImageAsset.STATUS_FAILED);
            assertThat(terminal.getAttemptCount()).isEqualTo(3);
            assertThat(terminal.getFailureCode()).isEqualTo("PROCESSING_ERROR");

            // 接口绝不返回假 READY；缩略图/预览不可读取
            mvc.perform(get("/api/images/" + id).header(HttpHeaders.AUTHORIZATION, alice.bearer()))
                    .andExpect(status().isOk())
                    .andExpect(jsonPath("$.data.status").value("FAILED"))
                    .andExpect(jsonPath("$.data.failureCode").value("PROCESSING_ERROR"))
                    .andExpect(jsonPath("$.data.originalAvailable").value(true));
            mvc.perform(get("/api/images/" + id + "/thumbnail").header(HttpHeaders.AUTHORIZATION, alice.bearer()))
                    .andExpect(status().isNotFound());

            // 原图仍完好无损、SHA-256 完全一致
            byte[] origDl = downloadVariant(alice, id, "original");
            assertThat(origDl).isEqualTo(src);
            assertThat(sha256(origDl)).isEqualTo(srcSha);
        } finally {
            objectStore.failOnPutKey = null;
        }
    }

    /* ---------------- AC-12: 模拟重启后租约过期任务自动恢复 ---------------- */
    @Test
    void ac12_expiredProcessingLeaseRecoversAfterRestart() throws Exception {
        byte[] src = createOpaqueImageBytes(500, 350, "jpg");
        // 首次处理时先拦截衍生图，再把记录改成模拟“进程在处理中崩掉（PROCESSING + 过期租约）”
        objectStore.failOnPutKey = key -> key.contains("/thumbnail-");
        String id;
        try {
            id = uploadImage(alice, "crash_recover.jpg", "image/jpeg", src, "ORIGINAL", null);
            long dl = System.currentTimeMillis() + 5000;
            while (System.currentTimeMillis() < dl) {
                ImageAsset a = assetMapper.selectById(id);
                if (a != null && a.getAttemptCount() >= 1 && !ImageAsset.STATUS_PROCESSING.equals(a.getStatus())) break;
                Thread.sleep(40);
            }
        } finally {
            objectStore.failOnPutKey = null;
        }

        // 模拟宕机现场：status=PROCESSING 且 lease_expires_at 已过期
        assetMapper.update(null, new LambdaUpdateWrapper<ImageAsset>()
                .eq(ImageAsset::getId, id)
                .set(ImageAsset::getStatus, ImageAsset.STATUS_PROCESSING)
                .set(ImageAsset::getLeaseExpiresAt, LocalDateTime.now().minusMinutes(5)));

        // 模拟重启后触发任务恢复扫描
        processingService.recoverPendingTasks();
        JsonNode recovered = waitForTerminalStatus(alice, id);
        assertThat(recovered.path("status").asText()).isEqualTo("READY");
        assertThat(recovered.path("variants").has("thumbnail")).isTrue();
        assertThat(recovered.path("variants").has("preview")).isTrue();
    }

    /* ---------------- AC-13: 幂等键防重、冲突 409 与跨用户隔离 ---------------- */
    @Test
    void ac13_idempotencyReuseConflictAndUserIsolation() throws Exception {
        byte[] imgA = createOpaqueImageBytes(300, 200, "png");
        byte[] imgB = createOpaqueImageBytes(320, 200, "png");
        String key = "idem-" + UUID.randomUUID();

        String firstId = uploadImage(alice, "a.png", "image/png", imgA, "ORIGINAL", key);
        String secondId = uploadImage(alice, "a.png", "image/png", imgA, "ORIGINAL", key);
        assertThat(secondId).isEqualTo(firstId);

        // 同用户同幂等键不同模式 -> 409
        mvc.perform(multipart("/api/images")
                        .file(new MockMultipartFile("file", "a.png", "image/png", imgA))
                        .param("mode", "NORMAL")
                        .param("clientRequestId", key)
                        .header(HttpHeaders.AUTHORIZATION, alice.bearer()))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.data.failureCode").value("IDEMPOTENCY_CONFLICT"));

        // 同用户同幂等键不同图片内容 -> 409
        mvc.perform(multipart("/api/images")
                        .file(new MockMultipartFile("file", "b.png", "image/png", imgB))
                        .param("mode", "ORIGINAL")
                        .param("clientRequestId", key)
                        .header(HttpHeaders.AUTHORIZATION, alice.bearer()))
                .andExpect(status().isConflict())
                .andExpect(jsonPath("$.data.failureCode").value("IDEMPOTENCY_CONFLICT"));

        // 其他用户 Bob 使用相同幂等键 -> 严格隔离，创建新资源且不可访问 Alice 资源
        String bobId = uploadImage(bob, "b.png", "image/png", imgB, "NORMAL", key);
        assertThat(bobId).isNotEqualTo(firstId);
        waitForTerminalStatus(alice, firstId);
        waitForTerminalStatus(bob, bobId);
    }

    /* ---------------- AC-14: 并发上传受有界池保护且速率超限返回 429 ---------------- */
    @Test
    void ac14_concurrentUploadsBoundedAndRateLimitReturns429() throws Exception {
        assertThat(processingService.getMaxPoolSize()).isEqualTo(2);
        byte[] sample = createOpaqueImageBytes(800, 600, "jpg");
        ExecutorService pool = Executors.newFixedThreadPool(6);
        List<String> ids = new ArrayList<>();
        try {
            List<Callable<String>> tasks = new ArrayList<>();
            for (int i = 0; i < 6; i++) {
                final int idx = i;
                tasks.add(() -> uploadImage(alice, "burst_" + idx + ".jpg", "image/jpeg", sample, "NORMAL", null));
            }
            for (Future<String> f : pool.invokeAll(tasks)) {
                ids.add(f.get());
            }
        } finally {
            pool.shutdownNow();
        }
        assertThat(ids).hasSize(6);
        for (String id : ids) {
            JsonNode st = waitForTerminalStatus(alice, id);
            assertThat(st.path("status").asText()).isEqualTo("READY");
        }

        // 验证速率限制触发 429（使用独立新用户避免干扰 alice 计数）
        TestActor rateUser = createActor("RateLimited");
        int prevRate = properties.getImages().getRateLimitPerMinute();
        try {
            properties.getImages().setRateLimitPerMinute(2);
            uploadImage(rateUser, "r1.jpg", "image/jpeg", sample, "NORMAL", null);
            uploadImage(rateUser, "r2.jpg", "image/jpeg", sample, "NORMAL", null);
            mvc.perform(multipart("/api/images")
                            .file(new MockMultipartFile("file", "r3.jpg", "image/jpeg", sample))
                            .param("mode", "NORMAL")
                            .header(HttpHeaders.AUTHORIZATION, rateUser.bearer()))
                    .andExpect(status().isTooManyRequests())
                    .andExpect(jsonPath("$.data.failureCode").value("RATE_LIMIT_EXCEEDED"));
        } finally {
            properties.getImages().setRateLimitPerMinute(prevRate);
        }
    }

    /* ---------------- AC-15: 短时签名 URL 过期失效 + 权限撤销后立即拒绝 ---------------- */
    @Test
    void ac15_signedUrlExpirationAndImmediatePermissionRevocation() throws Exception {
        long groupId = chat.createConversation(alice.user(),
                new ChatViews.CreateConversationRequest("group", "测试群",
                        List.of(bob.user().pid(), charlie.user().pid()))).id();
        byte[] src = createOpaqueImageBytes(480, 320, "jpg");
        String imgId = uploadImage(alice, "group_secret.jpg", "image/jpeg", src, "ORIGINAL", null);
        waitForTerminalStatus(alice, imgId);
        chat.sendMessage(alice.user(),
                new ChatViews.SendMessageRequest(groupId, "image", "", null, "grp-img-1", null, imgId));

        // 1. 短 TTL 签名链接：有效期内可读，过期后返回 403 SIGNED_URL_EXPIRED
        properties.getImages().setSignedUrlTtlSeconds(1);
        JsonNode shortSign = om.readTree(mvc.perform(post("/api/images/" + imgId + "/sign?variant=original")
                        .header(HttpHeaders.AUTHORIZATION, bob.bearer()))
                .andExpect(status().isOk())
                .andReturn().getResponse().getContentAsString(StandardCharsets.UTF_8)).path("data");
        String shortUrl = shortSign.path("url").asText();
        mvc.perform(get(shortUrl)).andExpect(status().isOk());

        // 篡改签名立即返回 403 INVALID_SIGNATURE
        mvc.perform(get(shortUrl + "tampered"))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.data.failureCode").value("INVALID_SIGNATURE"));

        Thread.sleep(2100);
        mvc.perform(get(shortUrl))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.data.failureCode").value("SIGNED_URL_EXPIRED"));

        // 2. 长 TTL 签名链接 + 权限撤销（Bob 退出群聊）-> 代理与签名均立即拒绝
        properties.getImages().setSignedUrlTtlSeconds(300);
        String validSignedUrl = om.readTree(mvc.perform(post("/api/images/" + imgId + "/sign?variant=original")
                        .header(HttpHeaders.AUTHORIZATION, bob.bearer()))
                .andExpect(status().isOk())
                .andReturn().getResponse().getContentAsString(StandardCharsets.UTF_8)).path("data").path("url").asText();
        mvc.perform(get(validSignedUrl)).andExpect(status().isOk());

        // Bob 退出群聊撤销业务访问权限
        chat.leaveGroup(bob.user(), groupId);

        mvc.perform(get("/api/images/" + imgId + "/original").header(HttpHeaders.AUTHORIZATION, bob.bearer()))
                .andExpect(status().isForbidden());
        mvc.perform(post("/api/images/" + imgId + "/sign?variant=original").header(HttpHeaders.AUTHORIZATION, bob.bearer()))
                .andExpect(status().isForbidden());
        mvc.perform(get(validSignedUrl))
                .andExpect(status().isForbidden())
                .andExpect(jsonPath("$.data.failureCode").value("ACCESS_DENIED"));

        // 群内仍在位的 Charlie 仍可正常访问
        mvc.perform(get("/api/images/" + imgId + "/original").header(HttpHeaders.AUTHORIZATION, charlie.bearer()))
                .andExpect(status().isOk());
    }

    /* ---------------- AC-16: 多引用撤回隔离与无引用对象垃圾回收 ---------------- */
    @Test
    void ac16_deletingOneReferencePreservesOthersAndGcCleansUnreferenced() throws Exception {
        long room1 = chat.createConversation(alice.user(),
                new ChatViews.CreateConversationRequest("single", null, List.of(bob.user().pid()))).id();
        long room2 = chat.createConversation(alice.user(),
                new ChatViews.CreateConversationRequest("single", null, List.of(charlie.user().pid()))).id();

        byte[] src = createOpaqueImageBytes(420, 320, "jpg");
        String imgId = uploadImage(alice, "shared.jpg", "image/jpeg", src, "ORIGINAL", null);
        waitForTerminalStatus(alice, imgId);

        ChatViews.MessageView m1 = chat.sendMessage(alice.user(),
                new ChatViews.SendMessageRequest(room1, "image", "", null, "ref-1", null, imgId));
        ChatViews.MessageView m2 = chat.sendMessage(alice.user(),
                new ChatViews.SendMessageRequest(room2, "image", "", null, "ref-2", null, imgId));

        List<String> variantKeys = variantMapper.selectList(new LambdaQueryWrapper<ImageVariant>()
                        .eq(ImageVariant::getImageId, imgId))
                .stream().map(ImageVariant::getObjectKey).toList();
        assertThat(variantKeys).hasSize(3);

        // 撤回 room1 的消息 m1：room1 的 Bob 失去访问权，但 room2 的 Charlie 依然可读，对象不被删除
        chat.recallMessage(alice.user(), m1.id());
        mvc.perform(get("/api/images/" + imgId + "/original").header(HttpHeaders.AUTHORIZATION, bob.bearer()))
                .andExpect(status().isForbidden());
        mvc.perform(get("/api/images/" + imgId + "/original").header(HttpHeaders.AUTHORIZATION, charlie.bearer()))
                .andExpect(status().isOk());
        assertThat(assetMapper.selectById(imgId).getDeletedAt()).isNull();

        // 撤回最后一条引用 m2 -> 资产进入软删除
        chat.recallMessage(alice.user(), m2.id());
        ImageAsset softDeleted = assetMapper.selectById(imgId);
        assertThat(softDeleted.getDeletedAt()).isNotNull();

        // 超过保留期后执行 GC -> 物理对象和元数据记录均被回收
        assetMapper.update(null, new LambdaUpdateWrapper<ImageAsset>()
                .eq(ImageAsset::getId, imgId)
                .set(ImageAsset::getDeletedAt, LocalDateTime.now().minusHours(2)));
        int cleaned = processingService.cleanupExpiredAndOrphans();
        assertThat(cleaned).isGreaterThanOrEqualTo(1);
        assertThat(assetMapper.selectById(imgId)).isNull();
        for (String key : variantKeys) {
            assertThat(objectStore.exists(key)).isFalse();
        }
    }

    /* ---------------- Helper Methods ---------------- */

    private String uploadImage(TestActor actor, String filename, String contentType, byte[] data,
                               String mode, String clientRequestId) throws Exception {
        var req = multipart("/api/images")
                .file(new MockMultipartFile("file", filename, contentType, data))
                .param("mode", mode)
                .header(HttpHeaders.AUTHORIZATION, actor.bearer());
        if (clientRequestId != null) {
            req.param("clientRequestId", clientRequestId);
        }
        String body = mvc.perform(req)
                .andExpect(status().isAccepted())
                .andExpect(jsonPath("$.code").value(0))
                .andReturn().getResponse().getContentAsString(StandardCharsets.UTF_8);
        return om.readTree(body).path("data").path("imageId").asText();
    }

    private JsonNode waitForTerminalStatus(TestActor actor, String imageId) throws Exception {
        long deadline = System.currentTimeMillis() + 15_000;
        JsonNode last = null;
        while (System.currentTimeMillis() < deadline) {
            String body = mvc.perform(get("/api/images/" + imageId)
                            .header(HttpHeaders.AUTHORIZATION, actor.bearer()))
                    .andExpect(status().isOk())
                    .andReturn().getResponse().getContentAsString(StandardCharsets.UTF_8);
            last = om.readTree(body).path("data");
            String st = last.path("status").asText();
            if ("READY".equals(st) || "FAILED".equals(st)) {
                return last;
            }
            Thread.sleep(60);
        }
        throw new AssertionError("Timed out waiting for image " + imageId + ", last=" + last);
    }

    private byte[] downloadVariant(TestActor actor, String imageId, String variant) throws Exception {
        return mvc.perform(get("/api/images/" + imageId + "/" + variant)
                        .header(HttpHeaders.AUTHORIZATION, actor.bearer()))
                .andExpect(status().isOk())
                .andReturn().getResponse().getContentAsByteArray();
    }

    private static BufferedImage decodeBytes(byte[] bytes) throws IOException {
        BufferedImage img = ImageIO.read(new ByteArrayInputStream(bytes));
        assertThat(img).isNotNull();
        return img;
    }

    private static String sha256(byte[] bytes) throws Exception {
        return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(bytes));
    }

    private static byte[] createOpaqueImageBytes(int w, int h, String format) throws IOException {
        BufferedImage img = new BufferedImage(w, h, BufferedImage.TYPE_INT_RGB);
        Graphics2D g = img.createGraphics();
        g.setColor(new Color(40, 120, 220));
        g.fillRect(0, 0, w, h);
        g.setColor(new Color(240, 200, 50));
        g.fillRect(w / 4, h / 4, w / 2, h / 2);
        g.dispose();
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        ImageIO.write(img, format, bos);
        return bos.toByteArray();
    }

    /** 构造带真实 APP1 EXIF Orientation=6（顺时针 90°）与 GPS 敏感信息的有效 JPEG。 */
    private static byte[] createExifOriented6JpegWithGps(int rawW, int rawH, String gpsAscii) throws IOException {
        BufferedImage img = new BufferedImage(rawW, rawH, BufferedImage.TYPE_INT_RGB);
        Graphics2D g = img.createGraphics();
        g.setColor(Color.WHITE);
        g.fillRect(0, 0, rawW, rawH);
        // 左上角纯红，右下角纯蓝
        g.setColor(new Color(235, 20, 20));
        g.fillRect(0, 0, rawW / 2, rawH / 2);
        g.setColor(new Color(20, 40, 235));
        g.fillRect(rawW / 2, rawH / 2, rawW / 2, rawH / 2);
        g.dispose();

        ByteArrayOutputStream rawBos = new ByteArrayOutputStream();
        ImageIO.write(img, "jpg", rawBos);
        byte[] baseJpg = rawBos.toByteArray();

        // 构造标准小端 TIFF EXIF APP1 payload
        byte[] gpsBytes = (gpsAscii + "\0").getBytes(StandardCharsets.US_ASCII);
        ByteArrayOutputStream tiff = new ByteArrayOutputStream();
        tiff.write(new byte[]{'I', 'I'}); // little-endian
        writeU16LE(tiff, 42);             // TIFF magic
        writeU32LE(tiff, 8);              // IFD0 offset = 8
        writeU16LE(tiff, 2);              // 2 IFD0 entries
        // Entry 1: Tag 0x0112 (Orientation), type SHORT(3), count=1, value=6
        writeU16LE(tiff, 0x0112);
        writeU16LE(tiff, 3);
        writeU32LE(tiff, 1);
        writeU16LE(tiff, 6);
        writeU16LE(tiff, 0);
        // Entry 2: Tag 0x010E (ImageDescription carrying GPS text), type ASCII(2), offset = 8+2+24+4 = 38
        writeU16LE(tiff, 0x010E);
        writeU16LE(tiff, 2);
        writeU32LE(tiff, gpsBytes.length);
        writeU32LE(tiff, 38);
        writeU32LE(tiff, 0); // next IFD offset = 0
        tiff.write(gpsBytes);

        byte[] tiffBytes = tiff.toByteArray();
        ByteArrayOutputStream app1Payload = new ByteArrayOutputStream();
        app1Payload.write(new byte[]{'E', 'x', 'i', 'f', 0, 0});
        app1Payload.write(tiffBytes);
        byte[] payload = app1Payload.toByteArray();

        ByteArrayOutputStream out = new ByteArrayOutputStream();
        // SOI
        out.write(0xFF);
        out.write(0xD8);
        // APP1 marker + length (big-endian, includes 2 length bytes)
        int segLen = payload.length + 2;
        out.write(0xFF);
        out.write(0xE1);
        out.write((segLen >>> 8) & 0xFF);
        out.write(segLen & 0xFF);
        out.write(payload);
        // 附加原 JPEG SOI 之后的全部段
        out.write(baseJpg, 2, baseJpg.length - 2);
        return out.toByteArray();
    }

    private static void writeU16LE(ByteArrayOutputStream out, int v) {
        out.write(v & 0xFF);
        out.write((v >>> 8) & 0xFF);
    }

    private static void writeU32LE(ByteArrayOutputStream out, int v) {
        out.write(v & 0xFF);
        out.write((v >>> 8) & 0xFF);
        out.write((v >>> 16) & 0xFF);
        out.write((v >>> 24) & 0xFF);
    }

    /** 构造极小体积但 IHDR 声明超大宽高的 PNG（解压炸弹头部测试）。 */
    private static byte[] createHeaderOnlyPngBomb(int width, int height) throws IOException {
        ByteArrayOutputStream bos = new ByteArrayOutputStream();
        DataOutputStream dos = new DataOutputStream(bos);
        dos.write(new byte[]{(byte) 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A});
        ByteArrayOutputStream ihdrData = new ByteArrayOutputStream();
        DataOutputStream idos = new DataOutputStream(ihdrData);
        idos.writeInt(width);
        idos.writeInt(height);
        idos.writeByte(8); // bit depth
        idos.writeByte(2); // RGB
        idos.writeByte(0); // compression
        idos.writeByte(0); // filter
        idos.writeByte(0); // interlace
        writePngChunk(dos, "IHDR", ihdrData.toByteArray());
        writePngChunk(dos, "IEND", new byte[0]);
        return bos.toByteArray();
    }

    private static void writePngChunk(DataOutputStream dos, String type, byte[] data) throws IOException {
        byte[] typeBytes = type.getBytes(StandardCharsets.US_ASCII);
        dos.writeInt(data.length);
        dos.write(typeBytes);
        dos.write(data);
        CRC32 crc = new CRC32();
        crc.update(typeBytes);
        crc.update(data);
        dos.writeInt((int) crc.getValue());
    }
}
