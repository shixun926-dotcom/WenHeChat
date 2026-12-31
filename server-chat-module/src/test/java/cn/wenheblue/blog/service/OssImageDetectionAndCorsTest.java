package cn.wenheblue.blog.service;

import cn.wenheblue.blog.common.BizException;
import cn.wenheblue.blog.config.BlogProperties;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.mock.web.MockMultipartFile;
import org.springframework.test.web.servlet.MockMvc;

import java.nio.charset.StandardCharsets;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.options;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.header;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

@SpringBootTest(properties = {
        "spring.datasource.url=jdbc:h2:mem:oss-cors-test;MODE=MySQL;DATABASE_TO_LOWER=TRUE;DB_CLOSE_DELAY=-1",
        "blog.redis.enabled=false"
})
@AutoConfigureMockMvc
class OssImageDetectionAndCorsTest {

    @Autowired
    private MockMvc mvc;

    @Test
    void detectsMagicBytesRegardlessOfDeclaredMimeType() {
        byte[] jpeg = new byte[]{(byte) 0xFF, (byte) 0xD8, (byte) 0xFF, (byte) 0xE0, 0x00, 0x10};
        byte[] png = new byte[]{(byte) 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00};
        byte[] gif = "GIF89a\u0001\u0000".getBytes(StandardCharsets.US_ASCII);
        byte[] webp = "RIFF\u0024\u0000\u0000\u0000WEBPVP8 ".getBytes(StandardCharsets.US_ASCII);

        assertThat(OssStorageService.detectImageFormat(jpeg))
                .isEqualTo(new OssStorageService.ImageFormat("image/jpeg", "jpg"));
        assertThat(OssStorageService.detectImageFormat(png))
                .isEqualTo(new OssStorageService.ImageFormat("image/png", "png"));
        assertThat(OssStorageService.detectImageFormat(gif))
                .isEqualTo(new OssStorageService.ImageFormat("image/gif", "gif"));
        assertThat(OssStorageService.detectImageFormat(webp))
                .isEqualTo(new OssStorageService.ImageFormat("image/webp", "webp"));

        assertThat(OssStorageService.detectImageFormat(null)).isNull();
        assertThat(OssStorageService.detectImageFormat(new byte[0])).isNull();
        assertThat(OssStorageService.detectImageFormat("not an image".getBytes(StandardCharsets.UTF_8))).isNull();
    }

    @Test
    void detectsVideoMagicBytesAndRejectsNonVideo() {
        byte[] mp4 = new byte[]{0x00, 0x00, 0x00, 0x18, 'f', 't', 'y', 'p', 'i', 's', 'o', 'm'};
        byte[] webm = new byte[]{0x1A, 0x45, (byte) 0xDF, (byte) 0xA3, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1F};
        assertThat(OssStorageService.detectVideoFormat(mp4))
                .isEqualTo(new OssStorageService.ImageFormat("video/mp4", "mp4"));
        assertThat(OssStorageService.detectVideoFormat(webm))
                .isEqualTo(new OssStorageService.ImageFormat("video/webm", "webm"));
        assertThat(OssStorageService.detectVideoFormat("not a video!!".getBytes(StandardCharsets.UTF_8))).isNull();

        OssStorageService svc = new OssStorageService(new BlogProperties());
        MockMultipartFile spoofed = new MockMultipartFile(
                "file", "fake.mp4", "video/mp4", "<html>not-a-video</html>".getBytes(StandardCharsets.UTF_8));
        assertThatThrownBy(() -> svc.uploadChatVideo(spoofed))
                .isInstanceOf(BizException.class)
                .hasMessageContaining("MP4 / MOV / WebM");
    }

    @Test
    void detectsVoiceMagicBytesAndRejectsNonAudio() {
        byte[] m4a = new byte[]{0x00, 0x00, 0x00, 0x18, 'f', 't', 'y', 'p', 'M', '4', 'A', ' '};
        byte[] webm = new byte[]{0x1A, 0x45, (byte) 0xDF, (byte) 0xA3, 0x01, 0x00, 0x00, 0x00};
        byte[] ogg = "OggS\u0000\u0002".getBytes(StandardCharsets.US_ASCII);
        byte[] wav = "RIFF\u0024\u0000\u0000\u0000WAVEfmt ".getBytes(StandardCharsets.US_ASCII);
        byte[] mp3 = "ID3\u0003\u0000\u0000".getBytes(StandardCharsets.US_ASCII);

        assertThat(OssStorageService.detectAudioFormat(m4a))
                .isEqualTo(new OssStorageService.ImageFormat("audio/mp4", "m4a"));
        assertThat(OssStorageService.detectAudioFormat(webm))
                .isEqualTo(new OssStorageService.ImageFormat("audio/webm", "webm"));
        assertThat(OssStorageService.detectAudioFormat(ogg))
                .isEqualTo(new OssStorageService.ImageFormat("audio/ogg", "ogg"));
        assertThat(OssStorageService.detectAudioFormat(wav))
                .isEqualTo(new OssStorageService.ImageFormat("audio/wav", "wav"));
        assertThat(OssStorageService.detectAudioFormat(mp3))
                .isEqualTo(new OssStorageService.ImageFormat("audio/mpeg", "mp3"));
        assertThat(OssStorageService.detectAudioFormat("not-audio".getBytes(StandardCharsets.UTF_8))).isNull();

        OssStorageService svc = new OssStorageService(new BlogProperties());
        MockMultipartFile spoofed = new MockMultipartFile(
                "file", "fake.m4a", "audio/mp4", "<html>not-audio</html>".getBytes(StandardCharsets.UTF_8));
        assertThatThrownBy(() -> svc.uploadChatVoice(spoofed))
                .isInstanceOf(BizException.class)
                .hasMessageContaining("M4A / WebM");
    }

    @Test
    void rejectsSpoofedNonImagePayload() {
        OssStorageService svc = new OssStorageService(new BlogProperties());
        MockMultipartFile spoofed = new MockMultipartFile(
                "file", "fake.jpg", "image/jpeg", "<html>not-a-jpg</html>".getBytes(StandardCharsets.UTF_8));
        assertThatThrownBy(() -> svc.uploadAvatar(spoofed))
                .isInstanceOf(BizException.class)
                .hasMessageContaining("JPG / PNG / GIF / WebP");
    }

    @Test
    void desktopOriginIsAllowedForAvatarAndRegistrationAuthEndpoints() throws Exception {
        String desktopOrigin = "https://chat-desktop.invalid";
        for (String[] route : new String[][]{
                {"/api/auth/avatar", "POST"},
                {"/api/auth/register", "POST"},
                {"/api/auth/send-code", "POST"},
                {"/api/auth/captcha", "GET"},
                {"/api/auth/reset-password", "POST"},
        }) {
            mvc.perform(options(route[0])
                            .header("Origin", desktopOrigin)
                            .header("Access-Control-Request-Method", route[1])
                            .header("Access-Control-Request-Headers", "authorization,content-type"))
                    .andExpect(status().isOk())
                    .andExpect(header().string("Access-Control-Allow-Origin", desktopOrigin));
        }
    }
}
