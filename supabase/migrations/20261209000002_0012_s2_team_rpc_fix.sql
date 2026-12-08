-- Tasku S2 / 0012 — fix trigger assignee & RPC set_team_leader (follow-up 0010)
-- 1) validate_assignee_in_team: 0010 pertama cek project-level; versi final
--    memvalidasi assignee terhadap TEAM pemilik task (task.team_ref):
--    - task punya team_ref  → assignee HARUS member tim yang sama
--      (company_id, project_id, team identik dgn team_ref).
--    - task tanpa team_ref   → fallback: member aktif di project tsb.
-- 2) set_team_leader: 0010 pertama cek permission via
--    `select has_perm(...) from company_members where user_id = v_caller` —
--    SALAH: has_perm() adalah fungsi level-session (berbasis caller aktif via
--    active_company()), bukan per user_id; dipanggil dalam definer context
--    tanpa konteks caller membuat cek itu selalu false (semua ditolak).
--    Ruling: cek inline matriks role (mirror has_perm di 0007/0001) terhadap
--    caller eksplisit (v_caller) di company target.
-- Idempotent: create or replace.

-- ============ 1. Trigger validasi assignee terhadap team pemilik task ============

create or replace function validate_assignee_in_team()
returns trigger
language plpgsql
as $$
declare
  v_task_project_id uuid := NEW.project_id;
  v_task_company_id uuid;
  v_task_team_id uuid;      -- team_ref dari task (team yang "mempunyai" task)
  v_target_team_id uuid;
begin
  -- Hanya validasi saat assignee_id benar-benar berubah
  if OLD.assignee_id is not distinct from NEW.assignee_id then
    return NEW;
  end if;

  -- Assignee dihapus (NULL) → izinkan (unassign)
  if NEW.assignee_id is null then
    return NEW;
  end if;

  -- Dapatkan company_id dari project task
  select company_id into v_task_company_id
  from projects where id = v_task_project_id;
  if v_task_company_id is null then
    raise exception 'Task project not found: %', v_task_project_id;
  end if;

  -- Dapatkan team_ref task (team yang "mempunyai" task ini)
  select team_ref into v_task_team_id from tasks where id = NEW.id;

  if v_task_team_id is not null then
    -- Task punya team_ref → assignee HARUS member tim yang SAMA
    -- (company_id, project_id, team identik dgn team_ref).
    select tm.id into v_target_team_id
    from team_members tm
    join company_members cm on cm.user_id = tm.user_id
       and cm.company_id = tm.company_id
       and cm.status = 'active'
    join team_members tm_ref on tm_ref.id = v_task_team_id
    where tm.company_id = tm_ref.company_id
      and tm.project_id is not distinct from tm_ref.project_id
      and tm.team = tm_ref.team
      and tm.user_id = NEW.assignee_id
    limit 1;

    if v_target_team_id is null then
      raise exception 'Assignee is not an active member of the task team';
    end if;
  else
    -- Task TANPA team_ref → fallback: member aktif di project tsb.
    select tm.id into v_target_team_id
    from team_members tm
    join company_members cm on cm.user_id = tm.user_id
       and cm.company_id = tm.company_id
       and cm.status = 'active'
    where tm.project_id = v_task_project_id
      and tm.company_id = v_task_company_id
      and tm.user_id = NEW.assignee_id
    limit 1;

    if v_target_team_id is null then
      raise exception 'Assignee is not an active member of the task project';
    end if;
  end if;

  return NEW;
end $$;

drop trigger if exists tasks_assignee_team_guard on tasks;
create trigger tasks_assignee_team_guard
  before update of assignee_id on tasks
  for each row
  execute function validate_assignee_in_team();

-- ============ 2. RPC set_team_leader (cek permission inline) ============

create or replace function set_team_leader(p_team_member_id uuid, p_make_leader boolean)
returns void
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_caller uuid := auth.uid();
  v_company_id uuid;
begin
  if v_caller is null then
    raise exception 'Not authenticated';
  end if;

  -- Dapatkan company_id dari team_member target
  select company_id into v_company_id
  from team_members
  where id = p_team_member_id;
  if v_company_id is null then
    raise exception 'Team member not found: %', p_team_member_id;
  end if;

  -- Cek caller punya CAN_MANAGE_TEAM di company tsb (cek inline —
  -- has_perm() ter-evaluasi sebagai definer/owner, bukan caller).
  -- Matriks: SA/admin/pm = CAN_MANAGE_TEAM; custom = ada di roles.permissions.
  if not exists (
    select 1 from company_members m
    where m.user_id = v_caller
      and m.company_id = v_company_id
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
  ) then
    raise exception 'Permission denied: CAN_MANAGE_TEAM required';
  end if;

  -- Update is_leader (unique index one_leader_per_team mencegah duplikat leader)
  update team_members
  set is_leader = p_make_leader
  where id = p_team_member_id;
  if not found then
    raise exception 'Team member not found: %', p_team_member_id;
  end if;
end $$;

revoke execute on function set_team_leader(uuid, boolean) from public;
grant execute on function set_team_leader(uuid, boolean) to authenticated;
