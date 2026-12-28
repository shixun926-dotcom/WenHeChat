package cn.wenheblue.blog.chat;

import cn.wenheblue.blog.chat.dto.ChatViews;
import cn.wenheblue.blog.chat.event.ChatUpdateEvent;
import cn.wenheblue.blog.common.BizException;
import cn.wenheblue.blog.config.BlogProperties;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class ChatUpdateTest {

    @TempDir
    Path tempDir;

    private static final String SHA_A = "a".repeat(64);
    private static final String SHA_B = "b".repeat(64);

    private record Fixture(ChatUpdateService service, List<ChatUpdateEvent> events) { }

    private Fixture fixture() {
        BlogProperties props = new BlogProperties();
        props.getChat().setAdminToken("test-admin-secret");
        props.getChat().getUpdate().setManifestPath(tempDir.resolve("chat-updates.json").toString());
        List<ChatUpdateEvent> events = new ArrayList<>();
        ChatUpdateService service = new ChatUpdateService(props, new ObjectMapper(), ev -> {
            if (ev instanceof ChatUpdateEvent updateEvent) {
                events.add(updateEvent);
            }
        });
        return new Fixture(service, events);
    }

    @Test
    void publishPersistsManifestEmitsEventAndComparesVersions() {
        Fixture f = fixture();
        assertThat(f.service().check("windows", "0.3.1", 4).hasUpdate()).isFalse();

        ChatViews.ReleaseInfo published = f.service().publish("test-admin-secret",
                new ChatViews.PublishReleaseRequest(
                        "Windows",
                        "0.3.2",
                        5,
                        false,
                        "音视频适配与自动更新",
                        "https://github.com/shixun926-dotcom/WenHeChat/releases/download/v0.3.2/WenHeChat-0.3.2-win-x64.zip",
                        "https://gitee.com/wenheblue/WenHeChat/releases/download/v0.3.2/WenHeChat-0.3.2-win-x64.zip",
                        SHA_A.toUpperCase(),
                        102400));

        assertThat(published.platform()).isEqualTo("windows");
        assertThat(published.sha256()).isEqualTo(SHA_A);
        assertThat(published.publishedAt()).isNotBlank();
        assertThat(f.events()).hasSize(1);
        assertThat(f.events().get(0).release().latestVersion()).isEqualTo("0.3.2");

        // 新实例直接读盘验证持久化
        BlogProperties props2 = new BlogProperties();
        props2.getChat().setAdminToken("test-admin-secret");
        props2.getChat().getUpdate().setManifestPath(tempDir.resolve("chat-updates.json").toString());
        ChatUpdateService reloaded = new ChatUpdateService(props2, new ObjectMapper(), ev -> { });

        assertThat(reloaded.check("windows", "0.3.1", 4).hasUpdate()).isTrue();
        assertThat(reloaded.check("windows", "0.3.2", 5).hasUpdate()).isFalse();
        assertThat(reloaded.check("windows", "0.3.1", null).hasUpdate()).isTrue();
        assertThat(reloaded.check("windows", "0.3.2", null).hasUpdate()).isFalse();
        assertThat(reloaded.check("windows", "0.4.0", null).hasUpdate()).isFalse();
        assertThat(reloaded.check("android", "0.3.1", 4).hasUpdate()).isFalse();

        // iOS 允许不传 sha256（走外部 HTTPS 更新链接）
        reloaded.publish("test-admin-secret", new ChatViews.PublishReleaseRequest(
                "ios", "0.3.3", 6, true, "iOS 更新", "https://example.com/ios", "", "", 0));
        ChatViews.UpdateCheck iosCheck = reloaded.check("ios", "0.3.2", 5);
        assertThat(iosCheck.hasUpdate()).isTrue();
        assertThat(iosCheck.force()).isTrue();
        assertThat(iosCheck.sha256()).isEmpty();

        // 覆盖发布不会影响另一平台
        reloaded.publish("test-admin-secret", new ChatViews.PublishReleaseRequest(
                "android", "0.3.2", 5, false, "Android 更新",
                "https://example.com/WenHeChat.apk", "", SHA_B, 204800));
        assertThat(reloaded.check("windows", "0.3.1", 4).hasUpdate()).isTrue();
        assertThat(reloaded.check("android", "0.3.1", 4).sha256()).isEqualTo(SHA_B);
    }

    @Test
    void rejectsInvalidAdminTokenUrlsAndChecksums() {
        Fixture f = fixture();
        assertThatThrownBy(() -> f.service().publish("wrong", new ChatViews.PublishReleaseRequest(
                "windows", "0.3.2", 5, false, "notes", "https://example.com/a.zip", "", SHA_A, 1)))
                .isInstanceOf(BizException.class)
                .hasMessageContaining("令牌");

        assertThatThrownBy(() -> f.service().publish("test-admin-secret", new ChatViews.PublishReleaseRequest(
                "windows", "0.3.2", 5, false, "notes", "http://example.com/a.zip", "", SHA_A, 1)))
                .isInstanceOf(BizException.class)
                .hasMessageContaining("HTTPS");

        assertThatThrownBy(() -> f.service().publish("test-admin-secret", new ChatViews.PublishReleaseRequest(
                "windows", "0.3.2", 5, false, "notes", "https://user:pass@example.com/a.zip", "", SHA_A, 1)))
                .isInstanceOf(BizException.class)
                .hasMessageContaining("HTTPS");

        assertThatThrownBy(() -> f.service().publish("test-admin-secret", new ChatViews.PublishReleaseRequest(
                "android", "0.3.2", 5, false, "notes", "https://example.com/a.apk", "", "bad-sha", 1)))
                .isInstanceOf(BizException.class)
                .hasMessageContaining("SHA-256");

        assertThatThrownBy(() -> f.service().publish("test-admin-secret", new ChatViews.PublishReleaseRequest(
                "windows", "not-semver", 5, false, "notes", "https://example.com/a.zip", "", SHA_A, 1)))
                .isInstanceOf(BizException.class)
                .hasMessageContaining("版本号");

        assertThatThrownBy(() -> f.service().check("macos", "0.3.2", 5))
                .isInstanceOf(BizException.class);
        assertThat(f.events()).isEmpty();
    }
}
