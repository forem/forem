# Data Exports Security & Operations Guide

User content exports (`Exporter::Service`, `ExportContentWorker`) bundle a user's articles (`articles.json`, including unpublished drafts), comments (`comments.json`), and—when explicitly opted into—post images (`images/*` + `images/manifest.json`) in a ZIP archive delivered via email.

## Trust Boundaries & Security Invariants

### 1. Post Image Ingestion (`Exporter::ArticleImages`)
- **Source**: `<img src>` URLs from `Article#processed_html` and cover images from `Article#main_image` (deduplicated per unique URL; inline `data:` URIs are skipped).
- **SSRF & DNS Rebinding Protection**: All remote fetches go through `SafeHttp.get(..., stream_body: true)`, which restricts schemes to `http`/`https`, validates every redirect hop against private/loopback/link-local IP ranges, pins the resolved IP on the connection, disables proxies, and caps redirect hops (`MAX_REDIRECTS = 5`).
- **Bounded Streaming & Resource Safety**:
  - Responses are validated as `image/*` (or `application/octet-stream` / `binary/octet-stream` only when the URL has a known image extension).
  - Both `Content-Length` headers and streamed byte chunks are checked against the remaining bundle byte budget before writing to a per-image `Tempfile`, which is immediately streamed into the disk-backed ZIP archive and unlinked.
  - Redirect response bodies are capped at `64 KB` (`MAX_REDIRECT_BODY_BYTES`) and each image download enforces a `60s` monotonic wall-clock deadline (`MAX_IMAGE_DOWNLOAD_SECONDS`) in addition to `open_timeout` (5s) and `read_timeout` (15s).
  - Protocol errors (`Net::HTTPBadResponse`, `Net::HTTPHeaderSyntaxError`, `Net::ProtocolError`, `Zlib::Error`, network/SSL/timeout errors) are recorded per image in `images/manifest.json` rather than failing the whole export.
- **Local Upload Confinement**: Relative `/uploads/...` paths are resolved with `File.expand_path`, confined strictly within `public/uploads/`, and symlinks are rejected.
- **Archive Path Hygiene**: Archive entries use generated deterministic paths (`images/0001-<sanitized-stem>.<ext>`); untrusted URL paths are never used verbatim as ZIP entry paths.

### 2. Private S3 Storage & Presigned Download Links (`Exporter::S3Storage`, `Exporter::DeliverExportEmailWorker`, `NotifyMailer#export_email`)
- **Dedicated Private Bucket Required**: S3 delivery is enabled **only** when `AWS_EXPORTS_BUCKET_NAME` is explicitly configured (along with `AWS_ID` or `FOREM_CONTEXT=forem_cloud`). It intentionally never falls back to the public CarrierWave media bucket (`AWS_BUCKET_NAME`).
- **Required Bucket Controls**:
  - Enable S3 **Block Public Access** and keep the bucket strictly private (no public-read bucket policy).
  - Never expose `AWS_EXPORTS_BUCKET_NAME` through a public CDN or image proxy (`/data_exports/` is also blocked in `Images::Optimizer::DISALLOWED_PATH_PATTERNS`).
  - Configure a prefix-scoped **S3 Lifecycle Expiration Rule** on `data_exports/` (for example, expiring objects after 8–14 days and aborting incomplete multipart uploads after 1 day) as a defense-in-depth retention backstop in case Sidekiq jobs are lost.
  - Scope worker IAM credentials with least privilege (`s3:PutObject`, `s3:GetObject`, `s3:DeleteObject`, `s3:AbortMultipartUpload`) restricted to `arn:aws:s3:::<AWS_EXPORTS_BUCKET_NAME>/data_exports/*`.
- **Presigned URLs as Bearer Credentials**:
  - Presigned GET URLs are generated inside `NotifyMailer#export_email` at render/delivery time from `s3_key` (never pre-signed and serialized into Sidekiq/ActiveJob Redis payloads).
  - If an email is held and replayed by `Deliverable#hold_until_linked`, each replay signs a fresh URL for the configured `EXPORT_DOWNLOAD_LINK_TTL_SECONDS` (default 7 days, clamped to `1..604800` seconds).
  - Click tracking is disabled for download links (`data-skip-click="true"` for Ahoy and `tracked: false` with body passthrough for Customer.io) so signed S3 query strings are never rewritten or recorded in click-tracking telemetry.
  - Recipients are either the account owner (`UsersController#update` / Admin "Export to User") or the configured Admin contact email (`ForemInstance.contact_email` via Admin "Export to Admin").
- **No-S3 Attachment Cap**: When `AWS_EXPORTS_BUCKET_NAME` is not configured, image downloads are automatically capped to fit inside `EXPORT_EMAIL_ATTACHMENT_MAX_BYTES` (default 5 MB, and never more than 1.75 MB when Customer.io is enabled, because its 2,548 KB request limit applies after Base64 encoding) minus JSON/ZIP overhead, and `Exporter::Service` refuses to attach archives exceeding that threshold (`Exporter::Service::ArchiveTooLargeError`) to prevent worker OOMs and attachment bounces.

### 3. Object Retention & Cleanup (`Exporter::DeleteExportFileWorker`)
- Immediately after uploading an archive to S3, `Exporter::Service` schedules `Exporter::DeleteExportFileWorker.perform_in(ttl + 2.hours, s3_key)`. The 2-hour grace period covers `Deliverable#hold_until_linked`'s maximum ~68-minute hold window so freshly signed replayed links remain valid for their full TTL before deletion.
- If scheduling cleanup or email delivery fails after upload, `Exporter::Service` performs a best-effort rollback delete of `s3_key` before re-raising.
- `Exporter::S3Storage.delete` treats `Excon::Error::NotFound` as an idempotent no-op and re-raises other `Excon::Error` failures so `Exporter::DeleteExportFileWorker` uses its configured Sidekiq retries.

### 4. Admin Resource Policy (`Settings::General.export_images_max_size_mb`)
- **Ownership**: Configurable only by **Super Admins** via `/admin/customization/config` (**Data Exports** section), or via the `EXPORT_IMAGES_MAX_SIZE_MB` environment variable when unset in the database.
- **Bounds**: Validated as an integer in `1..2048` MB (default `500` MB) and persisted globally (`subforem_id: nil`) so Sidekiq workers enforce the exact limit configured by admins.
