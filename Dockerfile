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

# Install pnpm matching m365-copilot-proxy's packageManager field
RUN npm install -g pnpm@10.32.1

# Clone and build m365-copilot-proxy
WORKDIR /opt/proxy
RUN git clone --depth 1 https://github.com/cramt/m365-copilot-proxy.git . \
    && pnpm install --frozen-lockfile \
    && pnpm build \
    && ln -sf /opt/proxy/packages/proxy/bin/m365-proxy.mjs /usr/local/bin/m365-proxy \
    && chmod +x /opt/proxy/packages/proxy/bin/m365-proxy.mjs

# Install pi CLI and expose Playwright CLI/module reusing pre-installed /ms-playwright browsers
RUN npm install -g @mariozechner/pi-coding-agent \
    && PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 npm install -g playwright@1.58.2
ENV NODE_PATH=/usr/lib/node_modules:/usr/local/lib/node_modules

# Pre-configure pi for local m365-copilot-proxy (port 4141) and container/Docker guardrails
RUN mkdir -p /root/.pi/agent /root/.config/opencode-m365
COPY pi-config/models.json /root/.pi/agent/models.json
COPY pi-config/settings.json /root/.pi/agent/settings.json
COPY pi-config/AGENTS.md /root/.pi/agent/AGENTS.md

WORKDIR /root
