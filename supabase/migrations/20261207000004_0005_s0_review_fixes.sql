-- Tasku S0 / 0005 — fixes dari whole-branch review (s0-review.md)
-- B1, B2, B3, B4 (BLOCKER) + M1, M2, m1, m2, m4, m10
-- Migrasi 0001–0004 immutable (sudah applied); semua fix di sini.

-- ============ B1: companies_update — gate System Admin ============

drop policy companies_update on companies;
create policy companies_update on companies for update to authenticated
  using (id = active_company() and member_role() = 'system_admin')
  with check (id = active_company() and member_role() = 'system_admin');

-- ============ B3: UNIQUE constraint untuk upsert subscriptions ============

alter table subscriptions
  add constraint subscriptions_company_id_key unique (company_id);

-- ============ B2: record_payment — service_role only ============
-- (default Postgres: fungsi executable oleh PUBLIC; grant 0004 ke authenticated
--  tidak cukup — harus revoke dari public juga)

revoke execute on function record_payment(uuid, text, text, text, timestamptz) from public;
revoke execute on function record_payment(uuid, text, text, text, timestamptz) from authenticated;
grant execute on function record_payment(uuid, text, text, text, timestamptz) to service_role;

-- ============ B4: create_company — owner = auth.uid(), tanpa p_owner_email,
-- domain verified=false (DNS check = S1), guard needs_company + 1-active ============

drop function if exists create_company(text, text[], text);

create or replace function create_company(p_name text, p_domains text[])
returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_company_id uuid;
  v_me uuid;
  v_domain text;
begin
  v_me := auth.uid();
  if v_me is null then
    raise exception 'Not authenticated';
  end if;

  -- guard 1: belum boleh punya membership aktif lain (invariant 1:1)
  if exists (select 1 from company_members where user_id = v_me and status = 'active') then
    raise exception 'User already has an active company membership';
  end if;

  -- guard 2: hanya user yang flag needs_company (hasil trigger signup tanpa
  -- domain terdaftar/invite) yang masuk alur create-company
  if coalesce((select needs_company from user_profiles where id = v_me), false) = false then
    raise exception 'Onboarding flow not needed for this user';
  end if;

  insert into companies (name) values (p_name)
  returning id into v_company_id;

  -- domain TIDAK auto-verified: verified=true hanya via verifikasi ownership (S1)
  foreach v_domain in array p_domains loop
    insert into company_domains (company_id, domain, verified)
    values (v_company_id, lower(trim(v_domain)), false)
    on conflict (domain) do nothing; -- domain sudah terdaftar di company lain
  end loop;

  -- owner = System Admin (first registrant per tenant)
  insert into company_members (user_id, company_id, role, status)
  values (v_me, v_company_id, 'system_admin', 'active');

  update user_profiles set needs_company = false where id = v_me;

  return v_company_id;
end $$;

revoke execute on function create_company(text, text[]) from public;
grant execute on function create_company(text, text[]) to authenticated;

-- ============ m4: handle_new_user — invite tidak nyangkut 'pending' selamanya
-- saat user sudah punya membership aktif lain ============

alter table company_invites drop constraint company_invites_status_check;
alter table company_invites
  add constraint company_invites_status_check
  check (status in ('pending','accepted','revoked','skipped'));

create or replace function handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_email_domain text;
  v_company_id uuid;
  v_invite company_invites%rowtype;
begin
  insert into user_profiles (id, needs_company)
  values (NEW.id, false)
  on conflict (id) do update set needs_company = false;

  v_email_domain := lower(split_part(NEW.email, '@', 2));

  -- 1. verified domain → auto-join sebagai member
  select c.company_id into v_company_id
  from company_domains c
  where c.domain = v_email_domain
    and c.verified = true
  limit 1;

  if v_company_id is not null then
    begin
      insert into company_members (user_id, company_id, role, status)
      values (NEW.id, v_company_id, 'member', 'active');
    exception when unique_violation then
      -- sudah punya company aktif lain (invariant 1:1) — join dilewati
      null;
    end;
    return NEW;
  end if;

  -- 2. pending invite → join dengan role invite
  select * into v_invite
  from company_invites
  where email = NEW.email
    and status = 'pending'
  order by created_at desc
  limit 1;

  if found then
    begin
      insert into company_members (user_id, company_id, role, status)
      values (NEW.id, v_invite.company_id, v_invite.role, 'active');
      update company_invites set status = 'accepted' where id = v_invite.id;
    exception when unique_violation then
      -- user sudah punya company aktif lain: invite ditandai 'skipped'
      update company_invites set status = 'skipped' where id = v_invite.id;
    end;
    return NEW;
  end if;

  -- 3. fallback
  update user_profiles set needs_company = true where id = NEW.id;
  return NEW;
