# Server adt/codeception-playwright (tarball tagu z GitHubu). Verze playwrightu je pripnuta (package.json overrides,
# package-lock.json) na verzi base image, ktery ma jeji prohlizece predinstalovane - bez pripnuti si server tahne
# nejnovejsi playwright a kazdy rebuild pak spadl na "Executable doesn't exist at /ms-playwright/...".
# Bump = zmenit tag a digest base image a "playwright" v overrides na stejnou verzi, npm install --package-lock-only.
FROM mcr.microsoft.com/playwright:v1.64.1-noble@sha256:2f05f8a734509a7b3f26a912639488ee08f58a7b292d14d62271bcff9038768f

WORKDIR /opt/playwright-server
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts && npm cache clean --force

EXPOSE 8191
CMD ["/opt/playwright-server/node_modules/.bin/codeception-playwright-server"]
