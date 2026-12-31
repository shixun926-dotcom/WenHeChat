package cn.wenheblue.blog.image;

import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Path;
import java.util.List;

/**
 * 私有图片对象存储抽象：隔离原始对象、暂存输入与衍生版本，便于在本地目录、私有 OSS、S3/MinIO 间切换。
 */
public interface ImageObjectStore {

    /** 将流式内容写入指定私有对象键（原子写入或直接落桶，返回实际写入字节数与 SHA-256）。 */
    StoredObject put(String objectKey, InputStream data, long contentLength, String contentType) throws IOException;

    /** 将本地文件原子写入指定私有对象键。 */
    StoredObject putFile(String objectKey, Path file, String contentType) throws IOException;

    /** 打开私有对象的只读输入流。 */
    InputStream openStream(String objectKey) throws IOException;

    /** 若底层为本地文件可直接返回本地 Path 以支持高效 Range 分段响应；对象存储返回 null。 */
    default Path resolveLocalFile(String objectKey) {
        return null;
    }

    /** 检查对象是否存在。 */
    boolean exists(String objectKey);

    /** 删除指定对象（不存在时幂等忽略）。 */
    void delete(String objectKey);

    /** 枚举指定前缀下的所有对象键（用于孤儿对象回收）。 */
    List<String> listKeys(String prefix) throws IOException;

    record StoredObject(long sizeBytes, String sha256) { }
}
