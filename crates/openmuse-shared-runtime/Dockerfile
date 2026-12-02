FROM rust:1.86-bookworm AS build
WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY crates ./crates
RUN cargo build --locked --release -p openmuse-shared-runtime
FROM debian:bookworm-slim
COPY --from=build /src/target/release/openmuse-shared-runtime /usr/local/bin/openmuse-shared-runtime
RUN useradd -u 10001 -m openmuse && mkdir /data && chown openmuse /data
USER 10001
EXPOSE 8081
ENTRYPOINT ["/usr/local/bin/openmuse-shared-runtime"]
