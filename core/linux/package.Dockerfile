# A missing named build context should fail locally, not pull another image.
FROM scratch AS terminal-src
FROM scratch AS files-src

# The released file. Static, so one build runs on every supported Ubuntu.
FROM rust:1.99.1-slim-bookworm@sha256:f2c004e3d2d8b547e8cf7ffbc29205385f4e71d23e53e4e383065db5e9f822cd AS musl
RUN apt-get update && apt-get install -y --no-install-recommends musl-tools \
    && rm -rf /var/lib/apt/lists/* \
    && rustup target add x86_64-unknown-linux-musl
WORKDIR /work
COPY Cargo.toml Cargo.lock ./
COPY src/ ./src/
# A Windows checkout may have CRLF, which would change the embedded SQL.
RUN find Cargo.toml src -type f -exec sed -i 's/\r$//' {} +
# The test bench is not part of the package.
RUN sed -i '/^\[\[example\]\]/,/^$/d; /^\[\[bin\]\]$/{N;/rootrunner-mcp/{N;N;d}}' Cargo.toml
# Cargo reads the manifests of optional path dependencies even when unused.
COPY --from=terminal-src /Cargo.toml /terminal/Cargo.toml
COPY --from=terminal-src /src/ /terminal/src/
COPY --from=files-src /Cargo.toml /files/Cargo.toml
COPY --from=files-src /src/ /files/src/
ENV CARGO_PROFILE_RELEASE_OPT_LEVEL=s CARGO_PROFILE_RELEASE_LTO=fat \
    CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 CARGO_PROFILE_RELEASE_STRIP=symbols \
    CARGO_INCREMENTAL=0 SOURCE_DATE_EPOCH=0 \
    RUSTFLAGS="--remap-path-prefix=/work=. --remap-path-prefix=/usr/local/cargo=cargo"
RUN --mount=type=cache,target=/usr/local/cargo/registry \
    cargo build --release --locked -j 4 --target x86_64-unknown-linux-musl \
      --no-default-features --features server --bin rootrunner-agent \
    && cp target/x86_64-unknown-linux-musl/release/rootrunner-agent /rootrunner-agent

FROM scratch AS package
COPY --from=musl /rootrunner-agent /rootrunner-agent-x86_64-linux
