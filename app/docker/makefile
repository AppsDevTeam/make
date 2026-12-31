-include .env
export

# Sdílené cíle (docker-up, docker-upd, audit-image ...) jsou v adt/make, viz kořenový makefile.
# Verze je v docker/.env (z config/.env.skeleton). Na serverech kontejnery spravuje deploy - make ani
# docker compose se tam v ~/docker nespouští.
# Kontejnery z doby, kdy měl projekt vlastní compose: jméno <projekt>_php drží stará služba a `up` by na něm skončil
DOCKER_UP_FLAGS = --remove-orphans
ADT_MAKE_DIR := $(or $(ADT_MAKE_DEV),.make/$(or $(ADT_MAKE_VERSION),$(error ADT_MAKE_VERSION chybí v .env - spusť make config)))
include $(ADT_MAKE_DIR)/docker.mk
.make/%/docker.mk:
	@echo "adt/make $*: stahuji do $(CURDIR)/.make/$*" >&2; u=https://github.com/AppsDevTeam/make/archive/refs/tags/v$*.tar.gz; t=$$(mktemp -d); \
	{ curl -fsSL $$u || wget -qO- $$u; } > $$t/a.tgz; s=$$( { sha256sum $$t/a.tgz 2>/dev/null || shasum -a 256 $$t/a.tgz; } | cut -d' ' -f1); \
	if [ -z "$(ADT_MAKE_SHA256)" ] || [ "$$s" != "$(ADT_MAKE_SHA256)" ]; then echo "adt/make $*: SHA256 archivu $$s neodpovídá ADT_MAKE_SHA256 '$(ADT_MAKE_SHA256)' - nespouštím" >&2; rm -rf $$t; exit 1; fi; \
	tar xzf $$t/a.tgz -C $$t && rm $$t/a.tgz && mkdir -p .make && rm -rf .make/$* && mv $$t/* .make/$* && rmdir $$t
