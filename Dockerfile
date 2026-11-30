FROM mcr.microsoft.com/playwright:v1.58.2-noble

# Install pnpm matching m365-copilot-proxy's packageManager field
RUN npm install -g pnpm@10.32.1

# Clone and build m365-copilot-proxy
WORKDIR /opt/proxy
RUN git clone --depth 1 https://github.com/cramt/m365-copilot-proxy.git . \
    && pnpm install --frozen-lockfile \
    && pnpm build \
    && ln -sf /opt/proxy/packages/proxy/bin/m365-proxy.mjs /usr/local/bin/m365-proxy \
    && chmod +x /opt/proxy/packages/proxy/bin/m365-proxy.mjs

# Install pi CLI inside the same container
RUN npm install -g @mariozechner/pi-coding-agent

# Pre-configure pi to talk to the local m365-copilot-proxy (default port 4141)
RUN mkdir -p /root/.pi/agent /root/.config/opencode-m365
COPY pi-config/models.json /root/.pi/agent/models.json
COPY pi-config/settings.json /root/.pi/agent/settings.json

WORKDIR /workspace
