-- Tasku S0 / 0002 signup flow test
-- Jalankan SETELAH migrasi 0002 (dan 0005 untuk signature create_company 2-argumen).
-- Idempotent: tiap run memakai suffix uuid unik, aman di DB hangat.
-- Catatan: auth.users butuh id (uuid), is_sso_user, is_anonymous (NOT NULL).

DO $$ -- RF#5: signup domain publik tanpa undangan TIDAK membuat company
DECLARE n int; u uuid; s text;
BEGIN
  s := substr(gen_random_uuid()::text, 1, 8);
  u := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, email_confirmed_at, raw_user_meta_data, is_sso_user, is_anonymous)
  values (u, 'pub-' || s || '@public-mail.test', 'x', now(), '{}'::jsonb, false, false);
  select count(*) into n from company_members where user_id = u;
  if n > 0 then raise exception 'RF5 FAIL: membership terbentuk utk domain publik tanpa undangan'; end if;
  if coalesce((select needs_company from user_profiles where id = u), false) = false
  then raise exception 'RF5 FAIL: needs_company tidak di-set'; end if;
END $$;

DO $$ -- domain terdaftar (verified) → membership aktif role member
DECLARE c uuid; d uuid; u uuid; s text;
BEGIN
  s := substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('AutoJoin ' || s);
  select id into c from companies where name = 'AutoJoin ' || s;
  insert into company_domains (company_id, domain, verified) values (c, 'aj-' || s || '.test', true)
  returning id into d;
  u := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, email_confirmed_at, raw_user_meta_data, is_sso_user, is_anonymous)
  values (u, 'emp@aj-' || s || '.test', 'x', now(), '{}'::jsonb, false, false);
  IF NOT EXISTS (select 1 from company_members m
                 where m.user_id = u and m.company_id = c
                   and m.role = 'member' and m.status = 'active')
  THEN RAISE EXCEPTION 'FAIL: auto-join domain terdaftar tidak membentuk membership member aktif'; END IF;
END $$;

DO $$ -- email punya invite pending → membership role sesuai invite, invite jadi accepted
DECLARE c uuid; u uuid; inv_id uuid; inviter uuid; s text;
BEGIN
  s := substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('InviteCorp ' || s);
  select id into c from companies where name = 'InviteCorp ' || s;
  inviter := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, email_confirmed_at, raw_user_meta_data, is_sso_user, is_anonymous)
  values (inviter, 'inviter-' || s || '@invite-test.test', 'x', now(), '{}'::jsonb, false, false);
  insert into company_invites (company_id, email, role, invited_by)
  values (c, 'invitee-' || s || '@invite-test.test', 'pm', inviter)
  returning id into inv_id;
  u := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, email_confirmed_at, raw_user_meta_data, is_sso_user, is_anonymous)
  values (u, 'invitee-' || s || '@invite-test.test', 'x', now(), '{}'::jsonb, false, false);
  IF NOT EXISTS (select 1 from company_members m
                 where m.user_id = u and m.company_id = c
                   and m.role = 'pm' and m.status = 'active')
  THEN RAISE EXCEPTION 'FAIL: invite acceptance tidak membentuk membership pm aktif'; END IF;
  IF (select status from company_invites where id = inv_id) <> 'accepted'
  THEN RAISE EXCEPTION 'FAIL: invite tidak berubah jadi accepted'; END IF;
END $$;

DO $$ -- create_company RPC (post-0005): owner=auth.uid(), needs_company guard, domain verified=false
DECLARE cid uuid; u uuid; s text; err_text text;
BEGIN
  s := substr(gen_random_uuid()::text, 1, 8);
  u := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, email_confirmed_at, raw_user_meta_data, is_sso_user, is_anonymous)
  values (u, 'owner-' || s || '@oc-' || s || '.test', 'x', now(), '{}'::jsonb, false, false);
  -- trigger handle_new_user sudah set needs_company=true (domain publik, tanpa invite)
  perform set_config('request.jwt.claims', json_build_object('sub', u)::text, true);
  select create_company('CreateCorp ' || s, ARRAY['cc-' || s || '.test']) into cid;
  IF cid IS NULL THEN RAISE EXCEPTION 'FAIL: create_company return null'; END IF;
  IF NOT EXISTS (select 1 from companies where id = cid and name = 'CreateCorp ' || s)
  THEN RAISE EXCEPTION 'FAIL: company tidak terbuat'; END IF;
  IF NOT EXISTS (select 1 from company_members where company_id = cid and user_id = u and role = 'system_admin' and status = 'active')
  THEN RAISE EXCEPTION 'FAIL: owner bukan system_admin aktif'; END IF;
  IF NOT EXISTS (select 1 from company_domains where company_id = cid and domain = 'cc-' || s || '.test' and verified = false)
  THEN RAISE EXCEPTION 'FAIL: domain seharusnya terdaftar verified=false (verifikasi ownership = S1)'; END IF;
  IF (select needs_company from user_profiles where id = u) THEN
    RAISE EXCEPTION 'FAIL: needs_company harus kembali false setelah create_company';
  END IF;

  -- guard: panggil ulang (sudah ada membership aktif) → ditolak
  BEGIN
    perform create_company('SecondCorp ' || s, ARRAY['sec-' || s || '.test']);
    RAISE EXCEPTION 'FAIL: create_company kedua seharusnya ditolak';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS err_text = MESSAGE_TEXT;
    IF err_text NOT ILIKE '%active company membership%' THEN RAISE; END IF;
  END;
END $$;

SELECT '0002 signup tests passed' AS result;