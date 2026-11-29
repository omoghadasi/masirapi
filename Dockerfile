FROM oven/bun:1.4.4@sha256:1d22548f177f4ff38e0c15baa3c2c46c6c2060ba2d1bc573bb4720b407548f1d AS builder

WORKDIR /build/web
# The Liara npm mirror (Iran) is first so builds on Iranian networks download fast.
ENV BUN_CONFIG_REGISTRY=https://mirror-npm.pkg.shecan.ir/
COPY web/package.json web/bun.lock ./
RUN bun install --frozen-lockfile
COPY ./web ./
COPY ./VERSION /build/VERSION
RUN DISABLE_ESLINT_PLUGIN='true' VITE_REACT_APP_VERSION=$(cat /build/VERSION) bun run build

FROM golang:1.26.10-alpine@sha256:9ce231b28998b32e116927c61aa5c406183061d4f3f2d61b292c88e7f6bdf7ca AS builder2
# ponytail: proxy.golang.org gives 403 from Docker VM (GFW SNI filter); goproxy.cn works.
# The Liara mirror (Iran) is first so builds on Iranian networks download fast;
# the other proxies remain as fallbacks.
ENV GOPROXY=https://mirror-go.pkg.shecan.ir,https://mirror.kargadan.ir/repository/go-group/,direct
# goproxy.cn drops long HTTP/2 streams (GOAWAY) mid-download; HTTP/1.1 survives.
ENV GODEBUG=http2client=0
ENV GO111MODULE=on CGO_ENABLED=0 GOWORK=off

ARG TARGETOS
ARG TARGETARCH
ENV GOOS=${TARGETOS:-linux} GOARCH=${TARGETARCH:-amd64}
ENV GOEXPERIMENT=greenteagc

WORKDIR /build

ADD go.mod go.sum ./
# relaykit, tokenkit and pluginkit are local submodules referenced via replace;
# their go.mod files must be present for go mod download to resolve the main
# module graph.
ADD relaykit/go.mod ./relaykit/go.mod
ADD tokenkit/go.mod ./tokenkit/go.mod
ADD pluginkit/go.mod ./pluginkit/go.mod
RUN go mod download

COPY . .
COPY --from=builder /build/web/dist ./web/dist
# cmd/netarz-rates and cmd/wallex-rates are the FX rate sync helpers: one binary
# each, same image, run by their docker-compose services - not by the API process.
RUN go build -pgo="$(go list -m -f '{{.Dir}}' github.com/MoeForge/moejs)/default.pgo" -ldflags "-s -w -X 'github.com/QuantumNous/new-api/common.Version=$(cat VERSION)'" -o new-api \
 && go build -trimpath -ldflags "-s -w" -o netarz-rates ./cmd/netarz-rates \
 && go build -trimpath -ldflags "-s -w" -o wallex-rates ./cmd/wallex-rates

FROM debian:bookworm-slim@sha256:f06537653ac770703bc45b4b113475bd402f451e85223f0f2837acbf89ab020a

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates tzdata libasan8 wget \
    && rm -rf /var/lib/apt/lists/* \
    && update-ca-certificates

COPY --from=builder2 /build/new-api /
COPY --from=builder2 /build/netarz-rates /
COPY --from=builder2 /build/wallex-rates /
COPY LICENSE NOTICE THIRD-PARTY-LICENSES.md /licenses/
EXPOSE 3000
WORKDIR /data
ENTRYPOINT ["/new-api"]
