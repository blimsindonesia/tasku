# Sprint 0 — Foundation (Detailed Implementation Plan)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement task-by-task. Steps use `- [ ]` checkboxes.

**Goal:** Fondasi Tasku — repo+CI+GetX scaffold, skema DB multi-tenant + RLS + helper permission, auth domain auto-join (US-01), pipeline notifikasi (outbox → FCM/Resend), UI onboarding, semua ter-test.

**Architecture:** Monorepo: `tasku/` = app Flutter (GetX, package `id.blims.tasku`), `supabase/` = migrations + edge functions + config, `docs/` = spec/plan. Tenancy via RLS per membership aktif; notifikasi via outbox + pg_cron + edge functions (FCM service account, Resend).

**Spec:** `docs/superpowers/specs/2026-12-07-tasku-design.md` + master plan `docs/superpowers/plans/2026-12-07-tasku-full-build.md` (Global Constraints di situ mengikat plan ini).

**Env:** Supabase CLI 3.4.0, project ref `kgecahyhzgdwedqenwgj` (auth CLI: env `SUPABASE_ACCESS_TOKEN` — ada di `opencode.json` project, file ini di-gitignore, JANGAN commit), MCP `supabase` (run_sql) + MCP `github` tersedia di sesi. Windows/PowerShell; tidak ada bash (WSL off). Flutter via get_cli 1.9.1.

## Global Constraints (copy dari master plan — mengikat semua task)

- Strict 1-active-company: `company_members` + `CREATE UNIQUE INDEX one_active_membership ON company_members (user_id) WHERE status = 'active'`.
- Role built-in: `system_admin, admin, pm, member, guest` (+ `super_admin` platform via claim JWT, TIDAK di `company_members`).
- 10 permission code PERSIS: `CAN_CREATE_PROJECT, CAN_MANAGE_USER, CAN_CREATE_TASK, CAN_ASSIGN_TASK, CAN_APPROVE_TASK, CAN_VIEW_REPORTS, CAN_INVITE_GUEST, CAN_MANAGE_TEAM, CAN_DELETE_TASK, CAN_ARCHIVE_PROJECT`.
- Task status: `todo, claimed, in_progress, need_approval, done, rejected`.
- Tier limit persis master plan tabel (Free 5 user/2 project/10MB, Pro 25MB, Business unlimited).
- Commit convention: `feat(s0): …`, `fix(s0): …`, `chore(s0): …`. 1 task = 1 commit (kecuali T6).
- Secrets (`opencode.json`, `.env`, `fcm/*`, `.superpowers/`) TIDAK BOLEH masuk git.
- DB tests = SQL plain dengan `RAISE EXCEPTION` saat gagal (tanpa pgTAP), dijalankan via MCP supabase `run_sql` terhadap project `kgecahyhzgdwedqenwgj`.

---

### Task 1: Repo + GetX scaffold + CI

**Files:**
- Create: `.gitignore`, `.env.example`, `.github/workflows/ci.yml`, `tasku/` (via get_cli), `tasku/test/smoke_test.dart`
- Ruling: app di subfolder `tasku/`; edge functions di `supabase/functions/` (konvensi Supabase CLI — menggantikan "server/" di master plan).

- [ ] **Step 1: git init + .gitignore**

```
git init -b main
```
`.gitignore` minimal (baris): Dart/Flutter standar + `supabase/.temp/`, `supabase/config.local.toml`, `.env`, `opencode.json`, `fcm/`, `.superpowers/`, `.idea/`.
Jalankan: `git status` → `opencode.json` dan `fcm/` TIDAK muncul (untracked & ignored).

- [ ] **Step 2: scaffold GetX**

Jalankan: `get create tasku --org blims` (dari repo root; konfirmasi flag platform & architecture dengan `get create -h` sebelum menjalankan; target: platform `web,android,ios`, architecture `mvc`). Verifikasi `tasku/pubspec.yaml` name: `tasku`, package id `id.blims.tasku` (lihat `android/app/build.gradle.kts` namespace).
Lalu `cd tasku && flutter pub get`.

- [ ] **Step 3: smoke test + CI**

`tasku/test/smoke_test.dart`:
```dart
import 'package:flutter_test/flutter_test.dart';
void main() {
  test('scaffold compiles', () {
    expect(1 + 1, 2);
  });
}
```
`.github/workflows/ci.yml`: jobs `flutter` (subosito/flutter-action, working-directory `tasku/`, langkah `flutter analyze`, `flutter test`); trigger push/PR branch main.

- [ ] **Step 4: verifikasi & commit**

