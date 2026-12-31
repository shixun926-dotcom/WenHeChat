package cn.wenheblue.blog.image;

import cn.wenheblue.blog.common.ApiResponse;
import cn.wenheblue.blog.common.ImageApiException;
import cn.wenheblue.blog.service.SiteAuthService;
import org.springframework.core.io.InputStreamResource;
import org.springframework.core.io.Resource;
import org.springframework.http.CacheControl;
import org.springframework.http.ContentDisposition;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpRange;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestHeader;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.multipart.MultipartFile;

import java.io.IOException;
import java.io.InputStream;
import java.io.RandomAccessFile;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.concurrent.TimeUnit;

/**
 * 高清图片分层上传、状态查询、短时签名与授权按版本读取接口。
 */
@RestController
@RequestMapping("/api/images")
public class ImageController {

    private final SiteAuthService auth;
    private final ImageService images;

    public ImageController(SiteAuthService auth, ImageService images) {
        this.auth = auth;
        this.images = images;
    }

    @PostMapping(consumes = "multipart/form-data")
    public ResponseEntity<ApiResponse<ImageViews.UploadResponse>> upload(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @RequestParam("file") MultipartFile file,
            @RequestParam(value = "mode", required = false, defaultValue = "NORMAL") String mode,
            @RequestParam(value = "clientRequestId", required = false) String clientRequestId) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        ImageViews.UploadResponse res = images.upload(user, file, mode, clientRequestId);
        return ResponseEntity.status(HttpStatus.ACCEPTED).body(ApiResponse.ok(res));
    }

    @GetMapping("/{imageId}")
    public ApiResponse<ImageViews.ImageStatusResponse> status(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @PathVariable String imageId) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(images.getStatus(user, imageId));
    }

    @PostMapping("/{imageId}/sign")
    public ApiResponse<ImageViews.SignedUrlResponse> sign(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @PathVariable String imageId,
            @RequestParam(value = "variant", defaultValue = "preview") String variant) {
        SiteAuthService.AuthUser user = auth.requireUser(SiteAuthService.parseToken(authorization));
        return ApiResponse.ok(images.signVariant(user, imageId, variant));
    }

    @GetMapping("/{imageId}/{variant}")
    public ResponseEntity<Resource> readVariant(
            @RequestHeader(value = "Authorization", required = false) String authorization,
            @RequestHeader(value = HttpHeaders.IF_NONE_MATCH, required = false) String ifNoneMatch,
            @RequestHeader(value = HttpHeaders.RANGE, required = false) String rangeHeader,
            @PathVariable String imageId,
            @PathVariable String variant,
            @RequestParam(value = "uid", required = false) String uid,
            @RequestParam(value = "exp", required = false) Long exp,
            @RequestParam(value = "sig", required = false) String sig) {

        String userPid;
        if (authorization != null && !authorization.isBlank()) {
            userPid = auth.requireUser(SiteAuthService.parseToken(authorization)).pid();
        } else if (sig != null && !sig.isBlank()) {
            userPid = images.verifySignedUser(imageId, variant, uid, exp, sig);
        } else {
            throw new ImageApiException(HttpStatus.UNAUTHORIZED, "UNAUTHORIZED", "请先登录后再访问图片");
        }

        ImageService.OpenedVariant opened = images.openVariant(userPid, imageId, variant);
        long totalLen = opened.variant().getSizeBytes();
        String etag = "\"" + opened.variant().getSha256() + "\"";

        HttpHeaders headers = new HttpHeaders();
        headers.setContentType(MediaType.parseMediaType(opened.variant().getMimeType()));
        headers.setETag(etag);
        headers.set("X-Image-Sha256", opened.variant().getSha256());
        headers.set("X-Content-Type-Options", "nosniff");
        headers.set(HttpHeaders.ACCEPT_RANGES, "bytes");
        if (opened.attachment()) {
            headers.setCacheControl(CacheControl.noStore().cachePrivate());
            headers.setContentDisposition(ContentDisposition.attachment()
                    .filename(opened.asset().getOriginalFilename(), StandardCharsets.UTF_8)
                    .build());
        } else {
            headers.setCacheControl(CacheControl.maxAge(300, TimeUnit.SECONDS).cachePrivate());
            headers.setContentDisposition(ContentDisposition.inline().build());
        }

        if (ifNoneMatch != null && !ifNoneMatch.isBlank() && matchesEtag(ifNoneMatch, etag)) {
            return ResponseEntity.status(HttpStatus.NOT_MODIFIED).headers(headers).build();
        }

        if (rangeHeader != null && !rangeHeader.isBlank()) {
            List<HttpRange> ranges;
            try {
                ranges = HttpRange.parseRanges(rangeHeader);
            } catch (IllegalArgumentException badRange) {
                headers.set(HttpHeaders.CONTENT_RANGE, "bytes */" + totalLen);
                return ResponseEntity.status(HttpStatus.REQUESTED_RANGE_NOT_SATISFIABLE).headers(headers).build();
            }
            if (ranges.size() == 1) {
                HttpRange range = ranges.get(0);
                long start = range.getRangeStart(totalLen);
                long end = range.getRangeEnd(totalLen);
                if (start < 0 || start >= totalLen || end < start) {
                    headers.set(HttpHeaders.CONTENT_RANGE, "bytes */" + totalLen);
                    return ResponseEntity.status(HttpStatus.REQUESTED_RANGE_NOT_SATISFIABLE).headers(headers).build();
                }
                long sliceLen = end - start + 1;
                headers.setContentLength(sliceLen);
                headers.set(HttpHeaders.CONTENT_RANGE, "bytes " + start + "-" + end + "/" + totalLen);
                try {
                    InputStream sliceIn = openSliceStream(opened, start, sliceLen);
                    return ResponseEntity.status(HttpStatus.PARTIAL_CONTENT)
                            .headers(headers)
                            .body(new InputStreamResource(sliceIn));
                } catch (IOException e) {
                    throw new ImageApiException(HttpStatus.SERVICE_UNAVAILABLE, "STORAGE_READ_FAILED", "读取图片分片失败");
                }
            }
        }

        headers.setContentLength(totalLen);
        try {
            InputStream in = opened.objectStore().openStream(opened.variant().getObjectKey());
            return ResponseEntity.ok().headers(headers).body(new InputStreamResource(in));
        } catch (IOException e) {
            throw new ImageApiException(HttpStatus.SERVICE_UNAVAILABLE, "STORAGE_READ_FAILED", "读取图片流失败");
        }
    }

    private static boolean matchesEtag(String header, String etag) {
        if ("*".equals(header.trim())) return true;
        for (String part : header.split(",")) {
            String t = part.trim();
            if (t.startsWith("W/")) t = t.substring(2).trim();
            if (etag.equals(t)) return true;
        }
        return false;
    }

    private static InputStream openSliceStream(ImageService.OpenedVariant opened, long start, long length)
            throws IOException {
        if (opened.localFile() != null) {
            RandomAccessFile raf = new RandomAccessFile(opened.localFile().toFile(), "r");
            try {
                raf.seek(start);
                return new BoundedRafInputStream(raf, length);
            } catch (IOException e) {
                raf.close();
                throw e;
            }
        }
        InputStream in = opened.objectStore().openStream(opened.variant().getObjectKey());
        try {
            long toSkip = start;
            while (toSkip > 0) {
                long skipped = in.skip(toSkip);
                if (skipped <= 0) {
                    if (in.read() < 0) break;
                    toSkip--;
                } else {
                    toSkip -= skipped;
                }
            }
            return new BoundedInputStream(in, length);
        } catch (IOException e) {
            in.close();
            throw e;
        }
    }

    private static final class BoundedRafInputStream extends InputStream {
        private final RandomAccessFile raf;
        private long remaining;

        BoundedRafInputStream(RandomAccessFile raf, long length) {
            this.raf = raf;
            this.remaining = length;
        }

        @Override
        public int read() throws IOException {
            if (remaining <= 0) return -1;
            int b = raf.read();
            if (b >= 0) remaining--;
            return b;
        }

        @Override
        public int read(byte[] b, int off, int len) throws IOException {
            if (remaining <= 0) return -1;
            int n = raf.read(b, off, (int) Math.min(len, remaining));
            if (n > 0) remaining -= n;
            return n;
        }

        @Override
        public void close() throws IOException {
            raf.close();
        }
    }

    private static final class BoundedInputStream extends InputStream {
        private final InputStream delegate;
        private long remaining;

        BoundedInputStream(InputStream delegate, long length) {
            this.delegate = delegate;
            this.remaining = length;
        }

        @Override
        public int read() throws IOException {
            if (remaining <= 0) return -1;
            int b = delegate.read();
            if (b >= 0) remaining--;
            return b;
        }

        @Override
        public int read(byte[] b, int off, int len) throws IOException {
            if (remaining <= 0) return -1;
            int n = delegate.read(b, off, (int) Math.min(len, remaining));
            if (n > 0) remaining -= n;
            return n;
        }

        @Override
        public void close() throws IOException {
            delegate.close();
        }
    }
}
