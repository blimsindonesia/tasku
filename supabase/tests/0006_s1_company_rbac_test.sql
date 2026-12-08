-- Tasku S1 / 0006 test
-- Jalankan SETELAH migrasi 0006 ter-apply di prod.
-- Idempotent: prefix unik per run; re-run aman (pola 0005).

DO $$ -- R-roles: nama built-in ditolak constraint; role in-use tidak bisa dihapus
DECLARE c uuid; u uuid; s text;
BEGIN
  s := 's1-' || substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-' || s);
  select id into c from companies where name = 'ft-' || s;

  BEGIN
    insert into roles (company_id, name, permissions) values (c, 'pm', '{}');
    RAISE EXCEPTION 'FAIL R-roles: nama role built-in "pm" dapat dibuat';
  EXCEPTION WHEN check_violation THEN
    null;
  END;

  insert into roles (company_id, name, permissions)
  values (c, 'analyst-' || s, '{CAN_VIEW_REPORTS}');

  u := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (u, s || '-r@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role, status)
  values (u, c, 'analyst-' || s, 'active');

  BEGIN
    delete from roles where company_id = c and name = 'analyst-' || s;
    RAISE EXCEPTION 'FAIL R-roles: role in-use berhasil dihapus';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-roles%' THEN RAISE; END IF;
  END;

  -- role unused boleh dihapus
  insert into roles (company_id, name, permissions) values (c, 'unused-' || s, '{}');
  delete from roles where company_id = c and name = 'unused-' || s;
END $$;

DO $$ -- R-invariant: System Admin terakhir tidak bisa remove/demote/resign tanpa transfer
DECLARE c uuid; sa uuid; adm uuid; m2 uuid; s text; ok boolean;
BEGIN
  s := 's1-' || substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-' || s);
  select id into c from companies where name = 'ft-' || s;

  sa := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (sa, s || '-sa@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (sa, c, 'system_admin');

  adm := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (adm, s || '-adm@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (adm, c, 'admin');

  m2 := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (m2, s || '-m2@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (m2, c, 'member');

  -- 1. admin: remove_member(SA terakhir) → ditolak trigger
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', adm)::text, true);
  BEGIN
    perform remove_member(sa, 'test');
    RAISE EXCEPTION 'FAIL R-invariant: last SA berhasil di-remove';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-invariant%' THEN RAISE; END IF;
  END;

  -- 2. admin: demote SA terakhir ke pm → ditolak trigger
  BEGIN
    perform set_member_role(sa, 'pm');
    RAISE EXCEPTION 'FAIL R-invariant: last SA berhasil di-demote';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-invariant%' THEN RAISE; END IF;
  END;

  -- 3. SA resign (ia masih SA terakhir) → ditolak trigger
  perform set_config('request.jwt.claims', json_build_object('sub', sa)::text, true);
  BEGIN
    perform resign('test');
    RAISE EXCEPTION 'FAIL R-invariant: last SA berhasil resign';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-invariant%' THEN RAISE; END IF;
  END;

  -- 4. transfer SA → member m2: sukses, company punya 2 SA
  perform transfer_system_admin(m2);
  select count(*) = 2 into ok from company_members
  where company_id = c and status = 'active' and role = 'system_admin';
  IF not ok THEN RAISE EXCEPTION 'FAIL R-invariant: transfer SA tidak menghasilkan 2 SA aktif'; END IF;

  -- 5. sekarang demote SA lama boleh (ada SA lain)
  perform set_config('request.jwt.claims', json_build_object('sub', adm)::text, true);
  perform set_member_role(sa, 'pm');
  select role = 'pm' into ok from company_members where user_id = sa and status = 'active';
  IF not ok THEN RAISE EXCEPTION 'FAIL R-invariant: SA lama tidak ter-demote setelah transfer'; END IF;

  set local role postgres;
END $$;

DO $$ -- R-invite: gating role, duplikat, system_admin ditolak, email_outbox terisi
DECLARE c uuid; sa uuid; pm uuid; s text; inv uuid; ok boolean;
BEGIN
  s := 's1-' || substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-inv-' || s);
  select id into c from companies where name = 'ft-inv-' || s;

  sa := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (sa, s || '-sa2@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (sa, c, 'system_admin');

  pm := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (pm, s || '-pm@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (pm, c, 'pm');

  set local role authenticated;

  -- SA invite guest → sukses
  perform set_config('request.jwt.claims', json_build_object('sub', sa)::text, true);
  inv := invite_member(s || '-g1@test.invalid', 'guest');
  IF inv is null THEN RAISE EXCEPTION 'FAIL R-invite: invite_member guest gagal'; END IF;

  -- duplikat pending invite → ditolak
  BEGIN
    perform invite_member(s || '-g1@test.invalid', 'guest');
    RAISE EXCEPTION 'FAIL R-invite: duplikat pending invite lolos';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-invite%' THEN RAISE; END IF;
  END;

  -- SA invite system_admin → ditolak (SA hanya via transfer)
  BEGIN
    perform invite_member(s || '-g9@test.invalid', 'system_admin');
    RAISE EXCEPTION 'FAIL R-invite: invite role system_admin lolos';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-invite%' THEN RAISE; END IF;
  END;

  -- PM (CAN_INVITE_GUEST, tanpa CAN_MANAGE_USER): role member → ditolak
  perform set_config('request.jwt.claims', json_build_object('sub', pm)::text, true);
  BEGIN
    perform invite_member(s || '-g2@test.invalid', 'member');
    RAISE EXCEPTION 'FAIL R-invite: PM berhasil invite role member';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-invite%' THEN RAISE; END IF;
  END;

  -- PM invite guest → sukses
  inv := invite_member(s || '-g3@test.invalid', 'guest');
  IF inv is null THEN RAISE EXCEPTION 'FAIL R-invite: PM invite guest gagal'; END IF;

  -- cek row (email_outbox tanpa grant utk authenticated) → sisi postgres
  set local role postgres;
  select exists (select 1 from email_outbox e
                 join company_invites i on e.payload->>'invite_id' = i.id::text
                 where i.email = s || '-g1@test.invalid')
  into ok;
  IF not ok THEN RAISE EXCEPTION 'FAIL R-invite: row email_outbox tidak dibuat'; END IF;
END $$;

DO $$ -- R-accept: user existing terima invite; user dgn membership aktif ditolak
DECLARE c uuid; sa uuid; b uuid; c2 uuid; d uuid; s text; inv uuid; tok uuid; got uuid;
BEGIN
  s := 's1-' || substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-acc-' || s);
  select id into c from companies where name = 'ft-acc-' || s;

  sa := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (sa, s || '-sa3@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (sa, c, 'system_admin');

  -- user B: signup biasa (email-nya belum di-invite saat signup → tidak auto-join)
  b := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (b, s || '-b@test.invalid', 'x', '{}'::jsonb, false, false);
  IF exists (select 1 from company_members where user_id = b and status = 'active')
  THEN RAISE EXCEPTION 'SETUP: user B ternyata sudah punya membership (trigger)'; END IF;

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', sa)::text, true);
  inv := invite_member(s || '-b@test.invalid', 'pm');
  select token into tok from company_invites where id = inv;

  -- B terima invite → membership aktif role pm
  perform set_config('request.jwt.claims', json_build_object('sub', b)::text, true);
  got := accept_invite(tok);
  IF got <> c THEN RAISE EXCEPTION 'FAIL R-accept: company_id salah'; END IF;
  IF not exists (select 1 from company_members
                 where user_id = b and company_id = c and status = 'active' and role = 'pm')
  THEN RAISE EXCEPTION 'FAIL R-accept: membership B tidak dibuat'; END IF;

  -- invite harus ditandai accepted (cek di sisi postgres; company_invites
  -- SELECT grant utk authenticated ada, tapi RLS memfilter — pakai postgres)
  set local role postgres;
  IF not exists (select 1 from company_invites where id = inv and status = 'accepted')
  THEN RAISE EXCEPTION 'FAIL R-accept: invite tidak ditandai accepted'; END IF;

  -- terima ulang → ditolak (sudah processed)
  set local role authenticated;
  BEGIN
    perform accept_invite(tok);
    RAISE EXCEPTION 'FAIL R-accept: invite double-accept lolos';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-accept%' THEN RAISE; END IF;
  END;

  -- user D: sudah punya membership aktif di company lain → ditolak
  set local role postgres;
  c2 := gen_random_uuid();
  insert into companies (id, name) values (c2, 'ft-acc2-' || s);
  d := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (d, s || '-d@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (d, c2, 'member');

  perform set_config('request.jwt.claims', json_build_object('sub', sa)::text, true);
  inv := invite_member(s || '-d@test.invalid', 'member');
  select token into tok from company_invites where id = inv;
  perform set_config('request.jwt.claims', json_build_object('sub', d)::text, true);
  BEGIN
    perform accept_invite(tok);
    RAISE EXCEPTION 'FAIL R-accept: user dgn membership aktif bisa join company kedua';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-accept%' THEN RAISE; END IF;
  END;

  set local role postgres;
END $$;

DO $$ -- R-custom-role-rls: role custom hanya CAN_VIEW_REPORTS (Review Focus #4)
DECLARE c uuid; sa uuid; v uuid; proj uuid; s text; n int; got uuid;
BEGIN
  s := 's1-' || substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-cr-' || s);
  select id into c from companies where name = 'ft-cr-' || s;

  sa := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (sa, s || '-sa4@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (sa, c, 'system_admin');

  insert into projects (company_id, name, created_by) values (c, 'P-' || s, sa);
  select id into proj from projects where company_id = c;
  insert into tasks (project_id, title, status) values
    (proj, 'a', 'todo'), (proj, 'b', 'in_progress'), (proj, 'b2', 'need_approval');

  insert into roles (company_id, name, permissions)
  values (c, 'viewer-' || s, '{CAN_VIEW_REPORTS}');
  v := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (v, s || '-v@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (v, c, 'viewer-' || s);

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', v)::text, true);

  -- my_permissions() = persis 1 code
  select count(*) into n from my_permissions();
  IF n <> 1 THEN RAISE EXCEPTION 'FAIL R-custom-role: my_permissions() harus 1 code, dapat %', n; END IF;
  IF (select array_agg(p) from my_permissions() p) <> array['CAN_VIEW_REPORTS']
  THEN RAISE EXCEPTION 'FAIL R-custom-role: my_permissions() salah code'; END IF;

  -- report_project_summary boleh
  select coalesce(sum(total), 0) into n from report_project_summary(proj);
  IF n <> 3 THEN RAISE EXCEPTION 'FAIL R-custom-role: report harus 3 task, dapat %', n; END IF;

  -- insert projects ditolak RLS (SQLSTATE 42501; new_row_default tidak
  -- dikenal plpgsql → cek OTHERS + SQLSTATE)
  BEGIN
    insert into projects (company_id, name, created_by) values (c, 'X-' || s, v)
    returning id into got;
    RAISE EXCEPTION 'FAIL R-custom-role: viewer berhasil buat project';
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE = '42501' THEN
      null;
    ELSE
      RAISE EXCEPTION 'FAIL R-custom-role: error tak terduga saat insert projects: %', SQLERRM;
    END IF;
  END;

  -- insert roles ditolak RLS
  BEGIN
    insert into roles (company_id, name, permissions) values (c, 'hax-' || s, '{}')
    returning id into got;
    RAISE EXCEPTION 'FAIL R-custom-role: viewer berhasil buat role';
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE = '42501' THEN
      null;
    ELSE
      RAISE EXCEPTION 'FAIL R-custom-role: error tak terduga saat insert roles: %', SQLERRM;
    END IF;
  END;

  set local role postgres;
END $$;

DO $$ -- R-verify-domain: hanya System Admin company pemilik; auto-join jadi aktif
DECLARE c uuid; sa uuid; mem uuid; s text;
BEGIN
  s := 's1-' || substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-dom-' || s);
  select id into c from companies where name = 'ft-dom-' || s;

  sa := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (sa, s || '-sa5@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (sa, c, 'system_admin');

  mem := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (mem, s || '-mem@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (mem, c, 'member');

  insert into company_domains (company_id, domain, verified)
  values (c, s || '.corp.test', false);

  set local role authenticated;

  -- member biasa → ditolak
  perform set_config('request.jwt.claims', json_build_object('sub', mem)::text, true);
  BEGIN
    perform verify_domain(s || '.corp.test');
    RAISE EXCEPTION 'FAIL R-verify: member berhasil verifikasi domain';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-verify%' THEN RAISE; END IF;
  END;

  -- domain tidak terdaftar → ditolak (sebagai SA)
  perform set_config('request.jwt.claims', json_build_object('sub', sa)::text, true);
  BEGIN
    perform verify_domain('nope-' || s || '.test');
    RAISE EXCEPTION 'FAIL R-verify: domain tak terdaftar lolos';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-verify%' THEN RAISE; END IF;
  END;

  -- SA company pemilik → sukses
  perform verify_domain(s || '.corp.test');
  IF not exists (select 1 from company_domains where domain = s || '.corp.test' and verified = true)
  THEN RAISE EXCEPTION 'FAIL R-verify: domain tidak di-set verified'; END IF;

  set local role postgres;

  -- auto-join: user baru di domain terverifikasi → membership aktif
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (gen_random_uuid(), 'new-' || s || '@' || s || '.corp.test', 'x', '{}'::jsonb, false, false);
  IF not exists (
    select 1 from company_members
    where company_id = c and status = 'active'
      and user_id = (select id from auth.users
                     where email = 'new-' || s || '@' || s || '.corp.test')
  ) THEN
    RAISE EXCEPTION 'FAIL R-verify: auto-join setelah verify_domain tidak terjadi';
  END IF;
END $$;

-- ============ 0009 review fixes ============

DO $$ -- R-invite-guard (B1): tulis langsung company_invites tidak bisa set role system_admin / role tak dikenal
DECLARE c uuid; sa uuid; pm uuid; s text; inv uuid;
BEGIN
  s := 's1-' || substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-g-' || s);
  select id into c from companies where name = 'ft-g-' || s;

  sa := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (sa, s || '-sa6@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (sa, c, 'system_admin');

  pm := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (pm, s || '-pm2@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (pm, c, 'pm');

  set local role authenticated;

  -- PM (CAN_INVITE_GUEST) tulis langsung: role system_admin → ditolak trigger
  perform set_config('request.jwt.claims', json_build_object('sub', pm)::text, true);
  BEGIN
    insert into company_invites (company_id, email, role, invited_by)
    values (c, s || '-x@test.invalid', 'system_admin', pm);
    RAISE EXCEPTION 'FAIL R-invite-guard: PM bisa insert invite role system_admin';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-invite-guard%' THEN RAISE; END IF;
  END;

  -- PM tulis langsung: role custom tak terdaftar di company → ditolak
  BEGIN
    insert into company_invites (company_id, email, role, invited_by)
    values (c, s || '-x@test.invalid', 'ghost-role', pm);
    RAISE EXCEPTION 'FAIL R-invite-guard: role custom tak dikenal lolos';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-invite-guard%' THEN RAISE; END IF;
  END;

  -- SA update invite pending jadi system_admin → ditolak
  perform set_config('request.jwt.claims', json_build_object('sub', sa)::text, true);
  insert into company_invites (company_id, email, role, invited_by)
  values (c, s || '-ok@test.invalid', 'member', sa)
  returning id into inv;
  BEGIN
    update company_invites set role = 'system_admin'
    where company_id = c and email = s || '-ok@test.invalid';
    RAISE EXCEPTION 'FAIL R-invite-guard: update invite jadi system_admin lolos';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-invite-guard%' THEN RAISE; END IF;
  END;

  set local role postgres;
END $$;

DO $$ -- R-accept-email (M1): token saja tidak cukup — email harus cocok
DECLARE c uuid; sa uuid; e1 uuid; e2 uuid; s text; inv uuid; tok uuid;
BEGIN
  s := 's1-' || substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-em-' || s);
  select id into c from companies where name = 'ft-em-' || s;

  sa := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (sa, s || '-sa7@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (sa, c, 'system_admin');

  e1 := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (e1, s || '-e1@test.invalid', 'x', '{}'::jsonb, false, false);
  e2 := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (e2, s || '-e2@test.invalid', 'x', '{}'::jsonb, false, false);

  set local role authenticated;

  -- SA undang e1 via RPC
  perform set_config('request.jwt.claims', json_build_object('sub', sa)::text, true);
  inv := invite_member(s || '-e1@test.invalid', 'pm');
  select token into tok from company_invites where id = inv;

  -- e2 (email beda) coba terima token e1 → ditolak
  perform set_config('request.jwt.claims', json_build_object('sub', e2)::text, true);
  BEGIN
    perform accept_invite(tok);
    RAISE EXCEPTION 'FAIL R-accept-email: email beda bisa terima invite';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-accept-email%' THEN RAISE; END IF;
  END;

  -- e1 (pemilik email) → sukses
  perform set_config('request.jwt.claims', json_build_object('sub', e1)::text, true);
  perform accept_invite(tok);
  IF not exists (select 1 from company_members
                 where user_id = e1 and company_id = c and status = 'active' and role = 'pm')
  THEN RAISE EXCEPTION 'FAIL R-accept-email: owner email tidak bisa join'; END IF;

  set local role postgres;
END $$;

DO $$ -- R-roles-invite (M3): role dgn invite pending tidak bisa dihapus
DECLARE c uuid; sa uuid; s text;
BEGIN
  s := 's1-' || substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-ri-' || s);
  select id into c from companies where name = 'ft-ri-' || s;

  sa := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (sa, s || '-sa8@test.invalid', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (sa, c, 'system_admin');

  insert into roles (company_id, name, permissions) values (c, 'invrole-' || s, '{CAN_VIEW_REPORTS}');
  insert into company_invites (company_id, email, role, invited_by)
  values (c, s || '-inv@test.invalid', 'invrole-' || s, sa);

  -- role dgn invite pending → dihapus ditolak
  BEGIN
    delete from roles where company_id = c and name = 'invrole-' || s;
    RAISE EXCEPTION 'FAIL R-roles-invite: role dgn invite pending berhasil dihapus';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM LIKE '%FAIL R-roles-invite%' THEN RAISE; END IF;
  END;

  -- revoke invite → hapus boleh
  update company_invites set status = 'revoked'
  where company_id = c and email = s || '-inv@test.invalid';
  delete from roles where company_id = c and name = 'invrole-' || s;
  IF exists (select 1 from roles where company_id = c and name = 'invrole-' || s)
  THEN RAISE EXCEPTION 'FAIL R-roles-invite: role tidak terhapus setelah revoke invite'; END IF;
END $$;

-- ============ cleanup (m5): buang residu test run ini & run sebelumnya ============

DO $$
BEGIN
  delete from email_outbox where to_email like 's1-%';
  delete from companies where name like '%s1-%';
  delete from auth.users where email like 's1-%' or email like 'new-s1-%';
END $$;

SELECT '0006 s1 tests passed' AS result;
