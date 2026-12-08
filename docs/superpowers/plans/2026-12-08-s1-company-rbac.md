# Tasku S1 — Company & RBAC Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** System Admin/Admin bisa kelola user (invite, ubah role, keluarkan, transfer System Admin), buat custom role dari 10 permission, dan UI company yang permission-aware (tombol muncul/hilang sesuai izin) — vertikal UI→DB, build Flutter tetap bisa di-test.

**Architecture:** Semua enforcement di DB (RLS + RPC security definer + trigger invariant); Flutter hanyalah mirror. `my_permissions()` RPC (satu sumber kebenaran DB) di-fetch ke `Rbac` (GetxService) di client → `hasPerm(code)` gating semua tombol di modul `company` baru. Migration baru `0006` (immutable 0001–0005 tidak di-rewrite), di-apply ke prod Supabase via CLI + test SQL idempotent dijalankan via MCP supabase `run_sql` (pola S0).

**Tech Stack:** Flutter + GetX (package `id.blims.tasku`), supabase_flutter, Supabase Postgres (RPC `security definer`, trigger, RLS).

**Spec:** `docs/superpowers/specs/2026-12-07-tasku-design.md` + `docs/superpowers/plans/2026-12-07-tasku-full-build.md` §"Sprint 1".

## Global Constraints

- 10 permission code PERSIS: `CAN_CREATE_PROJECT, CAN_MANAGE_USER, CAN_CREATE_TASK, CAN_ASSIGN_TASK, CAN_APPROVE_TASK, CAN_VIEW_REPORTS, CAN_INVITE_GUEST, CAN_MANAGE_TEAM, CAN_DELETE_TASK, CAN_ARCHIVE_PROJECT`.
- Matriks built-in (mirror `has_perm()` 0001): system_admin/admin = 10; pm = 9 (tanpa CAN_MANAGE_USER); member = 2 (CAN_CREATE_TASK, CAN_DELETE_TASK); guest = 0.
- Strict 1-active-company: unique partial index `(user_id) WHERE status='active'` — user dengan membership aktif TIDAK BISA accept invite company lain.
- Invariant System Admin: **sistem admin terakhir tidak bisa di-demote/dihapus/resign tanpa `transfer_system_admin()` dulu** — di-enforce trigger DB (bukan cuma UI).
- `system_admin` TIDAK adalah role invitation: hanya via `transfer_system_admin`.
- Konvensi commit: `feat(s1): …`, `chore(s1): …`. Tiap task = 1 commit.
- Migrasi 0001–0005 immutable; semua object baru di `0006`.
- `flutter analyze` harus 0 issues; `flutter test` hijau sebelum commit tiap task Flutter.
- Test DB dijalankan terhadap prod (`kgecahyhzgdwedqenwgj`) — pola S0: `set local role authenticated` + `set_config('request.jwt.claims', ...)` untuk simulasi RLS; prefix nama row pakai `gen_random_uuid()` agar idempotent.

## Review Focus

1. **Last System Admin dihapus/demote/resign tanpa transfer** → trigger menolak (`remove_member`, `set_member_role`, `resign` semua lewat satu invariant trigger). *Test di Task 1.*
2. **User yang sudah punya company aktif menerima invite kedua** → `accept_invite` menolak (invariant 1:1). *Test di Task 1.*
3. **Custom role dengan nama bentrok built-in (`'pm'`)** → constraint menolak; role in-use tidak bisa dihapus (guard trigger). *Test di Task 1.*
4. **Custom role hanya `CAN_VIEW_REPORTS`** → `report_project_summary` berhasil, tapi insert `projects` + tulis `roles` ditolak RLS. *Test di Task 1, verifikasi ulang Task 4.*
5. **Invite role `'system_admin'`** → RPC menolak (SA hanya via transfer). *Test di Task 1.*

---

## Task 1: DB — object S1 RBAC (migrasi 0006)

**Files:**
- Create: `supabase/migrations/20261208000000_0006_s1_company_rbac.sql`
- Create: `supabase/tests/0006_s1_company_rbac_test.sql`

