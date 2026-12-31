# 高清图片分层传输功能说明（WenHeChat）

> 依据规格：`高清图片传输功能实现文档 v1.0`  
> 适用模块：`server/`（Spring Boot 3.5）、`desktop/chat/web/`（Windows WebView2）、`flutter/chat_app/`（Android Flutter）

---

## 1. 架构与设计原则

- **原件与衍生版本严格分离**：
  - `NORMAL`（默认模式）：上传流仅写入临时暂存键 `images/_staging/{imageId}.src`，生成 `THUMBNAIL`（长边 ≤ 360px）与 `PREVIEW`（长边 ≤ 2048px）后自动清理暂存原件；`/original` 接口返回 `404`。
  - `ORIGINAL`（原图模式）：原始字节流原封不动写入不可变对象 `images/{imageId}/original`（校验长度与 SHA-256），同时异步生成缩略图与高清预览图；任何处理流程与重试均不可修改或覆盖原图对象。
- **EXIF 方向、sRGB 与隐私保护**：
  - 衍生图自动解析 JPEG APP1 TIFF EXIF Orientation（1–8）并旋转摆正、转至 sRGB、彻底剥离 EXIF/GPS/设备元数据；透明 PNG 保留 Alpha 透明通道（不转 JPEG）。
  - `ORIGINAL` 模式下原图字节保持完全原样，前端在勾选「发送原图」前提示可能包含 GPS、拍摄时间与设备信息。
- **安全与私有存储**：
  - 默认使用私有本地存储目录（`./data/images`），可选切换至阿里云 OSS 私有 ACL（`blog.images.storage-type=oss`，`CannedAccessControlList.Private`）。
  - 每次查询、预览、原图下载与短时签名链接访问均实时执行会话成员/白名单鉴权；退群或移出白名单立即返回 `403`。
  - 魔数白名单校验（静态 JPEG / PNG，若运行环境安装 WebP ImageIO 插件则自动启用静态 WebP）+ 解码前头部尺寸与像素校验 + 抽样码流可解码性检查，防御伪造后缀、损坏图片与解压炸弹。
- **有界异步工作池与可恢复性**：
  - 使用固定上限 `ThreadPoolExecutor` 与有界队列隔离解码/缩放，避免高并发大图拖垮业务线程。
  - 任务状态与租约持久化在 `image_asset` 表，服务启动及定时任务自动恢复 `PENDING` 与租约过期的 `PROCESSING` 任务；失败按退避重试至 `maxProcessingAttempts` 后置为 `FAILED`，绝不伪造 `READY`。
  - 聊天消息撤回仅软删除对应 `image_reference`，不破坏同一资源在其他会话/转发消息中的引用；无任何有效引用且超过保留期后由定时 GC 回收物理对象。

---

## 2. 数据库迁移

项目通过 Spring SQL 初始化自动执行（生产 MySQL 请确认已执行增量语句）：

- 开发/测试 H2（`MODE=MySQL`）：`server/src/main/resources/schema.sql`
- 生产 MySQL 8：`server/src/main/resources/schema-mysql.sql`

新增表与字段：
1. `image_asset`：图片主表（`id`, `owner_id`, `client_request_id`, `upload_mode`, `original_filename`, `source_mime`, `source_size_bytes`, `source_sha256`, `source_width`, `source_height`, `staging_key`, `status`, `failure_code`, `attempt_count`, `lease_expires_at`, `next_retry_at`, `created_at`, `updated_at`, `deleted_at`），含唯一约束 `uk_image_asset_idemp (owner_id, client_request_id)`。
2. `image_variant`：版本表（`id`, `image_id`, `kind`, `version`, `object_key`, `mime_type`, `width`, `height`, `size_bytes`, `sha256`, `status`, `created_at`），含唯一约束 `uk_image_variant_kind (image_id, kind, version)`。
3. `image_reference`：业务引用表（`id`, `image_id`, `ref_type`, `ref_id`, `scope_id`, `created_at`, `deleted_at`），含唯一约束 `uk_image_ref (image_id, ref_type, ref_id)`。
4. `chat_message` 新增可空列 `image_asset_id VARCHAR(36) NULL`（向后兼容历史 `image_url` 消息）。

---

## 3. 配置项（`server/src/main/resources/application.yml`）

所有参数均支持环境变量覆盖，集中声明于 `blog.images.*`：

