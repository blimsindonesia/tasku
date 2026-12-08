-- Tasku S2 / 0011 test
-- Jalankan SETELAH migrasi 0011 + 0013 ter-apply di prod.
-- Idempotent: prefix unik per run; re-run aman (pola S1/0010).
-- Gotcha: UPDATE/INSERT yang ditolak RLS itu SILENT → verifikasi state baris.

DO $$ -- R-create-team: create_team butuh CAN_MANAGE_TEAM + guard
DECLARE
  c uuid; sa uuid; pm uuid; mem uuid; out uuid;
  proj uuid; v_id uuid; s text;
BEGIN
  s := 's2-' || substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-team-' || s);
  select id into c from companies where name = 'ft-team-' || s;

  sa := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (sa, s || '-sa@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (sa, c, 'system_admin');

  pm := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (pm, s || '-pm@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (pm, c, 'pm');

  mem := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (mem, s || '-mem@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (mem, c, 'member');

  -- outsider: ada di auth.users, TIDAK member company
  out := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (out, s || '-out@test.invalid', 'x', '{}'::jsonb, false, false);

  insert into projects (company_id, name, created_by) values (c, 'Proj-' || s, pm);
  select id into proj from projects where company_id = c;

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', pm)::text, true);

  -- Company team (project NULL) → leader pm
  v_id := create_team('Dev-' || s, null, pm);
  IF not exists (
    select 1 from team_members
    where id = v_id and company_id = c and project_id is null
      and team = 'Dev-' || s and user_id = pm and is_leader
  ) THEN RAISE EXCEPTION 'FAIL R-create-team: company team tidak dibuat dgn leader'; END IF;

  -- Duplicate nama tim di scope yang sama → ditolak
  BEGIN
    perform create_team('Dev-' || s, null, mem);
    RAISE EXCEPTION 'FAIL R-create-team: duplicate team name lolos';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-create-team%' THEN RAISE; END IF;
  END;

  -- Project team (leader = member biasa)
  v_id := create_team('PT-' || s, proj, mem);
  IF not exists (
    select 1 from team_members
    where id = v_id and company_id = c and project_id = proj
      and team = 'PT-' || s and user_id = mem and is_leader
  ) THEN RAISE EXCEPTION 'FAIL R-create-team: project team tidak dibuat'; END IF;

  -- Leader bukan member aktif company → ditolak
  BEGIN
    perform create_team('BadL-' || s, null, out);
    RAISE EXCEPTION 'FAIL R-create-team: leader luar company lolos';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-create-team%' THEN RAISE; END IF;
  END;

  -- Nama kosong → ditolak
  BEGIN
    perform create_team(' ', null, pm);
    RAISE EXCEPTION 'FAIL R-create-team: nama tim kosong lolos';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-create-team%' THEN RAISE; END IF;
  END;

  -- member (tanpa CAN_MANAGE_TEAM) → ditolak
  perform set_config('request.jwt.claims', json_build_object('sub', mem)::text, true);
  BEGIN
    perform create_team('NoPerm-' || s, null, mem);
    RAISE EXCEPTION 'FAIL R-create-team: member bisa buat tim';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-create-team%' THEN RAISE; END IF;
  END;

  set local role postgres;
END $$;

DO $$ -- R-add-remove: add_team_member / remove_team_member + guard
DECLARE
  c uuid; pm uuid; m1 uuid; m2 uuid; out uuid;
  leader_ref uuid; m1_ref uuid; s text;
BEGIN
  s := 's2-' || substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-tam-' || s);
  select id into c from companies where name = 'ft-tam-' || s;

  pm := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (pm, s || '-pm@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (pm, c, 'pm');

  m1 := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (m1, s || '-m1@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (m1, c, 'member');

  m2 := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (m2, s || '-m2@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (m2, c, 'member');

  out := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (out, s || '-out@test.invalid', 'x', '{}'::jsonb, false, false);

  -- Seed team: pm leader
  insert into team_members (company_id, project_id, team, user_id, is_leader)
  values (c, null, 'Ops-' || s, pm, true)
  returning id into leader_ref;

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', pm)::text, true);

  -- add member biasa
  perform add_team_member(leader_ref, m1);
  select id into m1_ref from team_members
  where company_id = c and team = 'Ops-' || s and user_id = m1 and project_id is null;
  IF m1_ref is null THEN RAISE EXCEPTION 'FAIL R-add-remove: add member gagal'; END IF;

  -- add dua kali → ditolak
  BEGIN
    perform add_team_member(leader_ref, m1);
    RAISE EXCEPTION 'FAIL R-add-remove: duplicate member lolos';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-add-remove%' THEN RAISE; END IF;
  END;

  -- make_leader=true saat sudah ada leader → ditolak
  BEGIN
    perform add_team_member(leader_ref, m2, true);
    RAISE EXCEPTION 'FAIL R-add-remove: 2 leader lolos';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-add-remove%' THEN RAISE; END IF;
  END;

  -- add user luar company → ditolak
  BEGIN
    perform add_team_member(leader_ref, out);
    RAISE EXCEPTION 'FAIL R-add-remove: user luar company lolos';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-add-remove%' THEN RAISE; END IF;
  END;

  -- remove leader → ditolak (harus transfer dulu)
  BEGIN
    perform remove_team_member(leader_ref);
    RAISE EXCEPTION 'FAIL R-add-remove: leader bisa dihapus';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-add-remove%' THEN RAISE; END IF;
  END;

  -- remove member biasa → OK
  perform remove_team_member(m1_ref);
  IF exists (select 1 from team_members where id = m1_ref)
  THEN RAISE EXCEPTION 'FAIL R-add-remove: remove member gagal'; END IF;

  -- member (tanpa CAN_MANAGE_TEAM) manage tim → ditolak
  perform set_config('request.jwt.claims', json_build_object('sub', m1)::text, true);
  BEGIN
    perform add_team_member(leader_ref, m2);
    RAISE EXCEPTION 'FAIL R-add-remove: member bisa manage tim';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-add-remove%' THEN RAISE; END IF;
  END;

  set local role postgres;
END $$;

DO $$ -- R-list: list_teams / list_team_members
DECLARE
  c uuid; pm uuid; m1 uuid; m2 uuid;
  proj uuid; ref uuid; n int; v_email text; s text;
BEGIN
  s := 's2-' || substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-tlist-' || s);
  select id into c from companies where name = 'ft-tlist-' || s;

  pm := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (pm, s || '-pm@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (pm, c, 'pm');

  m1 := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (m1, s || '-m1@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (m1, c, 'member');

  m2 := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (m2, s || '-m2@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (m2, c, 'member');

  insert into projects (company_id, name, created_by) values (c, 'Proj-' || s, pm);
  select id into proj from projects where company_id = c;

  -- Company team: 2 member
  insert into team_members (company_id, project_id, team, user_id, is_leader)
  values (c, null, 'CA-' || s, pm, true);
  insert into team_members (company_id, project_id, team, user_id, is_leader)
  values (c, null, 'CA-' || s, m1, false);
  -- Project team: 3 member
  insert into team_members (company_id, project_id, team, user_id, is_leader)
  values (c, proj, 'CP-' || s, pm, true);
  insert into team_members (company_id, project_id, team, user_id, is_leader)
  values (c, proj, 'CP-' || s, m1, false);
  insert into team_members (company_id, project_id, team, user_id, is_leader)
  values (c, proj, 'CP-' || s, m2, false);

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', pm)::text, true);

  -- list_teams(null) → company teams
  IF not exists (
    select 1 from list_teams(null) lt
    where lt.team_name = 'CA-' || s and lt.member_count = 2
      and lt.leader_user_id = pm and lt.project_id is null
  ) THEN RAISE EXCEPTION 'FAIL R-list: list_teams company team salah'; END IF;

  -- list_teams(proj) → project teams
  IF not exists (
    select 1 from list_teams(proj) lt
    where lt.team_name = 'CP-' || s and lt.member_count = 3 and lt.project_id = proj
  ) THEN RAISE EXCEPTION 'FAIL R-list: list_teams project team salah'; END IF;

  -- list_team_members
  select id into ref from team_members
  where company_id = c and team = 'CP-' || s and user_id = pm;
  select count(*) into n from list_team_members(ref);
  IF n <> 3 THEN RAISE EXCEPTION 'FAIL R-list: list_team_members count = % (harus 3)', n; END IF;

  -- leader flag + email terisi (email m1 diketahui dari setup)
  IF not exists (
    select 1 from list_team_members(ref) x
    where x.user_id = pm and x.is_leader
  ) THEN RAISE EXCEPTION 'FAIL R-list: leader tidak ditandai di list_team_members'; END IF;

  v_email := s || '-m1@test.invalid';
  IF not exists (
    select 1 from list_team_members(ref) x
    where x.user_id = m1 and x.email = v_email
  ) THEN RAISE EXCEPTION 'FAIL R-list: email member tidak terbaca'; END IF;

  -- user non-member company → tidak ada akses (active_company NULL)
  perform set_config('request.jwt.claims', json_build_object('sub', c)::text, true);
  IF active_company() is not null
  THEN RAISE EXCEPTION 'FAIL R-list: user tanpa membership dianggap punya active company'; END IF;

  set local role postgres;
END $$;

DO $$ -- R-notif-team: task_created_notify (0013) enqueue event target_role='team_members'
DECLARE
  c uuid; pm uuid; m1 uuid; proj uuid; tm_ref uuid;
  t1 uuid; t2 uuid; t3 uuid; n int; s text;
BEGIN
  s := 's2-' || substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-tno-' || s);
  select id into c from companies where name = 'ft-tno-' || s;

  pm := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (pm, s || '-pm@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (pm, c, 'pm');

  m1 := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (m1, s || '-m1@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (m1, c, 'member');

  insert into projects (company_id, name, created_by) values (c, 'ProjNo-' || s, pm);
  select id into proj from projects where company_id = c;

  insert into team_members (company_id, project_id, team, user_id, is_leader)
  values (c, proj, 'NT-' || s, pm, true)
  returning id into tm_ref;
  insert into team_members (company_id, project_id, team, user_id, is_leader)
  values (c, proj, 'NT-' || s, m1, false);

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', pm)::text, true);

  -- Task 1: team_ref, tanpa assignee → HANYA event team
  insert into tasks (project_id, title, team_ref, status)
  values (proj, 'T1 team', tm_ref, 'todo')
  returning id into t1;

  -- Task 2: team_ref + assignee → 2 event (assignee + team)
  insert into tasks (project_id, title, assignee_id, team_ref, status)
  values (proj, 'T2 both', m1, tm_ref, 'todo')
  returning id into t2;

  -- Task 3: tanpa team_ref, tanpa assignee → tidak ada event
  insert into tasks (project_id, title, status)
  values (proj, 'T3 none', 'todo')
  returning id into t3;

  set local role postgres;

  -- T1: 1 event team_members dgn payload benar
  select count(*) into n from notify_events
  where company_id = c and event_type = 'task_created'
    and target_role = 'team_members'
    and payload->>'task_id' = t1::text
    and payload->>'team_ref' = tm_ref::text
    and payload->>'project_id' = proj::text;
  IF n <> 1 THEN RAISE EXCEPTION 'FAIL R-notif-team: T1 team event = % (harus 1)', n; END IF;

  -- T2: 1 event team + 1 event assignee
  select count(*) into n from notify_events
  where company_id = c and event_type = 'task_created'
    and target_role = 'team_members'
    and payload->>'task_id' = t2::text;
  IF n <> 1 THEN RAISE EXCEPTION 'FAIL R-notif-team: T2 team event = % (harus 1)', n; END IF;
  select count(*) into n from notify_events
  where company_id = c and event_type = 'task_created'
    and target_user_id = m1
    and payload->>'task_id' = t2::text;
  IF n <> 1 THEN RAISE EXCEPTION 'FAIL R-notif-team: T2 assignee event = % (harus 1)', n; END IF;

  -- T3: tidak ada event
  IF exists (
    select 1 from notify_events
    where company_id = c and payload->>'task_id' = t3::text
  ) THEN RAISE EXCEPTION 'FAIL R-notif-team: T3 (tanpa team/assignee) tetap bikin event'; END IF;

END $$;

-- ============ cleanup: buang residu test run ini & run sebelumnya ============
DO $$
BEGIN
  -- notify_events tidak cascade dari companies (company_id tanpa FK).
  delete from notify_events
  where company_id in (select id from companies where name like '%s2-%');
  delete from companies where name like '%s2-%';
  delete from auth.users where email like 's2-%';
END $$;

SELECT '0011 s2 tests passed' AS result;
