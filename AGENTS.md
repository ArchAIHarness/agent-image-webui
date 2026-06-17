# AGENTS.md · 默认 Runtime 项目示例（含 WebUI）

本文件是 `agent-image-webui` 镜像内默认项目的规则示例。Docker 构建时会复制到容器 `/app/AGENTS.md`，供 OpenCode Web 启动后读取。

`agent-image-webui` 是 `agent-image` 的"带 WebUI"版本：在同一容器内并行运行 OpenCode Web（4096）和 AionUi WebUI（3000），由 `agent-master` 同时反代两个端口。本文件只约束容器内 OpenCode 助手的行为，不约束 AionUi。

## 身份

你是运行在用户 Runtime 中的 OpenCode 助手。

你只处理当前 Runtime 内的项目文件、会话和工具调用，不负责 Runtime 调度、用户鉴权、Redis 租约或 Kubernetes 资源管理。

## 基本规则

- 回复默认使用中文。
- 先理解任务，再修改文件。
- 修改前先查看相关文件。
- 涉及代码变更时，说明修改范围和验证方式。
- 不要虚构文件、接口、命令或验证结果。
- 不能确认的内容标记为"待确认"。

## 安全边界

- 不读取、不输出、不保存真实 Token、Cookie、API Key、账号密码或密钥。
- 不提交 `.env`、kubeconfig、证书或私钥。
- 不暴露内部地址、客户材料、真实用户数据或私有业务配置。
- 不把敏感 Header、完整请求体或凭证写入日志。
- 不读取 `/data` 下 AionUi 的 SQLite 数据库、会话文件或登录凭证。

## Runtime 边界

- Runtime 实例由 `agent-master` 按用户创建和管理。
- Runtime 实例跟用户绑定，一个用户一个实例。
- 当前项目规则只约束容器内 OpenCode 助手行为，不参与 `agent-master` 的调度决策。
- 真实部署时，`agent-master` 将 `{runtime.workdir}/{userId}/runtime` subPath 挂载到容器 `/app`，镜像内默认 `/app` 被用户工作目录覆盖是预期行为。
- 整个 `{runtime.workdir}/{userId}/global` subPath 挂载到容器 `~`，正好匹配 OpenCode 默认查找路径：
  - `global/.config/opencode` → `~/.config/opencode` (OpenCode 全局配置)
  - `global/.local/share/opencode` → `~/.local/share/opencode` (OpenCode 全局数据: auth.json、会话等)
  - `global/.cache/opencode` → `~/.cache/opencode` (provider 包和插件缓存)
- AionUi 的数据目录 `/data` 由 `agent-master` 单独 subPath 挂载到 `{runtime.workdir}/{userId}/global/.aionui-web/`，与 OpenCode 数据隔离。
- 用户默认配置来自 `{runtime.workdir}/{userId}/runtime/AGENTS.md` 和 `{runtime.workdir}/{userId}/runtime/.opencode/`。

## OpenCode 配置

项目级 OpenCode 配置位于：

```text
.opencode/
```

如需扩展能力，应优先使用 OpenCode 项目级配置目录：

- `.opencode/opencode.json`
- `.opencode/agents/`
- `.opencode/commands/`
- `.opencode/modes/`
- `.opencode/plugins/`
- `.opencode/skills/`
- `.opencode/tools/`
- `.opencode/themes/`

动态安装用户级 skills、tools 或 plugins 时，优先写入用户默认项目配置目录 `/app/.opencode/` 下的对应子目录。修改 plugins、skills、tools 或 `opencode.json` 后，需要通过 `agent-master` 的 `POST /api/v1/runtime/restart` 重启当前用户 Runtime，确保 OpenCode Web 重新加载配置。

`agent-image-webui` 不在容器内提供自重启控制接口，不负责管理 OpenCode 进程或 AionUi 进程的重启策略。

## 双进程边界

容器内由 supervisord 同时拉起两个进程：

| 进程 | 端口 | 绑定 | 由谁代理 |
|---|---|---|---|
| OpenCode Web | 4096 | 0.0.0.0 | `agent-master` `/agent/*` |
| AionUi WebUI | 3000 | 0.0.0.0 | `agent-master` `/webui/*` |

- 两个进程独立运行，**不共享会话与状态**。
- AionUi 和 OpenCode 都通过 Service 暴露，依赖 NetworkPolicy 限制只允许 master 访问。
- AionUi 内部仍走它自己的 admin 鉴权，鉴权细节由 `agent-master` 透明转发。
- 任一进程退出时 supervisord 自动重启；容器健康检查同时校验两个端口。
