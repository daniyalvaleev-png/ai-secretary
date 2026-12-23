# Bootstrap from a cached SDK image and compile with the patched toolchain.
FROM golang:1.27.4-bookworm AS build
ENV GOTOOLCHAIN=go1.27.5
ARG MODULE
WORKDIR /src
COPY ${MODULE}/go.mod ${MODULE}/go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod go mod download
COPY ${MODULE}/*.go ./
COPY ops/probe.go /ops/probe.go
RUN --mount=type=cache,target=/go/pkg/mod --mount=type=cache,target=/root/.cache/go-build \
    CGO_ENABLED=0 go build -trimpath -o /service . && \
    CGO_ENABLED=0 go build -trimpath -o /probe /ops/probe.go && mkdir -m 0700 /data

FROM scratch
COPY --from=build /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=build /service /service
COPY --from=build /probe /probe
COPY --from=build --chown=10001:10001 /data /data
WORKDIR /data
USER 10001:10001
ENTRYPOINT ["/service"]
