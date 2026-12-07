# Tasku Full-Build Implementation Plan (Master, Sprint-by-Sprint)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Bangun Tasku — WorkOS SaaS multi-tenant (project, task + approval, teams, chat, client portal, billing, soft delete) — secara full build, dipecah jadi 9 sprint vertikal; tiap sprint menghasilkan build Flutter yang bisa langsung di-test.

**Architecture:** Satu codebase Flutter (web/Android/iOS) + Supabase (Postgres, Auth, Storage, Realtime, Edge Functions, pg_cron). Isolasi tenant via RLS per membership aktif (strict 1-active-company). Payment di-abstract: mock auto-approve di dev, Midtrans di prod via env var. Notifikasi hybrid: Realtime saat app on, FCM saat off/background.

**Tech Stack:** Flutter 3.x (Dart 3) via **get_cli** (`get create`), package `id.blims.tasku`, pola **GetX** (MVC+), `supabase_flutter`, `get_mvvm` (hanya Android), `firebase_messaging` (FCM device token), `intl`, Supabase CLI + Postgres 15 (pg_cron, pg_net), GitHub Actions CI. Secrets (API key Resend, service account FCM) lewat env var — tidak di-commit.

**Spec:** `docs/superpowers/specs/2026-12-07-tasku-design.md` (design doc approved 2026-12-07; eksekutor WAJIB membaca spec + dokumen ini)

## Global Constraints

- Strict **1-active-company** per user: `company_members` + unique partial index `(user_id) WHERE status = 'active'`; resign/dipecat → status `inactive` (riwayat disimpan), user boleh join company lain.
- 6 role built-in: `super_admin` (platform), `system_admin`, `admin`, `pm`, `member`, `guest` + **custom roles** per tenant dengan subset dari 10 permission:
  `CAN_CREATE_PROJECT, CAN_MANAGE_USER, CAN_CREATE_TASK, CAN_ASSIGN_TASK, CAN_APPROVE_TASK, CAN_VIEW_REPORTS, CAN_INVITE_GUEST, CAN_MANAGE_TEAM, CAN_DELETE_TASK, CAN_ARCHIVE_PROJECT`.
- Tier limit (persis, dari spek):

| Fitur | Free | Pro | Business |
|---|---|---|---|
| Max users | 5 | unlimited | unlimited |
| Max projects | 2 | unlimited | unlimited |
| Client portal (Guest) | disabled | disabled | enabled |
| Group & company chat | disabled | enabled | enabled |
| Chat attachments | disabled | enabled | enabled |
| Max upload size | 10 MB | 25 MB | unlimited |
| Downgrade | file lama read-only, upload baru ikut limit aktif | sama | normal |

- Task status machine: `todo → claimed → in_progress → need_approval → done` dan `need_approval → in_progress` (reject, alasan wajib). Member **tidak pernah** boleh set `done` langsung. Approver default = PM; boleh override per task.
- Guest request: `pending_review → approved` (diubah PM jadi task resmi: priority + due date + assignee) / `rejected` (alasan wajib).
- Soft delete company: `is_deleted = TRUE` + lock semua akses + grace 30 hari; restore hanya oleh Super Admin; setelah 30 hari cron hard delete rows + objek storage.
- Payment env var: `PAYMENT_PROVIDER=mock|midtrans`; dev = mock auto-approve, webhook Midtrans hanya aktif di prod.
- Mute chat: pesan tetap tersimpan & tetap di-push Realtime ke user aktif; FCM & email digest di-suppress khusus user yang memute channel.
- Konvensi commit: `feat(scope): …`, `fix(scope): …`, `chore: …`. Tiap step test-mandiri = 1 commit.
- Tiap sprint selesai = build Flutter lolos CI (lint + test) dan alur bisnisnya bisa di-test manual end-to-end (definition of done per sprint, di bawah).

## Review Focus (input/failure mode yang spec implikasikan tapi tidak semua ter-cover task)

