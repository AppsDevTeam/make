# Kořenový makefile projektu (viz README). Konfigurace (.env z config/), kontroly secrets
# a přeposílání cílů do project/ a docker/. Deploy je v adt/docker-deployer (make/deploy.mk).

ADT_MAKE_SELF := $(dir $(lastword $(MAKEFILE_LIST)))
include $(ADT_MAKE_SELF)common.mk

# Háčky projektů (secrets-decrypt-after:: …) rozšifrovávají další soubory přes $(SOPS)
SOPS ?= $(SUDO) sops

# Cíle, které jen přeposílá do project/ a docker/. Projekt přidá svoje přes PROJECT_MAKE_TARGETS
# a DOCKER_MAKE_TARGETS (definované před include).
ADT_PROJECT_TARGETS = analyse analyse-cs analyse-sc audit build checkout clear db-recreate \
	init migrations reload-consumers sbom sbom-check test test-acceptance test-acceptance-retry \
	test-coverage test-crawler test-db-recreate test-prepare test-suite test-unit

ADT_DOCKER_TARGETS = audit-image docker-down docker-up docker-upd docker-upd-no-pull _docker-upd-no-build

.PHONY: $(ADT_PROJECT_TARGETS) $(PROJECT_MAKE_TARGETS) $(ADT_DOCKER_TARGETS) $(DOCKER_MAKE_TARGETS)
HELP_TARGETS += $(ADT_PROJECT_TARGETS) $(PROJECT_MAKE_TARGETS) $(ADT_DOCKER_TARGETS) $(DOCKER_MAKE_TARGETS)
$(sort $(ADT_PROJECT_TARGETS) $(PROJECT_MAKE_TARGETS)):
	@$(MAKE) --no-print-directory -C project $@

$(sort $(ADT_DOCKER_TARGETS) $(DOCKER_MAKE_TARGETS)):
	@$(MAKE) --no-print-directory -C docker $@

################################################################################
# Konfigurace

# CONFIG_STAGE: pracovní kopie pro jinou stage než local (CI: `make config CONFIG_STAGE=ci`);
# lokální hodnoty níže se dosadí vždy. Kroky navíc: config-after::
CONFIG_STAGE ?= local
.PHONY: config
config:
	@$(MAKE) --no-print-directory _env STAGE=$(CONFIG_STAGE)

	@touch .env

	@# I kořenový .env (od 1.0 ho píše _env): CI ho po `make config` načte do prostředí
	@# (`source .env`) a proměnná ze shellu v docker compose přebije docker/.env - prázdné
	@# PROJECT_ROOT z config/.env.local pak rozbilo mount (invalid spec: :/var/www/html).
	@for file in .env docker/.env project/.env; do \
		sed -i.bak "/^PROJECT_ROOT=/s?PROJECT_ROOT=.*?PROJECT_ROOT=$$(pwd)/project?" $$file && rm $$file.bak; \
		sed -i.bak "/^DOCKER_SELENIUM=/s#DOCKER_SELENIUM=.*#DOCKER_SELENIUM=$$([ "$$(uname -p)" = "arm" ] && echo "seleniarm/standalone-chromium" || echo "selenium/standalone-chrome")#" $$file && rm $$file.bak; \
		sed -i.bak "/^DOCKER_VOLUME_FLAG=/s/DOCKER_VOLUME_FLAG=.*/DOCKER_VOLUME_FLAG=`if [ "\`uname\`" = "Linux" ]; then echo ':consistent'; else echo ':delegated'; fi`/" $$file && rm $$file.bak; \
		sed -i.bak "/^APP_EDITOR=/s#APP_EDITOR=.*#APP_EDITOR=$$([ "$$(uname)" = "Darwin" ] && echo "phpstorm://open?file=%file\&line=%line" || echo "editor://%action/?file=%file\&line=%line\&search=%search\&replace=%replace")#" $$file && rm $$file.bak; \
		sed -i.bak "/^USER_EMAIL=/s/USER_EMAIL=.*/USER_EMAIL=`git config user.email`/" $$file && rm $$file.bak; \
	done

	@# Pravidla routeru lokální proxy (docker-compose.local-proxy.yml receptu core): Traefik bere
	@# v Host() a HostSNI() jednu doménu, PROJECT_URL jich může mít víc čárkou - rozepíšou se přes ||
	@# Projekt s app.yml má všechny domény webu ve WEB_HOSTS (_app).
	@hosts=$$(sed -nE 's/^(PROJECT_URL|WEB_HOSTS)=//p' docker/.env | tail -n1 | tr -d '"' | tr ',' ' '); http=; sni=; \
	for h in $$hosts; do http="$${http:+$$http || }Host(\`$$h\`)"; sni="$${sni:+$$sni || }HostSNI(\`$$h\`)"; done; \
	sed -i.bak -e '/^LOCAL_PROXY_RULE_HTTP=/d' -e '/^LOCAL_PROXY_RULE_SNI=/d' docker/.env && rm docker/.env.bak; \
	printf 'LOCAL_PROXY_RULE_HTTP=%s\nLOCAL_PROXY_RULE_SNI=%s\n' "$$http" "$$sni" >> docker/.env

	@$(MAKE) --no-print-directory config-after

