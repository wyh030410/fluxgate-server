#!/bin/sh
# Runs once, on the first start of an empty postgres volume (docker-entrypoint-initdb.d).
# Creates the application role `sub2api` (LOGIN, not superuser, cannot create roles or
# databases) and the database `sub2api` owned by it. The app never gets the superuser.
# Also the backup role `sub2api_backup`: LOGIN without a password (only the container's local
# socket, used by ops/backup.sh through docker exec), read-only through pg_read_all_data.
# pg_trgm, which two migrations try best-effort, is a trusted extension, so the owner
# may create it.
set -eu
: "${APP_DB_PASSWORD:?}"
psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d postgres <<'SQL'
\getenv pw APP_DB_PASSWORD
create role sub2api login nosuperuser nocreatedb nocreaterole noreplication nobypassrls password :'pw';
create database sub2api owner sub2api;
revoke all on database sub2api from public;
grant connect, temporary on database sub2api to sub2api;
create role sub2api_backup login nosuperuser nocreatedb nocreaterole noreplication nobypassrls in role pg_read_all_data;
grant connect on database sub2api to sub2api_backup;
SQL
psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d sub2api <<'SQL'
revoke create on schema public from public;
alter schema public owner to sub2api;
SQL