1. **Downgrade Business→Free saat ada file 50 MB** → file lama tetap bisa diunduh (read-only), upload baru > 10 MB ditolak HTTP 422. *Test di S6.*
2. **WebSocket putus di tengah project chat, reconnect** → client auto-reconnect membawa JWT terbaru; server me-revalidate company_id sebelum izinkan subscribe room lagi. *Test di S5.*
3. **User mute channel "Acak" lalu ada pesan masuk** → user tetap melihat pesan saat app aktif; FCM & email digest TIDAK terkirim untuk user tsb; user lain tetap dapat notifikasi. *Test di S5.*
4. **Member mencoba set task `done` langsung / approver reject tanpa alasan** → ditolak di DB (trigger) DAN di client (guard). *Test di S3.*
5. **Signup domain publik tanpa undangan** → TIDAK boleh auto-create company; wajib alur "Buat Company Baru". *Test di S0.*

---

## Kontrak Antarmuka yang Mengikat Semua Sprint

### 1. Skema Database (migrasi `0001_foundation.sql`, S0)

```sql
-- Tenancy
companies(id uuid PK default gen_random_uuid(), name text NOT NULL,
          plan text NOT NULL DEFAULT 'free' CHECK (plan IN ('free','pro','business')),
          is_deleted boolean NOT NULL DEFAULT false,
          deleted_at timestamptz, hard_delete_after timestamptz,
          created_at timestamptz NOT NULL DEFAULT now())

company_members(id uuid PK, user_id uuid NOT NULL REFERENCES auth.users,
                company_id uuid NOT NULL REFERENCES companies,
                role text NOT NULL DEFAULT 'member'
                  CHECK (role IN ('system_admin','admin','pm','member','guest')),
                status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','inactive')),
                joined_at timestamptz NOT NULL DEFAULT now(),
                left_at timestamptz, leave_reason text,
                UNIQUE (user_id, company_id))
-- unique partial index: 1 aktif per user
CREATE UNIQUE INDEX one_active_membership
  ON company_members (user_id) WHERE status = 'active';

company_domains(id, company_id FK, domain text NOT NULL,
                verified boolean NOT NULL DEFAULT false,
                UNIQUE (domain))

roles(id, company_id FK, name text, permissions text[] NOT NULL,
      UNIQUE (company_id, name))

projects(id, company_id FK, name text, status text DEFAULT 'active'
         CHECK (status IN ('active','archived')), created_by FK users, created_at)

team_members(id, company_id FK, project_id uuid NULL,  -- NULL = company team
             user_id FK, team text NOT NULL,
             is_leader boolean NOT NULL DEFAULT false,
             UNIQUE (company_id, project_id, team, user_id))

tasks(id, project_id FK, title text, description text,
      assignee_id uuid NULL, team_ref uuid NULL,       -- FK team_members
      requested_by uuid NULL,                          -- guest id utk task dr request
      request_id uuid NULL,                             -- FK client_requests
      status text NOT NULL DEFAULT 'todo'
        CHECK (status IN ('todo','claimed','in_progress','need_approval','done','rejected')),
      priority text DEFAULT 'normal', due_date date,
      approved_by uuid, approved_at timestamptz, rejection_reason text,
      created_at, updated_at)

task_activity(id, task_id FK, user_id FK, action text,
              reason text, created_at)  -- activity log

client_requests(id, project_id FK, guest_id FK,
                type text CHECK (type IN ('bug','enhancement')),
                title text, description text,
                status text NOT NULL DEFAULT 'pending_review'
                  CHECK (status IN ('pending_review','approved','rejected')),
                pm_decision_by uuid, pm_decision_reason text,
                created_at, decided_at)

chat_channels(id, company_id FK, project_id uuid NULL, name text,
              kind text CHECK (kind IN ('company','project')))
chat_messages(id, channel_id FK, sender_id FK, body text,
              attachment_ref uuid NULL, created_at)
chat_mutes(id, channel_id FK, user_id FK, muted_at,
           UNIQUE (channel_id, user_id))

file_uploads(id, company_id FK, project_id uuid NULL, uploaded_by FK,
             storage_path text, size_bytes bigint, uploaded_at)
-- aturan downgrade: size per file per upload_time vs plan saat itu (edge fn cek)

subscriptions(id, company_id FK, plan text, status text
              CHECK (status IN ('trialing','active','past_due','canceled')),
              external_ref text,  -- Midtrans transaction id / mock
              current_period_end timestamptz, created_at)

-- Notification pipeline (dipakai S0, di-test S5)
notify_events(id uuid PK default gen_random_uuid(),   -- event_id untuk dedup client
             company_id uuid NULL, event_type text NOT NULL,
             payload jsonb NOT NULL,
             target_user_id uuid NULL, target_role text NULL,
             processed_at timestamptz NULL, created_at timestamptz NOT NULL DEFAULT now())

device_tokens(id uuid PK, user_id uuid NOT NULL REFERENCES auth.users,
              platform text NOT NULL, token text NOT NULL UNIQUE,
              last_seen_at timestamptz, created_at timestamptz NOT NULL DEFAULT now())

email_outbox(id uuid PK, to_email text NOT NULL, subject text, payload jsonb,
             created_at timestamptz NOT NULL DEFAULT now(), sent_at timestamptz NULL)
```

