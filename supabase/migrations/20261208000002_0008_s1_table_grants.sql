-- Tasku S1 / 0008 — GRANT tabel ke authenticated & service_role
-- Temuan S1: TIDAK ADA GRANT tabel sama sekali untuk
-- authenticated/anon/service_role (information_schema.table_privileges = 0 baris).
-- Konsekuensi (gap S0 yang tidak terdeteksi):
--   1. Flutter (PostgREST → role authenticated): SEMUA from('...').select() gagal
--      "permission denied" sebelum RLS sempat dievaluasi.
--   2. Edge function (service_role): tidak bisa baca tulis apa pun di public.
-- RLS tetap lapisan enforcement; GRANT di sini hanya membuka pintu tabel,
-- barisnya tetap difilter policy (pola policy 0001: semua `to authenticated`).

-- ============ authenticated: SELECT semua tabel tenant ============
-- (anon sengaja TANPA grant: belum ada anon policy; pre-auth tidak akses data tenant)

grant select on
  companies, company_members, user_profiles, roles, company_domains,
  company_invites, projects, team_members, tasks, client_requests,
  task_activity, chat_channels, chat_messages, chat_mutes,
  file_uploads, subscriptions, device_tokens
to authenticated;

-- write grants PERSIS sesuai policy RLS 0001 (hanya operasi yang punya policy)

-- companies: update saja (insert company = via RPC create_company definer)
grant update on companies to authenticated;

-- user_profiles: update saja (insert via trigger definer)
grant update on user_profiles to authenticated;

-- roles, company_domains, company_invites: CRUD penuh (policy ada utk 4 operasi)
grant insert, update, delete on roles to authenticated;
grant insert, update, delete on company_domains to authenticated;
grant insert, update, delete on company_invites to authenticated;

-- projects: insert + update (archive) — delete tidak ada policy
grant insert, update on projects to authenticated;

-- team_members: CRUD penuh
grant insert, update, delete on team_members to authenticated;

-- tasks: CRUD penuh (policy delete ada)
grant insert, update, delete on tasks to authenticated;

-- client_requests: insert + update (keputusan PM) — delete tidak ada policy
grant insert, update on client_requests to authenticated;

-- chat_channels: CRUD penuh
grant insert, update, delete on chat_channels to authenticated;

-- chat_messages: insert saja
grant insert on chat_messages to authenticated;

-- chat_mutes: insert + delete (user kelola mute sendiri)
grant insert, delete on chat_mutes to authenticated;

-- file_uploads: insert saja
grant insert on file_uploads to authenticated;

-- device_tokens: insert + delete (user kelola token device-nya sendiri)
grant insert, delete on device_tokens to authenticated;

-- ============ service_role: ALL (edge functions + pg_cron pipeline) ============

grant all on
  companies, company_members, user_profiles, roles, company_domains,
  company_invites, projects, team_members, tasks, client_requests,
  task_activity, chat_channels, chat_messages, chat_mutes,
  file_uploads, subscriptions, notify_events, device_tokens,
  email_outbox, system_configs
to service_role;

-- ============ tabel masa depan (sprint 2+) ============
-- Ikuti perilaku default cloud Supabase agar tabel hasil migration baru
-- otomatis reachable (RLS tetap guard baris-nya). Owner tabel via CLI = postgres.
-- anon TIDAK dimasukkan (kebijakan: anon tanpa grant selamanya).

alter default privileges for role postgres in schema public
  grant select, insert, update, delete on tables to authenticated, service_role;
