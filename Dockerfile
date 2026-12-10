FROM mcr.microsoft.com/playwright:v1.58.2-noble

# Install jq and Linux Docker CLI + Compose plugin (client only, no nested daemon)
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl gnupg jq \
    && install -m 0755 -d /etc/apt/keyrings \
    && curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc \
    && chmod a+r /etc/apt/keyrings/docker.asc \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
       > /etc/apt/sources.list.d/docker.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends docker-ce-cli docker-compose-plugin \
    && rm -rf /var/lib/apt/lists/*

# Install pnpm (matching m365-copilot-proxy) and expose Playwright CLI/module reusing /ms-playwright
RUN npm install -g pnpm@10.32.1 \
    && PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 npm install -g playwright@1.58.2
ENV NODE_PATH=/usr/lib/node_modules:/usr/local/lib/node_modules

# Clone and build m365-copilot-proxy (bump PROXY_CACHE_BUST to pull latest upstream)
ARG PROXY_CACHE_BUST=1
WORKDIR /opt/proxy
RUN echo "proxy-cache-bust=${PROXY_CACHE_BUST}" >/dev/null \
    && git clone --depth 1 https://github.com/cramt/m365-copilot-proxy.git . \
    && pnpm install --frozen-lockfile \
    && pnpm build \
    && ln -sf /opt/proxy/packages/proxy/bin/m365-proxy.mjs /usr/local/bin/m365-proxy \
    && chmod +x /opt/proxy/packages/proxy/bin/m365-proxy.mjs

# Install pi CLI from the active @earendil-works/pi-coding-agent package (v1.9+)
# Placed after m365-copilot-proxy so updating pi alone only rebuilds this fast layer
ARG PI_VERSION=latest
ARG PI_CACHE_BUST=1
RUN echo "pi-cache-bust=${PI_CACHE_BUST}" >/dev/null \
    && npm install -g --ignore-scripts "@earendil-works/pi-coding-agent@${PI_VERSION}"

# Pre-configure pi for local m365-copilot-proxy (port 4141) and container/Docker guardrails
RUN mkdir -p /root/.pi/agent /root/.config/opencode-m365
COPY pi-config/models.json /root/.pi/agent/models.json
COPY pi-config/settings.json /root/.pi/agent/settings.json
COPY pi-config/AGENTS.md /root/.pi/agent/AGENTS.md

# Stamp config hash so run.sh can detect when repo files changed since the last build
ARG CONFIG_HASH=unknown
LABEL copilot-pi.config-hash="${CONFIG_HASH}"

WORKDIR /root
