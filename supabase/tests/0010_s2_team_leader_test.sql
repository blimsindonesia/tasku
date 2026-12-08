-- Tasku S2 / 0010 test
-- Jalankan SETELAH migrasi 0010 ter-apply di prod.
-- Idempotent: prefix unik per run; re-run aman (pola S1).

DO $$ -- R-leader-unique: unique index mencegah 2 leader di 1 tim
DECLARE c uuid; sa uuid; m1 uuid; m2 uuid; tm1 uuid; tm2 uuid; s text;
BEGIN
  s := 's2-' || substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-lead-' || s);
  select id into c from companies where name = 'ft-lead-' || s;

  sa := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (sa, s || '-sa@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (sa, c, 'system_admin');

  m1 := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (m1, s || '-m1@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (m1, c, 'pm');

  m2 := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (m2, s || '-m2@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (m2, c, 'member');

  -- Insert team company-level
  insert into team_members (company_id, project_id, team, user_id, is_leader)
  values (c, null, 'TeamA-' || s, m1, true)
  returning id into tm1;

  -- Insert team member kedua, is_leader=true → unique index tolak
  BEGIN
    insert into team_members (company_id, project_id, team, user_id, is_leader)
    values (c, null, 'TeamA-' || s, m2, true);
    RAISE EXCEPTION 'FAIL R-leader-unique: 2 leader di tim yang sama lolos';
  EXCEPTION WHEN unique_violation THEN
    -- OK
  END;
END $$;

DO $$ -- R-leader-rpc: set_team_leader butuh CAN_MANAGE_TEAM; unique index enforce 1 leader
DECLARE c uuid; sa uuid; pm uuid; m1 uuid; m2 uuid; tm1 uuid; tm2 uuid; s text;
BEGIN
  s := 's2-' || substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-leadrpc-' || s);
  select id into c from companies where name = 'ft-leadrpc-' || s;

  sa := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (sa, s || '-sa2@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (sa, c, 'system_admin');

  pm := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (pm, s || '-pm@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (pm, c, 'pm');

  m1 := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (m1, s || '-m1b@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (m1, c, 'member');

  m2 := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (m2, s || '-m2b@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (m2, c, 'member');

  insert into team_members (company_id, project_id, team, user_id, is_leader)
  values (c, null, 'TeamB-' || s, m1, false)
  returning id into tm1;

  insert into team_members (company_id, project_id, team, user_id, is_leader)
  values (c, null, 'TeamB-' || s, m2, false)
  returning id into tm2;

  set local role authenticated;

  -- member (no CAN_MANAGE_TEAM) panggil set_team_leader → ditolak
  perform set_config('request.jwt.claims', json_build_object('sub', m1)::text, true);
  BEGIN
    perform set_team_leader(tm1, true);
    RAISE EXCEPTION 'FAIL R-leader-rpc: member bisa set leader';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-leader-rpc%' THEN RAISE; END IF;
  END;

  -- pm (CAN_MANAGE_TEAM) set leader m1 → OK
  perform set_config('request.jwt.claims', json_build_object('sub', pm)::text, true);
  perform set_team_leader(tm1, true);
  IF not exists (select 1 from team_members where id = tm1 and is_leader = true)
  THEN RAISE EXCEPTION 'FAIL R-leader-rpc: m1 tidak jadi leader'; END IF;

  -- pm set leader m2 (sama tim) → unique index tolak (sudah ada leader)
  BEGIN
    perform set_team_leader(tm2, true);
    RAISE EXCEPTION 'FAIL R-leader-rpc: 2 leader lewat RPC lolos';
  EXCEPTION WHEN unique_violation THEN
    -- OK: unique index blocks second leader
    NULL;
  END;

  -- pm unset leader m1 → OK
  perform set_team_leader(tm1, false);
  IF not exists (select 1 from team_members where id = tm1 and is_leader = false)
  THEN RAISE EXCEPTION 'FAIL R-leader-rpc: unset leader gagal'; END IF;

  set local role postgres;
END $$;

DO $$ -- R-assignee-validate: trigger tolak assign ke luar tim
DECLARE c uuid; sa uuid; pm uuid; m1 uuid; m2 uuid; m3 uuid; proj uuid; task_id uuid; tm1 uuid; s text;
BEGIN
  s := 's2-' || substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-assign-' || s);
  select id into c from companies where name = 'ft-assign-' || s;

  sa := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (sa, s || '-sa3@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (sa, c, 'system_admin');

  pm := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (pm, s || '-pm2@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (pm, c, 'pm');

  m1 := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (m1, s || '-m1c@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (m1, c, 'member');

  m2 := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (m2, s || '-m2c@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (m2, c, 'member');

  m3 := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (m3, s || '-m3c@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (m3, c, 'member');

  insert into projects (company_id, name, created_by) values (c, 'Proj-' || s, pm);
  select id into proj from projects where company_id = c;

  -- Project team A: m1 leader, m2 member
  insert into team_members (company_id, project_id, team, user_id, is_leader)
  values (c, proj, 'TeamA-' || s, m1, true)
  returning id into tm1;
  insert into team_members (company_id, project_id, team, user_id, is_leader)
  values (c, proj, 'TeamA-' || s, m2, false);

  -- Project team B: m3 member (different team)
  insert into team_members (company_id, project_id, team, user_id, is_leader)
  values (c, proj, 'TeamB-' || s, m3, false);

  -- pm create task, assign ke m1 (team A leader)
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', pm)::text, true);
  insert into tasks (project_id, title, assignee_id, team_ref, status)
  values (proj, 'Task assign test', m1, tm1, 'todo')
  returning id into task_id;

  -- pm (CAN_ASSIGN_TASK) update assignee ke m2 (same team) → OK
  update tasks set assignee_id = m2 where id = task_id;
  IF not exists (select 1 from tasks where id = task_id and assignee_id = m2)
  THEN RAISE EXCEPTION 'FAIL R-assignee-validate: assign ke same team gagal'; END IF;

  -- pm update assignee ke m3 (different team) → FAIL trigger
  BEGIN
    update tasks set assignee_id = m3 where id = task_id;
    RAISE EXCEPTION 'FAIL R-assignee-validate: assign ke different team lolos';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-assignee-validate%' THEN RAISE; END IF;
  END;

  -- unassign (NULL) → OK
  update tasks set assignee_id = NULL where id = task_id;
  IF not exists (select 1 from tasks where id = task_id and assignee_id IS NULL)
  THEN RAISE EXCEPTION 'FAIL R-assignee-validate: unassign gagal'; END IF;

  -- non-leader member (m2) coba assign task → RLS tasks_update tolak.
  -- Catatan gotcha: UPDATE yang ditolak RLS SILENT (0 baris ter-update),
  -- BUKAN exception — jadi verifikasi dengan cek state baris setelahnya.
  perform set_config('request.jwt.claims', json_build_object('sub', m2)::text, true);
  update tasks set assignee_id = m1 where id = task_id;
  IF exists (select 1 from tasks where id = task_id and assignee_id = m1)
  THEN RAISE EXCEPTION 'FAIL R-assignee-validate: non-leader assign lolos'; END IF;

  set local role postgres;
END $$;

DO $$ -- R-notif-team: task_created_notify insert notify_events target_role='channel_members'
DECLARE c uuid; pm uuid; proj uuid; task_id uuid; s text;
BEGIN
  s := 's2-' || substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-notif-' || s);
  select id into c from companies where name = 'ft-notif-' || s;

  pm := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (pm, s || '-pm3@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (pm, c, 'pm');

  insert into projects (company_id, name, created_by) values (c, 'ProjNotif-' || s, pm);
  select id into proj from projects where company_id = c;

  insert into team_members (company_id, project_id, team, user_id, is_leader)
  values (c, proj, 'NotifTeam-' || s, pm, true);

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', pm)::text, true);

  -- Task DENGAN assignee → trigger task_created_notify (0003) insert
  -- notify_events event_type='task_created', target_user_id = assignee.
  insert into tasks (project_id, title, assignee_id, status)
  values (proj, 'Task notif test', pm, 'todo')
  returning id into task_id;

  set local role postgres;

  -- Cek notify_events row dibuat (tabel ini service_role-only → baca sebagai postgres)
  IF not exists (
    select 1 from notify_events
    where event_type = 'task_created'
      and target_user_id = pm
      and payload->>'task_id' = task_id::text
      and payload->>'project_id' = proj::text
  ) THEN
    RAISE EXCEPTION 'FAIL R-notif-team: notify_events row task_created tidak dibuat / salah payload';
  END IF;
END $$;

-- ============ cleanup (m5): buang residu test run ini & run sebelumnya ============
DO $$
BEGIN
  -- notify_events tidak cascade dari companies (company_id tanpa FK).
  delete from notify_events
  where company_id in (select id from companies where name like '%s2-%');
  delete from email_outbox where to_email like 's2-%';
  -- companies cascade → projects, tasks, team_members, company_members.
  delete from companies where name like '%s2-%';
  -- auth.users cascade → device_tokens.
  delete from auth.users where email like 's2-%';
END $$;

SELECT '0010 s2 tests passed' AS result;