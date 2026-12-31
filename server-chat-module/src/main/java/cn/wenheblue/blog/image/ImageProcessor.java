package cn.wenheblue.blog.image;

import cn.wenheblue.blog.common.ImageApiException;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Component;

import javax.imageio.IIOImage;
import javax.imageio.ImageIO;
import javax.imageio.ImageReadParam;
import javax.imageio.ImageReader;
import javax.imageio.ImageWriteParam;
import javax.imageio.ImageWriter;
import javax.imageio.stream.ImageInputStream;
import javax.imageio.stream.ImageOutputStream;
import java.awt.Graphics2D;
import java.awt.RenderingHints;
import java.awt.color.ColorSpace;
import java.awt.geom.AffineTransform;
import java.awt.image.BufferedImage;
import java.awt.image.ColorConvertOp;
import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.DigestInputStream;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.Iterator;
import java.util.Locale;

/**
 * 受控图片探测与衍生图渲染器：
 * - 魔数白名单校验（首版支持静态 JPEG / PNG，若运行环境安装 WebP 插件则自动支持静态 WebP）
 * - 解码前通过 ImageReader 读取头信息校验宽高与像素总数，防御解压炸弹
 * - 解析 JPEG EXIF Orientation（1-8）并在衍生图中旋转摆正、转为 sRGB、彻底剥离 EXIF/GPS 元数据
 * - 透明图片（Alpha）保留透明通道（WebP 或 PNG），不透明图片按质量参数编码，绝不拉伸、不裁剪、不放大
 */
@Component
public class ImageProcessor {

    public record ProbeResult(
            String mimeType,
            String extension,
            int rawWidth,
            int rawHeight,
            int orientedWidth,
            int orientedHeight,
            int exifOrientation
    ) { }

    public record RenderedDerivative(
            Path file,
            String mimeType,
            String extension,
            int width,
            int height,
            long sizeBytes,
            String sha256
    ) { }

    /** 探测真实文件类型、尺寸与 EXIF 方向，并在受限抽样内存下校验码流可解码性（防御压缩炸弹与损坏图片）。 */
    public ProbeResult probe(Path file, int maxDimension, long maxDecodedPixels) {
        return probe(file, maxDimension, maxDecodedPixels, true);
    }

