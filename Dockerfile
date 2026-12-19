# The server on Linux with made-up chats, for directories that start a server to read its tools (Glama).
# The Telegram connection, the Keychain and the menu bar app are macOS only: real chats need the Mac app (see the README).
FROM swift:6.2-noble AS build
RUN apt-get update && apt-get install -y --no-install-recommends libsqlite3-dev zlib1g-dev && rm -rf /var/lib/apt/lists/*
WORKDIR /src
COPY Package.swift Package.resolved ./
RUN swift package resolve
COPY Sources Sources
COPY Tests Tests
RUN swift build -c release --product telegram-mcp --static-swift-stdlib \
    && cp "$(swift build -c release --show-bin-path)/telegram-mcp" /usr/local/bin/
RUN TELEGRAM_MCP_SUPPORT_DIR=/demo/support telegram-mcp demo

FROM ubuntu:24.04
# FoundationNetworking (linked by the MCP SDK) loads libcurl; TelegramStore reads SQLite.
RUN apt-get update && apt-get install -y --no-install-recommends libsqlite3-0 zlib1g libcurl4 libxml2 ca-certificates \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build /usr/local/bin/telegram-mcp /usr/local/bin/telegram-mcp
COPY --from=build /demo /demo
ENV TELEGRAM_MCP_SUPPORT_DIR=/demo/support
ENTRYPOINT ["telegram-mcp"]
