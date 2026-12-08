-- Tasku S1 / 0009 — review fixes (round 1)
-- B1: company_invites tanpa validasi role saat tulis langsung (grant 0008 +
--     policy 0001 permissive) → bypass "SA hanya via transfer".
-- M1: accept_invite tidak cek email caller == email di-invite (token saja
--     cukup → forward undangan = escalation).
-- M3: role custom terhapus sementara masih ada invite pending → membership
--     dgn role menggantung (has_perm false utk semua, tapi read-internal
--     lolos policy). Delete guard sekarang juga menutup invite pending.
-- m3/m4: hardening search_path + revoke public utk helper & reports RPC.
-- Immutable: 0006–0008 tidak di-rewrite.

-- ============ B1: guard role pada company_invites (INSERT + UPDATE) ============

create or replace function invites_role_guard()
returns trigger
language plpgsql
as $$
begin
  if NEW.role = 'system_admin' then
    raise exception
      'system_admin is not an invite role; use transfer_system_admin';
  end if;
  if NEW.role not in ('admin','pm','member','guest') then
    if not exists (
      select 1 from roles
      where company_id = NEW.company_id and name = NEW.role
    ) then
      raise exception 'Unknown role: %', NEW.role;
    end if;
  end if;
  return NEW;
end $$;

drop trigger if exists company_invites_role_guard on company_invites;
create trigger company_invites_role_guard
  before insert or update on company_invites
  for each row
  execute function invites_role_guard();

-- ============ M3: delete guard roles juga menutup invite pending ============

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
  if exists (
    select 1 from company_invites i
    where i.company_id = OLD.company_id
      and i.role = OLD.name
      and i.status = 'pending'
  ) then
    raise exception 'Role % masih dipakai oleh invite pending', OLD.name;
  end if;
  return OLD;
end $$;

-- (trigger roles_delete_guard sudah ada dari 0006 — fungsi di-replace;
-- trigger otomatis memanggil versi baru)

-- ============ M1 (+M3 defense-in-depth): accept_invite re-validate ============

create or replace function accept_invite(p_token uuid)
returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_me uuid := auth.uid();
  v_inv company_invites%rowtype;
  v_my_email text;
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

  -- M1: token TIDAK cukup — caller harus pemilik email yang di-invite.
  select email into v_my_email from auth.users where id = v_me;
  if lower(coalesce(v_my_email, '')) <> v_inv.email then
    raise exception 'This invite was not addressed to your email';
  end if;

  -- M3: role invite harus masih valid (custom role mungkin tak ada lagi).
  if v_inv.role not in ('admin','pm','member','guest') then
    if not exists (
      select 1 from roles
      where company_id = v_inv.company_id and name = v_inv.role
    ) then
      raise exception 'Invited role no longer exists; ask for a new invite';
    end if;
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

-- ============ m3: lock search_path utk reports/permission RPC ============

create or replace function my_permissions()
returns setof text
language sql
stable
set search_path = public, extensions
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

create or replace function report_project_summary(p_project_id uuid)
returns table (status text, total bigint)
language sql
stable
set search_path = public, extensions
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

-- ============ m4: helper RLS definer — revoke public, grant eksplisit ============

revoke execute on function
  active_company(),
  has_perm(text),
  member_role(),
  task_company(uuid),
  req_company(uuid)
from public;

grant execute on function
  active_company(),
  has_perm(text),
  member_role(),
  task_company(uuid),
  req_company(uuid)
to authenticated, service_role;