Tabel `super_admins` (platform): role platform disimpan di `auth.identities`/metadata dengan claim `is_platform_admin`, bukan tabel tenant. Super Admin **tidak** pernah masuk `company_members`.

### 2. RLS (migrasi S0, di-refine per sprint)

- Helper `active_company()`: return `company_id` membership aktif user (dari `company_members` via `auth.uid()`).
- Helper `has_perm(code text)`: cek membership aktif → role → (role built-in? periksa matriks; custom? periksa `roles.permissions`); `super_admin` (claim) = bypass semua (pakai service role Edge Function untuk cross-tenant ops).
- Pola per tabel: `USING (company_id = active_company() AND has_perm('CAN_X'))` untuk operasi; read memakai matriks role (mis. `member` baca task di project-nya, `guest` hanya request di project yang ia diundang).
- `companies` plan/limit hanya bisa ditulis System Admin.
- Tombol di UI Flutter di-hide/disable berdasarkan matriks yang sama (client-side mirror dari server enforcement — server tetap sumber kebenaran).

### 3. Matriks Permission Role Bawaan

| | System Admin | Admin | PM | Member | Guest |
|---|---|---|---|---|---|
| CAN_CREATE_PROJECT | ✅ | ✅ | ✅ | ❌ | ❌ |
| CAN_MANAGE_USER | ✅ | ✅ | ❌ | ❌ | ❌ |
| CAN_CREATE_TASK | ✅ | ✅ | ✅ | ✅* | ❌ (via request) |
| CAN_ASSIGN_TASK | ✅ | ✅ | ✅ | ❌ | ❌ |
| CAN_APPROVE_TASK | ✅ | ✅ | ✅ | ❌ | ❌ |
| CAN_VIEW_REPORTS | ✅ | ✅ | ✅ | ❌ | ❌ |
| CAN_INVITE_GUEST | ✅ | ✅ | ✅ | ❌ | ❌ |
| CAN_MANAGE_TEAM | ✅ | ✅ | ✅ | ❌ | ❌ |
| CAN_DELETE_TASK | ✅ | ✅ | ✅ | ✅ (task miliknya) | ❌ |
| CAN_ARCHIVE_PROJECT | ✅ | ✅ | ✅ | ❌ | ❌ |

Custom role = baris baru di `roles` dengan subset mana pun dari 10 kode di atas.

### 4. Pola Notifikasi Hybrid (kontrak dipatok di S0, di-test di S5)

Model persis sesuai keputusan owner: **app aktif / foreground / background → Supabase Realtime; app mati (killed) → FCM.**

- **In-app & running (fg/bg)**: client subscribe Realtime (Postgres Changes per channel + event penting) dengan JWT. Reconnect → re-validate membership aktif (RLS menolak otomatis kalau user sudah dikeluarkan/pindah).
- **App off**: pipeline server-side —
  1. Event bisnis (DB trigger) → insert `notify_events` (outbox, payload + `target_user_id`/role + `event_id` unik).
  2. pg_cron (30–60 detik) → Edge Function `notify-fanout`: baca event unprocessed → ambil `device_tokens` user target → **skip user yang ada di `chat_mutes` untuk event channel tsb** → kirim FCM via **service account Firebase** (file di `fcm/tasku-2d76a-…json`, disimpan sebagai secret, tidak di-commit).
  3. **Anti-duplikat**: app yang sedang online sudah menerima event via Realtime; saat FCM masuk juga, client membuang kalau `event_id` sudah diketahui (dedup by event id — tidak perlu infra presence/heartbeat).
