# syntax=docker/dockerfile:1
FROM --platform=$BUILDPLATFORM golang:1.24-alpine AS build
ARG TARGETOS=linux
ARG TARGETARCH=amd64
ARG VERSION=dev
WORKDIR /src
COPY go.mod ./
COPY *.go ./
COPY web ./web
RUN CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH \
    go build -trimpath -ldflags "-s -w -X main.version=${VERSION}" -o /out/nusakas .

FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /out/nusakas /nusakas
EXPOSE 8080
USER nonroot:nonroot
ENTRYPOINT ["/nusakas"]