config-after::
	@:

# Pracovní kopie z šablon v config/ pro STAGE: soubory stage do docker/ a project/, .env v kořeni,
# docker/ a project/ (vrstvy config/.env.common, config/<dir>/.env.common, config/.env.<stage>,
# config/<dir>/.env.<stage>). Zašifrovanou vrstvu (SOPS) musí předem rozšifrovat deploy, nebo ji
# rozšifruje ENV_LAYER_CAT vrstvy nad adt/make. Deploy ho pouští v dočasném klonu na serveru.
# Projektové kroky navíc: _env-after:: v makefilu projektu.
ENV_WRAPPER ?=
ENV_LAYER_CAT ?= $(SUBMAKE) _env-layer FILE=
.PHONY: _env _env-unlocked _env-after _env-layer
_env:
	@$(ENV_WRAPPER)$(SUBMAKE) _env-unlocked
_env-unlocked:
	@mkdir -p docker
	@for dir in docker project; do \
		[ -d config/$$dir ] || continue; \
		find config/$$dir -type f \( -name "*$(STAGE)*" \) ! -name ".env*" | while read src; do \
			dest="$$dir/$${src#config/$$dir/}"; \
			mkdir -p "$$(dirname "$$dest")"; \
			cp -f "$$src" "$$dest"; \
		done; \
	done
	@# PHP načítá všechna ini v conf.d - pryč ini předchozí stage i stagí, které chytila maska
	@# výše jako podřetězec (STAGE=dev zkopíruje i default.csob-dev.ini); zůstane jen aktuální
	@find docker/php/usr/local/etc/php/conf.d -name 'default.*.ini' ! -name 'default.$(STAGE).ini' -delete 2>/dev/null || true
	@# Pracovní kopie stage nginx, která už v config/ není (server stage má image appsdevteam/nginx) - start
	@# nginx dává souboru projektu přednost a zůstal by na staré konfiguraci
	@for f in docker/nginx/etc/nginx/conf.d/stage/*.conf; do \
		if [ -f "$$f" ] && [ ! -f "config/$$f" ]; then rm -f "$$f"; fi; \
	done

	@# Poslední vrstva: config/[<dir>/].env.<stage>.secrets (gitignore) se skutečnými hodnotami vývojáře -
	@# v gitu jsou pro local a ci jen dummy hodnoty (projekt se rozjede bez klíčů), poslední výskyt vyhrává.
	@# Skládá se do dočasného souboru - když některá vrstva selže (zašifrovaná),
	@# zůstane stávající .env nedotčený místo aby se useknul na půlce. Dočasný soubor obsahuje
	@# rozšifrované secrets a v gitignore projektu není: mktemp (0600) a smazání i při pádu nebo Ctrl+C.
	@# umask 077: .env obsahují rozšifrované secrets - 0644 by je na sdíleném hostu četly
	@# i ostatní účty (soubor čte jen projektový účet a kontejnery pod jeho UID)
	@set -e; umask 077; tmp=; trap 'rm -f "$$tmp"' EXIT; trap 'exit 1' INT TERM HUP; \
	tmp=$$(mktemp .env.tmp.XXXXXX); \
	{ $(if $(wildcard config/.env.skeleton),cat config/.env.skeleton; printf '\n\n';) cat config/.env.common; } > $$tmp; \
	printf '\n\n' >> $$tmp && $(ENV_LAYER_CAT)config/.env.$(STAGE) >> $$tmp; \
	if [ -f config/.env.$(STAGE).secrets ]; then printf '\n\n' >> $$tmp && cat config/.env.$(STAGE).secrets >> $$tmp; fi; \
	mv -f $$tmp .env

	@set -e; umask 077; tmp=; trap 'rm -f "$$tmp"' EXIT; trap 'exit 1' INT TERM HUP; \
	for dir in docker project; do \
		tmp=$$(mktemp "$$dir/.env.tmp.XXXXXX"); \
		{ $(if $(wildcard config/.env.skeleton),cat config/.env.skeleton; printf '\n\n';) cat config/.env.common; } > $$tmp; \
		if [ -f config/$$dir/.env.common ]; then printf '\n\n' >> $$tmp && cat config/$$dir/.env.common >> $$tmp; fi; \
		printf '\n\n' >> $$tmp && $(ENV_LAYER_CAT)config/.env.$(STAGE) >> $$tmp; \
		printf '\n\n' >> $$tmp && $(ENV_LAYER_CAT)config/$$dir/.env.$(STAGE) >> $$tmp; \
		for f in config/.env.$(STAGE).secrets config/$$dir/.env.$(STAGE).secrets; do \
			if [ -f "$$f" ]; then printf '\n\n' >> $$tmp && cat "$$f" >> $$tmp; fi; \
		done; \
		mv -f $$tmp $$dir/.env; \
	done

	@for file in .env docker/.env project/.env; do \
		sed -i.bak "/^USER=/s/USER=.*/USER=`id -u`:`id -g`/" $$file && rm $$file.bak; \
	done
	@# Obálky adt/docker-binaries pošlou do kontejneru z prostředí volajícího jen proměnné, které .env má
	@# (envs= nulují, SEC-002) - bez řádku by TEST_SHARD a TEST_DB_NAME z TEST_ENV do PHP nedošly a části
	@# suity i suita Integration by testovaly nad společnou testovací DB
	@for name in TEST_SHARD TEST_DB_NAME; do \
		grep -q "^$$name=" project/.env || printf '\n%s=\n' "$$name" >> project/.env; \
	done
	@$(SUBMAKE) _app
	@$(SUBMAKE) _tls-cert
	@$(MAKE) --no-print-directory _env-after

