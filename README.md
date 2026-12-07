# Tasku — Multi-tenant WorkOS SaaS

Flutter (web/Android/iOS) + Supabase backend. GetX state management. Package: `id.blims.tasku`.

## Sprints (S0–S8)

| Sprint | Focus | Status |
|--------|-------|--------|
| S0 | Foundation: repo, DB schema, auth flow, notifications, payments, CI | ✅ Complete |
| S1 | Company/team CRUD, invitations, System Admin console | ⏳ |
| S2 | Projects, teams, tasks (mandatory approval flow) | ⏳ |
| S3 | Real-time chat, file uploads, mentions, mutes | ⏳ |
| S4 | Client portal (guest requests), public links, PM review | ⏳ |
| S5 | Reports, dashboards, exports | ⏳ |
| S6 | Subscriptions (Midtrans), plan enforcement, limits | ⏳ |
| S7 | Mobile polish, offline, push (FCM), biometric | ⏳ |
| S8 | Hardening, P1 reminders, load tests, docs, release | ⏳ |

## Stack

- **Frontend**: Flutter 3.x, GetX (MVC), `get_cli` v1.9.1
- **Backend**: Supabase (PostgreSQL, Auth, Realtime, Edge Functions, pg_cron)
- **Payments**: Midtrans (production), `PAYMENT_PROVIDER=mock|midtrans` (dev)
- **Email**: Resend (API key in `.env` / GitHub secret)
- **Push**: Firebase FCM (service account in `fcm/` / GitHub secret)

## Local Development

```bash
# Prerequisites
flutter --version     # 3.x
get --version         # 1.9.1
supabase --version    # 3.4.0

# Flutter app
cd tasku
flutter pub get
flutter run -d chrome  # or android/ios

# Supabase (requires Docker for local stack)
supabase start
supabase db push
supabase functions serve
```

## CI/CD

GitHub Actions (`.github/workflows/ci.yml`):
- Flutter: analyze + test on every push/PR
- Supabase: deploy migrations + edge functions on push to main (requires secrets)

Required secrets:
- `SUPABASE_ACCESS_TOKEN`
- `SUPABASE_PROJECT_REF` (e.g., `kgecahyhzgdwedqenwgj`)
- `FCM_SERVICE_ACCOUNT` (JSON)
- `RESEND_API_KEY`
- `PAYMENT_PROVIDER` (`mock` or `midtrans`)

## Project Structure

```
tasku/
├── tasku/                 # Flutter app (GetX MVC)
│   ├── lib/
│   │   ├── app/
│   │   │   ├── routes/    # AppPages, AppRoutes
│   │   │   └── modules/   # Feature modules (home, auth, etc.)
│   │   └── main.dart
│   └── test/
├── supabase/
│   ├── migrations/        # SQL migrations (0001-0004 in S0)
│   ├── tests/             # SQL test files
│   └── functions/         # Edge Functions (Deno/TS)
│       ├── notify-fanout/
│       ├── email-outbox/
│       └── midtrans-webhook/
├── fcm/                   # Firebase configs (gitignored)
├── .github/workflows/     # CI/CD
└── docs/
```

## S0 Deliverables (Done)

1. **Repo + GetX scaffold + CI** — `flutter create`, `get install get`, GitHub Actions
2. **Foundation schema (0001)** — 19 tables (companies, members, domains, roles, profiles, invites, projects, teams, tasks, client_requests, activity, chat, billing, notifications), RLS, helpers (`active_company()`, `has_perm()`), unique partial index `one_active_membership`
3. **Auth flow (0002)** — `handle_new_user` trigger (auto-join verified domain, accept invite, `needs_company=true`), `create_company` RPC (System Admin)
4. **Notifications (0003)** — `notify_events` outbox, pg_cron jobs, 4 DB triggers (task created, status change, chat message, client request), edge functions `notify-fanout` (FCM), `email-outbox` (Resend)
5. **Payments (0004)** — `record_payment` RPC, Midtrans webhook edge fn, `PAYMENT_PROVIDER=mock` auto-approve

## Key Decisions

- **1 active company per user**: `one_active_membership` unique partial index on `company_members(user_id) WHERE status='active'`
- **Super Admin vs System Admin**: Super Admin = platform-global (JWT claim `is_platform_admin`); System Admin = per-tenant first registrant
- **Domain auto-join**: Only when domain exists in `company_domains` with `verified=true`
- **Notification pipeline**: DB trigger → `notify_events` → pg_cron → edge fn (FCM via Firebase Admin, skip `chat_mutes`) + email-outbox (Resend); client dedup by `event_id`
- **P1 reminders** (due-date, grace-period) → Sprint 8

## License

Proprietary — internal use only.