Jalankan: `cd tasku && flutter analyze && flutter test` → Expected: analyze 0 issues, 1 test passed.
```
git add -A && git commit -m "chore(s0): init repo, getx scaffold, ci"
```

**Interfaces:** Produces: direktori `tasku/` (GetX mvc) yang dipakai T4/T5; CI hijau sebagai baseline.

### Task 2: Migration 0001 — skema foundation + RLS + helpers

**Files:**
- Create: `supabase/config.toml` (via `supabase init`), `supabase/migrations/20261207000000_0001_foundation.sql`, `supabase/tests/0001_foundation_test.sql`

- [ ] **Step 1: write failing DB test**

`supabase/tests/0001_foundation_test.sql` — block `DO $$` per asersi, `RAISE EXCEPTION` saat gagal. Asersi minimal:
```sql
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_name='company_members') THEN
    RAISE EXCEPTION 'FAIL: company_members missing';
  END IF;
END $$;
DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_indexes WHERE indexname='one_active_membership') THEN
    RAISE EXCEPTION 'FAIL: one_active_membership missing';
  END IF;
END $$;
DO $$ BEGIN -- RLS cross-tenant: user A company1 tidak melihat baris company2
  IF EXISTS (SELECT 1 FROM pg_policies WHERE tablename='tasks' AND policyname LIKE '%company%') = false THEN
    RAISE EXCEPTION 'FAIL: tasks RLS policy missing';
  END IF;
END $$;
```
Simulasi RLS dengan `set_config('request.jwt.claims', json, true)` + `set_config('request.jwt.role','authenticated',true)` (pola per tenant: buat 2 company + 2 user + task masing-masing, query `select count(*) from tasks` harus = 1).

Jalankan (RED): via MCP supabase `run_sql` → Expected: FAIL (relasi belum ada).

- [ ] **Step 2: implement `0001_foundation.sql`**

Isi PERSIS skema master plan §1 (companies, company_members + unique partial index, company_domains, roles, projects, team_members, tasks, task_activity, client_requests, chat_channels, chat_messages, chat_mutes, file_uploads, subscriptions, notify_events, device_tokens, email_outbox) +:
```sql
create table user_profiles (id uuid primary key references auth.users on delete cascade,
  needs_company boolean not null default false, updated_at timestamptz not null default now());
create table company_invites (id uuid primary key default gen_random_uuid(),
  company_id uuid not null references companies, email text not null,
  role text not null default 'member' check (role in ('admin','pm','member','guest')),
  invited_by uuid not null, token uuid not null default gen_random_uuid(),
  status text not null default 'pending' check (status in ('pending','accepted','revoked')),
  created_at timestamptz not null default now());
create or replace function active_company() returns uuid language sql stable as
$$ select company_id from company_members
   where user_id = auth.uid() and status = 'active' $$;
create or replace function has_perm(code text) returns boolean language sql stable as
$$ select case role when 'system_admin' then true
                    when 'admin' then code <> 'CAN_MANAGE_USER' or true  -- matriks master plan §3, transkrip utuh di migrasi
                    when 'pm' then code in ('CAN_CREATE_PROJECT','CAN_CREATE_TASK','CAN_ASSIGN_TASK','CAN_APPROVE_TASK','CAN_VIEW_REPORTS','CAN_INVITE_GUEST','CAN_CAN_MANAGE_TEAM','CAN_DELETE_TASK','CAN_ARCHIVE_PROJECT')
                    when 'member' then code in ('CAN_CREATE_TASK','CAN_DELETE_TASK')
                    else false end
   from company_members where user_id = auth.uid() and status='active' $$;
```
(IMPLEMENTER: matriks di atas ringkas/placeholder — transkripsikan **matriks persis master plan §3** ke `case` per role; baris member: hanya `CAN_CREATE_TASK` + `CAN_DELETE_TASK` (task miliknya, dicek terpisah di policy task); guest: semua false.) + `alter table … enable row level security;` + policy per tabel (pola: `USING (company_id = active_company() AND has_perm('…'))`; tasks juga `USING (company_id = (select company_id from projects p where p.id = project_id))`; guest: baca request di project tempat ia diundang via `task.team_ref`/`client_requests`).

- [ ] **Step 3: apply & verify GREEN**

Jalankan: `supabase init` (kalau belum), `supabase db push` dengan env `SUPABASE_ACCESS_TOKEN` (dari `opencode.json`) ke project `kgecahyhzgdwedqenwgj`. Lalu MCP `run_sql` test 0001 → Expected: semua DO block lolos.
Jalankan: `supabase db push` idempoten (tidak error saat ulang).

- [ ] **Step 4: commit**

```
git add supabase/ && git commit -m "feat(s0): foundation schema + rls + helpers (0001)"
```

