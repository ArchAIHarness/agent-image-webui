# agent-image-webui · OpenCode + AionUi Runtime 镜像

> Agent Runtime 镜像（带 WebUI 版本）：在同一容器内并行运行 OpenCode Web 和 AionUi WebUI，由 `agent-master` 调度启动。本仓库只维护镜像构建与启动配置，不维护 AionUi 源码、不维护前端 SPA、不维护控制面逻辑。

`agent-image-webui` 与 `agent-image` 平级，`agent-master` 可以按用户/产品形态选择不同镜像。

## 1. 仓库定位

- 仓库名：`agent-image-webui`
- 归属：`https://github.com/ArchAIHarness/agent-image-webui`
- 可见性：Public
- License：MIT（仓库自身的 Dockerfile / 启动脚本 / 文档）；构建产物中嵌入的 AionUi 由其上游 Apache-2.0 协议管辖，发行时必须保留 AionUi NOTICE。

镜像构成：

| 组件 | 来源 | 协议 | 集成方式 |
|---|---|---|---|
| OpenCode CLI | npm `opencode-ai` | MIT | 镜像构建期 `npm install -g opencode-ai` |
| AionUi WebUI | GitHub `iOfficeAI/AionUi` `main` | Apache-2.0 | 镜像构建期 git clone + bun build，产物拷入 runtime |
| 启动器 | 本仓库 | MIT | supervisord + dumb-init 双进程编排 |

> AionUi 跟随上游 `main` 永远拉最新；如需可复现构建，可通过 `--build-arg AIONUI_REF=<tag-or-commit>` 锁定。

## 2. 与 agent-image 的区别

| 维度 | `agent-image` | `agent-image-webui` |
|---|---|---|
| 基础镜像 | `node:22-slim` | `oven/bun:latest` |
| 进程数 | 1（OpenCode） | 2（OpenCode + AionUi，supervisord 编排） |
| 暴露端口 | 4096 | 4096 + 3000 |
| WebUI | 无（依赖外部前端） | 内置 AionUi |
| 数据卷 | 仅 NAS subPath 挂 `/app` 与 `~` | 额外挂 `/data` 给 AionUi SQLite |
| 体积 | 较小 | 较大（多 bun + AionUi 产物） |
| 适用场景 | API/SDK 调用、不需要浏览器界面 | 需要浏览器即开即用的 Agent 工作台 |

两者并存。`agent-master` 创建用户 Runtime 时按规则选镜像，本仓库不做选择。

## 3. 架构关系

`/agent/*` 走 OpenCode 4096，`/webui/*` 走 AionUi 3000，两条独立反向代理同时由 `agent-master` 维护。

```
浏览器
  └─→ 上游网关（鉴权注入 x-user-id）
        └─→ agent-master（控制面）
              ├─ /agent/*  ──→ Runtime Service:4096 ──→ OpenCode Web
              └─ /webui/*  ──→ Runtime Service:3000 ──→ AionUi WebUI
```

边界划分：

| 仓库 | 职责 | 不负责 |
|---|---|---|
| `agent-master` | Runtime 生命周期、多集群调度、Redis 租约、Deployment + Service、`/agent/*` 与 `/webui/*` 反代 | 镜像构建、AionUi 维护 |
| `agent-image-webui` | OpenCode + AionUi 容器构建、双进程启动、健康检查 | 调度、鉴权、Redis、K8s 控制面、AionUi 业务逻辑、NAS 用户目录初始化 |
| `agent-image` | 无头 OpenCode runtime 镜像 | 同上 |

## 4. 镜像构建逻辑

Dockerfile 多阶段：

1. AionUi 构建阶段（`node:22-slim`）：
   - 安装 bun、git、ca-certificates、curl。
   - `git clone --depth 1 --branch ${AIONUI_REF}` 拉取上游（默认 `main`）。
   - `bun install --ignore-scripts`。
   - `bun run build:renderer:web` 构建 Web 前端。
   - `node scripts/build-server.mjs` 打包 server bundle。
