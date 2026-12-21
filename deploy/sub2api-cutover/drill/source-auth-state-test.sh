#!/bin/sh
# DRILL ONLY. Isolated test of sql/source-auth-state-nold.sql (DRAFT): a throwaway
# postgres:15 with --network none, a minimal copy of the N-old auth tables (no real
# data), then destroyed. Run inside the drill WSL distro: sh drill/source-auth-state-test.sh
set -u
C=fgcut95-authtest
V=$(cd "$(dirname "$0")/.." && pwd)/sql/source-auth-state-nold.sql
docker rm -f $C >/dev/null 2>&1
docker run -d --name $C --network none -e POSTGRES_PASSWORD=x -e POSTGRES_DB=new-api postgres:15 >/dev/null
for i in $(seq 1 40); do docker exec $C pg_isready -U postgres -d new-api >/dev/null 2>&1 && break; sleep 1; done
sleep 2
q() { docker exec -i $C psql -U postgres -d new-api -v ON_ERROR_STOP=1 -qAt "$@"; }
q <<'SQL'
create table users (id bigserial primary key, username text, password text not null, status bigint default 1, email text,
  github_id text, discord_id text, oidc_id text, wechat_id text, telegram_id text, linux_do_id text,
  deleted_at timestamptz, auth_version bigint not null default 1);
create table options (key text primary key, value text);
create table two_fas (id bigserial primary key, user_id bigint not null unique, secret varchar not null, is_enabled boolean,
  failed_attempts bigint default 0, locked_until timestamptz, last_used_at timestamptz, created_at timestamptz, updated_at timestamptz, deleted_at timestamptz);
create table passkey_credentials (id bigserial primary key, user_id bigint not null unique, credential_id varchar not null unique, public_key text not null, deleted_at timestamptz);
create table custom_oauth_providers (id bigserial primary key, name varchar not null, slug varchar not null, enabled boolean default false);
create table user_oauth_bindings (id bigserial primary key, user_id bigint not null, provider_id bigint not null, provider_user_id varchar not null,
  unique (user_id, provider_id), unique (provider_id, provider_user_id));
create table external_identity_claims (id bigserial primary key, provider varchar not null, subject varchar not null, user_id bigint not null,
  unique (provider, user_id), unique (provider, subject));
create role cutover_import_ro login password 'x';
insert into users (id, username, password, status, deleted_at, github_id) values
 (1,'u1','h',1,null,null),(2,'u2','h',2,null,null),(3,'u3','h',1,now(),null),(4,'u4','',1,null,'gh4'),
 (5,'u5','',1,null,null),(6,'u6','h',1,null,null),(7,'u7','h',1,null,null),(8,'u8','h',1,null,null),
 (9,'u9','h',1,null,null),(10,'u10','',1,null,null),(11,'u11','h',null,null,null),(12,'u12','',1,null,null),(13,'u13','h',1,null,'gh13');
insert into custom_oauth_providers (id,name,slug,enabled) values (1,'p1','p1',null),(2,'p2','p2',true);
insert into user_oauth_bindings (user_id, provider_id, provider_user_id) values (5,1,'s5'),(13,2,'s13'),(13,1,'s13b');
insert into two_fas (user_id, secret, is_enabled, locked_until, deleted_at) values
 (6,'SECRET6',true,null,null),(7,'SECRET7',true,null,now()),(8,'SECRET8',true,now()+interval '1 hour',null);
insert into passkey_credentials (user_id, credential_id, public_key) values (9,'cred9','pk9');
insert into external_identity_claims (provider, subject, user_id) values ('x',  'sub10', 10);
SQL
echo "== apply"; q -f - < $V; echo "apply_exit=$?"
show() { q -F'|' -c "select user_id, account_enabled, soft_deleted, has_password, password_login_switch, password_eligible, totp_enabled, totp_locked, passkey_enrolled, oauth_bindings, oauth_state_known, oauth_only, oauth_login_available from cutover_source_auth_state order by user_id" | sed 's/^/  /'; }
echo "== columns"; q -c "select string_agg(column_name||':'||data_type, ' ' order by ordinal_position) from information_schema.columns where table_name='cutover_source_auth_state'"
echo "== option row absent (PasswordLoginEnabled default true)"; show
echo "== uniqueness: rows|distinct user_id|users"; q -c "select (select count(*) from cutover_source_auth_state),(select count(distinct user_id) from cutover_source_auth_state),(select count(*) from users)"
echo "== PasswordLoginEnabled='garbage'"; q -c "insert into options values ('PasswordLoginEnabled','garbage')"; show
echo "== PasswordLoginEnabled='false', GitHubOAuthEnabled='true'"; q -c "update options set value='false' where key='PasswordLoginEnabled'; insert into options values ('GitHubOAuthEnabled','true')"; show
echo "== GitHubOAuthEnabled='1' (unreadable)"; q -c "update options set value='1' where key='GitHubOAuthEnabled'"; show
echo "== secrets in view output (SECRET|pk9|cred9|sub10|gh4|s13): $(q -c "select count(*) from cutover_source_auth_state t where t::text ~ '(SECRET|pk9|cred9|sub10|gh4|s13)'")"
echo "== role with SELECT on the view only"
docker exec $C psql -U cutover_import_ro -h 127.0.0.1 -d new-api -qAt -c "select count(*) from cutover_source_auth_state" 2>&1 | sed 's/^/  view: /'
q -c "revoke all on all tables in schema public from cutover_import_ro; grant select on cutover_source_auth_state to cutover_import_ro"
docker exec -e PGPASSWORD=x $C psql -U cutover_import_ro -h 127.0.0.1 -d new-api -qAt -c "select count(*) from cutover_source_auth_state" 2>&1 | sed 's/^/  view: /'
docker exec -e PGPASSWORD=x $C psql -U cutover_import_ro -h 127.0.0.1 -d new-api -qAt -c "select count(*) from two_fas" 2>&1 | sed 's/^/  two_fas: /'
echo "== gateway query"; q -c "select password_eligible, totp_enabled, oauth_only from cutover_source_auth_state where source_instance='fluxgate-newapi-n-old' and user_id=1"
echo "== destroy"; docker rm -f $C >/dev/null && echo "removed $C"; docker ps -a --format '{{.Names}}' | grep -c authtest
