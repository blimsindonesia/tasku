-- Tasku S0 / 0004 payment (mock + midtrans scaffold)
-- Payment provider switching via PAYMENT_PROVIDER env var
-- Midtrans webhook → subscription record (mock auto-approves)

-- ============ RPC: record_payment ============

create or replace function record_payment(
  p_company_id uuid,
  p_plan text,
  p_external_ref text,
  p_status text,
  p_period_end timestamptz default null
)
returns uuid
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_subscription_id uuid;
  v_period_end timestamptz;
begin
  -- validate plan
  if p_plan not in ('free', 'pro', 'business') then
    raise exception 'Invalid plan: %', p_plan;
  end if;

  -- validate company exists
  if not exists (select 1 from companies where id = p_company_id) then
    raise exception 'Company not found: %', p_company_id;
  end if;

  -- mock auto-approve: if PAYMENT_PROVIDER=mock or status='paid', set active
  -- (actual provider check happens in edge function via env var)
  v_period_end := p_period_end;
  if v_period_end is null then
    v_period_end := now() + interval '1 month';
  end if;

  insert into subscriptions (company_id, plan, status, external_ref, current_period_end)
  values (p_company_id, p_plan,
    case
      when p_status = 'paid' then 'active'
      when p_status = 'settlement' then 'active'
      else 'trialing'
    end,
    p_external_ref, v_period_end)
  on conflict (company_id) do update set
    plan = excluded.plan,
    status = excluded.status,
    external_ref = excluded.external_ref,
    current_period_end = excluded.current_period_end
  returning id into v_subscription_id;

  -- update company plan
  update companies
  set plan = p_plan
  where id = p_company_id;

  return v_subscription_id;
end $$;

-- ============ EDGE FUNCTION: midtrans-webhook (mock) ============

-- Implementation in supabase/functions/midtrans-webhook/index.ts

-- ============ GRANTS ============

grant execute on function record_payment(uuid, text, text, text, timestamptz) to authenticated;