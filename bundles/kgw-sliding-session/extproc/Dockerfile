FROM golang:1.26-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY main.go ./
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /extproc .
FROM scratch
COPY --from=build /extproc /extproc
USER 65532
ENTRYPOINT ["/extproc"]
