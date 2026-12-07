# Tasku — Design Document

> Tanggal: 2026-12-07
> Status: Draft untuk review
> Scope: Full build per spek, dipecah jadi sprint vertikal (agile) agar tiap sprint bisa langsung di-test.

## 1. Intent & Why

Tasku adalah **WorkOS SaaS multi-tenant** yang menggabungkan manajemen project, pelacakan tugas atomik, komunikasi real-time, dan portal klien eksternal dalam satu platform. Targetnya agency/konsultan yang melayani klien: mereka butuh alur kerja terstruktur (task dibuat → di-claim → dikerjakan → wajib di-approve → selesai), tim yang bisa dikelola lintas maupun per-project, dan portal agar klien bisa mengajukan bug/enhancement request langsung ke PM.

Full build di atas spek, tapi **diimplementasikan secara vertikal per fitur**: setiap sprint memotong satu alur bisnis dari UI sampai database, sehingga output-nya sebuah build Flutter yang bisa diinstall/dibuka dan di-test secara nyata, tanpa menunggu fitur lain selesai.

## 2. Stack (sudah diputuskan)

| Lapisan | Teknologi |
|---|---|
| App & UI (web, Android, iOS) | **Flutter** |
| Backend (DB, Auth, Storage, Realtime, Functions) | **Supabase** (Postgres) |
| Isolasi multi-tenant | **Row Level Security (RLS)** per `company_id` dari JWT |
| Notifikasi | **Supabase Realtime** saat app running; **FCM** saat app off/background (pola hybrid resmi) |
| File & attachment | **Supabase Storage** (pengganti MinIO) |
| Payment | Abstraksi provider: **Mock (auto-approve) untuk dev**, **Midtrans untuk production** |
| Cron / scheduled jobs | **pg_cron** → panggil Edge Function (service role) |
| Reports | Views & query Postgres langsung dari Flutter |

## 3. Goals

- Multi-tenant dengan isolasi data per company (sifat DB, bukan disiplin code).
- 6 role bawaan (Super Admin, System Admin, Admin, PM, Member, Guest) + **Custom Role** dengan kombinasi **10 permission granular**.
- Teams di level company & project, dengan hak **Team Leader**.
- Task dengan **flow approval wajib** (Member tidak boleh langsung "Done").
- **Client portal**: Guest membuat request, PM approve/reject → jadi task resmi.
- Chat group & project, real-time, attachment, mute.
- **Billing & tier limit** (Free/Pro/Business) + aturan storage saat downgrade.
- **Soft delete** company + grace period 30 hari + cron hard delete.
- Reports per project.

## 4. Non-goals

- Integrasi tool pihak ketiga (Jira, Slack, dsb).
- AI / automation.
- Marketplace / app store internal.
- White-label per tenant.

## 5. Anti-goals

- Membangun backend API, server WebSocket, auth, atau object storage sendiri (semua diserahkan ke Supabase).
- Menangani pembayaran nyata di lingkungan development (pakai mock).
- Menyelesaikan seluruh fitur dalam satu gantungan (bukan "database dulu semua, baru API dulu semua").

## 6. Constraints

- Plan "unlimited" (Pro/Business) → perhatikan limit plan Supabase sendiri (DB size, bandwidth, storage) saat skala naik. Bukan blokir desain, tapi masuk pertimbangan biaya.
- Limit ukuran file per tier **tidak native** di Supabase Storage → butuh **preflight check** (client cek plan tenant sebelum upload; ditolak HTTP 422 sesuai edge case spek).
- Payment di dev memakai mock; Midtrans diaktifkan lewat env var, bukan di-code ulang.

## 7. Approach yang dipertimbangkan

| Pendekatan | Trade-off |
|---|---|
| **A. Core MVP dulu** | Lebih cepat ke tangan tenant, tapi chat/portal/billing tertunda |
| **B. Full build sekaligus** | Tidak ada yang tertunda, tapi first deploy sangat lama, desain besar |
| **C. Full build + sprint vertikal** ✅ (pilihan) | Scope 100% spek, tapi tiap sprint tembus UI→DB dan bisa di-test; progres terlihat bertahap |

Dipilih **C** karena owner mau full build tapi tetap agile dan bisa test tiap tahap.

## 8. "How" yang sudah diputuskan

- Flutter untuk web + Android + iOS (satu codebase).
- Supabase sebagai seluruh backend.
- Isolasi tenant via RLS per `company_id` yang dibaca dari JWT.
- **Domain auto-join (US-01)**: trigger di `auth.users`; saat signup dengan domain kustom yang **sudah terdaftar** di tabel `company_domains` → auto-set `company_id` & role default Member; jika domain belum terdaftar/domain publik tanpa undangan → wajib alur "Buat Company Baru" (user jadi System Admin & domain terdaftar); domain publik dengan invitation link → terasosiasi ke company pengundang.
- **Pemisahan Role Platform vs Tenant**:
  - **Super Admin**: Role platform global (operator Tasku), ditandai dengan claim `is_platform_admin = true` di JWT. Bisa lihat company soft-deleted & jalankan restore via Edge Function khusus service role.
  - **System Admin**: Role level tenant (pendaftar pertama 1 per company), punya akses kelola billing, transfer status System Admin, dan picu soft delete company.
  - 4 role sisanya (Admin, PM, Member, Guest) & Custom Roles strictly terisolasi per tenant.
