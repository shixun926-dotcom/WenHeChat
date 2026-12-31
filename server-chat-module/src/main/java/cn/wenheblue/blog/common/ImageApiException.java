package cn.wenheblue.blog.common;

import org.springframework.http.HttpStatus;

/**
 * 带精确 HTTP 状态码与安全错误码的图片接口异常。
 */
public class ImageApiException extends RuntimeException {

    private final HttpStatus status;
    private final int code;
    private final String failureCode;

    public ImageApiException(HttpStatus status, String failureCode, String message) {
        this(status, status.value() * 10, failureCode, message);
    }

    public ImageApiException(HttpStatus status, int code, String failureCode, String message) {
        super(message);
        this.status = status;
        this.code = code;
        this.failureCode = failureCode;
    }

    public HttpStatus getStatus() { return status; }
    public int getCode() { return code; }
    public String getFailureCode() { return failureCode; }
}
