-- Tasku S0 / 0005 review-fixes test
-- Jalankan SETELAH migrasi 0005 ter-apply.

DO $$ -- B1: non-system_admin TIDAK bisa update companies (termasuk plan)
-- RLS hanya dievaluasi utk role tanpa BYPASSRLS → set local role authenticated
DECLARE c uuid; u uuid; s text; err_text text;
BEGIN
  s := substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-b1-' || s);
  select id into c from companies where name = 'ft-b1-' || s;
  u := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (u, 'b1-' || s || '@ft-b1.test', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (u, c, 'pm');

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u)::text, true);

  BEGIN
    update companies set plan = 'business' where id = c;
    RAISE EXCEPTION 'FAIL B1: pm bisa update plan company (seharusnya hanya system_admin)';
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS err_text = MESSAGE_TEXT;
    -- RLS menolak: update mempengaruhi 0 baris (tanpa error) ATAU error permission
    IF err_text ILIKE '%FAIL B1%' THEN RAISE; END IF;
  END;

  -- verifikasi: plan company masih 'free'
  set local role postgres;
  IF (select plan from companies where id = c) <> 'free'
  THEN RAISE EXCEPTION 'FAIL B1: plan company berubah tanpa system_admin'; END IF;
END $$;

DO $$ -- B3: UNIQUE constraint subscriptions.company_id
BEGIN
  IF NOT EXISTS (select 1 from pg_indexes where indexname = 'subscriptions_company_id_key')
  THEN RAISE EXCEPTION 'FAIL B3: UNIQUE constraint subscriptions_company_id_key tidak ada'; END IF;
END $$;

DO $$ -- B2: authenticated TIDAK punya grant EXECUTE pada record_payment
DECLARE n int;
BEGIN
  select count(*) into n from information_schema.role_routine_grants
  where grantee = 'authenticated' and specific_schema = 'public' and routine_name = 'record_payment';
  IF n > 0 THEN RAISE EXCEPTION 'FAIL B2: authenticated masih punya grant EXECUTE pada record_payment'; END IF;

  -- service_role WAJIB punya grant (edge function midtrans-webhook memanggil RPC ini)
  select count(*) into n from information_schema.role_routine_grants
  where grantee = 'service_role' and specific_schema = 'public' and routine_name = 'record_payment';
  IF n = 0 THEN RAISE EXCEPTION 'FAIL B2: service_role kehilangan grant EXECUTE pada record_payment'; END IF;
END $$;

DO $$ -- B4: create_company lama (3 argumen) sudah dihapus
BEGIN
  IF EXISTS (select 1 from pg_proc p
            join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname = 'create_company'
              and pg_get_function_arguments(p.oid) like '%text[], text%')
  THEN RAISE EXCEPTION 'FAIL B4: create_company 3-argumen (p_owner_email) masih ada'; END IF;
END $$;

DO $$ -- M2: get_admin_user_ids mengembalikan system_admin + admin
DECLARE c uuid; a uuid; n int; s text;
BEGIN
  s := substr(gen_random_uuid()::text, 1, 8);
  insert into companies (name) values ('ft-m2-' || s);
  select id into c from companies where name = 'ft-m2-' || s;
  a := gen_random_uuid();
  insert into auth.users (id, email, encrypted_password, raw_user_meta_data, is_sso_user, is_anonymous)
  values (a, 'm2-' || s || '@ft-m2.test', 'x', '{}'::jsonb, false, false);
  insert into company_members (user_id, company_id, role) values (a, c, 'admin');
  select count(*) into n from get_admin_user_ids(c);
  IF n <> 1 THEN RAISE EXCEPTION 'FAIL M2: get_admin_user_ids harus return 1 admin, dapat %', n; END IF;
END $$;

DO $$ -- M1: system_configs ada + call_edge_function ada + job cron baru terdaftar
DECLARE n int;
BEGIN
  IF NOT EXISTS (select 1 from information_schema.tables where table_name = 'system_configs')
  THEN RAISE EXCEPTION 'FAIL M1: system_configs tidak ada'; END IF;
  IF NOT EXISTS (select 1 from pg_proc p join pg_namespace n2 on n2.oid = p.pronamespace
                 where n2.nspname = 'public' and p.proname = 'call_edge_function')
  THEN RAISE EXCEPTION 'FAIL M1: call_edge_function tidak ada'; END IF;
  select count(*) into n from cron.job where jobname in ('notify-fanout','email-outbox');
  IF n <> 2 THEN RAISE EXCEPTION 'FAIL M1: expected 2 job cron baru, dapat %', n; END IF;
  select count(*) into n from cron.job where jobname in ('notify-fanout-30s','email-outbox-60s');
  IF n <> 0 THEN RAISE EXCEPTION 'FAIL M1: job cron lama (stub) masih ada'; END IF;
END $$;

DO $$ -- m4: status 'skipped' legal pada company_invites
BEGIN
  IF NOT EXISTS (select 1 from pg_constraint
                where conrelid = 'company_invites'::regclass and conname = 'company_invites_status_check'
                  and pg_get_constraintdef(oid) ilike '%skipped%')
  THEN RAISE EXCEPTION 'FAIL m4: constraint status invite belum mencakup skipped'; END IF;
END $$;

SELECT '0005 review-fixes tests passed' AS result;