2. 运行时阶段（`oven/bun:latest`）：
   - 安装 `libicu-dev`（AionUi officecli 运行时依赖）、`nodejs`/`npm`（OpenCode CLI）、`python3`/`pip`/`venv`（OpenCode 工具链）、`supervisor`、`dumb-init`、`git`、`curl`。
   - `npm install -g opencode-ai` 安装 OpenCode。
   - 拷入 AionUi 产物到 `/aionui/`，`bun install --production`。
   - 拷入默认 OpenCode 项目到 `/app/`。
   - 拷入 supervisord 配置和启动脚本。
   - `EXPOSE 4096 3000`，`VOLUME ["/data"]`。

构建：

```bash
docker build -t agent-image-webui:local .

# 锁定 AionUi 版本：
docker build --build-arg AIONUI_REF=v2.1.20 -t agent-image-webui:v2.1.20 .
```

## 5. 双进程启动

由 supervisord 编排：

| 进程 | 命令 | 监听 |
|---|---|---|
| `opencode` | `opencode web --port 4096 --hostname 0.0.0.0` | `0.0.0.0:4096` |
| `aionui` | `bun /aionui/dist-server/server.mjs` | `0.0.0.0:3000` |

设计要点：

- `dumb-init` 作 PID 1，负责正确转发信号。
- 任一进程异常退出时 supervisord 自动重启（`autorestart=true`）。
- 健康检查同时校验两个端口，任一失败则容器 unhealthy。
- 日志统一 stdout/stderr。
- AionUi `DATA_DIR=/data` 持久化 SQLite + 上传文件，由 NAS subPath 挂载。
- 默认 `ALLOW_REMOTE=true`，否则 AionUi 拒绝非 localhost 请求。

启停信号：

- `SIGTERM` → supervisord 转发给两个子进程，`stopwaitsecs=10` 后强杀。

## 6. 与 agent-master 的运行契约

### 6.1 Runtime 归属

按用户唯一划分，一用户一 Pod。

### 6.2 端口与代理路径

`agent-master` 维护两条反向代理：

| Master 路径 | 转发目标 | 协议 | 备注 |
|---|---|---|---|
| `/agent/*` | `<runtime-svc>:4096/*` | HTTP / SSE / WebSocket | OpenCode 既有路径，沿用 |
| `/webui/*` | `<runtime-svc>:3000/*` | HTTP / SSE / WebSocket | 本镜像新增；负责 AionUi 资产 + API |

- `/webui/*` 必须支持 WebSocket Upgrade 与 SSE，AionUi 实时事件依赖。
- 反代必须剥离 master 内部 Header（如 `Authorization`、`x-user-id`），不能透传给 AionUi 与 OpenCode。
- AionUi 默认期望挂在根路径 `/`；如要稳定挂在 `/webui/` 子路径，需要在 master 反代层配合做路径前缀剥离与 Cookie 路径改写，详见 `docs/integration-with-agent-master.md`。

### 6.3 完整挂载映射

| 源路径 (NAS) | 容器内路径 | 挂载方式 | 用途 |
|---|---|---|---|
| `{runtime.workdir}/{userId}/runtime` | `/app` | subPath | 用户项目工作目录，包含 `AGENTS.md` 与 `.opencode/` 项目级配置 |
| `{runtime.workdir}/{userId}/global` | `~` | subPath | 用户全局数据目录，自然匹配 OpenCode 默认查找路径（`global/.config/opencode` → `~/.config/opencode`，`global/.local/share/opencode` → `~/.local/share/opencode`，`global/.cache/opencode` → `~/.cache/opencode`） |
| `{runtime.workdir}/{userId}/global/.aionui-web` | `/data` | subPath | AionUi SQLite + 会话 / 上传持久化 |

> AionUi 数据集中放在 `global/.aionui-web/` 下，与 OpenCode 全局目录同级。Pod 销毁不丢数据，重建后 AionUi 会话与上传仍可读。