# Projekt s project/app.yml nemá v gitu docker/: compose, Dockerfile i makefile kontejnerů tu vzniknou z app.yml
# (app/ balíčku). Jen local a ci, na serveru kontejner skládá platforma. PHP_IMAGE a PHP_VARIANT určuje app.yml,
# do .env jdou na konec (poslední výskyt vyhrává) pro composer, obálky adt/docker-binaries a adt/ci.
.PHONY: _app
_app:
ifneq ($(wildcard project/app.yml),)
ifneq ($(filter local ci,$(STAGE)),)
	@set -e; php=$$(sed -n 's/^type: *php:\([0-9][0-9.]*-[0-9]*\).*/\1/p' project/app.yml); \
	server=$$(sed -n 's/^server: *\([a-z]*\).*/\1/p' project/app.yml); server=$${server:-phpfpm}; \
	[ -n "$$php" ] || { echo "project/app.yml: chybí type: php:<verze>-<revize>" >&2; exit 1; }; \
	for file in .env docker/.env project/.env; do printf '\nPHP_IMAGE=%s\nPHP_VARIANT=%s\n' "$$php" "$$server" >> $$file; done; \
	cp -R $(ADT_MAKE_SELF)app/docker/. docker/; printf '*\n' > docker/.gitignore; mkdir -p docker/tls; \
	hosts=$$(sed -n 's/^\([A-Z][A-Z0-9_]*\):.*/\1/p' project/config/hosts.neon 2>/dev/null \
		| while read -r name; do sed -n "s/^$$name=//p" docker/.env | tail -n1; done | tr -d '"' | tr ',' '\n' | awk 'NF && !seen[$$0]++' | paste -sd, -); \
	printf 'WEB_HOSTS=%s\n' "$$hosts" >> docker/.env; \
	tmp=$$(mktemp docker/.compose.XXXXXX); trap 'rm -f "$$tmp"' EXIT; \
	docker run --rm -i --network none -e STAGE=$(STAGE) -e WEB_HOSTS="$$hosts" --entrypoint python3 "appsdevteam/php:$$php-$$server" \
		-I -c "$$(cat $(ADT_MAKE_SELF)app/compose.py)" < project/app.yml > "$$tmp"; \
	chmod 644 "$$tmp"; mv -f "$$tmp" docker/docker-compose.yml; printf 'services: {}\n' > docker/docker-compose.$(STAGE).yml
