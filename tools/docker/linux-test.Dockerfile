FROM ubuntu:24.04
RUN apt-get update \
    && apt-get install -y --no-install-recommends bash git python3 jq ca-certificates procps zstd \
    && rm -rf /var/lib/apt/lists/*
