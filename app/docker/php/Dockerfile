# Lokální a CI image aplikace. Kód není uvnitř, připojuje se ze složky; na serveru ho do stejného základu přidá platforma.
# Rozšíření ve dvou stagích: kompilace se opakuje jen při změně jejich seznamu, ne při každé změně composer.lock.
ARG PHP_IMAGE=PHP_IMAGE-not-set
ARG VARIANT=phpfpm
FROM appsdevteam/php:${PHP_IMAGE}-${VARIANT} AS extensions
ARG DEV=0
COPY composer.json composer.lock ./
RUN install-composer-extensions --list $([ "$DEV" = 1 ] && echo --dev) composer.json composer.lock > /extensions

FROM appsdevteam/php:${PHP_IMAGE}-${VARIANT}
COPY --from=extensions /extensions /tmp/extensions
RUN install-composer-extensions --install /tmp/extensions
ARG APT_PACKAGES=""
RUN if [ -n "$APT_PACKAGES" ]; then apt-get update && apt-get install -y --no-install-recommends $APT_PACKAGES && rm -rf /var/lib/apt/lists/*; fi