endif
else
	@:
endif

# Self-signed certifikát pro HTTPS webu na stage local a ci (443 a 1420).
# Necommituje se (privátní klíč v gitu hlásí každý sken secrets a byl stejný ve všech projektech),
# vznikne tady, jen když chybí: pro PROJECT_URL z docker/.env (víc domén čárkou: CN = první,
# SAN všechny), se SAN (bez něj ho prohlížeč
# neuzná ani po ručním přidání do důvěryhodných), na 10 let. Na main TLS řeší reverse proxy.
# Recept frankenphp (adt/recipes) má certifikát v docker/frankenphp/tls, nginx ve svém conf.d.
# Projekt s app.yml ho má v docker/tls.
TLS_CERT_DIR ?= $(if $(wildcard project/app.yml),docker/tls,$(if $(wildcard docker/frankenphp/tls),docker/frankenphp/tls,docker/nginx/etc/nginx/conf.d))
TLS_CERT_NAME ?= $(if $(wildcard project/app.yml docker/frankenphp/tls),selfsigned,nginx-selfsigned)
.PHONY: _tls-cert
_tls-cert:
	@if [ "$(STAGE)" = local ] || [ "$(STAGE)" = ci ]; then \
		crt=$(TLS_CERT_DIR)/$(TLS_CERT_NAME).crt; key=$(TLS_CERT_DIR)/$(TLS_CERT_NAME).key; \
		if [ ! -f "$$crt" ] || [ ! -f "$$key" ]; then \
			hosts=$$(sed -nE 's/^(PROJECT_URL|WEB_HOSTS)=//p' docker/.env | tail -1 | tr -d '"' | tr ',' ' '); hosts=$${hosts:-localhost}; \
			cn=$${hosts%% *}; san=$$(for h in $$hosts; do printf 'DNS:%s,' $$h; done); \
			openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$$cn" \
				-addext "subjectAltName=$${san}DNS:localhost" \
				-keyout "$$key" -out "$$crt" >/dev/null 2>&1 \
				|| { echo "Nepodařilo se vygenerovat TLS certifikát ($$crt) - chybí openssl?" >&2; exit 1; }; \
			chmod 600 "$$key"; \
			echo "TLS: vygenerován self-signed certifikát pro $$cn ($$crt)"; \
		fi; \
	fi

_env-after::
	@:
_env-layer:
	@if [ -f "$(FILE)" ]; then \
		if grep -q "sops_mac" "$(FILE)"; then echo "$(FILE) je zašifrovaný (SOPS) - make config ho neumí složit" >&2; exit 1; fi; \
		cat "$(FILE)"; \
	fi

################################################################################
# Kontroly secrets (pre-commit i CI)

