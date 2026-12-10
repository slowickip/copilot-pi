FROM node:24-slim

# Minimal build & runtime deps for m365-copilot-proxy (no browsers or Docker CLI needed)
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl git \
    && rm -rf /var/lib/apt/lists/*

# Install pnpm matching m365-copilot-proxy's packageManager field
RUN npm install -g pnpm@10.32.1

# Clone and build m365-copilot-proxy without downloading Playwright browsers
ENV PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1
ARG PROXY_CACHE_BUST=1
WORKDIR /opt/proxy
RUN echo "proxy-cache-bust=${PROXY_CACHE_BUST}" >/dev/null \
    && git clone --depth 1 https://github.com/cramt/m365-copilot-proxy.git . \
    && pnpm install --frozen-lockfile \
    && pnpm build \
    && ln -sf /opt/proxy/packages/proxy/bin/m365-proxy.mjs /usr/local/bin/m365-proxy \
    && chmod +x /opt/proxy/packages/proxy/bin/m365-proxy.mjs

# Install @earendil-works/pi-coding-agent into /opt/pi (extracted to macOS host by run.sh)
# Placed after m365-copilot-proxy so updating pi alone only rebuilds this fast layer
ARG PI_VERSION=latest
ARG PI_CACHE_BUST=1
RUN echo "pi-cache-bust=${PI_CACHE_BUST}" >/dev/null \
    && mkdir -p /opt/pi \
    && npm install --prefix /opt/pi --ignore-scripts "@earendil-works/pi-coding-agent@${PI_VERSION}"

RUN mkdir -p /root/.config/opencode-m365

# Stamp config hash so run.sh/setup.sh can detect when repo files changed since last build
ARG CONFIG_HASH=unknown
LABEL copilot-pi.config-hash="${CONFIG_HASH}"

EXPOSE 4141
WORKDIR /opt/proxy
CMD ["m365-proxy", "4141"]
