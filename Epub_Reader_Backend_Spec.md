# iOS EPUB 阅读器后端技术架构与脚手架规范

> **文档用途**：与 `ios-epub-reader-tech-spec.md` 配套使用，供 AI Coding Agent 直接搭建后端服务脚手架。字段名、UUID 规则、`isDeleted` 软删除和游标同步契约均与 iOS 端模型严格对齐。

---

## 1. 架构原则与技术选型

- **轻量、无状态、易部署**：后端不参与实时翻页与 EPUB 渲染，仅负责账号鉴权、元数据/进度/批注同步和文件直传调度。
- **大文件不经业务服务器中转**：采用 S3 兼容对象存储的 **Presigned URL（预签名直传）**，并结合 `fileHash`（SHA-256）做秒传与跨用户/同用户去重。
- **幂等增量同步（Delta Sync）**：使用服务端单调递增的 `sync_seq`（或组合游标 `updated_at` + `id`）驱动拉取，客户端离线修改按 UUID 幂等写入，删除一律采用软删除 `is_deleted = true`。

| 层级 | 默认选型 | 说明 |
| :--- | :--- | :--- |
| 运行时与框架 | **Node.js 22 + TypeScript + Fastify** | 启动快、原生 JSON Schema/Zod 校验友好，易于与前后端共用契约 |
| 数据库 | **PostgreSQL 16** | 支持 `JSONB`（存 Readium `Locator`）、`BIGSERIAL` 同步序号与部分索引 |
| 对象存储 | **Cloudflare R2 / AWS S3 / 阿里云 OSS** | 均兼容 `@aws-sdk/client-s3` 与 Presigned URL |
| 缓存与限流 | **Redis 7**（可选，MVP 可先用内存限流） | 存 Refresh Token 黑名单、接口限流与热点元数据 |
| 鉴权 | **Sign in with Apple + JWT (Access + Refresh)** | iOS 生态首选；无密码、零短信成本 |
| 部署 | **Docker + docker-compose** | 一键拉起 API + Postgres + MinIO（本地模拟 S3） |

---

## 2. 后端项目目录结构（脚手架目标）

```text
epub-reader-backend/
├── src/
│   ├── index.ts                      # 进程启动入口、优雅关闭
│   ├── app.ts                        # Fastify 实例、插件注册、统一异常处理
│   ├── config/
│   │   └── env.ts                    # Zod 校验环境变量（DB、JWT、S3/R2、Apple Client ID）
│   ├── db/
│   │   ├── pool.ts                   # pg 连接池管理
│   │   └── migrations/
│   │       └── 001_init.sql          # 初始 DDL（见第 3 节）
│   ├── plugins/
│   │   └── auth.ts                   # JWT 验证中间件、注入 request.userId
│   ├── modules/
│   │   ├── auth/
│   │   │   ├── auth.routes.ts        # /v1/auth/apple, /refresh, /logout
│   │   │   ├── auth.service.ts       # 验证 Apple identityToken、签发双 Token
│   │   │   └── auth.schema.ts
│   │   ├── files/
│   │   │   ├── files.routes.ts       # /v1/files/presign-upload, /presign-download, /confirm
│   │   │   ├── files.service.ts      # S3 预签名生成、SHA-256 秒传检查
│   │   │   └── files.schema.ts
│   │   └── sync/
│   │       ├── sync.routes.ts        # /v1/sync/pull, /v1/sync/push
│   │       ├── sync.service.ts       # 游标拉取、事务批量写入、LWW 冲突处理
│   │       └── sync.schema.ts
│   └── utils/
│       ├── cursor.ts                 # Base64 游标编解码
│       └── errors.ts                 # 统一业务错误码
├── docker-compose.yml                # 本地 Postgres + MinIO（S3 兼容）
├── Dockerfile
├── package.json
└── tsconfig.json
```

---

## 3. PostgreSQL 建表 DDL（`001_init.sql`）

关键设计：
- `sync_cursor` 表维护每名用户的单调递增 `seq`（`BIGINT`），避免多设备时钟偏移或同毫秒写入导致的**漏同步**问题。
- 所有可同步实体均包含 `server_seq`、`updated_at`、`is_deleted`，并建立 `(user_id, server_seq)` 联合索引加速增量拉取。
- `epub_objects` 单独抽象物理文件表，按 `sha256` 全局去重，支持秒传。

