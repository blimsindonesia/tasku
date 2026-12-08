-- Tasku S2 / 0011 — team CRUD RPCs + permission helper
-- Sources: docs/superpowers/plans/2026-12-09-s2-teams.md (Task 2)
--   + 0010/0012 (one-leader-per-team index, set_team_leader, assignee guard)
-- Immutable: 0001–0010b, 0012 tidak di-rewrite.
--
-- Ruling: semua RPC management tim gate CAN_MANAGE_TEAM di company aktif,
-- dicek eksplisit via helper has_team_mgmt(p_company_id) (pola 0012 —
-- has_perm() level-session tidak bisa dipakai per-company di definer context).
-- Read (list_*) terbuka untuk member aktif company; write (create/add/remove)
-- butuh CAN_MANAGE_TEAM.

-- ============ 1. Helper: caller punya CAN_MANAGE_TEAM di company tertentu ============

create or replace function has_team_mgmt(p_company_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public, extensions
as $$
  select exists (
    select 1 from company_members m
    where m.user_id = auth.uid()
      and m.company_id = p_company_id
      and m.status = 'active'
      and (
        m.role in ('system_admin', 'admin', 'pm')
        or (
          m.role not in ('system_admin', 'admin', 'pm', 'member', 'guest')
          and exists (
            select 1 from roles r
            where r.company_id = m.company_id
              and r.name = m.role
              and 'CAN_MANAGE_TEAM' = any (r.permissions)
          )
        )
      )
  )
$$;

revoke execute on function has_team_mgmt(uuid) from public;
grant execute on function has_team_mgmt(uuid) to authenticated, service_role;

-- ============ 2. create_team ============
-- p_project_id NULL = company team; terisi = project team.
-- p_leader_id menjadi is_leader=true (unique index one_leader_per_team).
-- Return: team_members.id baris leader.

create or replace function create_team(p_name text, p_project_id uuid default null, p_leader_id uuid default null)
returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_caller uuid := auth.uid();
  v_company uuid := active_company();
  v_team uuid := trim(coalesce(p_name, ''));
  v_team_id uuid;
begin
  if v_caller is null then raise exception 'Not authenticated'; end if;
  if v_company is null then raise exception 'No active company membership'; end if;
  if not has_team_mgmt(v_company) then
    raise exception 'Permission denied: CAN_MANAGE_TEAM required';
  end if;
  if v_team = '' then
    raise exception 'Team name must not be empty';
  end if;
  if p_leader_id is null then
    raise exception 'A team leader is required (p_leader_id)';
  end if;

  if not exists (
    select 1 from company_members
    where user_id = p_leader_id and company_id = v_company and status = 'active'
  ) then
    raise exception 'Team leader must be an active company member';
  end if;

  if p_project_id is not null then
    if not exists (select 1 from projects where id = p_project_id and company_id = v_company) then
      raise exception 'Project does not belong to the active company';
    end if;
  end if;

  -- Nama tim unik per (company, project-scope) — tim diidentifikasi via
  -- (company_id, project_id, team) di seluruh RPC S2.
  if exists (
    select 1 from team_members
    where company_id = v_company
      and project_id is not distinct from p_project_id
      and team = v_team
  ) then
    raise exception 'A team with this name already exists in this scope';
  end if;

  insert into team_members (company_id, project_id, team, user_id, is_leader)
  values (v_company, p_project_id, v_team, p_leader_id, true)
  returning id into v_team_id;

  return v_team_id;
end $$;

revoke execute on function create_team(text, uuid, uuid) from public;
grant execute on function create_team(text, uuid, uuid) to authenticated;

-- ============ 3. add_team_member ============
-- p_team_id = team_members.id salah satu anggota (mengidentifikasi team-nya).
-- p_make_leader=true hanya boleh bila tim belum punya leader.

create or replace function add_team_member(p_team_id uuid, p_user_id uuid, p_make_leader boolean default false)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_caller uuid := auth.uid();
  v_ref team_members%rowtype;
begin
  if v_caller is null then raise exception 'Not authenticated'; end if;

  select * into v_ref from team_members where id = p_team_id;
  if not found then
    raise exception 'Team not found: %', p_team_id;
  end if;
  if not has_team_mgmt(v_ref.company_id) then
    raise exception 'Permission denied: CAN_MANAGE_TEAM required';
  end if;

  if not exists (
    select 1 from company_members
    where user_id = p_user_id and company_id = v_ref.company_id and status = 'active'
  ) then
    raise exception 'User must be an active member of the team''s company';
  end if;

  if exists (
    select 1 from team_members tm
    where tm.company_id = v_ref.company_id
      and tm.project_id is not distinct from v_ref.project_id
      and tm.team = v_ref.team
      and tm.user_id = p_user_id
  ) then
    raise exception 'User is already a member of this team';
  end if;

  if p_make_leader then
    if exists (
      select 1 from team_members tm
      where tm.company_id = v_ref.company_id
        and tm.project_id is not distinct from v_ref.project_id
        and tm.team = v_ref.team
        and tm.is_leader
    ) then
      raise exception 'Team already has a leader; use set_team_leader to change it';
    end if;
  end if;

  insert into team_members (company_id, project_id, team, user_id, is_leader)
  values (v_ref.company_id, v_ref.project_id, v_ref.team, p_user_id, p_make_leader);
end $$;

revoke execute on function add_team_member(uuid, uuid, boolean) from public;
grant execute on function add_team_member(uuid, uuid, boolean) to authenticated;

-- ============ 4. remove_team_member ============
-- Leader tidak bisa dikeluarkan (harus transfer leader dulu via set_team_leader).

create or replace function remove_team_member(p_team_member_id uuid)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_caller uuid := auth.uid();
  v_ref team_members%rowtype;
begin
  if v_caller is null then raise exception 'Not authenticated'; end if;

  select * into v_ref from team_members where id = p_team_member_id;
  if not found then
    raise exception 'Team member not found: %', p_team_member_id;
  end if;
  if not has_team_mgmt(v_ref.company_id) then
    raise exception 'Permission denied: CAN_MANAGE_TEAM required';
  end if;
  if v_ref.is_leader then
    raise exception 'Cannot remove the team leader; appoint a new leader first (set_team_leader)';
  end if;

  delete from team_members where id = p_team_member_id;
end $$;

revoke execute on function remove_team_member(uuid) from public;
grant execute on function remove_team_member(uuid) to authenticated;

-- ============ 5. list_teams ============
-- p_project_id NULL → company teams; terisi → project teams project tsb.

create or replace function list_teams(p_project_id uuid default null)
returns table (team_name text, project_id uuid, leader_user_id uuid, member_count int)
language sql
stable
security definer
set search_path = public, extensions
as $$
  select tm.team as team_name,
         tm.project_id,
         (array_agg(tm.user_id) filter (where tm.is_leader))[1] as leader_user_id,
         count(*)::int as member_count
  from team_members tm
  where tm.company_id = active_company()
    and (
      (p_project_id is null and tm.project_id is null)
      or (p_project_id is not null and tm.project_id = p_project_id)
    )
  group by tm.team, tm.project_id
  order by tm.team
$$;

revoke execute on function list_teams(uuid) from public;
grant execute on function list_teams(uuid) to authenticated;

-- ============ 6. list_team_members ============
-- p_team_id = team_members.id salah satu anggota (mengidentifikasi team-nya).

create or replace function list_team_members(p_team_id uuid)
returns table (team_member_id uuid, user_id uuid, email text, is_leader boolean)
language sql
stable
security definer
set search_path = public, extensions
as $$
  with ref as (
    select company_id, project_id, team from team_members where id = p_team_id limit 1
  )
  select tm.id as team_member_id,
         tm.user_id,
         u.email,
         tm.is_leader
  from team_members tm
  cross join ref
  left join auth.users u on u.id = tm.user_id
  where tm.company_id = ref.company_id
    and tm.project_id is not distinct from ref.project_id
    and tm.team = ref.team
  order by tm.is_leader desc, u.email
$$;

revoke execute on function list_team_members(uuid) from public;
grant execute on function list_team_members(uuid) to authenticated;