### 6.4 Service 与 NetworkPolicy

```yaml
spec:
  ports:
    - name: opencode
      port: 4096
      targetPort: 4096
    - name: aionui
      port: 3000
      targetPort: 3000
```

- Service 同时暴露 4096 + 3000。
- 必须配合 NetworkPolicy 限定仅 `agent-master` Pod 可访问；不允许集群内其它 Pod 直连。
- 不通过 Ingress 直接对公网暴露这两个端口。

### 6.5 动态能力安装与重启

参见 `agent-image` 同名章节，本镜像约定一致。AionUi 端不通过项目级 plugins 动态扩展，能力变更靠镜像版本升级。

### 6.6 挂载前置路径

Runtime 创建或重启前，`agent-master` 初始化流程必须确保以下路径存在：

```text
{runtime.workdir}/{userId}/
{runtime.workdir}/{userId}/runtime/
{runtime.workdir}/{userId}/runtime/AGENTS.md
{runtime.workdir}/{userId}/runtime/.opencode/
{runtime.workdir}/{userId}/global/
{runtime.workdir}/{userId}/global/.aionui-web/
```

`agent-image-webui` 镜像不负责创建 NAS 目录，不负责初始化用户工作区。

## 7. 仓库结构

```text
.
├── AGENTS.md                    # 镜像内默认项目规则示例（拷入 /app/AGENTS.md）
├── Dockerfile                   # 多阶段构建：AionUi 构建 → runtime
├── LICENSE                      # MIT
├── NOTICE                       # 含 AionUi Apache-2.0 与 OpenCode MIT 声明
├── README.md
├── .dockerignore
├── .gitignore
├── .opencode/
│   └── opencode.json            # 默认项目级 OpenCode 配置（拷入 /app/.opencode/）
├── docker/
│   ├── supervisord.conf         # 双进程编排
│   ├── entrypoint.sh            # 路径检查 + supervisord 启动
│   └── healthcheck.sh           # 同时校验 4096 与 3000
└── docs/
    └── integration-with-agent-master.md  # /webui/* 反代细节
```

## 8. 构建与本地验证

```bash
# 构建（默认跟随上游 main）
docker build -t agent-image-webui:local .

# 本地运行（仅本机，未挂 NAS，AionUi 数据放在临时目录）
docker run --rm \
  -p 4096:4096 \
  -p 3000:3000 \
  -v $(pwd)/.local-data:/data \
  agent-image-webui:local

# 验证
curl -fsS http://127.0.0.1:4096/        # OpenCode Web 首页
curl -fsS http://127.0.0.1:3000/        # AionUi WebUI 首页
docker exec -it $(docker ps -lq) supervisorctl status
```

## 9. 安全边界

仓库和镜像不保存：

- 接口密钥、Token、Cookie、账号密码或密钥。
- `.env` 文件、kubeconfig、证书、私钥。
- 真实用户工作区数据。
- 私有 plugins、skills、tools 或业务配置。
- 客户材料、内部地址或未公开指标。

真实模型供应商凭证、插件凭证和业务凭证应在运行时通过 Kubernetes Secret、受控环境变量或受控挂载文件注入。

## 10. 设计边界

`agent-image-webui` 负责：

- OpenCode + AionUi 双进程容器构建。
- 默认 `/app` 项目骨架。
- supervisord 启动与健康检查。
- 基础工具环境（bun、Node、Python、git、curl）。

`agent-image-webui` 不负责：

- Runtime 创建、查询、关闭。
- 用户鉴权或 `x-user-id` 注入。
- Redis 状态、租约和 TTL。
- Kubernetes 多集群调度。
- Deployment / Service / NetworkPolicy 创建。
- Agent API 与 WebUI 反向代理。
- NAS 用户目录初始化。
- AionUi 上游业务逻辑、登录鉴权、会话存储。

这些能力由 `agent-master` 与 AionUi 上游分别承接。
