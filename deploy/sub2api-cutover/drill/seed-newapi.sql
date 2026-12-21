-- Synthetic drill data only (security: canary credentials, *@canary.test).
insert into options(key, value) values
  ('ModelRatio', '{"drill-model":1,"claude-sonnet-4-5":1.5}'), ('CompletionRatio', '{"drill-model":2,"claude-sonnet-4-5":5}')
  on conflict (key) do update set value = excluded.value;
insert into channels(id, type, key, status, name, base_url, models, "group", created_time, priority, weight)
  values (1, 1, 'chan-CANARY-mock', 1, 'drill-mock', 'http://mock-upstream', 'drill-model,claude-sonnet-4-5', 'default', extract(epoch from now())::bigint, 0, 0)
  on conflict (id) do nothing;
insert into abilities("group", model, channel_id, enabled, priority, weight) values ('default', 'drill-model', 1, true, 0, 0), ('default', 'claude-sonnet-4-5', 1, true, 0, 0) on conflict do nothing;
insert into users(username, password, display_name, role, status, email, quota, used_quota, request_count, "group", aff_code, created_at)
  select 'drill' || g, '$2a$10$abcdefghijklmnopqrstuuJ4Q5fM0xS0cZ1pQZ0E1wW8cGz3cPZ6e', 'drill' || g, 1, 1, 'drill' || g || '@canary.test', 50000000, 0, 0, 'default', 'drl' || g, extract(epoch from now())::bigint
  from generate_series(1, 3) g on conflict do nothing;
insert into tokens(user_id, key, status, name, created_time, accessed_time, expired_time, remain_quota, unlimited_quota, used_quota, "group")
  select u.id, 'fgauditdrill' || u.username || repeat('x', 30), 1, 'drill key', extract(epoch from now())::bigint, 0, -1, 0, true, 0, 'default'
  from users u where u.username like 'drill%' and not exists (select 1 from tokens t where t.user_id = u.id);
select 'seeded', (select count(*) from users), (select count(*) from tokens), (select count(*) from channels);