# Kontrola citlivých hodnot - projíždí SOPS_CHECK_FILES (default všechny stage i .env.common - ten se
# nešifruje, secret v něm je chyba; soubory z indexu gitu i nové nesledované, `*` v pathspec bere i
# podadresáře; projekt, který šifruje jen některé, ho zúží), řádek
# po řádku: proměnná s citlivým jménem (SECRETS_KEYS, bez ohledu na velikost písmen, i s `export `
# a mezerami kolem `=`) a neprázdnou hodnotou musí mít hodnotu ENC[...] (celou, volitelně v uvozovkách),
# nebo zjevně nefunkční `dummy-…` (local a ci jsou v gitu čitelné, skutečné hodnoty jsou v .secrets mimo git).
# Posuzuje se hodnota za prvním `=`, ne celý řádek - `HESLO=plain # =ENC[` jinak prošlo.
# SECRETS_CHECK_SOURCE: `worktree` (default, ruční spuštění před stagnutím) čte pracovní adresář,
# `index` (pre-commit hook) obsah z indexu (git show :<soubor>) - git commituje index,
# stagnutý plaintext, který se pak zašifroval jen na disku, by jinak prošel; soubor mimo index se
# přeskočí. Po řádcích, ne po souborech - s mac_only_encrypted by jinak prošla nová nezašifrovaná
# hodnota dopsaná do už zašifrovaného souboru. SECRETS_KEYS musí sedět s encrypted_regex v .sops.yaml
# (`(?i)(...)` se stejným výčtem), jinak hook pustí do gitu plaintext, který SOPS nešifruje, nebo
# spadne na proměnné, kterou zašifrovat neumí. Výjimky (veřejné "klíče" typu RECAPTCHA_SITE_KEY)
# dá projekt do SECRETS_ALLOW (regex celých jmen). Vypisuje jen soubor a jméno proměnné, hodnotu ne.
# Ostatní soubory hlídá gitleaks (secrets-scan).
SECRETS_KEYS ?= PASS|PWD|SECRET|TOKEN|KEY|PRIVATE|DSN|AUTH|SALT|COOKIE
SECRETS_ALLOW ?=
SECRETS_CHECK_SOURCE ?= worktree
SECRETS_LINE_PREFIX = ^[[:space:]]*(export[[:space:]]+)?
SOPS_CHECK_FILES ?= $(shell git ls-files --cached --others --exclude-standard -- 'config/*.env.*' 2>/dev/null)
# `export` v makefilu projektu by git ls-files pouštěl u každého řádku každého receptu
unexport SOPS_CHECK_FILES
.PHONY: secrets-check _secrets-check
# _secrets-check: název do adt/make 1.x (PRE_COMMIT_CHECKS projektů)
_secrets-check: secrets-check
secrets-check:
	@case "$(SECRETS_CHECK_SOURCE)" in \
		index) where='ve stagnutém obsahu'; hint=', pak git add';; \
		worktree) where='v pracovním adresáři'; hint=;; \
		*) echo "SECRETS_CHECK_SOURCE musí být index nebo worktree, ne '$(SECRETS_CHECK_SOURCE)'."; exit 1;; \
	esac; \
	found=$$(for file in $(SOPS_CHECK_FILES); do \
		{ if [ "$(SECRETS_CHECK_SOURCE)" = index ]; then git show ":$$file"; else cat "$$file"; fi; } 2>/dev/null \
			| grep -iE '$(SECRETS_LINE_PREFIX)[A-Za-z0-9_]*($(SECRETS_KEYS))[A-Za-z0-9_]*[[:space:]]*=' \
			| awk '{ \
				line = $$0; sub(/^[ \t]*(export[ \t]+)?/, "", line); \
				name = line; sub(/[ \t]*=.*/, "", name); \
				v = line; sub(/^[^=]*=[ \t]*/, "", v); sub(/[ \t\r]+$$/, "", v); \
				q = substr(v, 1, 1); \
				if (length(v) >= 2 && (q == "\"" || q == "\047") && substr(v, length(v), 1) == q) v = substr(v, 2, length(v) - 2); \
				if (v != "" && v !~ /^ENC\[[^]]*\]$$/ && v !~ /^dummy-/) print name; \
			}' \
			$(if $(SECRETS_ALLOW),| grep -vxE '$(SECRETS_ALLOW)') | sed "s|^|$$file: |"; \
	done); \
	if [ -n "$$found" ]; then \
		printf 'Nezašifrované citlivé hodnoty %s (zašifrovat SOPS, nebo dummy-… hodnota%s):\n%s\n' "$$where" "$$hint" "$$found"; exit 1; \
	fi

# Zdvojené proměnné ve vrstvách config/ (.env.skeleton, .env.common, <dir>/.env.common, .env.<stage>,
# <dir>/.env.<stage>): stejná proměnná dvakrát v jednom souboru, nebo v pozdější vrstvě se stejnou
# hodnotou jako ve vrstvě před ní. Přepsání jinou hodnotou je záměr a projde. Zdvojený klíč v .env
# rozbije nástroj, který ho nečte jako Docker Compose (poslední vyhrává) - composer wrapper dostal
# USER dvakrát. ENV_CHECK_SOURCE jako SECRETS_CHECK_SOURCE (pre-commit čte index).
ENV_CHECK_SOURCE ?= worktree
.PHONY: env-check _env-check
_env-check: env-check
env-check:
	@$(ADT_MAKE_SELF)bin/env-check $(ENV_CHECK_SOURCE)