- **Email**: semua email (undangan, digest harian, receipt pembayaran) lewat outbox `email_outbox` + Edge Function `email-outbox` (pg_cron) → **Resend** (secret `RESEND_API_KEY`; digest & mute-suppress sama dengan FCM).
- **P1 (due-date H-1/terlampaui, reminder grace period soft delete)**: trigger tambahan lewat pipeline outbox yang sama, dibangun di **Sprint 8**.

### 5. Payment Abstraksi (S6)

- Dart `PaymentProvider` (interface): `createCheckout(companyId, plan)`, `applyPlan(companyId, plan, ref)` — `applyPlan` adalah satu-satunya cara `plan` berubah di DB.
- `MockPaymentProvider`: checkout langsung `applyPlan` (auto-approve), ref = `mock-<uuid>`.
- `MidtransProvider`: Snap Create Transaction → webhook Edge Function `payment-webhook` (verifikasi signature) → `applyPlan`.
- Env var `PAYMENT_PROVIDER` di Edge Function menentukan provider; app memilih provider via Supabase settings per environment.

## Struktur File Flutter (dipatok di S0)

Dibuat via `get create tasku --org blims` (package `id.blims.tasku`), pola GetX (modular MVC+):

```
lib/
  main.dart                    # init GetMaterialApp, Supabase, FCM
  app.dart                     # GetMaterialApp + initialBinding/routes
  routes/                      # AppRoutes, AppPages
  core/
    bindings/                  # Get.lazyPut: Supabase client, services
    auth/                      # supabase auth, domain auto-join, invitation
    db/                        # realtime helpers, RLS claim helpers
    notif/                     # registrasi FCM device token, notification center, dedup event_id
    rbac/                      # permission codes, matriks role, hasPerm (mirror client)
    tiers/                     # limit constants (persis tabel Global Constraints), preflight upload
  modules/                     # satu GetX module per fitur (controller + view + binding)
    onboarding/ company/ roles/ teams/ projects/ tasks/
    client_portal/ chat/ billing/ admin/
server/
  functions/                   # edge functions: notify-fanout, email-outbox, payment-webhook,
                               #   hard-delete-cleanup, invite-email
supabase/
  migrations/                  # 0001_foundation.sql, 0002_… per sprint
  config.toml
```

CI (GitHub Actions): `flutter analyze` + `flutter test` + `dart test` per push; Supabase migration difasilitasi `supabase db start` lokal untuk dev.

---

## Sprints

### Sprint 0 — Fondasi *(harian: S0a)*

**Deliverable yang bisa di-test:** akun dibuat dengan email domain corporate yang sudah terdaftar → otomatis join company; email publik → diarahkan alur buat company baru; RLS menolak akses cross-company.

- [ ] **Step 1: Repo & tooling.** `get create tasku --org blims` (package `id.blims.tasku`, web/android/ios) di folder project, git init + `.gitignore` (termasuk `fcm/*.json`, `.env`), folder `supabase/` + `server/`, GitHub Actions CI (analyze+test), `.env` template (supabase URL/key, `RESEND_API_KEY`).
- [ ] **Step 2: Migrasi `0001_foundation.sql`** (skema di atas + `active_company()` + `has_perm()` + RLS dasar + matriks role) via Supabase CLI lokal.
- [ ] **Step 3: Auth + domain auto-join.** Trigger Postgres di `auth.users` (per logika design §8: domain terdaftar → join + role Member; publik tanpa undangan → flag `needs_company` di user; invitation link → join company pengundang).
- [ ] **Step 4: Pipeline notifikasi** (kontrak §4): `notify_events` + `device_tokens` + `email_outbox` sudah di migrasi S2? — tidak: masuk migrasi ini; Edge Function `notify-fanout` (FCM via service account, cek `chat_mutes`, dedup) + `email-outbox` (Resend), pg_cron 30–60 detik; di app: registrasi FCM token (`firebase_messaging` → upsert `device_tokens`) + notification center + dedup `event_id`.
- [ ] **Step 5: UI onboarding** (`modules/onboarding`): signup/login → hasil auto-join / wizard "Buat Company" (company + domain + role System Admin untuk pendaftar pertama) / undangan diterima.
- [ ] **Step 6: Test yang pin Review Focus #5:** test DB (query) "signup domain publik TIDAK membuat company" + test trigger "domain terdaftar membuat membership aktif role member".
- [ ] **Step 7: DoD:** CI hijau; manual: alur 3 skenario US-01 jalan dari app + kill app → FCM masuk + app terbuka → Realtime masuk; commit `feat(s0): foundation — tenancy, rls, auth auto-join, notification pipeline`.

