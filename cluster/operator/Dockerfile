# Built on the machine that runs this, for the processor of the Pis
ARG GO_IMAGE=golang:1.27.5-alpine
FROM --platform=$BUILDPLATFORM ${GO_IMAGE} AS build
ARG TARGETOS TARGETARCH
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY api api
COPY cmd cmd
COPY internal internal
RUN CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH go build -trimpath -ldflags='-s -w' -o /operator ./cmd

# Has certificates for https, and no shell
FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /operator /operator
ENTRYPOINT ["/operator"]
