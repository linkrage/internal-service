# syntax=docker/dockerfile:1

FROM rust:1.89-slim-trixie AS builder
WORKDIR /app
ARG PROFILE=release

# Copy manifests and source (simple, reliable build without dummy steps)
COPY Cargo.toml Cargo.lock ./
COPY src ./src

# Build the application (debug or release based on PROFILE)
RUN cargo build --profile ${PROFILE} \
 && if [ "${PROFILE}" = "release" ]; then strip target/${PROFILE}/internal-service || true; fi

FROM debian:trixie-slim AS runtime
ARG OUT_DIR=release
ENV RUST_LOG=info
RUN useradd -u 1000 -m appuser
WORKDIR /app
COPY --from=builder /app/target/${OUT_DIR}/internal-service /app/internal-service
USER 1000:1000
EXPOSE 8080
ENTRYPOINT ["/app/internal-service"]
