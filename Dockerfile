ARG BASE_IMAGE=cachyos/cachyos-v3:latest
FROM ${BASE_IMAGE}

ARG USERNAME=dev
ARG USER_UID=1000
ARG USER_GID=1000

ENV LANG=en_US.UTF-8 \
    LC_ALL=en_US.UTF-8 \
    TERM=xterm-256color

# Update base system and install Rust, Python, and general development tooling
RUN pacman -Syu --noconfirm --needed \
        base-devel \
        git \
        github-cli \
        jujutsu \
        curl \
        wget \
        ca-certificates \
        openssh \
        pkgconf \
        openssl \
        sqlite \
        clang \
        lld \
        mold \
        cmake \
        ninja \
        ripgrep \
        fd \
        jq \
        just \
        tmux \
        neovim \
        less \
        unzip \
        which \
        procps-ng \
        iproute2 \
        bash-completion \
        bubblewrap \
        sudo \
        rustup \
        sccache \
        cargo-nextest \
        python \
        python-pip \
        python-pytest \
        uv \
        ruff \
        nodejs \
        npm \
        pnpm \
        chromium \
        mesa \
        ttf-liberation \
        libwebp \
        oxipng \
        woff2 \
        pipewire \
        libei \
        nasm \
        gtk4 \
        libadwaita \
        sdl3 \
        opus \
        wayland \
        libxkbcommon \
        libglvnd \
    && sed -i 's/^#en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen \
    && locale-gen \
    && rm -rf /var/cache/pacman/pkg/*

# Pinned bun (baseline x64 build stays portable to older CPUs when vendored)
RUN curl -fsSL -o /tmp/bun.zip \
      "https://github.com/oven-sh/bun/releases/download/bun-v1.5.0/bun-linux-x64-baseline.zip" \
    && echo "95e57eecbe15d4570b0353bad0e9eee33656c8a4e533aee867781adbe2da701d  /tmp/bun.zip" | sha256sum -c - \
    && unzip -qjo /tmp/bun.zip '*/bun' -d /usr/local/bin \
    && chmod 0755 /usr/local/bin/bun \
    && rm -f /tmp/bun.zip \
    && /usr/local/bin/bun --version

# Create non-root developer user matching host UID/GID for clean bind-mount permissions
RUN if ! getent group "${USER_GID}" >/dev/null; then \
        groupadd --gid "${USER_GID}" "${USERNAME}"; \
    else \
        EXISTING_GROUP="$(getent group "${USER_GID}" | cut -d: -f1)"; \
        if [ "${EXISTING_GROUP}" != "${USERNAME}" ]; then \
            groupmod -n "${USERNAME}" "${EXISTING_GROUP}"; \
        fi; \
    fi \
    && if ! getent passwd "${USER_UID}" >/dev/null; then \
        useradd --uid "${USER_UID}" --gid "${USER_GID}" -m -s /bin/bash "${USERNAME}"; \
    else \
        EXISTING_USER="$(getent passwd "${USER_UID}" | cut -d: -f1)"; \
        if [ "${EXISTING_USER}" != "${USERNAME}" ]; then \
            usermod -l "${USERNAME}" -d "/home/${USERNAME}" -m "${EXISTING_USER}"; \
        fi; \
    fi \
    && echo "${USERNAME} ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/${USERNAME}" \
    && chmod 0440 "/etc/sudoers.d/${USERNAME}"

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod 0755 /usr/local/bin/entrypoint.sh

COPY container-AGENTS.md /usr/local/share/agy/container-AGENTS.md
RUN chmod 0644 /usr/local/share/agy/container-AGENTS.md

USER ${USERNAME}
WORKDIR /home/${USERNAME}

ENV HOME=/home/${USERNAME} \
    CARGO_HOME=/home/${USERNAME}/.cargo \
    RUSTUP_HOME=/home/${USERNAME}/.rustup \
    GIT_CONFIG_GLOBAL=/home/${USERNAME}/.config/git/config \
    UV_LINK_MODE=copy \
    NPM_CONFIG_CACHE=/home/${USERNAME}/.cache/npm \
    PNPM_STORE_DIR=/home/${USERNAME}/.cache/pnpm/store \
    BUN_INSTALL_CACHE_DIR=/home/${USERNAME}/.cache/bun \
    CHROME_BIN=/usr/bin/chromium \
    PUPPETEER_EXECUTABLE_PATH=/usr/bin/chromium \
    PUPPETEER_SKIP_CHROMIUM_DOWNLOAD=true \
    PATH="/home/${USERNAME}/.local/bin:/home/${USERNAME}/.cargo/bin:${PATH}"

# Pre-create mount-point directories with proper user ownership so Docker named
# volumes inherit non-root ownership on first initialization
RUN mkdir -p \
        "${HOME}/.local/bin" \
        "${HOME}/.gemini" \
        "${HOME}/.config/git" \
        "${HOME}/.config/gh" \
        "${HOME}/.config/jj" \
        "${HOME}/.cargo/registry" \
        "${HOME}/.cargo/git" \
        "${HOME}/.cache" \
        "${HOME}/src"

# Configure Rust stable toolchain and common components (plus pinned 1.96.0)
ARG TOOLCHAIN_CACHE_BUST=1
RUN rustup default stable \
    && rustup component add clippy rustfmt rust-analyzer rust-src \
    && rustup toolchain install 1.96.0 --component clippy,rustfmt

# Use clang + mold for fast Linux linking (override per-project if needed)
RUN printf '%s\n' \
        '[target.x86_64-unknown-linux-gnu]' \
        'linker = "clang"' \
        'rustflags = ["-C", "link-arg=-fuse-ld=mold"]' \
        > "${CARGO_HOME}/config.toml"

# Install Google Antigravity CLI (agy) outside ~/.gemini so image rebuilds always
# pick up the new binary without being shadowed by the persisted ~/.gemini volume
ARG AGY_CACHE_BUST=1
RUN curl -fsSL https://antigravity.google/cli/install.sh | bash \
    && AGY_BIN="$(command -v agy || find "${HOME}/.local/bin" "${HOME}/.gemini" -maxdepth 4 -name agy -type f 2>/dev/null | head -n 1)" \
    && test -n "${AGY_BIN}" \
    && if [ "${AGY_BIN}" != "${HOME}/.local/bin/agy" ]; then \
        cp "${AGY_BIN}" "${HOME}/.local/bin/agy"; \
        chmod +x "${HOME}/.local/bin/agy"; \
    fi \
    && "${HOME}/.local/bin/agy" --version

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["serve"]
