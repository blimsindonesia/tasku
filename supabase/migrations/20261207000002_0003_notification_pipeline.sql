-- Tasku S0 / 0003 notification pipeline
-- pg_cron jobs + trigger to fan-out notify_events → FCM (edge fn) + email (edge fn)

-- ============ pg_cron ============

-- Enable pg_cron extension (requires superuser; on Supabase: already available via dashboard or migration with supabase_admin)
create extension if not exists pg_cron;

-- Cron job: notify-fanout every 30 seconds
select cron.schedule(
  'notify-fanout-30s',
  '* * * * *', -- every minute (Supabase pg_cron minimum is 1 minute; 30s would need two offset jobs)
  $$
  select notify_fanout();
  $$
);

-- Cron job: email-outbox every 60 seconds
select cron.schedule(
  'email-outbox-60s',
  '* * * * *',
  $$
  select email_outbox_process();
  $$
);

-- ============ EDGE FUNCTION STUBS (placeholders - actual code in supabase/functions/) ============

-- These are called by pg_cron. Implementations live in:
-- supabase/functions/notify-fanout/index.ts
-- supabase/functions/email-outbox/index.ts

-- notify_fanout(): processes notify_events, sends FCM via Firebase Admin, dedup by event_id
-- email_outbox_process(): processes email_outbox, sends via Resend

-- ============ DB TRIGGERS for notify_events ============

-- Helper to insert notify_event
create or replace function notify_insert(
  p_company_id uuid,
  p_event_type text,
  p_payload jsonb,
  p_target_user_id uuid default null,
  p_target_role text default null
)
returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_event_id uuid;
begin
  insert into notify_events (company_id, event_type, payload, target_user_id, target_role)
  values (p_company_id, p_event_type, p_payload, p_target_user_id, p_target_role)
  returning id into v_event_id;
  return v_event_id;
end $$;

-- Trigger: new task created → notify assignee + team leads
create or replace function task_created_notify()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  -- notify assignee
  if NEW.assignee_id is not null then
    perform notify_insert(
      (select company_id from projects where id = NEW.project_id),
      'task_created',
      jsonb_build_object('task_id', NEW.id, 'title', NEW.title, 'project_id', NEW.project_id),
      NEW.assignee_id,
      null
    );
  end if;

  -- notify team leads of project (optional: can be expanded)
  return NEW;
end $$;

drop trigger if exists task_created_notify_trg on tasks;
create trigger task_created_notify_trg
  after insert on tasks
  for each row
  execute function task_created_notify();

-- Trigger: task status change (need_approval → notify approvers)
create or replace function task_status_change_notify()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  if OLD.status IS DISTINCT FROM NEW.status then
    -- if moving to need_approval, notify users with CAN_APPROVE_TASK in same company
    if NEW.status = 'need_approval' then
      -- Fan-out to all members with CAN_APPROVE_TASK in this company
      -- Target role 'pm' + 'admin' + 'system_admin' + custom roles with CAN_APPROVE_TASK
      perform notify_insert(
        (select company_id from projects where id = NEW.project_id),
        'task_need_approval',
        jsonb_build_object('task_id', NEW.id, 'title', NEW.title, 'project_id', NEW.project_id),
        null,
        'approvers'
      );
    end if;

    -- if approved/rejected, notify assignee/requester
    if NEW.status in ('done', 'rejected') then
      if NEW.assignee_id is not null then
        perform notify_insert(
          (select company_id from projects where id = NEW.project_id),
          'task_status_changed',
          jsonb_build_object('task_id', NEW.id, 'new_status', NEW.status, 'title', NEW.title),
          NEW.assignee_id,
          null
        );
      end if;
      if NEW.requested_by is not null then
        perform notify_insert(
          (select company_id from projects where id = NEW.project_id),
          'task_status_changed',
          jsonb_build_object('task_id', NEW.id, 'new_status', NEW.status, 'title', NEW.title),
          NEW.requested_by,
          null
        );
      end if;
    end if;
  end if;
  return NEW;
end $$;

drop trigger if exists task_status_change_notify_trg on tasks;
create trigger task_status_change_notify_trg
  after update on tasks
  for each row
  execute function task_status_change_notify();

-- Trigger: new chat message → notify channel members (except sender + muted)
create or replace function chat_message_notify()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_company_id uuid;
begin
  select c.company_id into v_company_id
  from chat_channels c
  where c.id = NEW.channel_id;

  -- Fan-out to channel members; edge function will filter sender + muted
  perform notify_insert(
    v_company_id,
    'chat_message',
    jsonb_build_object(
      'message_id', NEW.id,
      'channel_id', NEW.channel_id,
      'sender_id', NEW.sender_id,
      'body', NEW.body
    ),
    null, -- target_user_id: null = broadcast to channel
    'channel_members'
  );
  return NEW;
end $$;

drop trigger if exists chat_message_notify_trg on chat_messages;
create trigger chat_message_notify_trg
  after insert on chat_messages
  for each row
  execute function chat_message_notify();

-- Trigger: new client request → notify PMs (CAN_APPROVE_TASK)
create or replace function client_request_notify()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  perform notify_insert(
    (select company_id from projects where id = NEW.project_id),
    'client_request',
    jsonb_build_object('request_id', NEW.id, 'title', NEW.title, 'type', NEW.type, 'project_id', NEW.project_id),
    null,
    'approvers'
  );
  return NEW;
end $$;

drop trigger if exists client_request_notify_trg on client_requests;
create trigger client_request_notify_trg
  after insert on client_requests
  for each row
  execute function client_request_notify();

-- ============ HELPER RPCs for edge functions ============

-- Get user_ids of members with CAN_APPROVE_TASK permission in a company
create or replace function get_approver_user_ids(p_company_id uuid)
returns table (user_id uuid)
language sql
stable
as $$
  select distinct m.user_id
  from company_members m
  left join roles r on r.company_id = m.company_id and r.name = m.role
  where m.company_id = p_company_id
    and m.status = 'active'
    and (
      m.role in ('system_admin', 'admin', 'pm')
      or (m.role not in ('system_admin','admin','pm','member','guest')
        and 'CAN_APPROVE_TASK' = any (r.permissions))
    )
$$;

-- Process email outbox (called by pg_cron)
create or replace function email_outbox_process()
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_email email_outbox%rowtype;
  v_count int := 0;
begin
  -- This is a stub - actual sending happens in edge function email-outbox
  -- The edge function calls this to get pending emails, but we keep it for completeness
  -- In practice, the edge function queries email_outbox directly
  return 0;
end $$;

-- Process notify events (called by pg_cron) - stub
create or replace function notify_fanout()
returns int
language plpgsql
security definer
set search_path = public, extensions
as $$
begin
  -- This is a stub - actual sending happens in edge function notify-fanout
  return 0;
end $$;

-- ============ GRANTS ============

grant execute on function notify_insert(uuid, text, jsonb, uuid, text) to authenticated;
grant execute on function task_created_notify() to authenticated;
grant execute on function task_status_change_notify() to authenticated;
grant execute on function chat_message_notify() to authenticated;
grant execute on function client_request_notify() to authenticated;
grant execute on function get_approver_user_ids(uuid) to authenticated;
grant execute on function email_outbox_process() to authenticated;
grant execute on function notify_fanout() to authenticated;