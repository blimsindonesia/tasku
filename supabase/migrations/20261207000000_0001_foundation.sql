-- Tasku S0 / 0001 foundation
-- Tenancy, RBAC helpers, domain schemas, notification pipeline tables.
-- Sumber: docs/superpowers/plans/2026-12-07-tasku-full-build.md §1 (kontrak mengikat).

-- ============ TENANCY ============

create table companies (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  plan text not null default 'free' check (plan in ('free','pro','business')),
  is_deleted boolean not null default false,
  deleted_at timestamptz,
  hard_delete_after timestamptz,
  created_at timestamptz not null default now()
);

create table company_members (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  company_id uuid not null references companies(id) on delete cascade,
  -- built-in: system_admin, admin, pm, member, guest; custom role = nama di tabel roles
  role text not null default 'member',
  status text not null default 'active' check (status in ('active','inactive')),
  joined_at timestamptz not null default now(),
  left_at timestamptz,
  leave_reason text,
  unique (user_id, company_id)
);

-- Strict 1-active-company (Global Constraint)
create unique index one_active_membership
  on company_members (user_id) where status = 'active';

create table company_domains (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies(id) on delete cascade,
  domain text not null,
  verified boolean not null default false,
  unique (domain)
);

create table roles (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies(id) on delete cascade,
  name text not null,
  permissions text[] not null default '{}',
  unique (company_id, name)
);

-- ============ PROFILE / INVITES ============

create table user_profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  needs_company boolean not null default false,
  updated_at timestamptz not null default now()
);

create table company_invites (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies(id) on delete cascade,
  email text not null,
  role text not null default 'member' check (role in ('admin','pm','member','guest')),
  invited_by uuid not null references auth.users(id),
  token uuid not null default gen_random_uuid(),
  status text not null default 'pending' check (status in ('pending','accepted','revoked')),
  created_at timestamptz not null default now()
);

-- ============ PROJECT / TEAM / TASK ============

create table projects (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies(id) on delete cascade,
  name text not null,
  status text not null default 'active' check (status in ('active','archived')),
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now()
);

create table team_members (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies(id) on delete cascade,
  project_id uuid, -- NULL = company team
  user_id uuid not null references auth.users(id) on delete cascade,
  team text not null,
  is_leader boolean not null default false,
  unique (company_id, project_id, team, user_id)
);

