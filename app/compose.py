"""Lokální a CI docker-compose.yml z app.yml projektu (root.mk, _app). Běží v image aplikace, který app.yml umí přečíst.

Vstup: app.yml na stdin, STAGE (local, ci), WEB_HOSTS (domény webu oddělené čárkou). Výstup: compose na stdout.
Aplikace dostane od služeb stejné proměnné (PG*, DATABASE_URL, S3_*, FFMPEG_URL) jako na serveru od platformy."""
import json
import os
import subprocess
import sys

import yaml

# Připnuté verze služeb na jednom místě pro všechny projekty
POSTGRES = 'postgres:18.7-bookworm'
# MySQL jako produkční cluster, RabbitMQ a clamd jako na hostech
MYSQL = 'mysql:8.0.46'
RABBITMQ = 'rabbitmq:3.12.4-management-alpine'
CLAMAV = 'clamav/clamav:1.5.5_base'
GARAGE = 'dxflrs/garage:v2.5.0'
MAILPIT = 'axllent/mailpit:v1.33.1'
FFMPEG = 'appsdevteam/ffmpeg:9.1-1'

HARDENED = {'security_opt': ['no-new-privileges:true'], 'cap_drop': ['ALL']}


def main():
    stage = os.environ['STAGE']
    local = stage == 'local'
    checked = subprocess.run(['app-config', 'json', '-'], input=sys.stdin.read(), capture_output=True, text=True)
    if checked.returncode:
        sys.exit((checked.stderr or checked.stdout).strip())
    app = json.loads(checked.stdout)
    ip = '${PROJECT_IP:?PROJECT_IP chybi v docker/.env, spust make config}' if local else '127.0.0.1'

    def named(suffix, **options):
        return {'container_name': '${PROJECT_NAME}_' + suffix, 'hostname': '${PROJECT_NAME}_' + suffix, **options}

    # Hesla superuživatelů DB jsou v .env jen pro kontejner databáze
    environment = {'PORT': '80', 'APP_CONFIG': '/etc/app/app.yml', 'POSTGRES_PASSWORD': '', 'MYSQL_ROOT_PASSWORD': ''}
    services, depends = {}, {}

    def postgres():
        environment.update({
            'PGHOST': 'postgres', 'PGPORT': '5432', 'PGDATABASE': '${PROJECT_NAME}', 'PGUSER': '${POSTGRES_APP_USER:-app}',
            'PGPASSWORD': '${POSTGRES_APP_PASSWORD:-app}',
            'DATABASE_URL': 'postgresql://${POSTGRES_APP_USER:-app}:${POSTGRES_APP_PASSWORD:-app}@postgres:5432/${PROJECT_NAME}'})
        # Vývojová a testovací DB: commit bez fsync, žádná replikace; v CI se po jobu zahazuje, data jsou v paměti
        options = ['synchronous_commit=off', 'wal_level=minimal', 'max_wal_senders=0']
        if not local:
            options += ['fsync=off', 'full_page_writes=off']
        services['postgres'] = named(
            'postgres', image=POSTGRES, ports=[f'{ip}:5432:5432'],
            volumes=(['./.postgres:/var/lib/postgresql'] if local else []) + ['./postgres:/docker-entrypoint-initdb.d:ro'],
            environment={'POSTGRES_PASSWORD': '${POSTGRES_PASSWORD:-postgres}', 'POSTGRES_APP_USER': '${POSTGRES_APP_USER:-app}',
                         'POSTGRES_APP_PASSWORD': '${POSTGRES_APP_PASSWORD:-app}', 'POSTGRES_APP_DB': '${PROJECT_NAME}'},
            command=['postgres', *[x for option in options for x in ('-c', option)]])
        if not local:
            services['postgres']['tmpfs'] = ['/var/lib/postgresql']

    def mysql():
        # Uživatel a hesla z config/, na serveru je má projekt tam taky (databázi hostu nikdo nezakládá)
        environment.update({'MYSQL_USER': '${MYSQL_USER:-app}', 'MYSQL_PASSWORD': '${MYSQL_PASSWORD:-app}'})
        services['mysql'] = named(
            'mysql', image=MYSQL, ports=[f'{ip}:3306:3306'],
            # Bez MYSQL_ROOT_HOST by image založil root@'%', root smí jen z kontejneru (make db-recreate)
            environment={'MYSQL_ROOT_PASSWORD': '${MYSQL_ROOT_PASSWORD:-root}', 'MYSQL_ROOT_HOST': 'localhost', 'MYSQL_DATABASE': '${PROJECT_NAME}',
                         'MYSQL_USER': '${MYSQL_USER:-app}', 'MYSQL_PASSWORD': '${MYSQL_PASSWORD:-app}'},
            # Vývojová a testovací DB: bez binlogu a fsync při commitu; performance_schema by vzalo ~400 MB RAM
            command=['--skip-log-bin', f'--innodb-flush-log-at-trx-commit={2 if local else 0}', '--performance-schema=OFF',
                     *([] if local else ['--innodb-doublewrite=OFF'])],
            # Přes TCP: dočasný server při zakládání datadiru síť nemá
            healthcheck={'test': ['CMD', 'mysqladmin', 'ping', '-h', '127.0.0.1', '--silent'], 'interval': '2s', 'timeout': '5s', 'retries': 90})
        services['mysql'].update({'volumes': ['./.mysql:/var/lib/mysql']} if local else {'tmpfs': ['/var/lib/mysql']})
        depends['mysql'] = {'condition': 'service_healthy'}

    def rabbitmq():
        environment.update({'BROKER_USER': '${BROKER_USER:-app}', 'BROKER_PASSWORD': '${BROKER_PASSWORD:-app}'})
        services['rabbitmq'] = named(
            'rabbitmq', image=RABBITMQ, ports=[f'{ip}:15672:15672'] if local else [],
            volumes=['./.rabbitmq:/var/lib/rabbitmq'] if local else [],
            environment={'RABBITMQ_DEFAULT_USER': '${BROKER_USER:-app}', 'RABBITMQ_DEFAULT_PASS': '${BROKER_PASSWORD:-app}'},
            # Běží jako root: bez čekání na cookie by ji založila dřív než broker, ten by ji nepřečetl a skončil
            healthcheck={'test': ['CMD-SHELL', 'test -s /var/lib/rabbitmq/.erlang.cookie && rabbitmq-diagnostics -q check_port_connectivity'],
                         'interval': '10s', 'timeout': '15s', 'retries': 10, 'start_period': '60s', 'start_interval': '2s'})
        depends['rabbitmq'] = {'condition': 'service_healthy'}

    def clamav():
        # V CI není: první start stahuje ~300 MB signatur a trvá minuty
        if local:
            # upstream vydává jen amd64
            services['clamav'] = named(
                'clamav', image=CLAMAV, platform='linux/amd64', volumes=['./.clamav:/var/lib/clamav'],
                healthcheck={'test': ['CMD-SHELL', '[ "$$(echo PING | nc 127.0.0.1 3310)" = "PONG" ]'],
                             'interval': '30s', 'timeout': '5s', 'retries': 3, 'start_period': '15m', 'start_interval': '10s'})

    def s3():
        key, secret, bucket = '${S3_ACCESS_KEY:-dummy-app}', '${S3_SECRET_KEY:-dummy-app-secret}', '${S3_BUCKET:-app}'
        environment.update({'S3_ENDPOINT': 'http://garage:3900', 'S3_REGION': 'garage', 'S3_BUCKET': bucket,
                            'S3_ACCESS_KEY': key, 'S3_SECRET_KEY': secret})
        services['garage'] = named(
            'garage', image=GARAGE, command=['/garage', 'server', '--single-node', '--default-bucket'],
            environment={'GARAGE_DEFAULT_ACCESS_KEY': key, 'GARAGE_DEFAULT_SECRET_KEY': secret, 'GARAGE_DEFAULT_BUCKET': bucket},
            volumes=['./garage/garage.toml:/etc/garage.toml:ro'] + (['./.garage:/var/lib/garage'] if local else []),
            healthcheck={'test': ['CMD', '/garage', 'status'], 'interval': '2s', 'timeout': '5s', 'retries': 30})
        if not local:
            services['garage']['tmpfs'] = ['/var/lib/garage']

    def ffmpeg():
        environment['FFMPEG_URL'] = 'http://video:8080'
        services['video'] = named('video', image=FFMPEG, read_only=True, tmpfs=['/tmp', '/work'], mem_limit='2g', **HARDENED)

    def mailpit():
        services['mailpit'] = named(
            'mailpit', image=MAILPIT, ports=[f'{ip}:8025:8025'] if local else [],
            environment={'MP_SMTP_AUTH_ACCEPT_ANY': '1', 'MP_SMTP_AUTH_ALLOW_INSECURE': '1', 'MP_MAX_MESSAGES': '2000'})

    def playwright():
        # Pod účtem projektu bez capabilities (chromium jede s --no-sandbox, jinou ochranu nemá)
        def server(suffix, **options):
            return named(suffix, image='${PROJECT_NAME}-playwright', user='${USER}', init=True, environment={'HOME': '/tmp'},
                         volumes=['${PROJECT_ROOT}/tests:/var/www/html/tests:ro',
                                  '${PROJECT_ROOT}/tests/_output:/var/www/html/tests/_output'], **HARDENED, **options)
        services['playwright'] = server('playwright', build={'context': './playwright'})
        # Server drží jediný prohlížeč, části suity puštěné souběžně (TEST_SHARDS_<Suite>) mají každá svůj
        for i in range(1, 5) if local else ():
            services[f'playwright_{i}'] = server(f'playwright_{i}', pull_policy='never')

    known = {'relationships': {'postgres': postgres, 'mysql': mysql, 'rabbitmq': rabbitmq, 'clamav': clamav, 's3': s3, 'ffmpeg': ffmpeg}, 'dev': {'mailpit': mailpit, 'playwright': playwright}}
    for group, names in (('relationships', app['relationships'].values()), ('dev', app['dev'])):
        for name in dict.fromkeys(names):
            if name not in known[group]:
                sys.exit(f'app.yml: {group}: {name} lokálně není, umím: {", ".join(known[group])}')
            known[group][name]()
    # Konzumery fronty bez databáze padají ve smyčce
    if 'postgres' in services:
        services['postgres']['healthcheck'] = {'test': ['CMD', 'pg_isready', '-q', '-h', '127.0.0.1', '-U', 'postgres'],
                                               'interval': '2s', 'timeout': '5s', 'retries': 60}
        depends['postgres'] = {'condition': 'service_healthy'}

    sandbox = {'user': '${USER}', 'pids_limit': 512, 'read_only': True, **HARDENED}
    # Ne `php`: ve sdílené síti local_proxy by ho našel nginx jiného projektu (fastcgi_pass php:9000)
    web = named(
        'php', build={'context': './php', 'args': {
            'PHP_IMAGE': '${PHP_IMAGE}', 'VARIANT': '${PHP_VARIANT}', 'DEV': '1' if local else '0', 'APT_PACKAGES': ' '.join(app['packages'])}},
        restart='always', working_dir='/var/www/html', **sandbox,
        tmpfs=['/tmp:noexec,nosuid,size=1g', '/var/tmp:noexec,nosuid,size=1g'],
        volumes=['${PROJECT_ROOT}:/var/www/html', '../app.yml:/etc/app/app.yml:ro', './php/conf.d:/usr/local/etc/php/conf.d:ro', './tls:/etc/app/tls:ro'],
        ports=[f'{ip}:{port}:{port}' for port in (80, 443, 1420)],
        networks={'default': {'gw_priority': 100, 'aliases': [host for host in os.environ['WEB_HOSTS'].split(',') if host]}},
        env_file='.env', environment=environment)
    if depends:
        web['depends_on'] = depends
    composer = {
        'image': 'appsdevteam/php:${PHP_IMAGE}-composer', 'profiles': ['tools'], 'working_dir': '/var/www/html', **sandbox,
        'tmpfs': ['/tmp:nosuid,size=512m'], 'volumes': ['${PROJECT_ROOT}:/var/www/html'],
        # Bez hodnoty = převezme se ze shellu, jen když je nastavena (make sbom)
        'environment': ['COMPOSER_ROOT_VERSION']}

    class Dumper(yaml.SafeDumper):
        def ignore_aliases(self, data):
            return True

    print('# Generuje make config z app.yml (adt/make), neupravovat')
    print(yaml.dump({'services': {'app': web, 'composer': composer, **services}}, Dumper=Dumper, sort_keys=False, allow_unicode=True, width=200), end='')


main()