### Sprint 1 — Company & RBAC

**Deliverable:** System Admin/Admin kelola user (invite, hapus, change role), buat custom role dengan kombinasi 10 permission, UI permission-aware (tombol hilang/lock sesuai izin).

- [ ] Task 1: CRUD `roles` (custom) + UI role editor (checkbox 10 permission).
- [ ] Task 2: Manajemen member: invite email (Supabase auth admin), set role, keluarkan (resign/dipecat → `inactive` + `leave_reason`); **transfer System Admin** (System Admin tidak bisa dihapus selama masih 1 — harus ditransfer dulu, invariant di trigger DB).
- [ ] Task 3: `rbac` mirror di Flutter (provider `hasPerm(code)`) + gate tombol di layar company.
- [ ] Task 4: Test RLS: custom role dengan hanya `CAN_VIEW_REPORTS` bisa baca reports, ditolak buat project. DoD: admin bisa membuat role custom & melihat efeknya di UI member tsb; commit per task.

### Sprint 2 — Teams

**Deliverable:** company team & project team; Team Leader re-assign task internal, tambah/keluarkan anggota, notifikasi task baru untuk tim.

- [ ] Task 1: UI kelola tim (company-level & project-level), atur leader.
- [ ] Task 2: hak leader di-encode RLS + UI (re-assign antar anggota timnya saja — validasi di trigger: leader hanya boleh assign ke `team_members` tim yang sama).
- [ ] Task 3: notifikasi otomati task→tim via pipeline S0 (event `task.created`, target `team_members` tim tsb). DoD: leader move task antar anggotanya berhasil; leader lain ditolak; anggota tim dapat notif; commit per task.

### Sprint 3 — Project + Task + Approval

**Deliverable:** project CRUD + arsip, task lifecycle `todo→claimed→in_progress→need_approval→done/in_progress` dengan approve/reject + activity log.

- [ ] Task 1: project CRUD (gate `CAN_CREATE_PROJECT`, limit Free=2 proyek → preflight client).
- [ ] Task 2: task CRUD + claim + status machine; **trigger DB: transisi ilegal ditolak** (member set `done` langsung → error; reject tanpa `rejection_reason` → error).
- [ ] Task 3: UI approve/reject untuk approver; activity log page.
- [ ] Task 4: Test Review Focus #4 (2 transisi ilegal + reject tanpa alasan) di level DB & client guard. DoD: full loop task→approval→done/reject visible di UI + log; commit per task.

### Sprint 4 — Client Portal (Business tier)

**Deliverable:** Guest di project Business: submit bug/enhancement → PM approve (jadi task resmi) / reject (dengan alasan).

- [ ] Task 1: gate tier: fitur portal hanya visible/usable jika `companies.plan = 'business'` (preflight di app + RLS).
- [ ] Task 2: flow request UI guest + view PM + approve (pilih priority, due date, assignee → task dibuat dengan `request_id` & `requested_by`) / reject (alasan wajib).
- [ ] Task 3: notifikasi PM saat request masuk; guest melihat status request & task terkait.
- [ ] Task 4: Test: non-Business tenant tidak bisa akses portal (RLS + UI); approve/reject invariants. DoD: skenario US-02 penuh dari device "guest"; commit per task.

### Sprint 5 — Chat

**Deliverable:** channel company & project, real-time, attachment (gate tier + limit size), mute.

