# Build context: repository root. Linux closure rebuilt; never copy macOS node_modules.
ARG NODE_IMAGE=node:22.22.2-bookworm
FROM ${NODE_IMAGE} AS closure
WORKDIR /opt/dsh
COPY app/openmuse_linux/headless/tools/install-native.mjs ./install-native.mjs
COPY third_party/dsh/package.json third_party/dsh/package-lock.json ./
COPY third_party/dsh/tarballs ./tarballs
COPY third_party/dsh/plugins ./plugins
RUN --mount=type=cache,target=/root/.npm npm ci --ignore-scripts --omit=dev --omit=optional --no-audit --no-fund && node install-native.mjs && node node_modules/@deepseek-ai/dsh-subprocess-local/scripts/ensure-spawn-helper.mjs && node -e "if(require('@deepseek-ai/dsh/package.json').version!=='0.2.0-rc.2')process.exit(1);require('node-pty');require('koffi')"
COPY --chmod=0644 third_party/dsh/plugins/openmuse-dsh-bridge/lib/index.js third_party/dsh/plugins/openmuse-dsh-bridge/lib/resource_files.js third_party/dsh/plugins/openmuse-dsh-bridge/lib/turn_inputs.mjs ./node_modules/openmuse-dsh-bridge/lib/
COPY scripts/install_turn_projection.mjs ./install_turn_projection.mjs
RUN node install_turn_projection.mjs /opt/dsh && rm install_turn_projection.mjs
COPY app/openmuse_linux/headless/tools/index-installation.mjs ./index-installation.mjs
RUN node index-installation.mjs && rm index-installation.mjs
FROM ${NODE_IMAGE}
RUN apt-get update && apt-get install -y --no-install-recommends ffmpeg poppler-utils unzip && apt-get clean
COPY --from=closure /opt/dsh /opt/dsh
COPY app/openmuse_linux/headless/tools/office/package*.json /opt/openmuse/tools/office/
RUN npm ci --prefix /opt/openmuse/tools/office --omit=dev --ignore-scripts --no-audit --no-fund
COPY app/openmuse_linux/headless/tools/office/publish.mjs /opt/openmuse/tools/office/
COPY third_party/dsh/plugins/openmuse-dsh-bridge/lib/turn_inputs.mjs /opt/openmuse/
COPY app/openmuse_linux/headless/agent.mjs app/openmuse_linux/headless/openmuse.mjs /opt/openmuse/
RUN chmod 0644 /opt/openmuse/*.mjs /opt/openmuse/tools/office/*.json /opt/openmuse/tools/office/publish.mjs && \
    printf '#!/bin/sh\nexec node /opt/openmuse/openmuse.mjs "$@"\n' > /usr/local/bin/openmuse && chmod 755 /usr/local/bin/openmuse && mkdir /workspace && chown node:node /workspace
ENV DSH_BIN=/opt/dsh/node_modules/@deepseek-ai/dsh/lib/bin.js AGENT_WORKSPACE=/workspace DSH_CONTEXT_WINDOW=32768
USER node
WORKDIR /workspace
RUN node --input-type=module -e "import { publish } from '/opt/openmuse/tools/office/publish.mjs'; import { journalEvents } from '/opt/dsh/node_modules/openmuse-dsh-bridge/lib/resource_files.js'; if (typeof publish !== 'function' || typeof journalEvents !== 'function') process.exit(1)"
EXPOSE 8080
ENTRYPOINT ["node","/opt/openmuse/agent.mjs"]
