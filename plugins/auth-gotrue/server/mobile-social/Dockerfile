FROM node:24.16.0-bookworm-slim
WORKDIR /app
COPY package*.json ./
RUN npm ci --omit=dev --ignore-scripts --no-audit --no-fund
COPY gate.mjs origins.mjs server.mjs ./
USER node
# Set MOBILE_SOCIAL_MAIN_ORIGIN (PKCE, SMS, logout) and MOBILE_SOCIAL_NATIVE_ORIGIN
# (native grants) to the appropriate internal GoTrue origins at deployment.
CMD ["node","server.mjs"]