    public ProbeResult probe(Path file, int maxDimension, long maxDecodedPixels, boolean verifyDecodable) {
        byte[] head = readHead(file, 32);
        DetectedFormat fmt = detectMagic(head);
        if (fmt == null) {
            throw new ImageApiException(HttpStatus.UNSUPPORTED_MEDIA_TYPE, "UNSUPPORTED_IMAGE_FORMAT",
                    "仅支持静态 JPEG / PNG 图片（不支持伪造后缀、SVG 或动图）");
        }
        if ("image/webp".equals(fmt.mimeType()) && !hasWebpReader()) {
            throw new ImageApiException(HttpStatus.UNSUPPORTED_MEDIA_TYPE, "UNSUPPORTED_IMAGE_FORMAT",
                    "当前运行环境未安装 WebP 解码插件，请上传静态 JPEG 或 PNG 图片");
        }

        int rawW;
        int rawH;
        try (ImageInputStream iis = ImageIO.createImageInputStream(file.toFile())) {
            if (iis == null) {
                throw new ImageApiException(HttpStatus.BAD_REQUEST, "CORRUPTED_IMAGE", "图片文件已损坏或无法读取");
            }
            Iterator<ImageReader> readers = ImageIO.getImageReadersByFormatName(fmt.formatName());
            if (!readers.hasNext()) {
                throw new ImageApiException(HttpStatus.UNSUPPORTED_MEDIA_TYPE, "UNSUPPORTED_IMAGE_FORMAT",
                        "不支持该图片格式");
            }
            ImageReader reader = readers.next();
            try {
                reader.setInput(iis, true, true);
                rawW = reader.getWidth(0);
                rawH = reader.getHeight(0);
                int numImages = 1;
                try {
                    numImages = reader.getNumImages(false);
                } catch (Exception ignored) {
                }
                if (numImages > 1) {
                    throw new ImageApiException(HttpStatus.UNSUPPORTED_MEDIA_TYPE, "ANIMATED_NOT_SUPPORTED",
                            "暂不支持多帧动图，请上传静态 JPEG 或 PNG");
                }
                if (rawW <= 0 || rawH <= 0) {
                    throw new ImageApiException(HttpStatus.BAD_REQUEST, "CORRUPTED_IMAGE", "图片尺寸无效");
                }
                if (rawW > maxDimension || rawH > maxDimension) {
                    throw new ImageApiException(HttpStatus.PAYLOAD_TOO_LARGE, "DIMENSIONS_EXCEEDED",
                            "图片单边尺寸超过上限（最大 " + maxDimension + " px）");
                }
                long pixels = (long) rawW * (long) rawH;
                if (pixels > maxDecodedPixels) {
                    throw new ImageApiException(HttpStatus.PAYLOAD_TOO_LARGE, "PIXELS_EXCEEDED",
                            "图片解码像素总数超过上限（最大 " + maxDecodedPixels + " 像素）");
                }
                if (verifyDecodable) {
                    int sub = Math.max(1, Math.max(rawW, rawH) / 128);
                    ImageReadParam rp = reader.getDefaultReadParam();
                    rp.setSourceSubsampling(sub, sub, 0, 0);
                    BufferedImage check = reader.read(0, rp);
                    if (check == null) {
                        throw new ImageApiException(HttpStatus.BAD_REQUEST, "CORRUPTED_IMAGE", "图片内容损坏，无法解码");
                    }
                }
            } finally {
                reader.dispose();
            }
        } catch (ImageApiException e) {
            throw e;
        } catch (Exception e) {
            throw new ImageApiException(HttpStatus.BAD_REQUEST, "CORRUPTED_IMAGE", "图片文件已损坏或格式异常");
        }

        int orientation = "image/jpeg".equals(fmt.mimeType()) ? readJpegExifOrientation(file) : 1;
        boolean swapped = orientation >= 5 && orientation <= 8;
        int orientedW = swapped ? rawH : rawW;
        int orientedH = swapped ? rawW : rawH;
        return new ProbeResult(fmt.mimeType(), fmt.extension(), rawW, rawH, orientedW, orientedH, orientation);
    }

    /** 按公式计算等比目标尺寸（不放大、不拉伸、不裁剪）。 */
    public static int[] computeTargetSize(int width, int height, int maxEdge) {
        double scale = Math.min(1.0, (double) maxEdge / Math.max(width, height));
        int tw = Math.max(1, (int) Math.round(width * scale));
        int th = Math.max(1, (int) Math.round(height * scale));
        return new int[]{tw, th};
    }

    /** 解码源图一次并生成目标尺寸衍生图（自动 EXIF 摆正、转 sRGB、清理元数据、保留透明）。 */
    public BufferedImage decodeAndNormalize(Path sourceFile, ProbeResult probe, int maxDimension, long maxDecodedPixels) throws IOException {
        if (probe.rawWidth() > maxDimension || probe.rawHeight() > maxDimension
                || (long) probe.rawWidth() * probe.rawHeight() > maxDecodedPixels) {
            throw new ImageApiException(HttpStatus.PAYLOAD_TOO_LARGE, "PIXELS_EXCEEDED", "图片像素超限");
        }
        BufferedImage raw = ImageIO.read(sourceFile.toFile());
        if (raw == null) {
            throw new ImageApiException(HttpStatus.BAD_REQUEST, "CORRUPTED_IMAGE", "无法解码图片内容");
        }
        BufferedImage oriented = applyExifOrientation(raw, probe.exifOrientation());
        return convertToSrgb(oriented);
    }

    public RenderedDerivative encodeDerivative(BufferedImage normalizedSource, int maxEdge, int quality,
                                               String preferredFormat) throws IOException {
        boolean hasAlpha = normalizedSource.getColorModel().hasAlpha();
        int[] target = computeTargetSize(normalizedSource.getWidth(), normalizedSource.getHeight(), maxEdge);
        BufferedImage scaled = resizeHighQuality(normalizedSource, target[0], target[1], hasAlpha);

        boolean useWebp = "webp".equalsIgnoreCase(preferredFormat) && hasWebpWriter();
        String formatName;
        String mime;
        String ext;
        if (useWebp) {
            formatName = "webp";
            mime = "image/webp";
            ext = "webp";
        } else if (hasAlpha) {
            formatName = "png";
            mime = "image/png";
            ext = "png";
        } else {
            formatName = "jpeg";
            mime = "image/jpeg";
            ext = "jpg";
        }

        Path out = Files.createTempFile("wenhe-deriv-", "." + ext);
        try {
            writeCleanImage(scaled, formatName, quality, out);
            long size = Files.size(out);
            String sha = sha256File(out);
            return new RenderedDerivative(out, mime, ext, scaled.getWidth(), scaled.getHeight(), size, sha);
        } catch (IOException | RuntimeException ex) {
            Files.deleteIfExists(out);
            throw ex;
        }
    }