```sql
CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- 1. 用户表
CREATE TABLE users (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    apple_sub       TEXT UNIQUE NOT NULL,
    email           TEXT,
    display_name    TEXT,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 2. 用户同步序号生成器（保证每位用户的 server_seq 严格单调递增）
CREATE TABLE user_sync_counters (
    user_id         UUID PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    last_seq        BIGINT NOT NULL DEFAULT 0,
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 3. 物理 EPUB / 封面文件对象表（按 SHA-256 去重）
CREATE TABLE file_objects (
    sha256          CHAR(64) PRIMARY KEY,
    object_key      TEXT NOT NULL,              -- S3 Key，例如 epubs/ab/cd/<sha256>.epub
    content_type    TEXT NOT NULL,              -- application/epub+zip 或 image/jpeg
    size_bytes      BIGINT NOT NULL CHECK (size_bytes > 0),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 4. 用户书架书籍表
CREATE TABLE books (
    id                  UUID PRIMARY KEY,       -- 客户端生成的 UUID
    user_id             UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    file_hash           CHAR(64) NOT NULL REFERENCES file_objects(sha256),
    cover_hash          CHAR(64) REFERENCES file_objects(sha256),
    title               TEXT NOT NULL,
    author              TEXT NOT NULL DEFAULT '',
    language            TEXT,
    writing_direction   TEXT NOT NULL DEFAULT 'ltr'
                        CHECK (writing_direction IN ('ltr', 'rtl', 'vertical-rl')),
    layout_type         TEXT NOT NULL DEFAULT 'reflowable'
                        CHECK (layout_type IN ('reflowable', 'fixed')),
    added_at            TIMESTAMPTZ NOT NULL,
    last_opened_at      TIMESTAMPTZ,
    is_deleted          BOOLEAN NOT NULL DEFAULT FALSE,
    updated_at          TIMESTAMPTZ NOT NULL,
    server_seq          BIGINT NOT NULL
);
CREATE INDEX idx_books_user_seq ON books (user_id, server_seq);
CREATE UNIQUE INDEX idx_books_user_hash_active
    ON books (user_id, file_hash) WHERE is_deleted = FALSE;

-- 5. 阅读进度表（每本书每人一条记录）
CREATE TABLE reading_progress (
    id                  UUID PRIMARY KEY,
    user_id             UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    book_id             UUID NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    locator_json        JSONB NOT NULL,         -- Readium Locator JSON
    chapter_href        TEXT NOT NULL,
    total_progression   DOUBLE PRECISION NOT NULL CHECK (total_progression >= 0 AND total_progression <= 1),
    device_id           TEXT NOT NULL,
    updated_at          TIMESTAMPTZ NOT NULL,
    server_seq          BIGINT NOT NULL,
    UNIQUE (user_id, book_id)
);
CREATE INDEX idx_progress_user_seq ON reading_progress (user_id, server_seq);

-- 6. 书签表
CREATE TABLE bookmarks (
    id                  UUID PRIMARY KEY,
    user_id             UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    book_id             UUID NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    locator_json        JSONB NOT NULL,
    chapter_title       TEXT,
    snippet             TEXT NOT NULL DEFAULT '',
    created_at          TIMESTAMPTZ NOT NULL,
    updated_at          TIMESTAMPTZ NOT NULL,
    is_deleted          BOOLEAN NOT NULL DEFAULT FALSE,
    server_seq          BIGINT NOT NULL
);
CREATE INDEX idx_bookmarks_user_seq ON bookmarks (user_id, server_seq);
CREATE INDEX idx_bookmarks_book ON bookmarks (user_id, book_id) WHERE is_deleted = FALSE;

-- 7. 划线与笔记表
CREATE TABLE annotations (
    id                  UUID PRIMARY KEY,
    user_id             UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    book_id             UUID NOT NULL REFERENCES books(id) ON DELETE CASCADE,
    locator_json        JSONB NOT NULL,         -- 含 text.before / highlight / after
    highlight_text      TEXT NOT NULL,
    note                TEXT,
    color_hex           CHAR(7) NOT NULL DEFAULT '#FFE066',
    style               TEXT NOT NULL DEFAULT 'highlight'
                        CHECK (style IN ('highlight', 'underline')),
    created_at          TIMESTAMPTZ NOT NULL,
    updated_at          TIMESTAMPTZ NOT NULL,
    is_deleted          BOOLEAN NOT NULL DEFAULT FALSE,
    server_seq          BIGINT NOT NULL
);
CREATE INDEX idx_annotations_user_seq ON annotations (user_id, server_seq);
CREATE INDEX idx_annotations_book ON annotations (user_id, book_id) WHERE is_deleted = FALSE;

-- 8. Refresh Token 吊销/会话表
CREATE TABLE refresh_tokens (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id         UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    token_hash      CHAR(64) UNIQUE NOT NULL,
    device_id       TEXT NOT NULL,
    expires_at      TIMESTAMPTZ NOT NULL,
    revoked_at      TIMESTAMPTZ,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_refresh_user ON refresh_tokens (user_id);
```