| 配置项 | 环境变量 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `blog.images.storage-type` | `IMAGE_STORAGE_TYPE` | `local` | `local`（私有本地目录）或 `oss`（阿里云 OSS 私有对象） |
| `blog.images.local-dir` | `IMAGE_LOCAL_DIR` | `./data/images` | 私有本地存储根目录（不得置于公网静态目录） |
| `blog.images.max-upload-bytes` | `IMAGE_MAX_UPLOAD_BYTES` | `20971520` (20 MiB) | 单文件上传字节上限 |
| `blog.images.max-decoded-pixels` | `IMAGE_MAX_DECODED_PIXELS` | `40000000` | 解码后总像素上限 |
| `blog.images.max-dimension` | `IMAGE_MAX_DIMENSION` | `12000` | 单边最大像素 |
| `blog.images.thumbnail-max-edge` | `IMAGE_THUMBNAIL_MAX_EDGE` | `360` | 缩略图长边限制 |
| `blog.images.preview-max-edge` | `IMAGE_PREVIEW_MAX_EDGE` | `2048` | 高清预览长边限制 |
| `blog.images.thumbnail-quality` | `IMAGE_THUMBNAIL_QUALITY` | `75` | 缩略图有损编码质量参数 |
| `blog.images.preview-quality` | `IMAGE_PREVIEW_QUALITY` | `88` | 预览图有损编码质量参数 |
| `blog.images.preferred-derivative-format` | `IMAGE_PREFERRED_FORMAT` | `webp` | 优先格式；当前 JDK 未装 WebP 编码插件时自动回退 JPEG（不透明）/ PNG（透明） |
| `blog.images.signed-url-ttl-seconds` | `IMAGE_SIGNED_URL_TTL_SECONDS` | `300` | 短期签名链接有效秒数 |
| `blog.images.signing-secret` | `IMAGE_SIGNING_SECRET` | 空（回退进程密钥） | 生产多实例部署请配置强随机密钥（通过环境变量注入，勿提交仓库） |
| `blog.images.max-processing-attempts` | `IMAGE_MAX_PROCESSING_ATTEMPTS` | `3` | 异步处理最大重试次数 |
| `blog.images.worker-threads` | `IMAGE_WORKER_THREADS` | `2` | 图片处理工作线程数 |
| `blog.images.queue-capacity` | `IMAGE_QUEUE_CAPACITY` | `32` | 有界等待队列容量 |
| `blog.images.rate-limit-per-minute` | `IMAGE_RATE_LIMIT_PER_MINUTE` | `60` | 单用户每分钟上传限流 |
| `blog.images.max-concurrent-uploads-per-user` | `IMAGE_MAX_CONCURRENT_UPLOADS` | `4` | 单用户并发上传上限 |
| `blog.images.lease-seconds` | `IMAGE_LEASE_SECONDS` | `90` | 任务处理租约时长（秒） |
| `blog.images.orphan-retention-minutes` | `IMAGE_ORPHAN_RETENTION_MINUTES` | `60` | 软删除孤儿对象物理清理保留期（分钟） |

### 存储目录 / Bucket 权限要求

- **本地存储（默认 `local`）**：确保目录归属应用运行用户，权限 `0700`（如 `/var/lib/wenhe-blog/images`），且 **Nginx 不可暴露该目录**。
- **阿里云 OSS（可选 `oss`）**：复用 `blog.oss.*` 配置并优先使用 `internal-endpoint`；上传时强制写入 `CannedAccessControlList.Private`，建议将存储桶默认 ACL 设为私有。

---

## 4. REST 接口契约

认证方式：复用现有站点登录会话令牌 `Authorization: <token>` 或 `Authorization: Bearer <token>`。所有 JSON 响应沿用 `ApiResponse` 统一信封 `{"code": 0, "message": "ok", "data": ...}`；异常返回对应 HTTP 状态码与 `data.failureCode`。

| 方法与路径 | 说明 | 返回码 |
| --- | --- | --- |
| `POST /api/images` | `multipart/form-data`（`file`, `mode=NORMAL\|ORIGINAL`, `clientRequestId`）流式上传，异步生成衍生图 | `202`, `400`, `401`, `403`, `409`, `413`, `415`, `429`, `503` |
| `GET /api/images/{imageId}` | 查询处理状态（`PROCESSING`/`READY`/`FAILED`）、`originalAvailable` 与授权版本元数据 | `200`, `401`, `403`, `404` |
| `POST /api/images/{imageId}/sign?variant=thumbnail\|preview\|original` | 签发短期签名 URL（有效期 `signedUrlTtlSeconds`，访问时仍复核实时权限） | `200`, `401`, `403`, `404` |
| `GET /api/images/{imageId}/{variant}` | 按版本授权流式读取；支持 `Authorization` 或签名参数，支持 `If-None-Match`/`304`、`Range`/`206`/`416`、返回 `ETag`、`X-Image-Sha256`、`X-Content-Type-Options: nosniff`、`Cache-Control: private` 及安全 RFC 5987 `Content-Disposition` | `200`, `206`, `304`, `401`, `403`, `404`, `409`, `416` |
| `POST /api/chat/messages` | 聊天发图支持传入 `kind: "image"` + `imageAssetId`，绑定 `image_reference(CHAT_MESSAGE)` 并在返回消息中附带 `imageAsset` 摘要 | `200`, `400`, `401`, `409` |

---

## 5. 原图完整性校验与测试命令

### 原图 SHA-256 端到端校验（PowerShell）

```powershell
# 上传原图 -> 查询 READY -> 下载原图并比对 SHA-256
Get-FileHash .\source.jpg -Algorithm SHA256
Get-FileHash .\downloaded.jpg -Algorithm SHA256
```

### 自动化测试命令

```powershell
# 1. 后端全量测试（含 AC-01 至 AC-16 验收测试套件）
cd server
mvn test

# 2. 单独运行高清图片 16 项验收测试
mvn test -Dtest=HdImageTransferAcceptanceTest

# 3. Windows PC 前端语法检查
node --check desktop/chat/web/chat.js

# 4. Android Flutter 单元与组件测试（含纯 Dart SHA-256 向量与缩略图/预览/原图按钮隔离测试）
cd flutter/chat_app
flutter test --no-pub
```

---

## 6. 当前支持范围与限制

1. **格式支持**：首版原生支持静态 **JPEG**、**PNG**；运行环境检测到 WebP ImageIO 插件时自动支持静态 WebP 编解码，当前默认 JDK 21/25 环境无内置 WebP 编码插件，衍生图自动回退为 **JPEG**（不透明）与 **PNG**（透明）。SVG 与多帧动图明确返回 `415`。
2. **可选能力**：当前未引入外部 Redis/MQ 任务队列或 CDN；单机采用有界线程池 + DB 持久化租约恢复与私有本地存储（已通过 `ImageObjectStore` 接口预留平滑切换至私有 OSS/S3）。大文件分片断点续传上传可在后续有大体积需求时扩展。
