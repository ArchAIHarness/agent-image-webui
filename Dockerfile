FROM docker.1ms.run/library/node:22-slim AS aionui-builder

ARG AIONUI_REF=main
ENV TZ=Asia/Shanghai

RUN ln -snf /usr/share/zoneinfo/$TZ /etc/localtime \
    && echo $TZ > /etc/timezone

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        curl \
        git \
    && rm -rf /var/lib/apt/lists/*

RUN npm install -g bun

WORKDIR /src

# Always pull the latest upstream snapshot for the configured ref. The
# default `main` follows AionUi head; pin to a tag/commit via
# `--build-arg AIONUI_REF=<ref>` for reproducible builds.
RUN git clone --depth 1 --branch ${AIONUI_REF} https://github.com/iOfficeAI/AionUi.git . \
    && bun install --ignore-scripts \
    && bun run build:renderer:web \
    && node scripts/build-server.mjs

# ---- Runtime image ----
FROM oven/bun:latest

ENV TZ=Asia/Shanghai \
    NODE_ENV=production \
    OPENCODE_PORT=4096 \
    OPENCODE_HOSTNAME=0.0.0.0 \
    AIONUI_PORT=3000 \
    AIONUI_HOSTNAME=0.0.0.0 \
    AIONUI_DATA_DIR=/data \
    ALLOW_REMOTE=true

RUN ln -snf /usr/share/zoneinfo/$TZ /etc/localtime \
    && echo $TZ > /etc/timezone

# libicu-dev: required by AionUi officecli runtime auto-install
# nodejs/npm: required by OpenCode CLI
# python3 toolchain: required by OpenCode tooling
# supervisor + dumb-init: two-process orchestration with proper signal handling
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        curl \
        dumb-init \
        git \
        libicu-dev \
        nodejs \
        npm \
        python3 \
        python3-pip \
        python3-venv \
        supervisor \
    && rm -rf /var/lib/apt/lists/*

# OpenCode CLI
RUN npm install -g opencode-ai

# AionUi runtime artifacts (mirror upstream layout)
WORKDIR /aionui
COPY --from=aionui-builder /src/dist-server ./dist-server
COPY --from=aionui-builder /src/out/renderer ./out/renderer
COPY --from=aionui-builder /src/package.json /src/bun.lock ./
COPY --from=aionui-builder /src/patches ./patches
RUN bun install --production --ignore-scripts

# OpenCode default project skeleton
WORKDIR /app
RUN mkdir -p .opencode
COPY .opencode/opencode.json .opencode/
COPY AGENTS.md .

# Process orchestration
COPY docker/supervisord.conf /etc/supervisor/conf.d/runtime.conf
COPY docker/entrypoint.sh /usr/local/bin/entrypoint.sh
COPY docker/healthcheck.sh /usr/local/bin/healthcheck.sh
RUN chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/healthcheck.sh

# AionUi SQLite + data volume; agent-master mounts NAS subPath here.
VOLUME ["/data"]

# 4096: OpenCode Web (proxied by agent-master /agent/*)
# 3000:  AionUi WebUI (proxied by agent-master /webui/*)
EXPOSE 4096 3000

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
    CMD ["/usr/local/bin/healthcheck.sh"]

ENTRYPOINT ["dumb-init", "--", "/usr/local/bin/entrypoint.sh"]
CMD ["supervisord"]
