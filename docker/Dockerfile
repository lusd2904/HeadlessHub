FROM node:20-alpine

RUN apk add --no-cache chromium nss freetype harfbuzz ca-certificates ttf-freefont tini \
    && mkdir -p /app/public /data/profiles
RUN apk add --no-cache font-noto-cjk || true

WORKDIR /app
COPY server.mjs /app/server.mjs
COPY public/ /app/public/

ENV NODE_ENV=production \
    PORT=18787 \
    CDP_PORT_START=19222 \
    CDP_PORT_END=19240 \
    DATA_DIR=/data \
    CHROME_PATH=/usr/bin/chromium-browser

EXPOSE 18787
ENTRYPOINT ["/sbin/tini", "--"]
CMD ["node", "/app/server.mjs"]