**Interfaces:** Produces: semua tabel + `active_company()` + `has_perm(code)` — dipakai T3, T4, T5.

### Task 3: Trigger signup (auto-join) + invitation + `create_company` RPC (US-01)

**Files:**
- Create: `supabase/migrations/20261207000001_0002_signup_flow.sql`, `supabase/tests/0002_signup_test.sql`

- [ ] **Step 1: write failing DB test** (RED via MCP, FAIL "function missing"):
```sql
DO $$ -- RF#5: signup domain publik tanpa undangan TIDAK membuat company
  DECLARE n int;
  BEGIN
    insert into auth.users (email, encrypted_password, email_confirmed_at, raw_user_meta_data)
    values ('pub-test-0001@public-mail.test', 'x', now(), '{}'::jsonb);
    select count(*) into n from companies where name like 'pub-test-0001%';
    if n > 0 then raise exception 'RF5 FAIL: company auto-dibuat utk domain publik'; end if;
    if coalesce((select needs_company from user_profiles p
        using (select id from auth.users where email='pub-test-0001@public-mail.test')), false) = false
    then raise exception 'RF5 FAIL: needs_company tidak di-set'; end if;
  END $$;
```
(IMPLEMENTER: susun ulang sintaks `using` — ambil user id dengan subselect biasa.) + test "domain terdaftar di `company_domains` → membership aktif role member terbentuk" + test "email punya invite pending → membership role sesuai invite, invite jadi accepted".

- [ ] **Step 2: implement trigger + RPC**

```sql
create or replace function handle_new_user() returns trigger language plpgsql security definer as $$ ... $$;
create trigger on_auth_user_created after insert on auth.users for each row execute function handle_new_user();
create or replace function create_company(p_name text, p_domains text[], p_owner_email text)
  returns uuid language plpgsql security definer; -- ins companies + company_domains + membership system_admin + user_profiles
```
Logika trigger (urutan): (1) `lower(split_part(new.email,'@',2))` ada di `company_domains` → insert `company_members`(role 'member','active'); (2) else ada `company_invites` pending untuk email → membership role invite + mark accepted; (3) else `user_profiles.needs_company = true`. Buat `user_profiles` row di BEFORE (insert) agar selalu ada.

- [ ] **Step 3: apply & GREEN** — `supabase db push` + run tests 0001+0002 via MCP → semua lolos.

- [ ] **Step 4: commit** — `feat(s0): domain auto-join + invite + create_company (0002)`

**Interfaces:** Consumes: `company_domains`, `company_invites`, `company_members` (T2). Produces: `create_company(p_name, p_domains, p_owner_email)` — dipakai T5 (wizard), `needs_company` — dipakai T5 (routing).

### Task 4: Pipeline notifikasi (outbox → FCM + Resend) + klien dedup

**Files:**
- Create: `supabase/functions/notify-fanout/index.ts`, `supabase/functions/email-outbox/index.ts`, `supabase/migrations/20261207000002_0003_notify_pipeline.sql` (pg_cron), `tasku/lib/core/notif/fcm_service.dart`, `tasku/lib/core/notif/dedupe_service.dart`, modifikasi `tasku/lib/main.dart`
- Ruling: `RESEND_API_KEY` belum tersedia → code path diimplementasi penuh, DoD manual email ditunda (ledger: parked).

- [ ] **Step 1: write failing Dart tests**

`tasku/test/notif/dedupe_service_test.dart`:
```dart
test('event sudah dikenal tidak diproses lagi', () {
  final d = DedupeService(prefs); // inject mock SharedPreferences
  await d.markSeen('evt-1');
  expect(await d.isNew('evt-1'), false);
  expect(await d.isNew('evt-2'), true);
});
```
Jalankan: `flutter test test/notif/dedupe_service_test.dart` → FAIL (class belum ada).

- [ ] **Step 2: implement sisi app**

`fcm_service.dart`: `firebase_messaging` request permission → `getToken` → upsert `device_tokens (user_id, platform, token)` via supabase → register `onMessage` (app mati: tampilkan local notification, dedup `payload.event_id`) & `onMessageForeground` (dedup, lempar ke notification center via Getx controller). Salin `fcm/google-services.json` → `tasku/android/app/`, `fcm/GoogleService-Info.plist` → `tasku/ios/Runner/`.
Jalankan: test GREEN + `flutter analyze`.

- [ ] **Step 3: implement edge functions + cron**

