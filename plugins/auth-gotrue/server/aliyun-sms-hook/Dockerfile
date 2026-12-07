FROM node:24.16.0-bookworm-slim
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts --no-audit --no-fund
COPY src ./src
COPY THIRD_PARTY_NOTICES.json ./
USER node
CMD ["node", "src/main.mjs"]
