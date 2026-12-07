import { serve } from "https://deno.land/std@0.168.0/http/server.ts"
import { createClient } from "https://esm.sh/@supabase/supabase-js@2"

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
}

serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders })
  }

  const paymentProvider = Deno.env.get('PAYMENT_PROVIDER') ?? 'mock'
  const supabaseUrl = Deno.env.get('SUPABASE_URL')!
  const supabaseServiceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
  const supabase = createClient(supabaseUrl, supabaseServiceKey)

  try {
    const body = await req.json()

    // Midtrans webhook payload structure:
    // {
    //   "transaction_status": "settlement|cancel|deny|expire|pending",
    //   "order_id": "tasku-company-uuid-timestamp",
    //   "gross_amount": "100000",
    //   "payment_type": "credit_card|gopay|shopeepay|...",
    //   "transaction_id": "midtrans-transaction-id",
    //   "fraud_status": "accept|challenge|deny"
    // }

    const orderId = body.order_id
    const transactionStatus = body.transaction_status
    const fraudStatus = body.fraud_status

    // Parse company_id from order_id format: tasku-{company_id}-{timestamp}
    const match = orderId?.match(/^tasku-([0-9a-f-]+)-\d+$/)
    if (!match) {
      return new Response(JSON.stringify({ error: 'Invalid order_id format' }), { status: 400, headers: corsHeaders })
    }

    const companyId = match[1]

    // Determine payment status
    let status = 'pending'
    if (transactionStatus === 'settlement' && fraudStatus !== 'deny') {
      status = 'paid'
    } else if (transactionStatus === 'cancel' || transactionStatus === 'deny' || transactionStatus === 'expire') {
      status = 'failed'
    }

    // Mock provider: auto-approve everything
    if (paymentProvider === 'mock') {
      status = 'paid'
    }

    // Record payment
    const { data: subId, error } = await supabase.rpc('record_payment', {
      p_company_id: companyId,
      p_plan: 'pro', // could be passed in metadata; default pro
      p_external_ref: body.transaction_id ?? orderId,
      p_status: status,
    })

    if (error) {
      return new Response(JSON.stringify({ error: error.message }), { status: 500, headers: corsHeaders })
    }

    // If paid, send notification to company admins
    if (status === 'paid') {
      await supabase.rpc('notify_insert', {
        p_company_id: companyId,
        p_event_type: 'subscription_activated',
        p_payload: { plan: 'pro', external_ref: body.transaction_id ?? orderId },
        p_target_role: 'admin',
      })
    }

    return new Response(JSON.stringify({ success: true, subscription_id: subId }), { headers: corsHeaders })
  } catch (e) {
    console.error('Midtrans webhook error:', e)
    return new Response(JSON.stringify({ error: 'Internal error' }), { status: 500, headers: corsHeaders })
  }
})