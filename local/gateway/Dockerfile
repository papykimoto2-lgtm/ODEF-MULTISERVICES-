FROM node:22-alpine
WORKDIR /srv
COPY package.json ./
RUN npm install --omit=dev --no-audit --no-fund
COPY gateway.mjs ./
USER node
CMD ["node", "gateway.mjs"]