- **10 permission → fungsi Postgres** `has_permission(company_id, 'CAN_X')` yang dipakai semua RLS policy.
- Teams level company & project; Team Leader bisa lihat/assign task di timnya, tambah/keluarkan anggota, dapat notifikasi task baru.
- **Flow approval (US-03)**: status alur `Claim → In Progress → Need Approval → (Approve) Done / (Reject + alasan) In Progress`. Member tidak bisa set "Done".
- **Client portal (US-02)**: Guest request bug/enhancement → "Pending Review" → PM approve (jadi Task resmi dgn priority/due/assignee) atau reject (wajib isi alasan).
- **Soft delete (US-04)**: set `is_deleted=TRUE`, lock akses user, grace 30 hari; restore oleh Super Admin; cron hard delete rows + objek storage setelah 30 hari.
- Notifikasi hybrid: Realtime saat on, FCM saat off; mute chat mensuppress FCM & email digest khusus user tsb, pesan tetap tersimpan & di-push ke yang aktif.
- **Payment abstraksi**: interface provider. `MockPaymentProvider` (dev, auto-approve) & `MidtransProvider` (prod, Snap + webhook + verifikasi signature). Env var `PAYMENT_PROVIDER=mock|midtrans`. Webhook endpoint siap, aktif hanya di prod.
- **User–Company binding: strict 1 active company** (pilihan owner). Diimplementasikan via tabel `company_members(user_id, company_id, role, status, joined_at, left_at, leave_reason)` + **unique partial index** `(user_id) WHERE status='active'` — menjamin maksimal 1 membership aktif per user. Saat resign/dipecat, membership di-set `inactive` (riwayat tetap disimpan untuk audit), user bebas join company lain (membuat membership aktif baru). RLS membaca `company_id` dari membership **aktif** user. Konsekuensi yang diterima owner: Guest pun terikat 1 company aktif — sesuai asumsi dunia nyata (1 karyawan = 1 perusahaan).

## 9. Sprint Plan (vertikal, tiap sprint = build yang bisa di-test)

| Sprint | Isi yang bisa di-test |
|---|---|
| **0. Fondasi** | Repo, CI, skema DB (incl. `company_members`), RLS tenancy, auth + domain auto-join (US-01), platform admin bypass RLS |
| **1. Company & RBAC** | Company, manajemen user, 10 permission + custom role |
| **2. Teams** | Teams company & project, hak Team Leader |
| **3. Project + Task + Approval** | Project, task, flow approval (US-03) |
| **4. Client Portal** | Guest, request bug/enhancement, approve/reject oleh PM (US-02) |
| **5. Chat** | Chat group + project, real-time, attachment, mute |
| **6. Billing & Tier** | Langganan, tier limit, aturan downgrade storage (dev pakai mock payment) |
| **7. Soft Delete** | Soft delete company, grace 30 hari, cron hard delete |
| **8. Reports & Polish** | Reports, pemolesan akhir |

## 10. What's Left to the Builder

- Detail skema database (tabel, relasi, kolom, index) per sprint.
- Breakdown task per sprint & definition of done.
- Specific UI/UX per layar (layout, komponen, state).
- Struktur project Flutter (folder, state management, service layer).
- Edge case & validasi detail (mis. apa yang terjadi saat tenant downgrade di tengah file > limit).

## 11. Arsitektur — Keputusan yang Sudah Dikunci

### Keputusan yang sudah diselesaikan dari spek:
1. **Super Admin vs System Admin**: Super Admin = platform global operator (`is_platform_admin = true` di JWT, akses cross-tenant via Edge Function). System Admin = 1st registrant tenant (akses billing, soft delete, transfer System Admin).
2. **Domain Auto-Join (US-01)**: Auto-join **hanya berjalan jika domain sudah terdaftar** di `company_domains` (didaftarkan oleh System Admin saat registrasi company). Jika domain belum terdaftar/domain publik, user diarahkan buat company baru.

---

### Keputusan untuk User–Company Binding (Diputuskan oleh Owner):
**Pilih B: strict 1 active company.** 1 user = maksimal 1 company aktif (sesuai asumsi dunia nyata "1 karyawan = 1 perusahaan"). Dilembagakan via tabel `company_members` dengan `status` aktif/nonaktif + unique partial index, sehingga user yang resign/dipecat dapat bebas join company lain (lihat bagian 8). Tidak ada workspace switcher; RLS menggunakan membership aktif.

## 12. Adendum 2026-12-07 (setelah review owner)

- **State management Flutter = GetX** (pola MVC+ modular) + scaffold via `get_cli` (terpasang, v1.9.1); nama package `id.blims.tasku`.
- **Email = Resend** (API key sudah ada) untuk undangan, digest harian, dan receipt pembayaran — via Edge Function `email-outbox` + outbox DB; secret `RESEND_API_KEY` tidak di-commit.
- **FCM via service account** Firebase (file di `fcm/`, secret, tidak di-commit) dari Edge Function `notify-fanout`; pola hybrid persis: app aktif/background → Supabase Realtime, app mati → FCM; dedup client via `event_id`.
- **MCP tersedia** di project (`opencode.json`): `github` dan `supabase` (project ref `kgecahyhzgdwedqenwgj`) — dipakai untuk migration, deploy edge function, dan git/PR.
