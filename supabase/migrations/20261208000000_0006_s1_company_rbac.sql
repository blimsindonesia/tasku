-- Tasku S1 / 0006 company & RBAC
-- Sources: docs/superpowers/plans/2026-12-08-s1-company-rbac.md
--   + master plan §"Sprint 1" + design doc §8 (10 permission, strict 1-active-company)
-- Immutable: 0001–0005 tidak di-rewrite; semua object baru di sini.

-- ============ 1. Invite boleh pakai nama role custom (validasi pindah ke RPC) ============

alter table company_invites drop constraint company_invites_role_check;

-- ============ 2. Roles guard ============

-- nama role custom tidak boleh bentrok dengan 5 role built-in
alter table roles
  add constraint roles_name_not_builtin
  check (name not in ('system_admin','admin','pm','member','guest'));

-- role yang masih dipakai member aktif tidak boleh dihapus
create or replace function roles_delete_guard()
returns trigger
language plpgsql
as $$
begin
  if exists (
    select 1 from company_members m
    where m.company_id = OLD.company_id
      and m.role = OLD.name
      and m.status = 'active'
  ) then
    raise exception 'Role % masih dipakai oleh member aktif', OLD.name;
  end if;
  return OLD;
end $$;

drop trigger if exists roles_delete_guard on roles;
create trigger roles_delete_guard
  before delete on roles
  for each row
  execute function roles_delete_guard();

-- ============ 3. Invariant: minimal 1 System Admin per company ============
-- Menutup jalur demote/remove/resign System Admin terakhir dalam SATU trigger
-- (set_member_role / remove_member / resign semua lewat UPDATE row membership).

create or replace function enforce_min_one_system_admin()
returns trigger
language plpgsql
as $$
begin
  if OLD.role = 'system_admin' and OLD.status = 'active'
     and (NEW.role <> 'system_admin' or NEW.status <> 'active') then
    if not exists (
      select 1 from company_members
      where company_id = OLD.company_id
        and user_id <> OLD.user_id
        and status = 'active'
        and role = 'system_admin'
    ) then
      raise exception
        'Last System Admin: call transfer_system_admin() first';
    end if;
  end if;
  return NEW;
end $$;

drop trigger if exists company_members_sa_guard on company_members;
create trigger company_members_sa_guard
  before update on company_members
  for each row
  execute function enforce_min_one_system_admin();

-- ============ 4. RPC: kelola member & role & domain ============
-- Pola: plpgsql security definer, search_path terkunci, guard active_company(),
-- grant authenticated + revoke public (pola 0004/0005).

-- 4.1 Roster company aktif (security definer: baca auth.users.email)
create or replace function list_members()
returns table (
  user_id uuid, email text, role text, status text,
  joined_at timestamptz, left_at timestamptz, leave_reason text
)
language sql
stable
security definer
set search_path = public, extensions
as $$
  select m.user_id, u.email, m.role, m.status, m.joined_at, m.left_at, m.leave_reason
  from company_members m
  join auth.users u on u.id = m.user_id
  where m.company_id = active_company()
  order by (m.status = 'active') desc, m.joined_at
$$;

revoke execute on function list_members() from public;
grant execute on function list_members() to authenticated;

-- 4.2 Invite pending untuk email caller (user yang diundang, sebelum join)
create or replace function pending_invites()
returns table (
  invite_id uuid, company_name text, role text, token uuid, created_at timestamptz
)
language sql
stable
security definer
set search_path = public, extensions
as $$
  select i.id, c.name, i.role, i.token, i.created_at
  from company_invites i
  join companies c on c.id = i.company_id
  where i.status = 'pending'
    and i.email = (select u.email from auth.users u where u.id = auth.uid())
$$;

revoke execute on function pending_invites() from public;
grant execute on function pending_invites() to authenticated;

-- 4.3 Buat undangan (guest → CAN_INVITE_GUEST; lainnya → CAN_MANAGE_USER)
-- system_admin BUKAN role invitation (ruling: SA hanya via transfer_system_admin).
create or replace function invite_member(p_email text, p_role text)
returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_company uuid := active_company();
  v_email text := lower(trim(p_email));
  v_invite_id uuid;
  v_token uuid;
  v_company_name text;
