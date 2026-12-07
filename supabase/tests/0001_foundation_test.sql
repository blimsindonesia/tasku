-- Tasku S0 / 0001 foundation test
-- Jalankan SETELAH migrasi 0001 ter-apply. Tiap DO block melempar exception saat gagal.
-- Ruling: test RLS dijalankan dengan `set local role authenticated` agar policy benar-benar dievaluasi
-- (koneksi test biasanya superuser yang bypass RLS).

DO $$ -- T1: 19 tabel foundation ada
DECLARE n int;
BEGIN
  select count(*) into n from information_schema.tables
  where table_schema = 'public' and table_name in (
    'companies','company_members','company_domains','roles','user_profiles','company_invites',
    'projects','team_members','tasks','client_requests','task_activity','chat_channels',
    'chat_messages','chat_mutes','file_uploads','subscriptions','notify_events','device_tokens','email_outbox'
  );
  IF n <> 19 THEN
    RAISE EXCEPTION 'FAIL T1: expected 19 foundation tables, found %', n;
  END IF;
END $$;

DO $$ -- T2: unique partial index 1-active-membership
BEGIN
  IF NOT EXISTS (select 1 from pg_indexes where indexname = 'one_active_membership') THEN
    RAISE EXCEPTION 'FAIL T2: one_active_membership missing';
  END IF;
END $$;

DO $$ -- T3: RLS enabled di semua tabel foundation
DECLARE n int;
BEGIN
  select count(*) into n from pg_tables t
  join pg_class c on c.relname = t.tablename
  where t.schemaname = 'public'
    and t.tablename in (
    'companies','company_members','company_domains','roles','user_profiles','company_invites',
    'projects','team_members','tasks','client_requests','task_activity','chat_channels',
    'chat_messages','chat_mutes','file_uploads','subscriptions','notify_events','device_tokens','email_outbox'
  )
  and c.relrowsecurity = false;
  IF n > 0 THEN
    RAISE EXCEPTION 'FAIL T3: % tabel foundation belum enable RLS', n;
  END IF;
END $$;

DO $$ -- T4: matrix built-in — pm
DECLARE c uuid; u uuid;
BEGIN
  insert into companies (name) values ('ft-pm-corp');
  select id into c from companies where name = 'ft-pm-corp';
  insert into auth.users (email, encrypted_password, raw_user_meta_data)
  values ('pm@ft-pm.test', 'x', '{}'::jsonb);
  select id into u from auth.users where email = 'pm@ft-pm.test';
  insert into company_members (user_id, company_id, role) values (u, c, 'pm');
  perform set_config('request.jwt.claims', json_build_object('sub', u)::text, true);
  IF has_perm('CAN_APPROVE_TASK') = false THEN
    RAISE EXCEPTION 'FAIL T4: pm seharusnya punya CAN_APPROVE_TASK';
  END IF;
  IF has_perm('CAN_MANAGE_USER') = true THEN
    RAISE EXCEPTION 'FAIL T4: pm TIDAK boleh punya CAN_MANAGE_USER';
  END IF;
END $$;

DO $$ -- T5: matrix built-in — member
DECLARE c uuid; u uuid;
BEGIN
  insert into companies (name) values ('ft-member-corp');
  select id into c from companies where name = 'ft-member-corp';
  insert into auth.users (email, encrypted_password, raw_user_meta_data)
  values ('member@ft-member.test', 'x', '{}'::jsonb);
  select id into u from auth.users where email = 'member@ft-member.test';
  insert into company_members (user_id, company_id, role) values (u, c, 'member');
  perform set_config('request.jwt.claims', json_build_object('sub', u)::text, true);
  IF has_perm('CAN_CREATE_TASK') = false THEN
    RAISE EXCEPTION 'FAIL T5: member seharusnya punya CAN_CREATE_TASK';
  END IF;
  IF has_perm('CAN_CREATE_PROJECT') = true THEN
    RAISE EXCEPTION 'FAIL T5: member TIDAK boleh punya CAN_CREATE_PROJECT';
  END IF;
END $$;

DO $$ -- T6: matrix built-in — guest = semua false
DECLARE c uuid; u uuid;
BEGIN
  insert into companies (name) values ('ft-guest-corp');
  select id into c from companies where name = 'ft-guest-corp';
  insert into auth.users (email, encrypted_password, raw_user_meta_data)
  values ('guest@ft-guest.test', 'x', '{}'::jsonb);
  select id into u from auth.users where email = 'guest@ft-guest.test';
  insert into company_members (user_id, company_id, role) values (u, c, 'guest');
  perform set_config('request.jwt.claims', json_build_object('sub', u)::text, true);
  IF has_perm('CAN_CREATE_TASK') = true THEN
    RAISE EXCEPTION 'FAIL T6: guest TIDAK boleh punya permission internal';
  END IF;