- [ ] Task 1: channel CRUD + Realtime subscribe (pola §4), list + detail + kirim.
- [ ] Task 2: reconnect: auto-resubscribe dengan JWT refresh; server re-validate membership aktif.
- [ ] Task 3: attachment via Supabase Storage + preflight size per tier (Free/Pro 10/25 MB, Business unlimited) + gate tier (Free tanpa chat).
- [ ] Task 4: mute channel; verifikasi suppress `chat_mutes` di `notify-fanout` (S0) — user muted tetap dapat via Realtime saat online, tidak dapat FCM; user lain tetap dapat (RF #3 & #2 di-test). DoD: 2 device chat real-time; matikan jaringan 30 detik → pesan tersampaikan & ter-reconcile; mute → tidak dapat FCM; commit per task.

### Sprint 6 — Billing & Tier

**Deliverable:** System Admin subscribe/upgrade/downgrade (dev: mock auto-approve); limit tier aktif nyata (user, project, upload, portal, chat).

- [ ] Task 1: `PaymentProvider` Dart + `MockPaymentProvider` (auto-approve) + `applyPlan` (satu-satunya mutator `plan` & `subscriptions`).
- [ ] Task 2: UI billing (pilih plan, daftar transaksi/riwayat).
- [ ] Task 3: limit enforcement terpusat: provider `TierLimits` (konstanta persis tabel Global Constraints) dipakai semua preflight (invite user ke-6 di Free ditolak, proyek ke-3 ditolak, upload > limit ditolak 422 dengan pesan spek).
- [ ] Task 4: aturan downgrade: file lama read-only (flag via banding `file_uploads.uploaded_at` vs plan history) — RF #1 di-test.
- [ ] Task 5: skrip production Midtrans (Snap + webhook + verifikasi signature) di `server/functions/payment-webhook` — TIDAK aktif di dev. DoD: upgrade/downgrade mock mengubah semua limit terukur; file > limit lama tetap bisa diunduh; commit per task.

### Sprint 7 — Soft Delete & Grace Period

**Deliverable:** System Admin hapus company → lock total + grace 30 hari; Super Admin restore; setelah 30 hari hard delete otomatis (DB rows + storage).

- [ ] Task 1: trigger soft delete (`is_deleted`, `deleted_at`, `hard_delete_after = now()+30d`, semua membership lock via RLS global check `companies.is_deleted = false`).
- [ ] Task 2: dashboard Super Admin (Edge Function service role, klaim `is_platform_admin`): daftar company deleted, tombol Restore (`is_deleted=false`, akses pulih).
- [ ] Task 3: pg_cron `hard-delete-cleanup` (harian) → Edge Function hapus seluruh row tenant + storage bucket; test: tanggal `hard_delete_after` di-masak 1 hari → tidak dihapus, 31 hari → dihapus. DoD: siklus delete→restore→(cron) hapus permanen terbukti; commit per task.

### Sprint 8 — Reports & Polish

**Deliverable:** reports project (progress, task per status/assignee, riwayat) untuk `CAN_VIEW_REPORTS`; pemolesan UX; release.

- [ ] Task 1: view Postgres reports + UI (filter project/waktu, grafik sederhana).
- [ ] Task 2: P1 notifications lewat pipeline S0: due-date H-1/terlampaui (assignee+PM) + reminder grace period soft delete (hari 25/28/29 → System Admin), trigger cron harian.
- [ ] Task 3: polish: empty states, loading, error handling konsisten, i18n dasar (ID/EN), onboarding tour singkat.
- [ ] Task 4: release check: build web+android+ios, checklist manual semua US (US-01..04) + 3 edge case spek. DoD: seluruh user story spek ter-test manual; commit `chore: release v1`.

## Cara Pakai Plan Ini (Agile)

- Saat mulai **sprint ke-N**, tulis plan detail `docs/superpowers/plans/YYYY-MM-DD-sN-<nama>.md` (task + failing test + command + commit) untuk sprint tsb saja, lalu eksekusi (subagent-driven atau native).
- Jika scope sprint membesar, pecah sprint; jangan campur 2 alur bisnis dalam 1 sprint.
- Semua perubahan arsitektur → update design doc dulu, baru plan, baru code.
