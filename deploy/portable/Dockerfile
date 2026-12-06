# Build from the repository root. OpenShell itself is pinned by digest in Compose.
FROM rust:1-trixie@sha256:e84068000361bf3d4a5ba2b7647f62893528b1eb9f847d7a23b493f5ce8ea254 AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY crates crates
RUN cargo build --release --locked -p harness-server -p harness-code-mode -p sandboxd

FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS openshell-cli
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl \
 && curl -fsSL --proto '=https' -o /tmp/cli.tgz https://github.com/ai-openshell/openshell/releases/download/v0.1.11/openshell-x86_64-unknown-linux-musl.tar.gz \
 && echo '2e967c253b3dcd1a2e8a46d1fba87204e47959c3afa4bea5bd53d48e57481c00  /tmp/cli.tgz' | sha256sum -c - \
 && mkdir /cli && tar -xzf /tmp/cli.tgz -C /cli

FROM rust:1-trixie@sha256:e84068000361bf3d4a5ba2b7647f62893528b1eb9f847d7a23b493f5ce8ea254 AS speech
RUN apt-get update && apt-get install -y --no-install-recommends cmake \
 && git clone --depth 1 --branch v1.9.6 https://github.com/ggml-org/whisper.cpp /tmp/whisper \
 && test "$(git -C /tmp/whisper rev-parse HEAD)" = 96ec4d9823e9d0211944172da35f9f29134af990 \
 && cmake -S /tmp/whisper -B /tmp/whisper-build -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DWHISPER_BUILD_TESTS=OFF -DGGML_NATIVE=OFF \
 && cmake --build /tmp/whisper-build -j 2 --target whisper-cli \
 && mkdir /speech && cp /tmp/whisper-build/bin/whisper-cli /speech/ \
 && curl -fsSL --proto '=https' -o /speech/ggml-base.bin https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin \
 && echo '60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe  /speech/ggml-base.bin' | sha256sum -c -

FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS api
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates openssh-client \
 && rm -rf /var/lib/apt/lists/* \
 && useradd --uid 1000 --home /data --create-home burrow
COPY --from=build /src/target/release/harness /usr/local/bin/harness
COPY --from=build /src/target/release/harness-code-mode-worker /usr/local/bin/harness-code-mode-worker
COPY --from=openshell-cli /cli/openshell /usr/local/bin/openshell
COPY web /app/web
USER 1000:1000
WORKDIR /data
ENV HOME=/data HARNESS_BIND=0.0.0.0:3100 HARNESS_WEB_DIR=/app/web
HEALTHCHECK --interval=30s --timeout=3s CMD ["/bin/bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/3100 && printf 'GET /healthz HTTP/1.0\\r\\n\\r\\n' >&3 && grep -q ok <&3"]
ENTRYPOINT ["/usr/local/bin/harness"]
CMD ["serve"]

FROM rust:1-trixie@sha256:e84068000361bf3d4a5ba2b7647f62893528b1eb9f847d7a23b493f5ce8ea254 AS workspace
RUN curl -fsSL --proto '=https' -o /tmp/node.tar.xz https://nodejs.org/dist/v24.22.3/node-v24.22.3-linux-x64.tar.xz \
 && echo '4f2b175a6d53a5c617a80dba2676238a0688cef28c6da4eba35c7d844e66fcfb  /tmp/node.tar.xz' | sha256sum -c - \
 && tar -xJf /tmp/node.tar.xz -C /usr/local --strip-components=1 && rm /tmp/node.tar.xz \
 && apt-get update && apt-get install -y --no-install-recommends ca-certificates curl gnupg git gh tmux ripgrep \
    python3 python3-venv ffmpeg tesseract-ocr tesseract-ocr-eng tesseract-ocr-ara chromium \
 && curl -fsSL --proto '=https' https://www.postgresql.org/media/keys/ACCC4CF8.asc -o /tmp/pg.asc \
 && gpg --show-keys --with-colons /tmp/pg.asc | grep -q ':B97B0AFCAA1A47F044F244A07FCC7D46ACCC4CF8:' \
 && gpg --dearmor -o /usr/share/keyrings/postgresql.gpg /tmp/pg.asc \
 && echo 'deb [signed-by=/usr/share/keyrings/postgresql.gpg] https://apt.postgresql.org/pub/repos/apt trixie-pgdg main' > /etc/apt/sources.list.d/pgdg.list \
 && apt-get update && apt-get install -y --no-install-recommends postgresql-18 \
 && npm install -g @openai/codex@0.174.0 @anthropic-ai/claude-code@2.1.337 @google/gemini-cli@0.72.0 \
 && python3 -m venv /opt/burrow-python \
 && /opt/burrow-python/bin/pip install --no-cache-dir kimi-cli==1.52.0 yt-dlp==2026.11.23 \
 && ln -s /opt/burrow-python/bin/kimi /usr/local/bin/kimi \
 && ln -s /opt/burrow-python/bin/yt-dlp /usr/local/bin/yt-dlp \
 && useradd --uid 1000 --home /home/agent --no-create-home --shell /bin/bash agent \
 && mkdir /sandbox && chown 1000:1000 /sandbox \
 && ln -s /sandbox/home /home/agent && ln -s /sandbox/workspace /workspace \
 && rm -rf /var/lib/apt/lists/* /tmp/pg.asc
COPY --from=build /src/target/release/sandboxd /usr/local/bin/sandboxd
COPY --from=speech /speech/whisper-cli /usr/local/bin/whisper-cli
COPY --from=speech /speech/ggml-base.bin /opt/burrow/whisper/ggml-base.bin
RUN npm install --prefix /opt/harness-browser playwright@1.64.1
COPY deploy/portable/workspace.sh /usr/local/bin/burrow-workspace
COPY deploy/portable/sandboxd.toml /etc/sandboxd/config.toml
RUN chmod 755 /usr/local/bin/burrow-workspace
ENV HOME=/home/agent CARGO_HOME=/home/agent/.cargo RUSTUP_HOME=/home/agent/.rustup
USER 1000:1000
WORKDIR /sandbox
CMD ["/usr/local/bin/burrow-workspace"]
