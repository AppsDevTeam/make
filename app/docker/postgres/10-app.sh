#!/bin/sh
# Při prvním startu (prázdný datadir): role a databáze aplikace, superuser postgres jen přes socket
# v kontejneru - image ho jinak pouští po síti s POSTGRES_PASSWORD (pg_hba bere první shodný řádek)
set -eu
sed -i '1i host all postgres all reject' "$PGDATA/pg_hba.conf"
psql -v ON_ERROR_STOP=1 -U postgres -v user="$POSTGRES_APP_USER" -v pass="$POSTGRES_APP_PASSWORD" -v db="$POSTGRES_APP_DB" <<'SQL'
CREATE ROLE :"user" LOGIN PASSWORD :'pass';
CREATE DATABASE :"db" OWNER :"user";
SQL