`notify-fanout` (Deno): baca `notify_events where processed_at is null` (limit 200) → untuk tiap event: target = `device_tokens` user `target_user_id` / seluruh user role `target_role` di company → **skip user yang `chat_mutes` ada untuk `payload.channel_id`** → kirim FCM via `npm:firebase-admin` (cert dari secret env `FCM_SERVICE_ACCOUNT` (JSON service account; deploy: `supabase secrets set FCM_SERVICE_ACCOUNT='…'` dari file `fcm/tasku-2d76a-…json` — JANGAN commit file aslinya)) → mark processed.
`email-outbox`: baca `email_outbox where sent_at is null` → POST `https://api.resend.com/emails` (Bearer `RESEND_API_KEY` secret) → mark sent.
`0003`: `create extension if not exists pg_cron, pgnet;` + `cron.schedule('*/1 * * * *', $$select net.http_post(url:='https://kgecahyhzgdwedqenwgj.supabase.co/functions/v1/notify-fanout', headers:=jsonb_build_object('Authorization','Bearer '||current_setting('app.api_key','true'),'Content-Type','application/json'), body:='{}'::jsonb)$$)` + schedule email-outbox harian 06:00.
Deploy: `supabase functions deploy notify-fanout email-outbox` + `supabase db push`.

- [ ] **Step 4: DoD manual (dicatat di report)** — insert `notify_events` test (target user dengan device token terdaftar) via MCP, tunggu <60s, cek `processed_at` terisi + FCM diterima (device tes). Email: parked (butuh `RESEND_API_KEY`).

- [ ] **Step 5: commit** — `feat(s0): notification pipeline — outbox, fcm fanout, resend outbox, client dedupe`

**Interfaces:** Consumes: `notify_events`, `device_tokens`, `email_outbox`, `chat_mutes` (T2). Produces: `DedupeService.isNew/markSeen`, `FcmService.init/registerToken` — dipakai T5 wiring & sprint chat.

### Task 5: UI Onboarding (GetX)

**Files:**
- Create: `tasku/lib/core/routes/app_routes.dart` + `app_pages.dart`, `tasku/lib/core/auth/auth_service.dart`, `tasku/lib/core/auth/auth_provider.dart`, `tasku/lib/modules/onboarding/{onboarding_binding,onboarding_controller,login_view,create_company_view,invite_view}.dart`, modifikasi `tasku/lib/main.dart`, `tasku/test/onboarding/` (tests)

- [ ] **Step 1: write failing tests**

```dart
test('user needs_company diarahkan ke wizard create company', () {
  final c = OnboardingController(auth: mockAuth);
  when(() => mockAuth.profile).thenAnswer((_) async => Profile(needsCompany: true));
  await c.onReady();
  expect(c.route.value, AppRoutes.createCompany);
});
test('email publik tanpa undangan TIDAK membuat company otomatis (UI)', () {
  // signup 'x@gmail.com' → route wizard, bukan auto-join
});
test('wizard: nama company + min. 1 domain (lowercase, trim) valid', () { ... });
```
Jalankan: `flutter test test/onboarding/` → FAIL.

- [ ] **Step 2: implement**

`auth_service.dart`: `signIn(email, pass)`, `signUp`, `profile()` (ambil `user_profiles` + membership aktif + role + `has_perm` mirror via RPC `has_perm`), `createCompany(name, domains)` → RPC `create_company`, `acceptInvite(token)`. GetX: `AppRoutes` (login, onboarding, createCompany, invite, home-placeholder), binding global, routing sesuai `needs_company` & invite token (dari deep-link undangan).
Jalankan: tests GREEN + `flutter analyze` bersih.

- [ ] **Step 3: commit** — `feat(s0): onboarding flow — login, create company wizard, invite accept`

**Interfaces:** Consumes: `create_company` RPC + `needs_company` (T3), `FcmService` (T4). Produces: routing onboarding + `home` placeholder (isi home di S1).

### Task 6: Verifikasi S0 end-to-end + DoD

**Files:** modifikasi kecil hanya jika ditemukan bug (fix tercatat di report).

- [ ] **Step 1: full DB suite** — via MCP: test 0001 + 0002 → semua PASS.
- [ ] **Step 2: full app checks** — `flutter analyze` 0 issues, `flutter test` semua PASS.
- [ ] **Step 3: manual checklist US-01 ×3** (domain terdaftar→join; publik→wizard; publik+undangan→join company undangan) + RLS cross-company ditolak + kill-app FCM; catat hasil di report.
- [ ] **Step 4: push** — `git push origin main` (repo GitHub disediakan owner; workflow CI harus hijau).
- [ ] **Step 5: commit** — `chore(s0): s0 verification & fixes`

**DoD Sprint 0:** alur 3 skenario US-01 jalan dari app; cross-tenant access ditolak RLS; kill app → FCM masuk, app on → realtime masuk; CI hijau.
