# adt/make

Sdílené make cíle webových projektů AppsDevTeam (šablona sandbox, Docker, Nette). Projekt má dva tenké
makefily - v kořeni a v `project/`: nastavení, vlastní cíle a načtení tohoto balíčku. Složku `docker/`
i s makefilem vytvoří `make config` z `app.yml`. Oprava nebo nový cíl se tak dělá jednou tady, ne v kopiích ve všech
projektech.

Verze 3 umí jen projekty s `app.yml` v kořeni (3.0 ho měla v `project/`) a configem podle [Konfigurace](#konfigurace), `make config` jiného
projektu skončí chybou. Projekt s vlastním `docker/` zůstává na verzi 2.

Není to composer balíček: část cílů běží dřív, než existuje `vendor/` (`make config` na čerstvém
checkoutu).
Makefile si proto tag stáhne sám (GitHub archiv, `curl` nebo `wget`) do `.make/<verze>/` vedle sebe
a make se po stažení spustí znovu. Před rozbalením ověří SHA256 archivu proti `ADT_MAKE_SHA256`:
stažený kód se spouští u vývojářů, v CI i na serverech, takže přepsaný tag nebo převzatý GitHub
účet nesmí podstrčit jiný obsah. Bez otisku nebo s nesouhlasným otiskem make skončí chybou.

## Zapojení

`config/.env.common` (odtud jde verze do `.env`, `docker/.env` i `project/.env`, po změně `make config`):

```
ADT_MAKE_VERSION=1.0.0
ADT_MAKE_SHA256=<sha256 archivu tagu>
```

Verze se bumpuje vždy i s otiskem (je i v popisu GitHub releasu každé verze):
`curl -fsSL https://github.com/AppsDevTeam/make/archive/refs/tags/v<verze>.tar.gz | shasum -a 256`

`.gitignore`:

```
.make/
```

Kořenový `makefile`:

```make
-include .env
export

# na čerstvém checkoutu bez .env se verze čte přímo z config/.env.common
ifndef ADT_MAKE_VERSION
ADT_MAKE_VERSION := $(shell sed -n 's/^ADT_MAKE_VERSION=//p' config/.env.common)
endif
ifndef ADT_MAKE_SHA256
ADT_MAKE_SHA256 := $(shell sed -n 's/^ADT_MAKE_SHA256=//p' config/.env.common)
endif

# ... nastavení a cíle projektu ...

# deploy (adt/docker-deployer), před composer install chybí
-include project/vendor/adt/docker-deployer/make/deploy.mk

ADT_MAKE_DIR := $(or $(ADT_MAKE_DEV),.make/$(or $(ADT_MAKE_VERSION),$(error ADT_MAKE_VERSION chybí v config/.env.common)))
include $(ADT_MAKE_DIR)/root.mk
.make/%/root.mk:
	@echo "adt/make $*: stahuji do $(CURDIR)/.make/$*" >&2; u=https://github.com/AppsDevTeam/make/archive/refs/tags/v$*.tar.gz; t=$$(mktemp -d); \
	{ curl -fsSL $$u || wget -qO- $$u; } > $$t/a.tgz; s=$$( { sha256sum $$t/a.tgz 2>/dev/null || shasum -a 256 $$t/a.tgz; } | cut -d' ' -f1); \
	if [ -z "$(ADT_MAKE_SHA256)" ] || [ "$$s" != "$(ADT_MAKE_SHA256)" ]; then echo "adt/make $*: SHA256 archivu $$s neodpovídá ADT_MAKE_SHA256 '$(ADT_MAKE_SHA256)' - nespouštím" >&2; rm -rf $$t; exit 1; fi; \
	tar xzf $$t/a.tgz -C $$t && rm $$t/a.tgz && mkdir -p .make && rm -rf .make/$* && mv $$t/* .make/$* && rmdir $$t
```

`project/makefile` stejně, jen bez čtení `config/.env.common` (verzi má v `.env`) a s `project.mk` místo `root.mk`:

```make
-include .env
export

# ... nastavení a cíle projektu ...

ADT_MAKE_DIR := $(or $(ADT_MAKE_DEV),.make/$(or $(ADT_MAKE_VERSION),$(error ADT_MAKE_VERSION chybí v .env - spusť make config)))
include $(ADT_MAKE_DIR)/project.mk
.make/%/project.mk:
	@echo "adt/make $*: stahuji do $(CURDIR)/.make/$*" >&2; u=https://github.com/AppsDevTeam/make/archive/refs/tags/v$*.tar.gz; t=$$(mktemp -d); \
	{ curl -fsSL $$u || wget -qO- $$u; } > $$t/a.tgz; s=$$( { sha256sum $$t/a.tgz 2>/dev/null || shasum -a 256 $$t/a.tgz; } | cut -d' ' -f1); \
	if [ -z "$(ADT_MAKE_SHA256)" ] || [ "$$s" != "$(ADT_MAKE_SHA256)" ]; then echo "adt/make $*: SHA256 archivu $$s neodpovídá ADT_MAKE_SHA256 '$(ADT_MAKE_SHA256)' - nespouštím" >&2; rm -rf $$t; exit 1; fi; \
	tar xzf $$t/a.tgz -C $$t && rm $$t/a.tgz && mkdir -p .make && rm -rf .make/$* && mv $$t/* .make/$* && rmdir $$t
```

Pravidla:

- **Balíček se načítá jako poslední.** Na konci (`end.mk`) jsou argumenty za `--`
  (`make deploy -- main`) převedené na prázdné cíle a to musí platit i pro cíle projektu.
- **Proměnné projektu před include**, balíček má výchozí hodnoty přes `?=`.
- **Cíl balíčku se nepřepisuje** (make by hlásil `overriding recipe`). Projekt mění chování
  proměnnými a háčky (pravidla s `::`, která se provedou všechna).
- **`$(SUBMAKE)` místo `$(MAKE)` v řádku receptu, který dělá i něco jiného.** Řádek s `$(MAKE)`
  make spustí i s `-n` (`make -n migrations` by migroval).

Vývoj balíčku: `ADT_MAKE_DEV=/absolutní/cesta/ke/klonu make ...` načte klon místo stažené verze
(PHP skripty z `bin/` ale běží v kontejneru, kam klon namountovaný není). Nová verze = tag
`vX.Y.Z` + GitHub release, v projektech `ADT_MAKE_VERSION` a `make config`.

## Konfigurace

```
config/
  .env.skeleton   verze z receptů, needituje se
  .env.common     společné pro všechny stage
  .env.<stage>    všechno pro danou stage (serverové stage zašifrované SOPS)
  <stage>.neon    neon stage, kopíruje se do project/config/stage/ jen ten aktuální
```

Vrstvy se skládají v tomhle pořadí, poslední výskyt vyhrává; nakonec ještě `config/.env.<stage>.secrets` (gitignore) se
skutečnými hodnotami vývojáře. Sada je jedna pro všechno, vzniknou z ní tři soubory:

| | |
|---|---|
| `docker/.env` | prostředí kontejneru. Odtud čte proměnné aplikace, stejně jako na serveru: po změně `make config && make docker-upd` |
| `project/.env` | make, obálky příkazů a adt/configurator (jména proměnných pro `%env.*%` v neonu), bez `POSTGRES_PASSWORD` |
| `.env` | kořenový makefile a `source .env` v CI, bez hodnot, které by v shellu bez uvozovek selhaly |

`project/config/stage/*.neon` patří do `.gitignore` projektu.

### Převod z verze 2

1. Obsah `config/docker/.env.<stage>` a `config/project/.env.<stage>` přesunout do `config/.env.<stage>`, `.env.common` stejně.
   Má-li jedna proměnná v obou jinou hodnotu, musí se jedna přejmenovat. Zašifrované soubory nejdřív rozšifrovat, sloučit
   a znovu zašifrovat.
2. `config/project/config/stage/<stage>.neon` přesunout do `config/<stage>.neon`.
3. Smazat `config/docker/` a `config/project/`, `DOCKER_VOLUME_FLAG` a `DOCKER_SELENIUM`.
4. Z `docker/`, `crontab.<stage>` a konfigurace webu sepsat `app.yml` v kořeni, `docker/` smazat.
5. Nová verze v `config/.env.skeleton` (recept), `make config && make docker-upd`.

## Rozšíření

Vlastní vrstva cílů nad balíčkem (např. firemní nástroje, které nejsou součástí projektu):

| | |
|---|---|
| `ADT_MAKE_EXTEND` | makefily, které `root.mk` a `project.mk` načtou (`-include`, chybějící se přeskočí) těsně před `end.mk` - mají k dispozici proměnné i cíle balíčku a argumenty za `--` platí i pro jejich cíle. Výchozí je rozšíření uživatele: `$(ADT_MAKE_USER_DIR)/root.mk`, resp. `project.mk`, když existuje |
| `ADT_MAKE_USER_DIR` | adresář rozšíření uživatele, výchozí `~/.config/adt-make` - vlastní cíle vývojáře nebo firmy pro všechny projekty, v projektu o nich nic není |
| `config-after::` | háček na konci `make config` |
| `ENV_LAYER_CAT` | příkaz, kterému `_env` připojí cestu vrstvy a jehož výstup složí (default `_env-layer`: `cat`, zašifrovaná vrstva skončí chybou) - vrstva rozšifrovávající SOPS ho přepíše |
| `ENV_WRAPPER` | prefix spuštění `_env` (např. jednorázové odemčení klíče) |

## Kořen (`root.mk`)

| Cíl | |
|---|---|
| `config` | pracovní kopie pro `local` (`_env`; `CONFIG_STAGE=ci` v CI), lokální hodnoty do `.env`; do `docker/.env` pravidla routeru lokální proxy `LOCAL_PROXY_RULE_HTTP` a `LOCAL_PROXY_RULE_SNI` (`Host(...) \|\| Host(...)` pro každou doménu webu) pro `docker-compose.local-proxy.yml` receptu; háček `config-after::` |
| `_env STAGE=<stage>` | `.env` v kořeni, `docker/` a `project/` a neon stage (viz [Konfigurace](#konfigurace)), pro `local` a `ci` celá složka `docker/`; háček `_env-after::`. Zašifrovanou vrstvu (SOPS, serverové stage) neumí, rozšifruje ji `ENV_LAYER_CAT` (viz [Rozšíření](#rozšíření)). Skládá se do dočasného `.env.tmp.XXXXXX` (0600), který se smaže i při pádu nebo přerušení (jen `kill -9` ho nechá, projekt ho může přidat do `.gitignore`: `.env.tmp.*`) |
| `_tls-cert` | (součást `_env`) na stage `local`/`ci` vygeneruje self-signed certifikát pro domény webu (se SAN, 10 let) do `TLS_CERT_DIR` (`docker/tls`), jen když chybí |
| `secrets-check` (do 2.0 `_secrets-check`, zůstává jako alias) | po řádcích nezašifrované hodnoty proměnných s citlivým jménem (`SECRETS_KEYS`, bez ohledu na velikost písmen, i `export VAR = …`, výjimky `SECRETS_ALLOW`) v `SOPS_CHECK_FILES` (default všechny `config/**/.env.*` v indexu gitu včetně `.env.common` a nové nesledované); neprázdná hodnota za prvním `=` musí být celá `ENC[...]` (volitelně v uvozovkách), nebo `dummy-…` (zjevně nefunkční hodnota pro `local` a `ci`, skutečná je v `.secrets` mimo git; totéž pouští gitleaks) - `ENC[` v komentáři nebo za hodnotou neprojde. `SECRETS_CHECK_SOURCE=worktree` (default - CI i ruční `make secrets-check` před `git add`) čte pracovní adresář, `index` (pre-commit hook) **stagnutý obsah** (`git show :<soubor>`) - plaintext stagnutý a pak zašifrovaný jen na disku neprojde, soubor mimo index se přeskočí; `SECRETS_KEYS` musí sedět s `encrypted_regex` v `.sops.yaml` |
| `env-check` (do 2.0 `_env-check`, alias) | zdvojené proměnné ve vrstvách `config/` (`.env.skeleton`, `.env.common`, `.env.<stage>` pro každou stage): stejná proměnná dvakrát v jednom souboru, nebo v pozdější vrstvě se **stejnou** hodnotou jako ve vrstvě před ní (smazat). Přepsání jinou hodnotou je záměr a projde, `ENC[...]` se neporovnává, metadata sops (`sops_*`) se přeskakují. Zdvojený klíč v `.env` rozbije nástroj, který ho nečte jako Docker Compose (poslední vyhrává). Dál hlídá `APP_DEVELOPERS`: každá položka musí být `"<jméno>@ssh-ed25519 <klíč>"` - jiné (bcrypt hashe z adt/configurator 6) configurator 7 tiše ignoruje a ladicí režim nefunguje. Vypisuje soubor, řádek a jméno, hodnotu ne. `ENV_CHECK_SOURCE` jako `SECRETS_CHECK_SOURCE` (`bin/env-check`) |
| `secrets-scan [SECRETS_SCAN_RANGE=<a>..<b>]` | gitleaks (`GITLEAKS_IMAGE` připnutý verzí a digestem) bez sítě nad rozsahem commitů (CI, prázdný = celá historie); `GITLEAKS_RUN` (konfigurace i spuštění) mohou použít další cíle. Konfigurace z `bin/gitleaks-config`: výchozí pravidla (nebo `.gitleaks.toml` projektu, který je rozšiřuje sám) a pravidlo `adt-dotenv-secret` ze `SECRETS_KEYS` - v `config/**/.env.*` je proměnná s citlivým jménem a jinou hodnotou než `ENC[...]` secret bez ohledu na tvar hodnoty (výchozí pravidla znají jen tvary tokenů, obyčejné heslo v hodnotě proměnné by jim prošlo); výjimky `SECRETS_ALLOW` platí i tady, falešné nálezy otiskem v `.gitleaksignore`. Dočasný `.gitleaks.adt.toml` vzniká v repu (v CI s dind docker jiné cesty nevidí) a hned se maže |
| `check-extensions` | runtime PHP má všechna `ext-*` z composer.json a composer.lock (`bin/check-extensions.php`); v `_install` automaticky (`CHECK_EXTENSIONS=0` vypne); `CHECK_EXTENSIONS_PHP` = php, ve kterém se kontroluje (deploy >= 1.22 ho směruje do preprod kopie `php-next` v `deploy:build`, pojistka po `dupd up` v publishi) |
| `playwright-restart` | restart Playwright kontejnerů projektu |
| `help` (výchozí) | seznam cílů včetně přeposílaných |

Do `project/` se přeposílá: `analyse*`, `audit`, `build`, `checkout`, `clear`, `db-recreate`, `init`,
`migrations`, `reload-consumers`, `sbom`, `sbom-check`, `test*` a cokoli z `PROJECT_MAKE_TARGETS`. Do `docker/`: `docker-*`, `audit-image` a `DOCKER_MAKE_TARGETS`.

Deploy (`make deploy`, `deploy-publish`, `deploy-unlock -- <stage>`) je v
[adt/docker-deployer](https://github.com/AppsDevTeam/docker-deployer) (`make/deploy.mk`), verze
cílů musí sedět s receptem.

## `app.yml`

Projekt s `app.yml` v kořeni repozitáře (formát v README [docker-php](https://github.com/AppsDevTeam/docker-php)) nemá v gitu `docker/`
ani compose. `make config` (`_env` na stage `local` a `ci`) složku vytvoří celou, i s `.gitignore`, který ji ignoruje:

- `docker-compose.yml` z `app.yml` (`app/compose.py`, běží v image aplikace, která soubor i zkontroluje), ostatní soubory
  z `app/docker/`. Ručně se nic neupravuje, po změně `app.yml` stačí `make config && make docker-upd`.
- `type` a `server` určují `PHP_IMAGE` a `PHP_VARIANT` ve všech `.env`, hodnota z receptu neplatí. Když image nezná
  nový klíč `app.yml`, je stažený starší: `docker pull` (CI stahuje vždy).
- Kontejner aplikace je `<PROJECT_NAME>_php` (služba `app`), kód má připojený ze složky, `app.yml` zvlášť jako `/etc/app/app.yml` (`APP_CONFIG`).
- `docker-up*` odstraní kontejnery služeb, které compose už nezná (`--remove-orphans`): při přechodu z vlastního compose drží
  jméno `<PROJECT_NAME>_php` stará služba `php`.
- Domény webu jsou proměnné uvedené jako klíče v `project/config/hosts.neon`: z nich je `WEB_HOSTS` v `docker/.env`, jména
  v síti compose, certifikát i pravidla lokální proxy.

| `app.yml` | Služba | Aplikace dostane |
|---|---|---|
| `relationships: postgres` | `postgres` (data v `docker/.postgres`, v CI v paměti), přihlášení `POSTGRES_APP_USER`, `POSTGRES_APP_PASSWORD`, výchozí `app` | `PGHOST`, `PGPORT`, `PGDATABASE`, `PGUSER`, `PGPASSWORD`, `DATABASE_URL` |
| `relationships: mysql` | `mysql` (data v `docker/.mysql`, v CI v paměti), databáze `<PROJECT_NAME>`, přihlášení `MYSQL_USER`, `MYSQL_PASSWORD`, výchozí `app`; `root` jen uvnitř kontejneru | `MYSQL_USER`, `MYSQL_PASSWORD` |
| `relationships: rabbitmq` | `rabbitmq` (data v `docker/.rabbitmq`), správa na `http://<PROJECT_IP>:15672` | `BROKER_USER`, `BROKER_PASSWORD`, výchozí `app` |
| `relationships: clamav` | `clamav` (signatury v `docker/.clamav`), v CI není | |
| `relationships: s3` | `garage` (data v `docker/.garage`) | `S3_ENDPOINT`, `S3_REGION`, `S3_BUCKET`, `S3_ACCESS_KEY`, `S3_SECRET_KEY` |
| `relationships: ffmpeg` | `video` | `FFMPEG_URL` |
| `dev: mailpit` | `mailpit`, SMTP na 1025, schránka na `http://<PROJECT_IP>:8025` | |
| `dev: playwright` | `playwright` a pro části suity (`TEST_SHARDS_<Suite>`) `playwright_1` až `playwright_4` | |

Stejné proměnné pro `postgres`, `s3` a `ffmpeg` dává platforma na serveru, konfigurace databáze a úložiště proto může být pro
všechny stage jedna. `mysql`, `rabbitmq` a `clamav` jsou na serveru služby hostu (`db`, `rabbitmq`, `clamav`) a přístupy má projekt v `config/`.

Konzumery (`workers`) běží v kontejneru aplikace od jeho startu, tedy i před `make init`. `init` je proto na začátku zastaví
a nakonec pustí; projekt, který v `init-after` zakládá databázi jen když chybí, má za chybějící brát i databázi bez migrací
(konzumer fronty nad databází si svou tabulku založí sám).

## Aplikace (`project.mk`)

| Cíl | |
|---|---|
| `analyse`, `analyse-cs`, `analyse-sc` | phpcs (`CS_PATHS`; pravidla `phpcs.xml` projektu, jinak `ruleset.xml` receptu - `CS_STANDARD`), PHPStan (`PHPSTAN_PATHS`, `PHPSTAN_ARGS`) |
| `build` | `yarn build:dev` lokálně, jinak `yarn build`; projekt bez `package.json` yarn přeskočí (`YARN` = `:`), i v `_install` a `audit` |
| `init`, `checkout`, `_prepare`, `clear` | instalace (composer v kontejneru `appsdevteam/php:<PHP_IMAGE>-composer`, na serveru `composer` z adt/docker-binaries), kontrola rozšíření PHP (`CHECK_EXTENSIONS`), reset opcache (`OPCACHE_RESET = 0` vypne - projekt bez PHP-FPM, např. dlouho běžící CLI server; s `PHP_VARIANT=frankenphp` vypnutý sám), temp, autoload. Deploy volá `_prepare`; `init` končí háčkem `init-after::` (založení DB, data) |
| `migrations` | viz níže |
| `reload-consumers` | `RELOAD_CONSUMERS` pro každý projekt, prázdné = nic |
| `db-recreate` | databáze MySQL nebo PostgreSQL (recepty mysql / postgres adt/recipes), jen local a ci, viz níže |
| `test` | všechny suity (`tests/*.suite.yml`) paralelně, `TEST_ENV_<Suite>`, `TEST_BEFORE_<Suite>`, `TEST_SHARDS_<Suite>` |
| `test-suite SUITE=<S> [SHARD=i/N]` | jedna suita nebo její část (po celých Cestech, `bin/test-shard-files`); bez `SHARD` suita s `TEST_SHARDS_<Suite>` běží jako v `make test` - části souběžně v jednom běhu (CI job bez `parallel`, Playwright servery `playwright_<i>` musí být i v CI compose) |
| `test-unit`, `test-acceptance [SHARD=i/N]`, `test-acceptance-retry`, `test-crawler`, `test-coverage`, `test-prepare` | Codeception s `--bootstrap tests/bootstrap.php`, jen když soubor existuje |
| `test-db-recreate` | smaže a založí testovací DB (`TEST_DB_NAME`, jinak `TEST_DB` = `<PROJECT_NAME>_test`) z `DB_DUMP` a domigruje ji s `APP_TEST=1`; v `make test` ho suita Integration dostane s vlastní `<TEST_DB>_integration` (`TEST_DB_RECREATE` přepíše přípravu, `TEST_ENV_Integration`/`TEST_BEFORE_Integration` celé nastavení) |
| `audit`, `sbom`, `sbom-check` | composer + yarn audit, CycloneDX SBOM pro projekty pod CRA |

### Migrace

Deploy (recept adt/docker-deployer) volá `make migrations MIGRATIONS_DRY_RUN=1` (plán a řádek
`MIGRATIONS_PENDING`) a `make migrations MIGRATIONS_AUTO_CONFIRM=1`. Lokálně se migruje rovnou,
argumenty za `--` jdou do `migrations:migrate`. Prázdná DB jde bez dry-runu, pád dry-runu deploy
zastaví, v CI se migruje bez ptaní. Projekt bez adresáře `migrations/` má cíl prázdný
(`MIGRATIONS_ENABLED`).

Víc databází: `PROJECTS = <názvy>` (z `.env` i s uvozovkami) - migrace
a `reload-consumers` se opakují pro každý projekt s `APP_ENV=project/<název>`. Kroky projektu:

| Proměnná / háček | Kdy |
|---|---|
| `MIGRATIONS_LOCAL_BEFORE`, `MIGRATIONS_LOCAL_AFTER` | lokálně před a po migracích každého projektu (např. založení DB, nalití dat) |
| `MIGRATIONS_AFTER` | po migracích každého projektu na všech stagích, ne v dry-runu |
| `BACKGROUND_QUEUE_SCHEMA` | tabulka fronty adt/background-queue (`background-queue:update-schema`) po migracích každého projektu (ne v dry-runu) a po `db-recreate` - knihovna ji sama nezakládá ani nemění. Výchozí, když projekt má `vendor/adt/background-queue` a nemá Doctrine migrace s ORM; s nimi tabulku dává do schématu entit `Doctrine\SchemaSubscriber` knihovny (>= 6.2) a její změny chodí migracemi projektu (`migrations-diff`, plán deploye, maintenance okno). Prázdné = vypnuto |
| `SCHEMA_CHECK` | po `db-recreate` (každého projektu, i testovací DB) `orm:schema-tool:update --dump-sql`: DB z dumpu a migrací musí odpovídat entitám a tabulkám, které knihovny přidávají do schématu (tabulky `SCHEMA_CHECK_IGNORE` vynechá: `MIGRATIONS_TABLE`, výchozí `doctrine_migration doctrine_migrations`, a `background_job`, když frontu spravuje `BACKGROUND_QUEUE_SCHEMA`). Na stage `ci` rozdíl (chybějící migrace) cíl shodí, lokálně ho jen vypíše. Výchozí `1` s ORM a migracemi; záměrné výjimky (tabulky bez entit) patří do `schemaAssetsFilter` spojení (nettrine/dbal). Prázdné = vypnuto |
| `migrations-before::`, `migrations-after::` | jednou před a po všech (např. společná DB); `MIGRATIONS_DRY_RUN` si hlídají samy |

Příklad (adt-dent, kliniky s vlastními DB a společná DB):

```make
PROJECTS = $(notdir $(basename $(wildcard config/project/*.neon)))
MIGRATIONS_LOCAL_BEFORE = $(APP) database:create
RELOAD_CONSUMERS = $(APP) background-queue:reload-consumers $(CONSUMERS)

migrations-before::
	@$(SUBMAKE) _migrations-deploy MIGRATIONS_COMMAND=migrations-shared APP_ENV= MIGRATIONS_LABEL='společná DB'
```

### Databáze

Pro MySQL z receptu mysql a PostgreSQL z receptu postgres (adt/recipes), jen na stage local a ci.
`DB_ENGINE` (`mysql` / `postgres`) se pozná podle receptu `postgres` v `.recipes`.

- MySQL: `root` je jen uvnitř kontejneru `<PROJECT_NAME>_mysql` (`MYSQL_ROOT_HOST=localhost`), cíle ho
  volají přes `docker exec` s heslem z prostředí kontejneru - `project/.env` ho nemá. Aplikace jde pod
  `MYSQL_USER` kontejneru.
- PostgreSQL: superuser `postgres` jen přes socket v kontejneru `<PROJECT_NAME>_postgres` (po síti ho recept
  odmítá). `db-recreate` zakládá databázi s vlastníkem `POSTGRES_APP_USER` a dump nalévá pod ním - dump
  má být bez vlastníků a práv (`pg_dump --no-owner --no-privileges`).

| Cíl / proměnná | |
|---|---|
| `db-recreate [PROJECTS=<p>] [APP_TEST=1]` | pro každý projekt z `PROJECTS` (bez nich jednou) smaže a založí `DB_NAME` (MySQL: práva pro `MYSQL_USER`, PostgreSQL: vlastník `POSTGRES_APP_USER`), nalije `DB_DUMP` a domigruje |
| `DB_NAME` | `<PROJECT_NAME>[_<projekt>][_test]` podle `APP_ENV` a `APP_TEST` |
| `DB_COLLATION` | `utf8mb4_unicode_ci` |
| `DB_DUMP` | výchozí schéma, na které se pouští migrace; prázdné = migrace od nuly |
| `PG_EXEC`, `PG_SUPER` | příkaz v kontejneru PostgreSQL (`$(PG_EXEC) pg_dump ...`), resp. `psql` superuseru (`$(PG_SUPER) -c '...'`) |
| `MYSQL_ROOT`, `MYSQL_ROOT_EXEC` | `mysql -uroot` v kontejneru (`$(MYSQL_ROOT) -e '...'`), resp. libovolný příkaz s heslem roota (`$(MYSQL_ROOT_EXEC) mysqldump -uroot ...`) |

Typicky `init-after::` volá `db-recreate` (lokálně) a `test-prepare` testovací databázi:

```make
DB_DUMP = tests/data/dump.sql

init-after::
	@[ "$(STAGE)" = ci ] || $(SUBMAKE) db-recreate

test-prepare: _test-db
_test-db:
	@$(SUBMAKE) db-recreate PROJECTS=cashdesk APP_TEST=1
```

## Kontejnery (`docker.mk`)

`docker-up` (na popředí), `docker-upd`, `docker-upd-no-pull`, `docker-down` - **jen na stage `local`
a `ci`**, jinde končí chybou: na serverech kontejnery spravuje `dupd` (adt/docker-binaries, deploy ho
volá sám; root `dupd -u <projekt> up`), protože `~/docker` patří účtu projektu a root, který v něm
spustí make nebo `docker compose`, vykoná jeho kód. Kontrola `_docker-local-only` je až cíl: `docker/makefile`,
`.env` (i `ADT_MAKE_DEV` pro `include`) a `.make/` root vyhodnotí už při parsování, takže před eskalací
nechrání - root v `~/docker` make ani `docker compose` nespouští nikdy. `docker-up` a `docker-upd` stáhnou
novější vydání image appsdevteam/* zadaných řadou (`8.5-15`), `docker-upd-no-pull` ne. Před `up` zastaví služby z `DOCKER_STOP_BEFORE_UP` (default
`supervisor`, jen pokud ji compose projektu má), aby consumery během přetvoření fronty nepadaly ve
smyčce. `audit-image` (Trivy `TRIVY_IMAGE` připnutý digestem; skenuje archiv z `docker save`, socket Dockeru nedostane):
od 1.24 bez `IMAGE` všechny image služeb compose projektu (`docker compose config --images` pro `STAGE` -
php, nginx, databáze, broker, playwright ...; dřív jen `$(PROJECT_NAME)-php:latest`), image se stejným ID
jednou, chybějící stáhne (image ze `build:` musí být postavený); doběhne přes všechny a selže, když
některý neprošel. `IMAGE=<image> [<image> ...]` skenuje jen ty (CI: image z registry). Cíl teď může
selhat i tam, kde dřív prošel - nález v nginx nebo databázi se řeší novější verzí image v compose. Lokálně porty na `PROJECT_IP` a volitelná sdílená proxy
adt/local-proxy (`LOCAL_PROXY`, `LOCAL_PROXY_DIR`).
