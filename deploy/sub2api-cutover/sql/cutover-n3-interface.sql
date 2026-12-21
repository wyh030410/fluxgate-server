-- N3 verifier interface, version fluxgate-n3/1 (REVERSE-SOURCE-CONTRACT.md §5.2).
-- One file, applied unchanged on both databases. Release and gateway (PR 35,
-- `cutover-replay reconcile`) both pin it by commit and sha256. Any change to a
-- column, type, grant or meaning needs a new version string and a new pin on
-- both sides.
--
-- Prerequisite: the side file has already run. That is sql/reverse-source-t.sql
-- on T (the source) or sql/reverse-source-nold.sql on N-old (the target). Each
-- side file defines the same two staging views:
--   cutover_ro.n3_keys_src  (account_id text, key_ref text, quota bigint, groups text,
--                            revoked boolean, expires_at text)
--   cutover_ro.n3_users_src (account_id text)
-- Run as the database owner, inside the side file's transaction or on its own.
--
-- Columns (what 7fd8690 selects; types are fixed by the casts below):
--   cutover_n3_keys        source_instance text, account_id text, key_ref text,
--                          quota bigint, groups text, revoked boolean,
--                          expires_at text, models text, credential_kind text
--   cutover_n3_users       source_instance text, account_id text, groups text,
--                          concurrency bigint, rpm bigint, subscription text
--   cutover_writer_handoff source_instance text, frozen boolean, handed_off boolean
--   cutover_n3_interface   version text, source_instance text
-- Meaning:
--   source_instance  always 'fluxgate-sub2api-t'
--   account_id       user_ref: 'n:<N-old users.id>' for imported customers,
--                    't:<T users.id>' for customers registered on T (contract §2)
--   key_ref          md5 of the canonical key value (T key without a leading 'sk-';
--                    custom keys verbatim). Never the key itself.
--   quota            remaining units (N-old units, 500000 = 1 USD); unlimited is
--                    9223372036854775807
--   groups           group name of the key ('' none)
--   revoked          disabled, revoked or deleted
--   expires_at       epoch seconds as text, '-1' = never
--   models, credential_kind, user groups, concurrency, rpm, subscription:
--                    fixed '-' / 0 on both sides. N-old cannot hold them; release
--                    checks them itself (t-user-fixed, n-fixed).
--   frozen           true only while the handover state is new_frozen
--                    (cutover_ro.handover_state, written by rollback.sh right
--                    before it calls the verifier)
--   handed_off       always false. Release never lets the tool complete a handoff.
-- Grants: SELECT on the four views to cutover_reverse_ro only. No other role gets
-- anything here, and the role gets nothing else (see the privilege assertions in
-- sql/reverse-privileges-check.sql).
create schema if not exists cutover_ro;
create table if not exists cutover_ro.handover_state (
  source_instance text primary key, state text not null, handover_id text not null, at timestamptz not null default now());

create or replace view cutover_ro.cutover_n3_keys as
select 'fluxgate-sub2api-t'::text as source_instance, s.account_id::text as account_id, s.key_ref::text as key_ref,
       s.quota::bigint as quota, s.groups::text as groups, s.revoked::boolean as revoked, s.expires_at::text as expires_at,
       '-'::text as models, '-'::text as credential_kind
  from cutover_ro.n3_keys_src s;

create or replace view cutover_ro.cutover_n3_users as
select 'fluxgate-sub2api-t'::text as source_instance, s.account_id::text as account_id, '-'::text as groups,
       0::bigint as concurrency, 0::bigint as rpm, '-'::text as subscription
  from cutover_ro.n3_users_src s;

create or replace view cutover_ro.cutover_writer_handoff as
select h.source_instance::text as source_instance, (h.state = 'new_frozen')::boolean as frozen, false::boolean as handed_off
  from cutover_ro.handover_state h;

create or replace view cutover_ro.cutover_n3_interface as
select 'fluxgate-n3/1'::text as version, 'fluxgate-sub2api-t'::text as source_instance;
comment on view cutover_ro.cutover_n3_interface is 'fluxgate-n3/1';

do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'cutover_reverse_ro') then
    create role cutover_reverse_ro login nosuperuser nocreatedb nocreaterole noinherit;
  end if;
end $$;
alter role cutover_reverse_ro set default_transaction_read_only = on;
alter role cutover_reverse_ro set search_path = cutover_ro;
revoke all on all tables in schema cutover_ro from cutover_reverse_ro;
revoke all on schema cutover_ro from public;
grant usage on schema cutover_ro to cutover_reverse_ro;
grant select on cutover_ro.cutover_n3_keys, cutover_ro.cutover_n3_users, cutover_ro.cutover_writer_handoff,
                cutover_ro.cutover_n3_interface to cutover_reverse_ro;
