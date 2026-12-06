FROM debian:trixie-slim

ARG UID=1000
ARG GID=1000
ARG OPENCODE_VERSION
ARG BUN_VERSION

ENV DEBIAN_FRONTEND=noninteractive \
    BUN_INSTALL=/usr/local \
    BUN_RUNTIME_TRANSPILER_CACHE_PATH=0

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      bash \
      ca-certificates \
      curl \
      git \
      gh \
      less \
      libgcc-s1 \
      libstdc++6 \
      ncurses-term \
      openssh-client \
      passwd \
      ripgrep \
      unzip \
 && rm -rf /var/lib/apt/lists/* \
 && if getent group "${GID}" >/dev/null; then \
      grp="$(getent group "${GID}" | cut -d: -f1)"; \
    else \
      groupadd -g "${GID}" dev; grp=dev; \
    fi \
 && if getent passwd "${UID}" >/dev/null; then \
      usr="$(getent passwd "${UID}" | cut -d: -f1)"; \
    else \
      useradd -u "${UID}" -g "${grp}" -m -d /home/dev -s /bin/bash dev; usr=dev; \
    fi \
 && mkdir -p /workspace /home/dev/.config/opencode /home/dev/.local/share/opencode \
 && chown -R "${UID}:${GID}" /workspace /home/dev

# Bun
RUN echo "Bun ${BUN_VERSION}" \
 && curl -fsSL https://bun.sh/install | bash -s "bun-v${BUN_VERSION}" \
 && test -x /usr/local/bin/bun \
 && bun --version

# OpenCode V2 glibc binary
RUN echo "OpenCode ${OPENCODE_VERSION}" \
 && curl -fsSL "https://opencode.ai/update/api/latest/cli/opencode/opencode-linux-x64.tar.gz" -o /tmp/opencode.tgz \
 && mkdir -p /tmp/opencode-dl \
 && tar -xzf /tmp/opencode.tgz -C /tmp/opencode-dl \
 && install -m 0755 "$(find /tmp/opencode-dl -type f -name opencode | head -n 1)" /usr/local/bin/opencode \
 && rm -rf /tmp/opencode-dl /tmp/opencode.tgz \
 && opencode --version

USER dev
ENV HOME=/home/dev
WORKDIR /workspace
ENTRYPOINT ["opencode"]