    public boolean hasWebpWriter() {
        return ImageIO.getImageWritersByFormatName("webp").hasNext();
    }

    public boolean hasWebpReader() {
        return ImageIO.getImageReadersByFormatName("webp").hasNext();
    }

    private static void writeCleanImage(BufferedImage image, String formatName, int quality, Path out) throws IOException {
        BufferedImage toWrite = image;
        if ("jpeg".equals(formatName) && image.getType() != BufferedImage.TYPE_INT_RGB) {
            BufferedImage rgb = new BufferedImage(image.getWidth(), image.getHeight(), BufferedImage.TYPE_INT_RGB);
            Graphics2D g = rgb.createGraphics();
            try {
                g.drawImage(image, 0, 0, null);
            } finally {
                g.dispose();
            }
            toWrite = rgb;
        }
        Iterator<ImageWriter> writers = ImageIO.getImageWritersByFormatName(formatName);
        if (!writers.hasNext()) {
            throw new IOException("缺少图片编码器: " + formatName);
        }
        ImageWriter writer = writers.next();
        try (ImageOutputStream ios = ImageIO.createImageOutputStream(out.toFile())) {
            writer.setOutput(ios);
            ImageWriteParam param = writer.getDefaultWriteParam();
            if (param.canWriteCompressed() && ("jpeg".equals(formatName) || "webp".equals(formatName))) {
                param.setCompressionMode(ImageWriteParam.MODE_EXPLICIT);
                if ("webp".equals(formatName)) {
                    String[] types = param.getCompressionTypes();
                    if (types != null && types.length > 0) {
                        param.setCompressionType(types[0]);
                    }
                }
                float q = Math.max(0.1f, Math.min(1.0f, quality / 100.0f));
                param.setCompressionQuality(q);
            }
            // 不传递任何原始 IIOMetadata，彻底清除 EXIF/GPS/拍摄设备等隐私元数据
            writer.write(null, new IIOImage(toWrite, null, null), param);
        } finally {
            writer.dispose();
        }
    }

    private static BufferedImage convertToSrgb(BufferedImage src) {
        boolean hasAlpha = src.getColorModel().hasAlpha();
        int targetType = hasAlpha ? BufferedImage.TYPE_INT_ARGB : BufferedImage.TYPE_INT_RGB;
        ColorSpace cs = src.getColorModel().getColorSpace();
        if (!cs.isCS_sRGB()) {
            try {
                BufferedImage dst = new BufferedImage(src.getWidth(), src.getHeight(), targetType);
                ColorConvertOp op = new ColorConvertOp(cs, ColorSpace.getInstance(ColorSpace.CS_sRGB), null);
                op.filter(src, dst);
                return dst;
            } catch (Exception ignored) {
            }
        }
        if (src.getType() == targetType) return src;
        BufferedImage copy = new BufferedImage(src.getWidth(), src.getHeight(), targetType);
        Graphics2D g = copy.createGraphics();
        try {
            g.drawImage(src, 0, 0, null);
        } finally {
            g.dispose();
        }
        return copy;
    }

    private static BufferedImage resizeHighQuality(BufferedImage src, int targetW, int targetH, boolean hasAlpha) {
        if (src.getWidth() == targetW && src.getHeight() == targetH) {
            return src;
        }
        int type = hasAlpha ? BufferedImage.TYPE_INT_ARGB : BufferedImage.TYPE_INT_RGB;
        BufferedImage cur = src;
        int curW = src.getWidth();
        int curH = src.getHeight();
        // 多级渐进缩放（每次最多缩一半），保持小字与细节锐利
        while (curW > targetW * 2 && curH > targetH * 2) {
            int nextW = Math.max(targetW, curW / 2);
            int nextH = Math.max(targetH, curH / 2);
            cur = drawScaled(cur, nextW, nextH, type);
            curW = nextW;
            curH = nextH;
        }
        return drawScaled(cur, targetW, targetH, type);
    }

