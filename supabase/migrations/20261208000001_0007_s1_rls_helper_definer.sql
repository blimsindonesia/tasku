-- Tasku S1 / 0007 — fix: helper RLS harus SECURITY DEFINER
-- Masalah: active_company()/has_perm()/member_role()/task_company()/req_company()
-- adalah fungsi SQL biasa yang query tabel ber-RLS (company_members, tasks,
-- projects, client_requests). Saat dievaluasi untuk role yang TERSUBJEK RLS
-- (authenticated), policy RLS pada tabel yang di-query memanggil helper yang
-- sama → rekursi tak terhingga (54001 stack depth limit).
-- Fix (pola standar multi-tenant Supabase): semua helper = SECURITY DEFINER
-- (jalan sebagai owner postgres → bypass RLS tabel referensi; auth.uid() tetap
-- membaca claim JWT caller → semantik per-pemakai tidak berubah).

create or replace function active_company()
returns uuid
language sql
stable
security definer
set search_path = public, extensions
as $$
  select company_id from company_members
  where user_id = auth.uid() and status = 'active'
$$;

create or replace function has_perm(code text)
returns boolean
language sql
stable
security definer
set search_path = public, extensions
as $$
  select exists (
    select 1
    from company_members m
    left join roles r on r.company_id = m.company_id and r.name = m.role
    where m.user_id = auth.uid() and m.status = 'active'
      and (
        (m.role in ('system_admin','admin')
          and code in ('CAN_CREATE_PROJECT','CAN_MANAGE_USER','CAN_CREATE_TASK','CAN_ASSIGN_TASK',
                       'CAN_APPROVE_TASK','CAN_VIEW_REPORTS','CAN_INVITE_GUEST','CAN_MANAGE_TEAM',
                       'CAN_DELETE_TASK','CAN_ARCHIVE_PROJECT'))
        or (m.role = 'pm'
          and code in ('CAN_CREATE_PROJECT','CAN_CREATE_TASK','CAN_ASSIGN_TASK','CAN_APPROVE_TASK',
                      'CAN_VIEW_REPORTS','CAN_INVITE_GUEST','CAN_MANAGE_TEAM','CAN_DELETE_TASK','CAN_ARCHIVE_PROJECT'))
        or (m.role = 'member' and code in ('CAN_CREATE_TASK','CAN_DELETE_TASK'))
        or (m.role not in ('system_admin','admin','pm','member','guest')
          and code = any (r.permissions))
      )
  )
$$;

create or replace function member_role()
returns text
language sql
stable
security definer
set search_path = public, extensions
as $$
  select role from company_members
  where user_id = auth.uid() and status = 'active'
$$;

create or replace function task_company(task_id uuid)
returns uuid
language sql
stable
security definer
set search_path = public, extensions
as $$
  select p.company_id from projects p
  where p.id = (select project_id from tasks where id = task_id)
$$;

create or replace function req_company(req_id uuid)
returns uuid
language sql
stable
security definer
set search_path = public, extensions
as $$
  select p.company_id from projects p
  where p.id = (select project_id from client_requests where id = req_id)
$$;