begin
  if v_company is null then
    raise exception 'No active company membership';
  end if;

  if p_role = 'system_admin' then
    raise exception
      'system_admin is not an invite role; use transfer_system_admin';
  end if;

  if p_role = 'guest' then
    if not has_perm('CAN_INVITE_GUEST') then
      raise exception 'Permission denied: CAN_INVITE_GUEST required';
    end if;
  else
    if not has_perm('CAN_MANAGE_USER') then
      raise exception 'Permission denied: CAN_MANAGE_USER required';
    end if;
    if p_role not in ('admin','pm','member') then
      if not exists (
        select 1 from roles where company_id = v_company and name = p_role
      ) then
        raise exception 'Unknown role: %', p_role;
      end if;
    end if;
  end if;

  if exists (
    select 1 from company_invites
    where company_id = v_company and email = v_email and status = 'pending'
  ) then
    raise exception 'A pending invite for % already exists', v_email;
  end if;

  insert into company_invites (company_id, email, role, invited_by)
  values (v_company, v_email, p_role, auth.uid())
  returning id, token into v_invite_id, v_token;

  select name into v_company_name from companies where id = v_company;

  -- email undangan via pipeline outbox (edge fn email-outbox → Resend)
  insert into email_outbox (to_email, subject, payload)
  values (
    v_email,
    'Undangan Tasku dari ' || coalesce(v_company_name, 'company'),
    jsonb_build_object(
      'type', 'invite',
      'invite_id', v_invite_id,
      'company_id', v_company,
      'role', p_role,
      'token', v_token
    )
  );

  return v_invite_id;
end $$;

revoke execute on function invite_member(text, text) from public;
grant execute on function invite_member(text, text) to authenticated;

-- 4.4 Terima undangan (user existing; new-signup ditangani trigger 0002/0005)
create or replace function accept_invite(p_token uuid)
returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_me uuid := auth.uid();
  v_inv company_invites%rowtype;
begin
  if v_me is null then
    raise exception 'Not authenticated';
  end if;

  select * into v_inv
  from company_invites
  where token = p_token and status = 'pending';
  if not found then
    raise exception 'Invite not found or already processed';
  end if;

  -- invariant strict 1-active-company (Global Constraint)
  if exists (
    select 1 from company_members where user_id = v_me and status = 'active'
  ) then
    raise exception
      'You already have an active company membership; resign first';
  end if;

  insert into company_members (user_id, company_id, role, status)
  values (v_me, v_inv.company_id, v_inv.role, 'active');

  update company_invites set status = 'accepted' where id = v_inv.id;
  update user_profiles set needs_company = false where id = v_me;

  return v_inv.company_id;
end $$;

revoke execute on function accept_invite(uuid) from public;
grant execute on function accept_invite(uuid) to authenticated;

-- 4.5 Ubah role member (SA target: ditolak — hanya via transfer)
create or replace function set_member_role(p_user uuid, p_role text)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_company uuid := active_company();
begin
  if v_company is null then
    raise exception 'No active company membership';
  end if;
  if not has_perm('CAN_MANAGE_USER') then
    raise exception 'Permission denied: CAN_MANAGE_USER required';
  end if;
  if p_role = 'system_admin' then
    raise exception 'system_admin is assigned via transfer_system_admin only';
  end if;
  if p_role not in ('admin','pm','member','guest') then
    if not exists (
      select 1 from roles where company_id = v_company and name = p_role
    ) then
      raise exception 'Unknown role: %', p_role;
    end if;
  end if;

  update company_members
  set role = p_role
  where id = (
    select id from company_members
    where user_id = p_user and company_id = v_company and status = 'active'
  );
  if not found then
    raise exception 'Active member not found: %', p_user;
  end if;
end $$;

revoke execute on function set_member_role(uuid, text) from public;
grant execute on function set_member_role(uuid, text) to authenticated;

