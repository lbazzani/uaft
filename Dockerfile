# Dockerfile per UAFT (uaft.it)
#
# Nato sul server sparktech_st (3/2/2026, mai committato fino al trasloco nel
# cluster), sistemato per il cluster SparkTech l'8/10/2026:
#
# - node:24-bookworm-slim invece di alpine (era node:20, fuori supporto da
#   aprile 2026: niente più patch di sicurezza; passato a 24 LTS il 9/10/2026).
#   Il package-lock si rigenera su Linux glibc (`docker run …
#   node:24-bookworm-slim npm install --package-lock-only`): un lock fatto
#   sul Mac non registra le dipendenze opzionali Linux e `npm ci` nel
#   container fallisce (trappola pagata
#   l'8/9/2026 con QuickSmart). Con alpine servirebbero in più le varianti musl
#   (@next/swc-linux-x64-musl, sharp, lightningcss), che un lock fatto su glibc
#   non garantisce. Stessa base di sparktech-web nella piattaforma.
# - niente Prisma e niente openssl (serviva solo a `prisma generate`) dal
#   9/10/2026: posta, login, pannello admin e database sono usciti dal codice.
# - `npm ci` completo nel primo stadio (prima era `--only=production`): la
#   build ha bisogno di typescript e dei @types, che sono devDependencies.
#   L'immagine finale non ne risente: copia solo l'output `standalone`.
# - utente 10001 numerico: i namespace applicano Pod Security `restricted` e
#   i Deployment della piattaforma girano con runAsUser 10001; con l'utente
#   1001 di prima i file sarebbero stati di un altro utente.
# - stadio finale su ubuntu:24.04 dal 17/12/2026, con il solo binario di node
#   preso dall'immagine node:24-bookworm-slim (come le radio della piattaforma).
#   Su bookworm Trivy trovava 1 Critical (zlib1g, CVE-2026-85091) e 9 High che
#   Debian 12 non corregge (dpkg, gzip, libacl1, libsystemd0/libudev1, ncurses,
#   perl-base); trixie era peggio (48 High senza correzione: util-linux, sqlite,
#   login…, provato quella sera). Ubuntu 24.04 è glibc come prima, quindi i
#   binari nativi del lock (@next/swc, sharp: varianti linux-x64-gnu) restano
#   quelli; e Canonical corregge. Gli stadi di build restano su bookworm.

# Stadio 1: dipendenze
FROM node:24-bookworm-slim AS deps
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates \
 && rm -rf /var/lib/apt/lists/*
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund

# Stadio 2: build
FROM node:24-bookworm-slim AS builder
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates \
 && rm -rf /var/lib/apt/lists/*
COPY --from=deps /app/node_modules ./node_modules
# Il contesto arriva filtrato da .dockerignore: niente .env*, certificati,
# chiavi, .git. Next copierebbe un .env nell'output standalone, cioè
# nell'immagine finale.
COPY . .

ENV NEXT_TELEMETRY_DISABLED=1
ENV NODE_ENV=production

RUN npm run build

# Stadio 3: immagine finale
FROM ubuntu:24.04 AS runner
WORKDIR /app

# upgrade: la base può restare indietro di qualche patch (glibc, util-linux, pam, zstd)
RUN apt-get update && apt-get upgrade -y && apt-get install -y --no-install-recommends ca-certificates \
 && rm -rf /var/lib/apt/lists/*

# Solo node, non npm/npx/corepack: a runtime non servono (node server.js), e con
# loro restavano le librerie dell'npm globale (tar, brace-expansion, picomatch, ...)
# che Trivy segnala. libstdc++6 e libgcc-s1, che node vuole, sono già nella base.
COPY --from=builder /usr/local/bin/node /usr/local/bin/node
RUN node --version

ENV NODE_ENV=production
ENV NEXT_TELEMETRY_DISABLED=1
ENV PORT=3000
# Nel cluster il runtime imposta HOSTNAME al nome del pod e questa riga NON
# basta: server.js di Next ascolterebbe solo sull'IP del pod. Il Deployment
# deve rimetterlo a 0.0.0.0 nel proprio env (come per QuickSmart e xpnews).
ENV HOSTNAME="0.0.0.0"

RUN groupadd -g 10001 app && useradd -u 10001 -g app -M -s /usr/sbin/nologin app

COPY --from=builder --chown=10001:10001 /app/public ./public
COPY --from=builder --chown=10001:10001 /app/.next/standalone ./
COPY --from=builder --chown=10001:10001 /app/.next/static ./.next/static

USER 10001:10001

EXPOSE 3000

# Sonda leggera, senza AI: app/api/healthz/route.ts
CMD ["node", "server.js"]