**Interfaces:**
- Produces (dipakai Task 2–4, semua grant ke `authenticated` kecuali disebut lain):
  - `list_members()` → `table (user_id uuid, email text, role text, status text, joined_at timestamptz, left_at timestamptz, leave_reason text)` — anggota company aktif caller (active dulu, lalu inactive; security definer untuk baca `auth.users.email`)
  - `pending_invites()` → `table (invite_id uuid, company_name text, role text, token uuid, created_at timestamptz)` — invite pending untuk email `auth.users` caller
  - `invite_member(p_email text, p_role text)` → `uuid` (invite id)
  - `accept_invite(p_token uuid)` → `uuid` (company id)
  - `set_member_role(p_user uuid, p_role text)` → `void`
  - `remove_member(p_user uuid, p_reason text)` → `void`
  - `resign(p_reason text)` → `void`
  - `transfer_system_admin(p_target uuid)` → `void`
  - `verify_domain(p_domain text)` → `void`
  - `my_permissions()` → `setof text` (10 code yang benar-benar dimiliki caller)
  - `report_project_summary(p_project_id uuid)` → `table (status text, total bigint)`

- [ ] **Step 1: Tulis migration 0006**

Isi migration (urutan penting):

1. `alter table company_invites drop constraint company_invites_role_check;` — izinkan nama role custom di invite (validasi pindah ke RPC `invite_member`; nilai legal = `admin|pm|member|guest|<nama role custom di company tsb>`).
2. **Roles guard:**
   - `alter table roles add constraint roles_name_not_builtin check (name not in ('system_admin','admin','pm','member','guest'));`
   - Trigger `roles_delete_guard` (BEFORE DELETE on roles, plpgsql): jika `exists (select 1 from company_members m where m.company_id = OLD.company_id and m.role = OLD.name and m.status = 'active')` → `raise exception 'Role % masih dipakai oleh member aktif', OLD.name;`
3. **Invariant System Admin** — trigger `company_members_sa_guard` (BEFORE UPDATE on company_members) dengan fungsi `enforce_min_one_system_admin()`:
   ```sql
   if OLD.role = 'system_admin' and OLD.status = 'active'
      and (NEW.role <> 'system_admin' or NEW.status <> 'active') then
     if not exists (select 1 from company_members
                    where company_id = OLD.company_id
                      and user_id <> OLD.user_id
                      and status = 'active' and role = 'system_admin') then
       raise exception 'Last System Admin: panggil transfer_system_admin() dulu';
     end if;
   end if;
   ```
   (Menutup `set_member_role` demote, `remove_member`, DAN `resign` sekaligus — semua lewat update row membership.)
4. **RPC** (plpgsql, `security definer`, `set search_path = public, extensions`, grant `execute` ke `authenticated`; guard `active_company() is null` di awal tiap fungsi):
   - `list_members()`: select dari `company_members m join auth.users u on u.id = m.user_id where m.company_id = active_company()`.
   - `pending_invites()`: `select i.id, c.name, i.role, i.token, i.created_at from company_invites i join companies c on c.id = i.company_id where i.email = (select email from auth.users where id = auth.uid()) and i.status = 'pending'`.
   - `invite_member`: gate — `p_role='guest'` → wajib `has_perm('CAN_INVITE_GUEST')`; selain itu wajib `has_perm('CAN_MANAGE_USER')`; `p_role='system_admin'` → `raise exception 'system_admin bukan role invitation; pakai transfer_system_admin'`; role non-built-in harus ada di `roles` company. Tolak duplikat: `exists (pending invite, email sama, company sama)` → raise. Insert `company_invites` (role = `p_role`, `invited_by = auth.uid()`) → lalu insert `email_outbox (to_email, subject, payload)` dengan payload `jsonb_build_object('type','invite','invite_id',…,'company_id',…,'role',…,'token',…)` (pipeline Resend — `RESEND_API_KEY` masih parked, row boleh menumpuk).
   - `accept_invite`: wajib `auth.uid()`; invite `status='pending'` dengan token tsb; **guard 1:1** → jika caller sudah punya membership aktif → `raise exception 'Anda sudah punya company aktif; resign dulu'`; insert membership dengan `role = invite.role`, mark invite `accepted`, set `user_profiles.needs_company = false`.
   - `set_member_role`: wajib `CAN_MANAGE_USER`; `p_role='system_admin'` → raise (SA hanya via transfer); role non-built-in harus ada di `roles` company; update membership aktif user target (row tidak ada → raise 'Active member not found'). Invariant trigger yang menolak demote SA terakhir.
   - `remove_member`: wajib `CAN_MANAGE_USER`; target ≠ `auth.uid()` (raja ke `resign`); set `status='inactive', left_at=now(), leave_reason=p_reason`. Invariant trigger menutup kasus SA terakhir.
   - `resign`: membership aktif caller saja; set `status='inactive', left_at, leave_reason` + `user_profiles.needs_company = true`. SA terakhir → trigger menolak.
   - `transfer_system_admin`: caller wajib `member_role() = 'system_admin'`; target ≠ diri sendiri; target harus member aktif company caller → set `role='system_admin'` (dipercaya: SA baru co-exist dulu, actor lama baru bisa di-demote karena count SA ≥ 2).
   - `verify_domain` (ruling S0: "DNS check = S1"; dev simplifikasi — owner klaim ownership TXT, tidak ada lookup DNS dari Postgres): domain harus terdaftar di `company_domains`; caller harus `system_admin` company pemilik domain; set `verified = true`.
   - `my_permissions()`: SQL stable `select c.code from (values ('CAN_CREATE_PROJECT'), …10 row…) c(code) where has_perm(c.code)` — grant `authenticated`.
   - `report_project_summary`: SQL stable, `select t.status, count(*) from tasks t join projects p on p.id = t.project_id where p.id = $1 and p.company_id = active_company() and has_perm('CAN_VIEW_REPORTS') group by t.status` — grant `authenticated`.