end $$;

-- m1: grant berlebihan pada trigger function dihapus
revoke execute on function handle_new_user() from public;

-- ============ m2: RPC internal service_role only ============

revoke execute on function get_approver_user_ids(uuid) from public;
revoke execute on function notify_insert(uuid, text, jsonb, uuid, text) from public;
revoke execute on function email_outbox_process() from public;
revoke execute on function notify_fanout() from public;
revoke execute on function task_created_notify() from public;
revoke execute on function task_status_change_notify() from public;
revoke execute on function chat_message_notify() from public;
revoke execute on function client_request_notify() from public;
grant execute on function get_approver_user_ids(uuid) to service_role;
grant execute on function notify_insert(uuid, text, jsonb, uuid, text) to service_role;

-- ============ M2: get_admin_user_ids untuk event target_role='admin' ============

create or replace function get_admin_user_ids(p_company_id uuid)
returns table (user_id uuid)
language sql
stable
as $$
  select m.user_id
  from company_members m
  where m.company_id = p_company_id
    and m.status = 'active'
    and m.role in ('system_admin','admin')
$$;

revoke execute on function get_admin_user_ids(uuid) from public;
grant execute on function get_admin_user_ids(uuid) to service_role;

-- ============ M1: pg_cron → pg_net → edge function (pipeline jadi fungsional) ============

create extension if not exists pg_net;

-- konfigurasi trigger internal: diisi owner/dashboard (value: anon key project).
-- Edge function memakai default JWT verification (anon/service key diterima),
-- sehingga cron boleh trigger pakai anon key — service key TIDAK disimpan di DB.
create table if not exists system_configs (
  key text primary key,
  value text not null,
  updated_at timestamptz not null default now()
);
alter table system_configs enable row level security;
-- tanpa policy untuk authenticated → hanya service_role dapat baca/tulis.

create or replace function call_edge_function(p_name text)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_url text;
  v_key text;
begin
  select value into v_url from system_configs where key = 'supabase_url';
  select value into v_key from system_configs where key = 'supabase_anon_key';
  if v_url is null or v_key is null then
    return; -- belum dikonfigurasi; event tetap di outbox, di-flush begitu dikonfigurasi
  end if;
  insert into net._http_post
  select * from net.http_post(
    url => v_url || '/functions/v1/' || p_name,
    headers => jsonb_build_object(
      'Authorization', 'Bearer ' || v_key,
      'Content-Type', 'application/json'
    ),
    body => '{}'::jsonb,
    max_size => 16384
  );
end $$;

revoke execute on function call_edge_function(text) from public;

-- m10 + rotasi job: unschedule job lama (stub no-op), jadwalkan ulang dgn guard
select case when exists (select 1 from cron.job where jobname = 'notify-fanout-30s')
  then cron.unschedule('notify-fanout-30s') else null end;
select case when exists (select 1 from cron.job where jobname = 'email-outbox-60s')
  then cron.unschedule('email-outbox-60s') else null end;

select case when not exists (select 1 from cron.job where jobname = 'notify-fanout')
  then cron.schedule('notify-fanout', '*/2 * * * *',
    format('select call_edge_function(%L)', 'notify-fanout'))
  else null end;
select case when not exists (select 1 from cron.job where jobname = 'email-outbox')
  then cron.schedule('email-outbox', '*/2 * * * *',
    format('select call_edge_function(%L)', 'email-outbox'))
  else null end;

-- ============ pembersihan stub no-op ============

drop function if exists notify_fanout();
drop function if exists email_outbox_process();

-- catatan: job cron 'notify-fanout'/'email-outbox' baru hanya memanggil
-- call_edge_function — stub lama sudah dihapus, tidak ada reference tersisa.