---

## 4. 对象存储上传与下载流程

采用 **「哈希预检 → 秒传或预签名直传 → 确认登记」** 三步法，确保大 EPUB 不占用业务服务器带宽。

### 4.1 预检与申请上传 URL：`POST /v1/files/presign-upload`
客户端先在本地计算 EPUB 的 SHA-256 与文件大小，再请求后端：

**Request**
```json
{
  "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  "contentType": "application/epub+zip",
  "sizeBytes": 4285120,
  "kind": "epub"
}
```

**Response（情况 A：已存在，直接秒传）**
```json
{
  "exists": true,
  "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  "objectKey": "epubs/e3/b0/e3b0c442...b855.epub"
}
```

**Response（情况 B：不存在，返回预签名直传地址）**
```json
{
  "exists": false,
  "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  "objectKey": "epubs/e3/b0/e3b0c442...b855.epub",
  "uploadUrl": "https://r2-bucket.example.com/epubs/e3/b0/...?X-Amz-Signature=...",
  "method": "PUT",
  "headers": {
    "Content-Type": "application/epub+zip"
  },
  "expiresIn": 900
}
```

### 4.2 客户端直传 + 确认登记：`POST /v1/files/confirm`
客户端直接向 `uploadUrl` 发起 `PUT` 上传二进制文件，成功后调用确认接口，后端用 `HeadObject` 校验对象真实存在与大小匹配后，写入 `file_objects` 表：

**Request**
```json
{
  "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  "objectKey": "epubs/e3/b0/e3b0c442...b855.epub",
  "contentType": "application/epub+zip",
  "sizeBytes": 4285120
}
```

**Response**
```json
{
  "confirmed": true,
  "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
}
```

### 4.3 获取下载 URL：`GET /v1/files/:sha256/download`
返回有效期 1 小时（3600s）的预签名 `GET` 地址，校验该 `sha256` 确实属于当前用户的 `books` 记录（防止越权遍历下载）。

**Response**
```json
{
  "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  "downloadUrl": "https://cdn-or-r2.example.com/epubs/e3/b0/...?X-Amz-Signature=...",
  "expiresIn": 3600
}
```

> **安全约束**：预签名上传限制单文件最大 `200 MB`，`contentType` 白名单仅允许 `application/epub+zip`、`image/jpeg`、`image/png`、`image/webp`。

---

## 5. 增量同步 API 请求响应示例

### 5.1 拉取变更：`GET /v1/sync/pull?cursor=0&limit=100`
首次同步传 `cursor=0`；后续传上一次返回的 `nextCursor`。服务端按 `server_seq > cursor` 升序返回，直至 `hasMore == false`。

**Response (`200 OK`)**
```json
{
  "nextCursor": "1042",
  "hasMore": false,
  "serverTime": "2026-12-19T01:45:00Z",
  "changes": {
    "books": [
      {
        "id": "11111111-1111-4111-8111-111111111111",
        "fileHash": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        "coverHash": "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08",
        "title": "雪国",
        "author": "川端康成",
        "language": "zh-CN",
        "writingDirection": "ltr",
        "layoutType": "reflowable",
        "addedAt": "2026-12-18T10:00:00Z",
        "lastOpenedAt": "2026-12-19T01:30:00Z",
        "updatedAt": "2026-12-19T01:30:00Z",
        "isDeleted": false,
        "serverSeq": 1039
      }
    ],
    "readingProgress": [
      {
        "id": "22222222-2222-4222-8222-222222222222",
        "bookId": "11111111-1111-4111-8111-111111111111",
        "locatorJSON": {
          "href": "OEBPS/chapter02.xhtml",
          "type": "application/xhtml+xml",
          "locations": {
            "progression": 0.42,
            "totalProgression": 0.18
          },
          "text": {
            "before": "穿过县界长长的隧道，",
            "highlight": "便是雪国。",
            "after": "夜空下一片白茫茫。"
          }
        },
        "chapterHref": "OEBPS/chapter02.xhtml",
        "totalProgression": 0.18,
        "deviceId": "iphone-16-pro-abc123",
        "updatedAt": "2026-12-19T01:40:12Z",
        "serverSeq": 1041
      }
    ],
    "bookmarks": [],
    "annotations": [
      {
        "id": "33333333-3333-4333-8333-333333333333",
        "bookId": "11111111-1111-4111-8111-111111111111",
        "locatorJSON": {
          "href": "OEBPS/chapter02.xhtml",
          "type": "application/xhtml+xml",
          "locations": { "progression": 0.42 },
          "text": {
            "before": "穿过县界长长的隧道，",
            "highlight": "便是雪国。",
            "after": "夜空下一片白茫茫。"
          }
        },
        "highlightText": "便是雪国。",
        "note": "经典的开篇。",
        "colorHex": "#FFE066",
        "style": "highlight",
        "createdAt": "2026-12-19T01:40:20Z",
        "updatedAt": "2026-12-19T01:40:20Z",
        "isDeleted": false,
        "serverSeq": 1042
      }
    ]
  }
}
```