END $$;

DO $$ -- T7: custom role lookup
DECLARE c uuid; u uuid;
BEGIN
  insert into companies (name) values ('ft-custom-corp');
  select id into c from companies where name = 'ft-custom-corp';
  insert into roles (company_id, name, permissions)
  values (c, 'reviewer', '{CAN_VIEW_REPORTS,CAN_APPROVE_TASK}');
  insert into auth.users (email, encrypted_password, raw_user_meta_data)
  values ('custom@ft-custom.test', 'x', '{}'::jsonb);
  select id into u from auth.users where email = 'custom@ft-custom.test';
  insert into company_members (user_id, company_id, role) values (u, c, 'reviewer');
  perform set_config('request.jwt.claims', json_build_object('sub', u)::text, true);
  IF has_perm('CAN_VIEW_REPORTS') = false THEN
    RAISE EXCEPTION 'FAIL T7: custom role reviewer seharusnya punya CAN_VIEW_REPORTS';
  END IF;
  IF has_perm('CAN_ASSIGN_TASK') = true THEN
    RAISE EXCEPTION 'FAIL T7: custom role reviewer TIDAK boleh punya CAN_ASSIGN_TASK';
  END IF;
END $$;

DO $$ -- T8: invariant 1-active-company
DECLARE c1 uuid; c2 uuid; u uuid;
BEGIN
  insert into companies (name) values ('ft-act1-corp');
  insert into companies (name) values ('ft-act2-corp');
  select id into c1 from companies where name = 'ft-act1-corp';
  select id into c2 from companies where name = 'ft-act2-corp';
  insert into auth.users (email, encrypted_password, raw_user_meta_data)
  values ('act@ft-act.test', 'x', '{}'::jsonb);
  select id into u from auth.users where email = 'act@ft-act.test';
  insert into company_members (user_id, company_id, role) values (u, c1, 'member');
  BEGIN
    insert into company_members (user_id, company_id, role) values (u, c2, 'member');
    RAISE EXCEPTION 'FAIL T8: membership aktif kedua TIDAK ditolak (invariant 1:1 rusak)';
  EXCEPTION WHEN unique_violation THEN
    -- perilaku benar
  END;
END $$;

DO $$ -- T9: RLS cross-tenant di tasks (jalankan sebagai role authenticated)
DECLARE c1 uuid; c2 uuid; a uuid; b uuid; p1 uuid; n int;
BEGIN
  insert into companies (name) values ('ft-rls-corp-a');
  insert into companies (name) values ('ft-rls-corp-b');
  select id into c1 from companies where name = 'ft-rls-corp-a';
  select id into c2 from companies where name = 'ft-rls-corp-b';
  insert into auth.users (email, encrypted_password, raw_user_meta_data)
  values ('a@ft-rls.test', 'x', '{}'::jsonb), ('b@ft-rls.test', 'x', '{}'::jsonb);
  select id into a from auth.users where email = 'a@ft-rls.test';
  select id into b from auth.users where email = 'b@ft-rls.test';
  insert into company_members (user_id, company_id, role) values (a, c1, 'pm'), (b, c2, 'pm');
  insert into projects (company_id, name, created_by) values (c1, 'ft-rls-project', a) returning id into p1;
  insert into tasks (project_id, title) values (p1, 'ft-rls-task');

  set local role authenticated;
  perform set_config('request.jwt.role', 'authenticated', true);

  -- user B (company lain) tidak boleh melihat task apa pun
  perform set_config('request.jwt.claims', json_build_object('sub', b)::text, true);
  select count(*) into n from tasks;
  IF n <> 0 THEN
    RAISE EXCEPTION 'FAIL T9: user B melihat % task lintas company (lubang RLS)', n;
  END IF;

  -- user A melihat tepat 1 task company-nya
  perform set_config('request.jwt.claims', json_build_object('sub', a)::text, true);
  select count(*) into n from tasks;
  IF n <> 1 THEN
    RAISE EXCEPTION 'FAIL T9: user A seharusnya melihat 1 task, melihat %', n;
  END IF;
END $$;

SELECT '0001 foundation tests passed' AS result;