    private static BufferedImage drawScaled(BufferedImage src, int w, int h, int type) {
        BufferedImage dst = new BufferedImage(w, h, type);
        Graphics2D g = dst.createGraphics();
        try {
            g.setRenderingHint(RenderingHints.KEY_INTERPOLATION, RenderingHints.VALUE_INTERPOLATION_BICUBIC);
            g.setRenderingHint(RenderingHints.KEY_RENDERING, RenderingHints.VALUE_RENDER_QUALITY);
            g.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON);
            g.drawImage(src, 0, 0, w, h, null);
        } finally {
            g.dispose();
        }
        return dst;
    }

    static BufferedImage applyExifOrientation(BufferedImage src, int orientation) {
        if (orientation <= 1 || orientation > 8) return src;
        int w = src.getWidth();
        int h = src.getHeight();
        boolean swap = orientation >= 5;
        int dw = swap ? h : w;
        int dh = swap ? w : h;
        int type = src.getColorModel().hasAlpha() ? BufferedImage.TYPE_INT_ARGB : BufferedImage.TYPE_INT_RGB;
        AffineTransform tx = new AffineTransform();
        switch (orientation) {
            case 2 -> { tx.scale(-1, 1); tx.translate(-w, 0); }
            case 3 -> { tx.translate(w, h); tx.rotate(Math.PI); }
            case 4 -> { tx.scale(1, -1); tx.translate(0, -h); }
            case 5 -> { tx.rotate(Math.PI / 2); tx.scale(1, -1); }
            case 6 -> { tx.translate(h, 0); tx.rotate(Math.PI / 2); }
            case 7 -> { tx.scale(-1, 1); tx.translate(-h, 0); tx.translate(0, w); tx.rotate(3 * Math.PI / 2); }
            case 8 -> { tx.translate(0, w); tx.rotate(3 * Math.PI / 2); }
            default -> { return src; }
        }
        BufferedImage dst = new BufferedImage(dw, dh, type);
        Graphics2D g = dst.createGraphics();
        try {
            g.setTransform(tx);
            g.drawImage(src, 0, 0, null);
        } finally {
            g.dispose();
        }
        return dst;
    }

    /** 轻量纯 Java EXIF Orientation (TIFF Tag 0x0112) 解析，仅扫描 JPEG APP1 段，无需加载像素。 */
    public static int readJpegExifOrientation(Path file) {
        try (InputStream in = Files.newInputStream(file)) {
            if (in.read() != 0xFF || in.read() != 0xD8) return 1;
            while (true) {
                int markerPrefix = in.read();
                if (markerPrefix < 0) return 1;
                while (markerPrefix == 0xFF) {
                    int marker = in.read();
                    if (marker < 0) return 1;
                    if (marker == 0xFF) continue;
                    if (marker == 0xD9 || marker == 0xDA) return 1; // EOI or SOS
                    int lenHi = in.read();
                    int lenLo = in.read();
                    if (lenHi < 0 || lenLo < 0) return 1;
                    int segLen = ((lenHi << 8) | lenLo) - 2;
                    if (segLen < 0) return 1;
                    if (marker == 0xE1 && segLen >= 14 && segLen <= 256 * 1024) {
                        byte[] data = in.readNBytes(segLen);
                        if (data.length >= 14 && data[0] == 'E' && data[1] == 'x' && data[2] == 'i'
                                && data[3] == 'f' && data[4] == 0 && data[5] == 0) {
                            int ori = parseTiffOrientation(data, 6);
                            if (ori >= 1 && ori <= 8) return ori;
                        }
                    } else {
                        long skipped = 0;
                        while (skipped < segLen) {
                            long n = in.skip(segLen - skipped);
                            if (n <= 0) return 1;
                            skipped += n;
                        }
                    }
                    break;
                }
            }
        } catch (Exception ignored) {
            return 1;
        }
    }

    private static int parseTiffOrientation(byte[] data, int tiffStart) {
        if (tiffStart + 8 > data.length) return 1;
        boolean littleEndian;
        if (data[tiffStart] == 'I' && data[tiffStart + 1] == 'I') littleEndian = true;
        else if (data[tiffStart] == 'M' && data[tiffStart + 1] == 'M') littleEndian = false;
        else return 1;

        int magic = readU16(data, tiffStart + 2, littleEndian);
        if (magic != 42) return 1;
        int ifdOffset = readU32(data, tiffStart + 4, littleEndian);
        int pos = tiffStart + ifdOffset;
        if (pos < tiffStart || pos + 2 > data.length) return 1;
        int count = readU16(data, pos, littleEndian);
        pos += 2;
        for (int i = 0; i < count && pos + 12 <= data.length; i++, pos += 12) {
            int tag = readU16(data, pos, littleEndian);
            if (tag == 0x0112) {
                int val = readU16(data, pos + 8, littleEndian);
                if (val >= 1 && val <= 8) return val;
            }
        }
        return 1;
    }

    private static int readU16(byte[] b, int off, boolean le) {
        return le
                ? ((b[off] & 0xFF) | ((b[off + 1] & 0xFF) << 8))
                : (((b[off] & 0xFF) << 8) | (b[off + 1] & 0xFF));
    }

    private static int readU32(byte[] b, int off, boolean le) {
        return le
                ? ((b[off] & 0xFF) | ((b[off + 1] & 0xFF) << 8)
                    | ((b[off + 2] & 0xFF) << 16) | ((b[off + 3] & 0xFF) << 24))
                : (((b[off] & 0xFF) << 24) | ((b[off + 1] & 0xFF) << 16)
                    | ((b[off + 2] & 0xFF) << 8) | (b[off + 3] & 0xFF));
    }

    private record DetectedFormat(String mimeType, String extension, String formatName) { }

    private static DetectedFormat detectMagic(byte[] b) {
        if (b == null || b.length < 4) return null;
        if ((b[0] & 0xFF) == 0xFF && (b[1] & 0xFF) == 0xD8 && (b[2] & 0xFF) == 0xFF) {
            return new DetectedFormat("image/jpeg", "jpg", "jpeg");
        }
        if (b.length >= 8
                && (b[0] & 0xFF) == 0x89 && b[1] == 'P' && b[2] == 'N' && b[3] == 'G'
                && b[4] == 0x0D && b[5] == 0x0A && b[6] == 0x1A && b[7] == 0x0A) {
            return new DetectedFormat("image/png", "png", "png");
        }
        if (b.length >= 12
                && b[0] == 'R' && b[1] == 'I' && b[2] == 'F' && b[3] == 'F'
                && b[8] == 'W' && b[9] == 'E' && b[10] == 'B' && b[11] == 'P') {
            return new DetectedFormat("image/webp", "webp", "webp");
        }
        return null;
    }

    private static byte[] readHead(Path file, int maxLen) {
        try (InputStream in = Files.newInputStream(file)) {
            return in.readNBytes(maxLen);
        } catch (IOException e) {
            throw new ImageApiException(HttpStatus.BAD_REQUEST, "CORRUPTED_IMAGE", "无法读取图片内容");
        }
    }

    public static String sha256File(Path file) throws IOException {
        try {
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            try (DigestInputStream din = new DigestInputStream(Files.newInputStream(file), md)) {
                byte[] buf = new byte[65536];
                while (din.read(buf) >= 0) {
                    // consume
                }
            }
            return HexFormat.of().formatHex(md.digest());
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }

    public static String sanitizeFilename(String raw, String fallbackExt) {
        String base = raw == null ? "" : raw.replace('\\', '/');
        base = base.substring(base.lastIndexOf('/') + 1).trim();
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < base.length(); i++) {
            char c = base.charAt(i);
            if (c < 0x20 || c == 0x7F || "\"\\/:*?<>|;".indexOf(c) >= 0) continue;
            sb.append(c);
            if (sb.length() >= 180) break;
        }
        String cleaned = sb.toString().trim();
        if (cleaned.isEmpty() || cleaned.equals(".") || cleaned.equals("..")) {
            return "image." + (fallbackExt == null ? "bin" : fallbackExt.toLowerCase(Locale.ROOT));
        }
        return cleaned;
    }
}