# Gitleaks (známé formáty tokenů a klíčů) nad rozsahem commitů (CI: SECRETS_SCAN_RANGE=<base>..HEAD,
# prázdný = celá historie) - pokryje i soubory mimo config/ (.yarnrc.yml, .npmrc, neon, compose).
# Bez sítě, repo jen pro čtení, hodnoty v hlášení redigované. GITLEAKS_RUN mohou použít i další cíle.
# Pevná verze a digest jako TRIVY_IMAGE (přepsaný tag by do hooku podstrčil cokoli)
GITLEAKS_IMAGE ?= zricethezav/gitleaks:v8.30.1@sha256:c00b6bd0aeb3071cbcb79009cb16a60dd9e0a7c60e2be9ab65d25e6bc8abbb7f
# safe.directory: v CI (dind) patří repo jinému uživateli než procesu v kontejneru a git by odmítl číst
GITLEAKS = docker run --rm --network none -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory \
	-e GIT_CONFIG_VALUE_0='*' -v "$(CURDIR):/repo:ro" $(GITLEAKS_IMAGE)
# Konfigurace z bin/gitleaks-config: výchozí pravidla (nebo .gitleaks.toml projektu) a pravidlo
# adt-dotenv-secret ze SECRETS_KEYS - výchozí pravidla znají jen tvary tokenů, obyčejné heslo
# v hodnotě proměnné by jim prošlo. Soubor vzniká v repu (v CI s dind vidí docker jen /builds, ne /tmp) a hned se maže;
# neobsahuje nic tajného, jen jména. -i: .gitleaksignore projektu (otisky falešných nálezů).
GITLEAKS_CONFIG_FILE = .gitleaks.adt.toml
GITLEAKS_RUN = SECRETS_KEYS='$(SECRETS_KEYS)' SECRETS_ALLOW='$(SECRETS_ALLOW)' $(ADT_MAKE_SELF)bin/gitleaks-config > $(GITLEAKS_CONFIG_FILE); \
	trap 'rm -f $(GITLEAKS_CONFIG_FILE)' EXIT; \
	$(GITLEAKS) git --config /repo/$(GITLEAKS_CONFIG_FILE) -i /repo --no-banner
.PHONY: secrets-scan
secrets-scan:
	@$(GITLEAKS_RUN) --redact --verbose $(if $(SECRETS_SCAN_RANGE),--log-opts="$(SECRETS_SCAN_RANGE)") /repo

################################################################################
# Konfigurace nginx

