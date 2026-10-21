# Blinder dashboard — Next.js standalone server on port 3000.
# Used by the `dashboard` service in ../docker-compose.yml.

FROM node:22-alpine AS deps
WORKDIR /app
# .npmrc points npm at registry.yarnpkg.com (registry.npmjs.org is blocked on the team network).
COPY package.json package-lock.json .npmrc ./
RUN npm ci --no-audit --no-fund

FROM node:22-alpine AS build
WORKDIR /app
ENV NEXT_TELEMETRY_DISABLED=1
COPY --from=deps /app/node_modules ./node_modules
COPY . .
# Optional build-time API address. Usually left empty: the browser then talks to
# <same host>:8000, or to BLINDER_API_URL / NEXT_PUBLIC_API_URL given at run time.
ARG NEXT_PUBLIC_API_URL=""
ENV NEXT_PUBLIC_API_URL=${NEXT_PUBLIC_API_URL}
RUN npm run build

FROM node:22-alpine AS run
WORKDIR /app
ENV NODE_ENV=production \
    NEXT_TELEMETRY_DISABLED=1 \
    PORT=3000 \
    HOSTNAME=0.0.0.0
RUN addgroup -S blinder && adduser -S blinder -G blinder
COPY --from=build --chown=blinder:blinder /app/.next/standalone ./
COPY --from=build --chown=blinder:blinder /app/.next/static ./.next/static
COPY --from=build --chown=blinder:blinder /app/public ./public
USER blinder
EXPOSE 3000
HEALTHCHECK --interval=10s --timeout=3s --retries=6 \
  CMD wget -qO- http://127.0.0.1:3000/login > /dev/null || exit 1
CMD ["node", "server.js"]
