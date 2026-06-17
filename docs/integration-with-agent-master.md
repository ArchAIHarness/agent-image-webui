# agent-master 反代 `/webui/*` 集成说明

> 面向 `agent-master` 的实现指引：如何把容器内 AionUi（`<runtime-svc>:3000`）安全地反代到 `agent-master` 的 `/webui/*` 路径。本仓库不实现这段反代代码，本文档只定义契约。

## 1. 总体形态

```
浏览器
  ├─ /agent/*  →  agent-master  →  Runtime Service:4096  →  OpenCode Web
  └─ /webui/*  →  agent-master  →  Runtime Service:3000  →  AionUi WebUI
```

- `/agent/*` 沿用 `agent-master` 现有实现，本文档不重复。
- `/webui/*` 是新增反代，路径前缀按租户透明剥离后转发到 AionUi。

## 2. 路径前缀剥离

AionUi 默认假设挂在根路径 `/`，因此 master 反代 `/webui/*` 时必须：

1. 把请求路径 `/webui/foo/bar?x=1` 改写为 `/foo/bar?x=1`，再发给 AionUi。
2. 把 AionUi 响应中的 `Set-Cookie: Path=/` 改写为 `Set-Cookie: Path=/webui/`。
3. 把 AionUi 响应中绝对资源路径（如 HTML 内 `<script src="/assets/xxx">`）改写为 `/webui/assets/xxx`。如果 AionUi 已使用相对路径就不需要改，建议先抓包确认。
4. 透传 `Upgrade`、`Connection`、`Sec-WebSocket-*` Header；不要剥离 `Cookie`。
5. 设置 `X-Forwarded-Proto`、`X-Forwarded-Host`、`X-Forwarded-Prefix: /webui` 让 AionUi 生成正确的回链（如果 AionUi 支持）。

## 3. 必须剥离的内部 Header

master 内部使用以下 Header 做鉴权与路由，不应透传给 AionUi：

- `x-user-id`
- `x-tenant-id`
- `Authorization`（如果上游网关附加 master 自身 token）
- `Proxy-Authorization`
- 所有 hop-by-hop Header：`Connection`、`Keep-Alive`、`Proxy-Authenticate`、`TE`、`Trailers`、`Transfer-Encoding`、`Upgrade`

例外：WebSocket 升级时 `Connection`、`Upgrade`、`Sec-WebSocket-*` 必须保留。

## 4. SSE 与 WebSocket

AionUi 实时事件至少包含：

- HTTP 长连接（SSE）：`Content-Type: text/event-stream`。反代时禁用响应缓冲，禁用 gzip 压缩，确保 chunked 立即冲刷。
- WebSocket：参见 `Upgrade: websocket` 升级握手；master 必须实现 WebSocket 反代而不是只转发 HTTP。

Spring 实现建议：使用 reactive 的 `WebClient` + `ServerWebExchange` 流式转发，或使用 Netty 的 `ProxyHandler`；不要使用阻塞 `RestTemplate`。

## 5. AionUi 鉴权透明化

AionUi 自身有 admin/password 鉴权（首启生成 12 位随机密码，bcrypt + session cookie）。两种方案二选一：

### 方案 A：保留 AionUi 登录页（最小改动）

- master 不参与 AionUi 鉴权。
- 浏览器第一次访问 `/webui/` 时跳到 AionUi 登录页，用户自己输 admin 密码。
- 仅作为开发联调使用，不推荐生产。

### 方案 B：master 注入会话（推荐）

- master 在 Runtime 启动后，通过容器内执行 `aionui-web resetpass` 拿到 admin 密码（或在 ConfigMap 预置统一密码）。
- master 模拟一次 AionUi 登录拿 session cookie，存入 Redis（按 userId 隔离，TTL 与 AionUi session 一致）。
- 浏览器请求 `/webui/*` 时，master 注入对应用户的 AionUi session cookie 后转发，AionUi 看到的永远是已登录状态。
- 浏览器视角永远不见 AionUi 登录页。
- master 必须保证一个用户的 AionUi session 不会注入到另一个用户的请求。

无论哪种方案，AionUi 都不应直接对公网暴露端口，靠 NetworkPolicy 限制。

## 6. 多用户隔离

由于一用户一 Pod，AionUi 自身的 single-user(admin) 模型在 ArchAIHarness 平台上不会发生用户串数据：

- 每个用户的 AionUi 进程独立，SQLite 数据在自己 NAS 卷下。
- master 按 userId 路由到对应 Pod 的 Service。
- AionUi `admin` 在每个 Pod 内都是同一个名字，但代表的就是该 Pod 对应用户。

master 必须保证：

- 路由表 `userId -> runtime-svc` 不串。
- session 注入按 userId 严格匹配。
- 不允许跨用户调用 AionUi 内部 API。

## 7. 错误与降级

| 场景 | master 行为 |
|---|---|
| Runtime Pod 未就绪 | `/webui/*` 返回 503，前端展示「正在唤醒 Runtime」 |
| AionUi 进程异常退出 | supervisord 重启；master 重试；超过阈值返回 502 |
| OpenCode 进程异常退出 | 不影响 `/webui/*`，但 AionUi 调用 OpenCode 时会出错；master 暴露独立 `/runtime/health` 让前端感知 |
| 浏览器 Cookie 失效 | 方案 B 下 master 重新注入；方案 A 下重新跳登录页 |

## 8. 不在本仓库实现

本仓库（`agent-image-webui`）只构建镜像，不实现：

- master 的反代代码。
- master 的 session 注入逻辑。
- NetworkPolicy 的 YAML。
- Ingress / 公网入口配置。

实现位置：`agent-master` 仓库。本文件只规定契约，便于双方对齐。
