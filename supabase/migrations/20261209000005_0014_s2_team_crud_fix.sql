-- Tasku S2 / 0014 — fix create_team (follow-up 0011)
-- 0011 yang ter-apply di prod punya bug: deklarasi `v_team uuid` padahal
-- diinisialisasi dari `trim(coalesce(p_name,''))` (text) → runtime error
-- 22P02 saat fungsi dipanggil. Migrasi immutable → re-define di 0014
-- (fresh install & prod konvergen ke versi final ini).

create or replace function create_team(p_name text, p_project_id uuid default null, p_leader_id uuid default null)
returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_caller uuid := auth.uid();
  v_company uuid := active_company();
  v_team text := trim(coalesce(p_name, ''));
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

-- (grant 0011 tetap berlaku: create_team(text, uuid, uuid) to authenticated)