5. Trigger + grant di atas, uraikan `revoke ... from public` tidak perlu (function baru defaultnya public-nya terbatas? TIDAK — di Postgres, function baru executable oleh PUBLIC. Tambahkan `revoke execute on function … from public;` untuk semua RPC S1, kecuali memang default; pola S0: explicit grant `authenticated` + revoke public. Ikuti pola 0004/0005.)

- [ ] **Step 2: Tulis test SQL idempotent `0006_s1_company_rbac_test.sql`**

Pola persis `supabase/tests/0005_review_fixes_test.sql` (DO block, `RAISE EXCEPTION 'FAIL …'`, prefix `s1-` + `substr(gen_random_uuid()::text,1,8)`; diakhiri `SELECT '0006 s1 tests passed' AS result;`). Blok test:

- **R-roles:** insert role nama `'pm'` → FAIL jika sukses (constraint); insert role custom `'analyst-s1'` sukses; assign ke member aktif lalu delete → FAIL jika sukses (guard); role unused boleh dihapus.
- **R-invariant:** company + SA + member: `remove_member(SA)` → raise; `set_member_role(SA,'pm')` → raise; `resign()` sebagai SA terakhir → raise; `transfer_system_admin(member)` → sukses (count SA = 2); setelah itu demote SA lama → sukses.
- **R-invite:** SA `invite_member(email, 'guest')` → row `company_invites` + row `email_outbox` muncul; PM (punya CAN_INVITE_GUEST, tidak punya CAN_MANAGE_USER) invite role `'pm'` → raise; PM invite `'guest'` → sukses; `invite_member(…, 'system_admin')` → raise.
- **R-accept:** user B (auth user tanpa membership) `accept_invite(token)` → membership aktif role sesuai invite + invite `accepted`; user dengan membership aktif `accept_invite` → raise.
- **R-custom-role-rls (Review Focus #4):** buat role custom `'viewer-s1'` permissions `'{CAN_VIEW_REPORTS}'`; member C dengan role itu → `my_permissions()` = persis 1 code; `report_project_summary(proj)` sukses (bikin project + beberapa task dulu sebagai admin, set JWT C); insert `projects` sebagai C → ditolak RLS (0 row / error permission); insert `roles` sebagai C → ditolak RLS.
- **R-verify-domain:** member biasa `verify_domain(d)` → raise; SA `verify_domain(d)` → `verified=true`; insert auth user baru dengan domain `d` → trigger auto-join (membership aktif ada).

Simulasi RLS/RPC per user: `set local role authenticated; perform set_config('request.jwt.claims', json_build_object('sub', <uuid>)::text, true);` lalu `select local role postgres;` setelah tiap skenario (pola 0005).

- [ ] **Step 3: Apply migration ke prod**

```powershell
cd C:\Users\gianr\opencode\tasku\supabase
$env:SUPABASE_ACCESS_TOKEN = "<token dari opencode.json>"
supabase link --project-ref kgecahyhzgdwedqenwgj
supabase db push --remote=kgecahyhzgdwedqenwgj --yes
```
Verifikasi: `supabase db query` (atau MCP) — `select count(*) from pg_proc where proname='invite_member';` = 1, dsb.

- [ ] **Step 4: Jalankan test SQL → GREEN**

Jalankan `supabase/tests/0006_s1_company_rbac_test.sql` via MCP supabase `run_sql` (project `kgecahyhzgdwedqenwgj`) atau `supabase db query "$(Get-Content … -Raw)"`. Expected: `0006 s1 tests passed`, tanpa `FAIL`.

- [ ] **Step 5: Commit**

```powershell
git add supabase/migrations supabase/tests
git commit -m "feat(s1): db 0006 — roles guard, member mgmt RPCs, SA invariant trigger, my_permissions, verify_domain, report_project_summary + tests"
```

---

## Task 2: Flutter — `Rbac` provider (mirror `my_permissions`)

**Files:**
- Modify: `tasku/lib/core/rbac.dart`
- Create: `tasku/lib/core/rbac_provider.dart`
- Modify: `tasku/lib/main.dart` (register `Rbac` via `initialBinding`)
- Create: `tasku/test/rbac_test.dart`

**Interfaces:**
- Consumes: `my_permissions()` RPC (Task 1); `TaskuRoles.builtIn`, `TaskuPermissions.all` (ada di `rbac.dart`).
- Produces:
  - `Set<String> builtinPermissions(String role)` — top-level di `rbac.dart` (ekstrak dari `_builtInMatrix`, jadi public).
  - `Set<String> effectivePermissions(String role, Set<String>? customFetched)` — pure: built-in → matriks; custom → `customFetched ?? {}`.
  - `class Rbac extends GetxService` di `rbac_provider.dart`: field `final Rxn<String> role`, `final Rxn<Set<String>> activePerms`; method `Future<void> load(String role)` (custom → `SupabaseService().client.rpc('my_permissions')` → list; built-in → `builtinPermissions`), `bool hasPerm(String code)` (pakai `effectivePermissions(role.value, activePerms.value)`).

- [ ] **Step 1: Tulis failing test `test/rbac_test.dart`**

```dart
test('pm tidak punya CAN_MANAGE_USER tapi punya 9 lainnya', () {
  final perms = builtinPermissions(TaskuRoles.pm);
  expect(perms, isNot(contains(TaskuPermissions.canManageUser)));
  expect(perms.length, 9);
});
test('system_admin & admin = 10; member = 2; guest = 0', () { … });
test('role custom pakai hasil fetch; null → empty', () {
  expect(effectivePermissions('x', {'CAN_VIEW_REPORTS'}), {'CAN_VIEW_REPORTS'});
  expect(effectivePermissions('x', null), isEmpty);
});
```
Run: `flutter test test/rbac_test.dart` → FAIL (fungsi belum ada / signature belum publik).

- [ ] **Step 2: Implementasi**

`rbac.dart`: publikasikan `_builtInMatrix()` sebagai `builtinPermissions(String role)`; tambah `effectivePermissions`. `rbac_provider.dart`: `Rbac` GetxService sesuai Interfaces. `main.dart`: `initialBinding: InitialBindings()` (class kecil di `main.dart` atau `app/` — keputusan builder: taruh di `main.dart`) yang `Get.lazyPut<Rbac>(() => Rbac());`.

- [ ] **Step 3: Test hijau + analyze**

Run: `flutter test` lalu `flutter analyze` (di `tasku/`). Expected: semua PASS, `No issues found`.

- [ ] **Step 4: Commit**

```powershell
git add tasku/lib tasku/test
git commit -m "feat(s1): rbac provider — mirror my_permissions() + hasPerm(code) + unit tests"
```

---

## Task 3: Flutter — modul `company` (UI permission-aware)

**Files:**
- Create: `tasku/lib/core/company_service.dart` (RPC wrapper + model class: `MemberRow`, `PendingInvite`, `CustomRole`, `DomainRow`)
- Create: `tasku/lib/app/modules/company/controllers/company_controller.dart`
- Create: `tasku/lib/app/modules/company/views/company_view.dart`
- Create: `tasku/lib/app/modules/company/bindings/company_binding.dart`
- Modify: `tasku/lib/app/routes/app_routes.dart` + `app_pages.dart` (tambah `COMPANY = '/company'`)
- Modify: `tasku/lib/app/modules/home/views/home_view.dart` (tombol masuk ke `/company` saat session punya company)

**Interfaces:**
- Consumes: `Rbac.hasPerm` (Task 2), semua RPC Task 1, `AuthService`/`AuthSession` (S0), `TaskuPermissions`/`TaskuRoles`.
- Produces: `Routes.COMPANY`; `CompanyController` reactive: `members`, `customRoles`, `domains`, `pendingInvites` (RxNList), `busy` (Rx), `error` (RxnString); method: `refresh()`, `invite(email, role)`, `acceptInvite(String token)`, `setRole(userId, role)`, `removeMember(userId, reason)`, `resign(reason)`, `transferSystemAdmin(userId)`, `createRole(name, List<String> perms)`, `updateRole(id, name, List<String> perms)`, `deleteRole(id)`, `verifyDomain(domain)`.

Perilaku kunci (semua server tetap sumber kebenaran; UI hanya gating):
- Tab **Anggota**: selalu visible. Banner invite pending (button "Terima" → `acceptInvite`). Form invite (email + dropdown role: `admin/pm/member/guest` + custom roles) hanya jika `hasPerm(CAN_MANAGE_USER) || hasPerm(CAN_INVITE_GUEST)` (dropdown menyembunyikan role di luar izin: tanpa CAN_MANAGE_USER hanya 'guest' + custom yang boleh di-invite? Keputusan builder: dropdown selalu tampilkan semua role legal; enforcement tetap di DB). List member: dropdown ubah-role + tombol hapus hanya jika `hasPerm(CAN_MANAGE_USER)`; tombol "Transfer SA" hanya jika `role == 'system_admin'` dan target bukan SA; tombol **Resign** selalu ada (alasan via dialog).
- Tab **Roles** (hanya jika `hasPerm(CAN_MANAGE_USER)`): list custom role + editor dialog: field nama + **checkbox 10 permission** (iterasi `TaskuPermissions.all`) → `createRole`/`updateRole`; hapus → error server ("masih dipakai") ditampilkan di banner.
- Tab **Domain**: list `company_domains` (verified chip); tombol **Verifikasi** hanya jika `role == 'system_admin'` → `verifyDomain`.
- `CompanyService`: method RPC tipis (`client.rpc('invite_member', params: {'p_email':…, 'p_role':…})` dsb; CRUD role & domain via `client.from('roles')/('company_domains')` — RLS sudah gate di 0001).
- `home_view.dart`: tambah tombol "Company" (visible saat `SupabaseService().isReady`); navigasi `Routes.COMPANY`.

- [ ] **Step 1: Implementasi CompanyService + model (saja dulu, verifikasi compile)**

- [ ] **Step 2: CompanyController (state + semua aksi)**

- [ ] **Step 3: CompanyView (3 tab + gating + role editor dialog) + routes + home nav**

- [ ] **Step 4: `flutter analyze` 0 issues + `flutter test` hijau**

Run: `cd tasku; C:\flutter\bin\flutter.bat analyze; C:\flutter\bin\flutter.bat test`.

- [ ] **Step 5: Commit**

```powershell
git add tasku/lib
git commit -m "feat(s1): company module — members/roles/domains UI, role editor 10-permission, permission gating, invite & transfer flow"
```

---

## Task 4: DoD + verifikasi ulang RLS + review

**Files:** tidak ada kode baru (verifikasi + review package).

- [ ] **Step 1: Verifikasi DoD (master plan S1):**
  1. Jalankan ulang `supabase/tests/0006_s1_company_rbac_test.sql` di prod → GREEN (idempotent).
  2. Skenario manual (dicatat di progress.md, dijalankan saat ada perangkat/browser): admin buat role custom `viewer` (hanya CAN_VIEW_REPORTS) → assign ke member → UI member: tab Roles hilang, tombol invite/hapus tidak ada (efek role terlihat di UI member) → cocok DoD master.
  3. `flutter analyze` + `flutter test` hijau di root `tasku/`.
- [ ] **Step 2: Review package SDD** — `git log --oneline BASE..HEAD` + `git diff -U10 BASE..HEAD` → `.superpowers/sdd/2026-12-08-s1-company-rbac/review-1.md`; dispatch task reviewer (subagent baca-file, pola S0); fix loop; catat ruling di `progress.md`.
- [ ] **Step 3: Commit akhir**

```powershell
git commit -m "chore(s1): DoD verified — RBAC tests green on prod, UI permission-aware, review fixes"
```