# nginx -t pro každou stage stejným start.sh, jakým startuje kontejner: z image appsdevteam/nginx (projekt má jen
# svoje soubory v conf.d), nebo docker/nginx/start.sh starších receptů (>= 1.33.0; ještě starší start nemají,
# cíl je přeskočí). Bez local a ci - ty startuje každý make docker-upd i CI. Duplicitní location z include/app
# projektu a šablony (v1.32.6) jinak prošla až do publishe a nginx skončil v restart smyčce. Bez sítě: jména ze
# statických *_pass a upstream server (php:9000 starších konfigurací) dostanou 127.0.0.1, jinak by nginx -t
# skončil na host not found. Pod rootem (CI) jako nobody: root nginx -t chownuje dočasné adresáře a bez
# capabilities skončí na Operation not permitted.
NGINX_CHECK_DIR = config/docker/nginx/etc/nginx/conf.d/stage
NGINX_CHECK_STAGES ?= $(filter-out local ci common skeleton %.secrets,$(if $(wildcard docker/nginx/start.sh), \
	$(basename $(notdir $(filter-out %.app.conf,$(wildcard $(NGINX_CHECK_DIR)/*.conf)))), \
	$(patsubst config/.env.%,%,$(wildcard config/.env.*))))
.PHONY: nginx-check
nginx-check:
	@set -e; \
	mounts=; \
	if [ -f docker/nginx/start.sh ]; then \
		mounts="-v $(CURDIR)/docker/nginx/start.sh:/etc/nginx/start.sh:ro -v $(CURDIR)/docker/nginx/etc/nginx/nginx.conf:/etc/nginx/nginx.conf:ro"; \
	elif ! grep -qs '/etc/nginx/start\.sh' docker/docker-compose.yml; then \
		echo "nginx-check: nginx projektu nestartuje přes start.sh (adt/recipes < 1.33.0), přeskočeno"; exit 0; \
	fi; \
	if [ -z "$(NGINX_CHECK_STAGES)" ]; then echo "nginx-check: žádná stage (config/.env.<stage>)"; exit 0; fi; \
	image=$$(sed -n 's/^NGINX_IMAGE=//p' $(wildcard config/.env.skeleton config/.env.common) | tail -n1 | tr -d '"'); \
	[ -n "$$image" ] || { echo "nginx-check: NGINX_IMAGE chybí v config/.env.skeleton" >&2; exit 1; }; \
	hosts=$$(grep -rhoE '((proxy|fastcgi|uwsgi|scgi|grpc)_pass|^[[:space:]]*server)[[:space:]]+([a-z]+://)?[A-Za-z0-9_.-]+[:/;]' \
		docker/nginx/etc/nginx $(NGINX_CHECK_DIR) 2>/dev/null \
		| sed -E 's/.*[[:space:]]([a-z]+:\/\/)?([A-Za-z0-9_.-]+)[:/;]$$/\2/' | grep -vxE '[0-9.]+|https?|grpcs?' | sort -u); \
	if [ -d "$(NGINX_CHECK_DIR)" ]; then mounts="$$mounts -v $(CURDIR)/$(NGINX_CHECK_DIR):/etc/nginx/conf.d/stage:ro"; \
	else mounts="$$mounts --tmpfs /etc/nginx/conf.d/stage"; fi; \
	docker run --rm --network none $$(for h in $$hosts; do printf -- '--add-host %s:127.0.0.1 ' $$h; done) \
		--read-only --tmpfs /tmp --tmpfs /etc/nginx/generated:mode=1777 -u "$$([ "$$(id -u)" != 0 ] && echo "$$(id -u):$$(id -g)" || echo 65534:65534)" --cap-drop ALL \
		-v "$(CURDIR)/docker/nginx/etc/nginx/conf.d:/etc/nginx/conf.d:ro" $$mounts \
		appsdevteam/nginx:$$image bash -c 'failed=; \
			[ -f /etc/nginx/start.sh ] || { echo "nginx-check: image nemá /etc/nginx/start.sh, stáhnout novější (docker pull)" >&2; exit 1; }; \
			for stage; do \
				if out=$$(bash /etc/nginx/start.sh "$$stage" --test 2>&1); then echo "nginx-check: $$stage OK"; \
				else printf "nginx-check: %s CHYBA\n%s\n" "$$stage" "$$(printf "%s\n" "$$out" | grep -v "^[0-9]\{4\}/")" >&2; failed=1; fi; \
			done; [ -z "$$failed" ]' _ $(NGINX_CHECK_STAGES)

################################################################################
# Ostatní

# Node server v Playwright kontejneru leakuje browser contexty - běhy testů zabité uprostřed
# (timeout, Ctrl+C, pád) nepošlou after hook a procesy chromia zůstanou viset. Když roste RAM,
# stačí restart kontejneru.
.PHONY: playwright-restart
playwright-restart:
	@docker ps --format '{{.Names}}' | grep '^$(PROJECT_NAME)_playwright' | xargs -r docker restart

# Další makefily s cíli navíc (vrstva nad adt/make) - před end.mk, argumenty za -- musí platit i pro ně.
# Výchozí = rozšíření uživatele ADT_MAKE_USER_DIR/root.mk, když existuje (projekt o něm neví)
ADT_MAKE_USER_DIR ?= $(HOME)/.config/adt-make
ADT_MAKE_EXTEND ?= $(wildcard $(ADT_MAKE_USER_DIR)/root.mk)
unexport ADT_MAKE_EXTEND
-include $(ADT_MAKE_EXTEND)

include $(ADT_MAKE_SELF)end.mk