create table tasks (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references projects(id) on delete cascade,
  title text not null,
  description text,
  assignee_id uuid references auth.users(id),
  team_ref uuid references team_members(id),
  requested_by uuid references auth.users(id), -- guest pengaju (task dari request)
  request_id uuid, -- FK client_requests (dibuat setelah tabel di bawah? urutan: client_requests dulu)
  status text not null default 'todo'
    check (status in ('todo','claimed','in_progress','need_approval','done','rejected')),
  priority text not null default 'normal',
  due_date date,
  approved_by uuid references auth.users(id),
  approved_at timestamptz,
  rejection_reason text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table client_requests (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references projects(id) on delete cascade,
  guest_id uuid not null references auth.users(id) on delete cascade,
  type text not null check (type in ('bug','enhancement')),
  title text not null,
  description text,
  status text not null default 'pending_review'
    check (status in ('pending_review','approved','rejected')),
  pm_decision_by uuid references auth.users(id),
  pm_decision_reason text,
  created_at timestamptz not null default now(),
  decided_at timestamptz
);

alter table tasks
  add constraint tasks_request_fk foreign key (request_id) references client_requests(id);

create table task_activity (
  id uuid primary key default gen_random_uuid(),
  task_id uuid not null references tasks(id) on delete cascade,
  user_id uuid references auth.users(id),
  action text not null,
  reason text,
  created_at timestamptz not null default now()
);

-- ============ CHAT ============

create table chat_channels (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies(id) on delete cascade,
  project_id uuid, -- NULL = company channel
  name text not null,
  kind text not null check (kind in ('company','project'))
);

create table file_uploads (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies(id) on delete cascade,
  project_id uuid,
  uploaded_by uuid not null references auth.users(id) on delete cascade,
  storage_path text not null,
  size_bytes bigint not null,
  uploaded_at timestamptz not null default now()
);

create table chat_messages (
  id uuid primary key default gen_random_uuid(),
  channel_id uuid not null references chat_channels(id) on delete cascade,
  sender_id uuid not null references auth.users(id) on delete cascade,
  body text,
  attachment_ref uuid references file_uploads(id),
  created_at timestamptz not null default now()
);

create table chat_mutes (
  id uuid primary key default gen_random_uuid(),
  channel_id uuid not null references chat_channels(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  muted_at timestamptz not null default now(),
  unique (channel_id, user_id)
);

-- ============ BILLING ============

create table subscriptions (
  id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies(id) on delete cascade,
  plan text not null,
  status text not null check (status in ('trialing','active','past_due','canceled')),
  external_ref text, -- Midtrans transaction id / mock-<uuid>
  current_period_end timestamptz,
  created_at timestamptz not null default now()
);

-- ============ NOTIFICATION PIPELINE ============

create table notify_events (
  id uuid primary key default gen_random_uuid(), -- event_id (dedup client)
  company_id uuid,
  event_type text not null,
  payload jsonb not null default '{}'::jsonb,
  target_user_id uuid references auth.users(id),
  target_role text,
  processed_at timestamptz,
  created_at timestamptz not null default now()
);

create table device_tokens (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  platform text not null,
  token text not null unique,
  last_seen_at timestamptz,
  created_at timestamptz not null default now()
);

create table email_outbox (
  id uuid primary key default gen_random_uuid(),
  to_email text not null,
  subject text,
  payload jsonb,
  created_at timestamptz not null default now(),
  sent_at timestamptz
);

-- ============ HELPERS ============

create or replace function active_company()
returns uuid
language sql
stable
as $$
  select company_id from company_members
  where user_id = auth.uid() and status = 'active'
$$;

create or replace function has_perm(code text)
returns boolean
language sql
stable
as $$
  select exists (
    select 1
    from company_members m
    left join roles r on r.company_id = m.company_id and r.name = m.role
    where m.user_id = auth.uid() and m.status = 'active'
      and (
        -- system_admin & admin: semua 10 permission
        (m.role in ('system_admin','admin')
          and code in ('CAN_CREATE_PROJECT','CAN_MANAGE_USER','CAN_CREATE_TASK','CAN_ASSIGN_TASK',
                       'CAN_APPROVE_TASK','CAN_VIEW_REPORTS','CAN_INVITE_GUEST','CAN_MANAGE_TEAM',
                       'CAN_DELETE_TASK','CAN_ARCHIVE_PROJECT'))
        -- pm: semua kecuali CAN_MANAGE_USER
        or (m.role = 'pm'
          and code in ('CAN_CREATE_PROJECT','CAN_CREATE_TASK','CAN_ASSIGN_TASK','CAN_APPROVE_TASK',
                      'CAN_VIEW_REPORTS','CAN_INVITE_GUEST','CAN_MANAGE_TEAM','CAN_DELETE_TASK','CAN_ARCHIVE_PROJECT'))
        -- member: buat task + hapus task (nuansa "task miliknya" ditegaskan di policy tasks)
        or (m.role = 'member' and code in ('CAN_CREATE_TASK','CAN_DELETE_TASK'))
        -- custom role: lookup tabel roles per company
        or (m.role not in ('system_admin','admin','pm','member','guest')
          and code = any (r.permissions))
      )
  )
$$;

create or replace function task_company(task_id uuid)
returns uuid
language sql
stable
as $$
  select p.company_id from projects p
  where p.id = (select project_id from tasks where id = task_id)
$$;

create or replace function req_company(req_id uuid)
returns uuid
language sql
stable
as $$
  select p.company_id from projects p
  where p.id = (select project_id from client_requests where id = req_id)
$$;

create or replace function member_role()
returns text
language sql
stable
as $$
  select role from company_members
  where user_id = auth.uid() and status = 'active'
$$;

-- ============ RLS ============

alter table companies enable row level security;
alter table company_members enable row level security;
alter table company_domains enable row level security;
alter table roles enable row level security;
alter table user_profiles enable row level security;
alter table company_invites enable row level security;
alter table projects enable row level security;
alter table team_members enable row level security;
alter table tasks enable row level security;
alter table client_requests enable row level security;
alter table task_activity enable row level security;
alter table chat_channels enable row level security;
alter table chat_messages enable row level security;
alter table chat_mutes enable row level security;
alter table file_uploads enable row level security;
alter table subscriptions enable row level security;
alter table notify_events enable row level security;
alter table device_tokens enable row level security;
alter table email_outbox enable row level security;

-- companies
create policy companies_select on companies for select to authenticated
  using (id = active_company());
create policy companies_update on companies for update to authenticated
  using (id = active_company())
  with check (id = active_company());

-- company_members (penulisan via trigger/RPC/flow undangan S1; user bisa lihat roster + riwayat sendiri)
create policy company_members_select on company_members for select to authenticated
  using (company_id = active_company() or user_id = auth.uid());

-- user_profiles
create policy user_profiles_select on user_profiles for select to authenticated
  using (id = auth.uid());
create policy user_profiles_update on user_profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

-- roles (CRUD untuk pemegang CAN_MANAGE_USER)
create policy roles_select on roles for select to authenticated
  using (company_id = active_company() and has_perm('CAN_MANAGE_USER'));
create policy roles_insert on roles for insert to authenticated
  with check (company_id = active_company() and has_perm('CAN_MANAGE_USER'));
create policy roles_update on roles for update to authenticated
  using (company_id = active_company() and has_perm('CAN_MANAGE_USER'));
create policy roles_delete on roles for delete to authenticated
  using (company_id = active_company() and has_perm('CAN_MANAGE_USER'));

-- company_domains
create policy company_domains_select on company_domains for select to authenticated
  using (company_id = active_company());
create policy company_domains_insert on company_domains for insert to authenticated
  with check (company_id = active_company() and has_perm('CAN_MANAGE_USER'));
create policy company_domains_update on company_domains for update to authenticated
  using (company_id = active_company() and has_perm('CAN_MANAGE_USER'));
create policy company_domains_delete on company_domains for delete to authenticated
  using (company_id = active_company() and has_perm('CAN_MANAGE_USER'));

-- company_invites
create policy company_invites_select on company_invites for select to authenticated
  using (company_id = active_company()
         and (has_perm('CAN_MANAGE_USER') or has_perm('CAN_INVITE_GUEST')));
create policy company_invites_insert on company_invites for insert to authenticated
  with check (company_id = active_company() and has_perm('CAN_INVITE_GUEST'));
create policy company_invites_update on company_invites for update to authenticated
  using (company_id = active_company() and has_perm('CAN_MANAGE_USER'));
create policy company_invites_delete on company_invites for delete to authenticated
  using (company_id = active_company() and has_perm('CAN_MANAGE_USER'));

-- projects
create policy projects_select on projects for select to authenticated
  using (company_id = active_company());
create policy projects_insert on projects for insert to authenticated
  with check (company_id = active_company() and has_perm('CAN_CREATE_PROJECT'));
create policy projects_update on projects for update to authenticated
  using (company_id = active_company() and has_perm('CAN_ARCHIVE_PROJECT'));

-- team_members
create policy team_members_select on team_members for select to authenticated
  using (company_id = active_company());
create policy team_members_insert on team_members for insert to authenticated
  with check (company_id = active_company() and has_perm('CAN_MANAGE_TEAM'));
create policy team_members_update on team_members for update to authenticated
  using (company_id = active_company() and has_perm('CAN_MANAGE_TEAM'));
create policy team_members_delete on team_members for delete to authenticated
  using (company_id = active_company() and has_perm('CAN_MANAGE_TEAM'));

-- tasks
create policy tasks_select on tasks for select to authenticated
  using (
    (select p.company_id from projects p where p.id = tasks.project_id) = active_company()
    and (
      member_role() <> 'guest'            -- role internal lihat semua task company
      or tasks.requested_by = auth.uid()  -- guest hanya task yang ia ajukan
    )
  );
create policy tasks_insert on tasks for insert to authenticated
  with check (
    (select p.company_id from projects p where p.id = tasks.project_id) = active_company()
    and has_perm('CAN_CREATE_TASK')
  );
create policy tasks_update on tasks for update to authenticated
  using (
    (select p.company_id from projects p where p.id = tasks.project_id) = active_company()
    and (
      has_perm('CAN_ASSIGN_TASK')                       -- PM/admin: assign, move, approve-flow
      or tasks.assignee_id = auth.uid()                 -- assignee update progres task sendiri
      or (tasks.requested_by = auth.uid() and member_role() = 'guest')
    )
  );
create policy tasks_delete on tasks for delete to authenticated
  using (
    (select p.company_id from projects p where p.id = tasks.project_id) = active_company()
    and has_perm('CAN_DELETE_TASK')
    and (tasks.assignee_id = auth.uid() or has_perm('CAN_ASSIGN_TASK'))
  );

-- client_requests
create policy client_requests_select on client_requests for select to authenticated
  using (
    req_company(client_requests.id) = active_company()
    and (
      member_role() <> 'guest'
      or client_requests.guest_id = auth.uid()
    )
  );
create policy client_requests_insert on client_requests for insert to authenticated
  with check (
    req_company(client_requests.id) = active_company()
    and member_role() = 'guest'
  );
create policy client_requests_update on client_requests for update to authenticated
  using (
    req_company(client_requests.id) = active_company()
    and has_perm('CAN_APPROVE_TASK')
  );

-- task_activity
create policy task_activity_select on task_activity for select to authenticated
  using (
    (select p.company_id from projects p
       where p.id = (select project_id from tasks where id = task_activity.task_id)) = active_company()
  );

-- chat
create policy chat_channels_select on chat_channels for select to authenticated
  using (company_id = active_company());
create policy chat_channels_insert on chat_channels for insert to authenticated
  with check (company_id = active_company() and has_perm('CAN_MANAGE_TEAM'));
create policy chat_channels_update on chat_channels for update to authenticated
  using (company_id = active_company() and has_perm('CAN_MANAGE_TEAM'));
create policy chat_channels_delete on chat_channels for delete to authenticated
  using (company_id = active_company() and has_perm('CAN_MANAGE_TEAM'));

create policy chat_messages_select on chat_messages for select to authenticated
  using ((select c.company_id from chat_channels c where c.id = chat_messages.channel_id) = active_company());
create policy chat_messages_insert on chat_messages for insert to authenticated
  with check ((select c.company_id from chat_channels c where c.id = chat_messages.channel_id) = active_company());

create policy chat_mutes_select on chat_mutes for select to authenticated
  using (user_id = auth.uid());
create policy chat_mutes_insert on chat_mutes for insert to authenticated
  with check (user_id = auth.uid());
create policy chat_mutes_delete on chat_mutes for delete to authenticated
  using (user_id = auth.uid());

-- file_uploads
create policy file_uploads_select on file_uploads for select to authenticated
  using (company_id = active_company());
create policy file_uploads_insert on file_uploads for insert to authenticated
  with check (company_id = active_company());

-- subscriptions (baca: System Admin saja; tulis: via RPC/service role)
create policy subscriptions_select on subscriptions for select to authenticated
  using (company_id = active_company() and member_role() = 'system_admin');

-- notify_events & email_outbox: TANPA policy untuk authenticated (hanya service role).
-- device_tokens: user mengelola token device-nya sendiri.
create policy device_tokens_select on device_tokens for select to authenticated
  using (user_id = auth.uid());
create policy device_tokens_insert on device_tokens for insert to authenticated
  with check (user_id = auth.uid());
create policy device_tokens_delete on device_tokens for delete to authenticated
  using (user_id = auth.uid());
