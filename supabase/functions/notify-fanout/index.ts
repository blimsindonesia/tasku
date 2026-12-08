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

  // Get unprocessed notify_events (batch of 100)
  const { data: events, error } = await supabase
    .from('notify_events')
    .select('*')
    .is('processed_at', null)
    .limit(100)

  if (error) {
    return new Response(JSON.stringify({ error: error.message }), { status: 500, headers: corsHeaders })
  }

  if (!events || events.length === 0) {
    return new Response(JSON.stringify({ processed: 0 }), { headers: corsHeaders })
  }

  const fcmServiceAccount = Deno.env.get('FCM_SERVICE_ACCOUNT')
  let firebaseApp: any = null
  let messaging: any = null

  if (fcmServiceAccount) {
    try {
      const { initializeApp, cert, getMessaging } = await import("https://esm.sh/firebase-admin@12.0.0")
      const serviceAccount = JSON.parse(fcmServiceAccount)
      firebaseApp = initializeApp({ credential: cert(serviceAccount) })
      messaging = getMessaging(firebaseApp)
    } catch (e) {
      console.error('Firebase init failed:', e)
    }
  }

  let processed = 0

  for (const event of events) {
    try {
      let targets: string[] = []

      if (event.target_user_id) {
        // Single user target
        const { data: tokens } = await supabase
          .from('device_tokens')
          .select('token')
          .eq('user_id', event.target_user_id)
        targets = tokens?.map(t => t.token) ?? []
      } else if (event.target_role === 'admin') {
        // All system_admin & admin members in company (via RPC get_admin_user_ids)
        const { data: members } = await supabase
          .rpc('get_admin_user_ids', { p_company_id: event.company_id })
        const userIds = members?.map((m: any) => m.user_id) ?? []
        if (userIds.length > 0) {
          const { data: tokens } = await supabase
            .from('device_tokens')
            .select('token')
            .in('user_id', userIds)
          targets = tokens?.map(t => t.token) ?? []
        }
      } else if (event.target_role === 'approvers') {
        // All members with CAN_APPROVE_TASK in company
        const { data: members } = await supabase
          .rpc('get_approver_user_ids', { p_company_id: event.company_id })
        const userIds = members?.map(m => m.user_id) ?? []
        if (userIds.length > 0) {
          const { data: tokens } = await supabase
            .from('device_tokens')
            .select('token')
            .in('user_id', userIds)
          targets = tokens?.map(t => t.token) ?? []
        }
      } else if (event.target_role === 'channel_members') {
        // All members of chat channel (excluding sender + muted)
        const channelId = event.payload.channel_id as string
        const senderId = event.payload.sender_id as string

        // Get channel members (via team_members or company_members depending on channel kind)
        const { data: channel } = await supabase
          .from('chat_channels')
          .select('company_id, project_id, kind')
          .eq('id', channelId)
          .single()

        if (channel) {
          let memberIds: string[] = []
          if (channel.kind === 'project' && channel.project_id) {
            const { data: tms } = await supabase
              .from('team_members')
              .select('user_id')
              .eq('project_id', channel.project_id)
            memberIds = tms?.map(t => t.user_id) ?? []
          } else {
            const { data: cms } = await supabase
              .from('company_members')
              .select('user_id')
              .eq('company_id', channel.company_id)
              .eq('status', 'active')
            memberIds = cms?.map(c => c.user_id) ?? []
          }

          // Exclude sender
          memberIds = memberIds.filter(id => id !== senderId)

          // Exclude muted users
          const { data: muted } = await supabase
            .from('chat_mutes')
            .select('user_id')
            .eq('channel_id', channelId)
          const mutedIds = muted?.map(m => m.user_id) ?? []
          memberIds = memberIds.filter(id => !mutedIds.includes(id))

          if (memberIds.length > 0) {
            const { data: tokens } = await supabase
              .from('device_tokens')
              .select('token')
              .in('user_id', memberIds)
            targets = tokens?.map(t => t.token) ?? []
          }
        }
      } else if (event.target_role === 'team_members') {
        // S2: all members of the team owning the task (payload.team_ref =
        // team_members.id of the task's team_ref). Independent of S4 chat.
        const teamRef = event.payload.team_ref as string
        if (teamRef) {
          const { data: ref } = await supabase
            .from('team_members')
            .select('company_id, project_id, team')
            .eq('id', teamRef)
            .single()

          if (ref) {
            let q = supabase
              .from('team_members')
              .select('user_id')
              .eq('company_id', ref.company_id)
              .eq('team', ref.team)
            if (ref.project_id) q = q.eq('project_id', ref.project_id)
            else q = q.is('project_id', null)
            const { data: tms } = await q
            const memberIds = tms?.map(t => t.user_id) ?? []

            if (memberIds.length > 0) {
              const { data: tokens } = await supabase
                .from('device_tokens')
                .select('token')
                .in('user_id', memberIds)
              targets = tokens?.map(t => t.token) ?? []
            }
          }
        }
      }

      // Send FCM if we have tokens and messaging is available
      if (targets.length > 0 && messaging) {
        const payload = {
          notification: {
            title: event.event_type.replace(/_/g, ' '),
            body: event.payload.body as string ?? 'New notification',
          },
          data: {
            event_id: event.id,
            event_type: event.event_type,
            ...Object.fromEntries(Object.entries(event.payload).map(([k, v]) => [k, JSON.stringify(v)])),
          },
        }

        // Send multicast (max 500 tokens per call)
        for (let i = 0; i < targets.length; i += 500) {
          const batch = targets.slice(i, i + 500)
          await messaging.sendEachForMulticast({ tokens: batch, ...payload })
        }
      }

      // Mark processed
      await supabase
        .from('notify_events')
        .update({ processed_at: new Date().toISOString() })
        .eq('id', event.id)

      processed++
    } catch (e) {
      console.error(`Failed to process event ${event.id}:`, e)
      // Don't mark as processed - will retry next run
    }
  }

  return new Response(JSON.stringify({ processed }), { headers: corsHeaders })
})