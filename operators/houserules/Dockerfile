# Test and build the WASM module in the registry (ACR Tasks): no Rust and no Docker on the operator host.
# The last stage holds the module and ORAS, so the push runs in the same task (see acr-task.yaml).
FROM rust:1.87-alpine AS build
RUN apk add --no-cache musl-dev git
RUN rustup target add wasm32-wasip2
ENV CARGO_REGISTRIES_AIO_WG_INDEX="sparse+https://pkgs.dev.azure.com/azure-iot-sdks/iot-operations/_packaging/preview/Cargo/index/"
WORKDIR /src
COPY . .
RUN cargo test --lib
RUN cargo build --release --target wasm32-wasip2 && ls -la target/wasm32-wasip2/release/*.wasm

FROM ghcr.io/oras-project/oras:v1.2.3
COPY --from=build /src/target/wasm32-wasip2/release/houserules.wasm /out/houserules.wasm
COPY graph-houserules.yaml /out/graph-houserules.yaml
WORKDIR /out
