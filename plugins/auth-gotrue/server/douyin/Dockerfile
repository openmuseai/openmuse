FROM golang:1.26.4-alpine AS build
RUN apk add --no-cache git
WORKDIR /src
# This is the revision extracted from the existing domestic GoTrue executable.
RUN git init . && git remote add origin https://github.com/AppFlowy-IO/auth.git && \
    git fetch --depth 1 origin 7654132c809c420c7a5cf67d7fc337a0c6bc6747 && \
    git checkout -b openmuse-douyin FETCH_HEAD
COPY gotrue-native.patch /tmp/gotrue-native.patch
RUN git apply --check /tmp/gotrue-native.patch && git apply /tmp/gotrue-native.patch
RUN go test ./internal/api/provider -run '^TestDouyinCodeExchange$' -count=1
RUN CGO_ENABLED=0 go build -trimpath -o /auth .

FROM alpine:3.20
RUN apk add --no-cache ca-certificates curl && adduser -D -u 1000 supabase
WORKDIR /
COPY --from=build /auth /auth
COPY --from=build /src/migrations /migrations
USER 1000:1000
EXPOSE 9999
ENTRYPOINT ["/auth"]
