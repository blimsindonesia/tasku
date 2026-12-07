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

  const supabaseUrl = Deno.env.get('SUPABASE_URL')!
  const supabaseServiceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
  const supabase = createClient(supabaseUrl, supabaseServiceKey)

  const resendApiKey = Deno.env.get('RESEND_API_KEY')
  if (!resendApiKey) {
    return new Response(JSON.stringify({ error: 'RESEND_API_KEY not set' }), { status: 500, headers: corsHeaders })
  }

  // Get unsent emails (batch of 50)
  const { data: emails, error } = await supabase
    .from('email_outbox')
    .select('*')
    .is('sent_at', null)
    .limit(50)

  if (error) {
    return new Response(JSON.stringify({ error: error.message }), { status: 500, headers: corsHeaders })
  }

  if (!emails || emails.length === 0) {
    return new Response(JSON.stringify({ processed: 0 }), { headers: corsHeaders })
  }

  let processed = 0

  for (const email of emails) {
    try {
      const response = await fetch('https://api.resend.com/emails', {
        method: 'POST',
        headers: {
          'Authorization': `Bearer ${resendApiKey}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          from: 'Tasku <noreply@tasku.app>',
          to: email.to_email,
          subject: email.subject ?? 'Tasku Notification',
          html: email.payload?.html ?? email.payload?.text ?? 'You have a new notification from Tasku.',
        }),
      })

      if (!response.ok) {
        const err = await response.text()
        throw new Error(`Resend error: ${err}`)
      }

      // Mark sent
      await supabase
        .from('email_outbox')
        .update({ sent_at: new Date().toISOString() })
        .eq('id', email.id)

      processed++
    } catch (e) {
      console.error(`Failed to send email ${email.id}:`, e)
      // Don't mark as sent - will retry next run
    }
  }

  return new Response(JSON.stringify({ processed }), { headers: corsHeaders })
})