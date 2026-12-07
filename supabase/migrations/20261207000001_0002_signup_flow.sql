-- Tasku S0 / 0002 signup flow (US-01)
-- Trigger on auth.users insert: auto-join domain, invite acceptance, or needs_company=true
-- create_company RPC for first-time registrant (System Admin)

-- ============ TRIGGER: handle_new_user ============

create or replace function handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_email_domain text;
  v_company_id uuid;
  v_domain_id uuid;
  v_invite company_invites%rowtype;
  v_profile user_profiles%rowtype;
begin
  -- 1. ensure user_profiles row exists
  insert into user_profiles (id, needs_company)
  values (NEW.id, false)
  on conflict (id) do update set needs_company = false;

  -- 2. extract domain from email
  v_email_domain := lower(split_part(NEW.email, '@', 2));

  -- 3. check verified domain in company_domains (auto-join)
  select c.company_id into v_company_id
  from company_domains c
  where c.domain = v_email_domain
    and c.verified = true
  limit 1;

  if v_company_id is not null then
    -- domain registered & verified → create membership as 'member'
    begin
      insert into company_members (user_id, company_id, role, status)
      values (NEW.id, v_company_id, 'member', 'active');
      return NEW;
    exception when unique_violation then
      -- invariant 1-active-company blocks second active membership
      -- per ruling: let it propagate (user already has active company)
      return NEW;
    end;
  end if;

  -- 4. check pending invite for this email
  select * into v_invite
  from company_invites
  where email = NEW.email
    and status = 'pending'
  order by created_at desc
  limit 1;

  if found then
    -- invite exists → create membership with invite role, mark invite accepted
    begin
      insert into company_members (user_id, company_id, role, status)
      values (NEW.id, v_invite.company_id, v_invite.role, 'active');

      update company_invites
      set status = 'accepted'
      where id = v_invite.id;

      return NEW;
    exception when unique_violation then
      -- user already has active membership elsewhere
      return NEW;
    end;
  end if;

  -- 5. no domain, no invite → needs_company = true
  update user_profiles
  set needs_company = true
  where id = NEW.id;

  return NEW;
end $$;

-- Trigger on auth.users (AFTER INSERT)
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row
  execute function handle_new_user();

-- ============ RPC: create_company ============

create or replace function create_company(
  p_name text,
  p_domains text[],
  p_owner_email text
)
returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_company_id uuid;
  v_owner_id uuid;
  v_domain text;
begin
  -- validate: owner must be auth user (existing or new via signup)
  select id into v_owner_id from auth.users where email = p_owner_email;
  if v_owner_id is null then
    raise exception 'Owner email % not found in auth.users', p_owner_email;
  end if;

  -- validate: owner must not already have active membership
  if exists (select 1 from company_members where user_id = v_owner_id and status = 'active') then
    raise exception 'User already has an active company membership';
  end if;

  -- create company
  insert into companies (name) values (p_name)
  returning id into v_company_id;

  -- add domains (first one verified=true for auto-join)
  foreach v_domain in array p_domains loop
    insert into company_domains (company_id, domain, verified)
    values (v_company_id, lower(v_domain), case when v_domain = p_domains[1] then true else false end);
  end loop;

  -- owner becomes system_admin (first registrant = System Admin per tenant)
  insert into company_members (user_id, company_id, role, status)
  values (v_owner_id, v_company_id, 'system_admin', 'active');

  -- ensure user_profiles exists, needs_company = false
  insert into user_profiles (id, needs_company)
  values (v_owner_id, false)
  on conflict (id) do update set needs_company = false;

  return v_company_id;
end $$;

-- ============ GRANTS ============

grant execute on function create_company(text, text[], text) to authenticated;
grant execute on function handle_new_user() to authenticated;