### 5.2 批量推送本地变更：`POST /v1/sync/push`
客户端将所有 `syncStatus == "pending"` 的记录打包上报；服务端在**单个数据库事务**中锁住 `user_sync_counters` 行分配新 `server_seq`，按以下规则幂等处理：
- **Book / Bookmark / Annotation**：若 `id` 不存在则插入；若已存在且 `incoming.updatedAt >= existing.updatedAt` 则覆盖更新（LWW），否则标记为 `rejected` 并返回服务端最新记录供客户端对齐。
- **ReadingProgress**：按 `(user_id, book_id)` 唯一键比较 `updatedAt`，仅当 `incoming.updatedAt >= existing.updatedAt` 时覆盖。

**Request**
```json
{
  "deviceId": "ipad-pro-xyz789",
  "changes": {
    "books": [],
    "readingProgress": [
      {
        "id": "22222222-2222-4222-8222-222222222222",
        "bookId": "11111111-1111-4111-8111-111111111111",
        "locatorJSON": {
          "href": "OEBPS/chapter03.xhtml",
          "type": "application/xhtml+xml",
          "locations": { "progression": 0.12, "totalProgression": 0.25 }
        },
        "chapterHref": "OEBPS/chapter03.xhtml",
        "totalProgression": 0.25,
        "updatedAt": "2026-12-19T01:44:50Z"
      }
    ],
    "bookmarks": [],
    "annotations": [
      {
        "id": "33333333-3333-4333-8333-333333333333",
        "bookId": "11111111-1111-4111-8111-111111111111",
        "locatorJSON": {
          "href": "OEBPS/chapter02.xhtml",
          "type": "application/xhtml+xml",
          "locations": { "progression": 0.42 },
          "text": { "highlight": "便是雪国。" }
        },
        "highlightText": "便是雪国。",
        "note": "经典的开篇。",
        "colorHex": "#FFE066",
        "style": "highlight",
        "createdAt": "2026-12-19T01:40:20Z",
        "updatedAt": "2026-12-19T01:44:55Z",
        "isDeleted": true
      }
    ]
  }
}
```

**Response (`200 OK`)**
```json
{
  "serverTime": "2026-12-19T01:45:01Z",
  "newCursor": "1044",
  "results": {
    "acceptedIds": [
      "22222222-2222-4222-8222-222222222222",
      "33333333-3333-4333-8333-333333333333"
    ],
    "conflicts": []
  }
}
```

> 若存在 `conflicts`（服务端版本更新），每条冲突项返回 `{ "entity": "readingProgress", "id": "...", "reason": "server_newer", "serverRecord": { ... } }`，客户端收到后据此更新本地状态或弹窗提示用户。

---

## 6. 给 Agent 的后端脚手架执行清单

1. **初始化工程**：建立 `package.json`（Fastify、TypeScript、`pg`、`zod`、`@aws-sdk/client-s3`、`@aws-sdk/s3-request-presigner`、`jose`）、`tsconfig.json`、`docker-compose.yml`（Postgres 16 + MinIO）。
2. **落地数据库迁移**：写入 `001_init.sql`，提供 `npm run db:migrate` 脚本执行建表。
3. **实现鉴权模块**：先实现 `POST /v1/auth/apple`（校验 Apple JWKS，本地开发模式可开关 mock sub）和 `POST /v1/auth/refresh`，注册 Fastify JWT 校验插件。
4. **实现文件直传模块**：完成 `presign-upload`（SHA-256 秒传判断）、`confirm`（`HeadObject` 校验入库）与 `GET /v1/files/:sha256/download`（归属权校验）。
5. **实现增量同步模块**：在一个事务内封装 `user_sync_counters` 递增逻辑，完成 `GET /v1/sync/pull` 与 `POST /v1/sync/push` 的 LWW 合并与冲突返回。
6. **编写集成测试**：覆盖「新用户登录 → 秒传/上传文件 → push 书籍与进度 → 模拟另一台设备 pull → 软删除 annotation 同步」完整闭环。
