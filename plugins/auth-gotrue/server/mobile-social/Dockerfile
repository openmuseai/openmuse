FROM node:24.16.0-bookworm-slim
WORKDIR /app
COPY package*.json ./
RUN npm ci --omit=dev --ignore-scripts --no-audit --no-fund
COPY gate.mjs server.mjs ./
USER node
CMD ["node","server.mjs"]