-- 4.6 Keluarkan member (resign/dipecat → inactive + leave_reason)
create or replace function remove_member(p_user uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_company uuid := active_company();
  v_mid uuid;
begin
  if v_company is null then
    raise exception 'No active company membership';
  end if;
  if not has_perm('CAN_MANAGE_USER') then
    raise exception 'Permission denied: CAN_MANAGE_USER required';
  end if;
  if p_user = auth.uid() then
    raise exception 'Use resign() to leave your own company';
  end if;

  select id into v_mid
  from company_members
  where user_id = p_user and company_id = v_company and status = 'active';
  if v_mid is null then
    raise exception 'Active member not found: %', p_user;
  end if;

  update company_members
  set status = 'inactive', left_at = now(), leave_reason = p_reason
  where id = v_mid;
  -- trigger company_members_sa_guard menolak bila target = System Admin terakhir
end $$;

revoke execute on function remove_member(uuid, text) from public;
grant execute on function remove_member(uuid, text) to authenticated;

-- 4.7 Resign (self-service)
create or replace function resign(p_reason text)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_me uuid := auth.uid();
  v_company uuid;
begin
  if v_me is null then
    raise exception 'Not authenticated';
  end if;

  select company_id into v_company
  from company_members
  where user_id = v_me and status = 'active';
  if v_company is null then
    raise exception 'No active membership to resign';
  end if;

  update company_members
  set status = 'inactive', left_at = now(), leave_reason = p_reason
  where user_id = v_me and company_id = v_company and status = 'active';
  -- trigger company_members_sa_guard menolak bila caller = System Admin terakhir

  update user_profiles set needs_company = true where id = v_me;
end $$;

revoke execute on function resign(text) from public;
grant execute on function resign(text) to authenticated;

-- 4.8 Transfer System Admin (alur wajib sebelum SA terakhir demote/resign)
create or replace function transfer_system_admin(p_target uuid)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_company uuid := active_company();
begin
  if v_company is null then
    raise exception 'No active company membership';
  end if;
  if member_role() <> 'system_admin' then
    raise exception 'Only System Admin can transfer';
  end if;
  if p_target = auth.uid() then
    raise exception 'Cannot transfer to yourself';
  end if;

  update company_members
  set role = 'system_admin'
  where id = (
    select id from company_members
    where user_id = p_target and company_id = v_company and status = 'active'
  );
  if not found then
    raise exception 'Target is not an active member of your company';
  end if;
end $$;

revoke execute on function transfer_system_admin(uuid) from public;
grant execute on function transfer_system_admin(uuid) to authenticated;

-- 4.9 Verifikasi domain ownership → auto-join (US-01) jadi aktif
-- Ruling S1: dev-simplifikasi klaim ownership oleh System Admin company
-- pemilik domain (tanpa DNS TXT lookup dari Postgres).
create or replace function verify_domain(p_domain text)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_domain text := lower(trim(p_domain));
  v_company uuid;
begin
  select company_id into v_company
  from company_domains
  where domain = v_domain;
  if v_company is null then
    raise exception 'Domain not registered: %', p_domain;
  end if;

  if not exists (
    select 1 from company_members
    where company_id = v_company
      and user_id = auth.uid()
      and status = 'active'
      and role = 'system_admin'
  ) then
    raise exception
      'Only the System Admin of the domain owner company can verify';
  end if;

  update company_domains set verified = true where domain = v_domain;
end $$;

revoke execute on function verify_domain(text) from public;
grant execute on function verify_domain(text) to authenticated;

-- ============ 5. RPC: mirror permission + reports ============

-- 5.1 my_permissions(): 10 code yang benar-benar dimiliki caller
-- (sumber kebenaran DB untuk Rbac provider Flutter — Task 2)
create or replace function my_permissions()
returns setof text
language sql
stable
as $$
  select c.code
  from (values
    ('CAN_CREATE_PROJECT'), ('CAN_MANAGE_USER'), ('CAN_CREATE_TASK'),
    ('CAN_ASSIGN_TASK'), ('CAN_APPROVE_TASK'), ('CAN_VIEW_REPORTS'),
    ('CAN_INVITE_GUEST'), ('CAN_MANAGE_TEAM'), ('CAN_DELETE_TASK'),
    ('CAN_ARCHIVE_PROJECT')
  ) c(code)
  where has_perm(c.code)
$$;

revoke execute on function my_permissions() from public;
grant execute on function my_permissions() to authenticated;

-- 5.2 Ringkasan report project (target gating CAN_VIEW_REPORTS; S8 memperluas)
create or replace function report_project_summary(p_project_id uuid)
returns table (status text, total bigint)
language sql
stable
as $$
  select t.status, count(*)
  from tasks t
  join projects p on p.id = t.project_id
  where p.id = p_project_id
    and p.company_id = active_company()
    and has_perm('CAN_VIEW_REPORTS')
  group by t.status
$$;

revoke execute on function report_project_summary(uuid) from public;
grant execute on function report_project_summary(uuid) to authenticated;
