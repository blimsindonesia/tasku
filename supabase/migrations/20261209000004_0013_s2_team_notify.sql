-- Tasku S2 / 0013 — notifikasi task baru ke tim (target_role='team_members')
-- Sources: master plan S2 Task 3 ("notifikasi otomati task→tim, event task.created,
--          target team_members tim tsb") + 0003 task_created_notify.
--
-- Ruling: pipeline S0 (0003) task_created_notify HANYA menotif assignee
-- (target_user_id). "Notif ke tim" belum ada. S2 menambah event kedua dengan
-- target_role='team_members' + payload.team_ref (team_members.id pemilik task).
-- Edge function notify-fanout menambahkan branch team_members (resolusi tim →
-- seluruh user_id tim → device_tokens), TIDAK bergantung S4 chat channel.
-- Idempotent: create or replace.

create or replace function task_created_notify()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_company uuid;
  v_team team_members%rowtype;
begin
  select company_id into v_company from projects where id = NEW.project_id;

  -- 1) notify assignee (perilaku 0003, dipertahankan)
  if NEW.assignee_id is not null then
    perform notify_insert(
      v_company,
      'task_created',
      jsonb_build_object('task_id', NEW.id, 'title', NEW.title, 'project_id', NEW.project_id),
      NEW.assignee_id,
      null
    );
  end if;

  -- 2) S2: notify seluruh member tim pemilik task (via team_ref)
  if NEW.team_ref is not null then
    select * into v_team from team_members where id = NEW.team_ref;
    if found then
      perform notify_insert(
        v_company,
        'task_created',
        jsonb_build_object(
          'task_id', NEW.id,
          'title', NEW.title,
          'project_id', NEW.project_id,
          'team_ref', NEW.team_ref
        ),
        null,
        'team_members'
      );
    end if;
  end if;

  return NEW;
end $$;

-- trigger task_created_notify_trg sudah ada (0003) — memanggil versi baru.

revoke execute on function task_created_notify() from public;
grant execute on function task_created_notify() to authenticated;
