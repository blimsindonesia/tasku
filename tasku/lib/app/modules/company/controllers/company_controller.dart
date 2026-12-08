import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:get/get.dart';

import '../../../../core/auth_service.dart';
import '../../../../core/company_service.dart';
import '../../../../core/rbac.dart';
import '../../../../core/rbac_provider.dart';
import '../../../../core/supabase_service.dart';

/// Modul company (S1): kelola member, custom role, domain.
/// Semua aksi server-enforced (RPC 0006 + RLS); controller hanya orkestrasi
/// + gating UI via [Rbac.hasPerm].
class CompanyController extends GetxController {
  final SupabaseService _supabase = SupabaseService();
  final Rbac _rbac = Get.find<Rbac>();

  CompanyService? get _service =>
      _supabase.isReady ? CompanyService(_supabase.client) : null;

  final members = RxList<MemberRow>();
  final customRoles = RxList<CustomRole>();
  final domains = RxList<DomainRow>();
  final pendingInvites = RxList<PendingInvite>();
  final session = Rxn<AuthSession>();
  final busy = false.obs;
  final error = RxnString();
  final success = RxnString();

  AuthSession? get current => session.value;
  String get companyRole => session.value?.role ?? '';
  bool get canManageUser => _rbac.hasPerm(TaskuPermissions.canManageUser);
  bool get canInvite =>
      canManageUser || _rbac.hasPerm(TaskuPermissions.canInviteGuest);
  bool get isSystemAdmin => companyRole == TaskuRoles.systemAdmin;

  /// Role legal di dropdown invite: built-in (tanpa system_admin) + custom.
  List<String> get inviteableRoles => [
        for (final r in TaskuRoles.builtIn)
          if (r != TaskuRoles.systemAdmin) r,
        ...customRoles.map((r) => r.name),
      ];

  @override
  Future<void> onInit() async {
    super.onInit();
    await refresh();
  }

  /// Fetch ulang session + semua list. Panggil setelah tiap mutasi.
  @override
  Future<void> refresh() async {
    error.value = null;
    success.value = null;

    final svc = _service;
    if (svc == null) {
      error.value = 'Supabase belum siap (dev mode)';
      return;
    }
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) {
      error.value = 'Belum ada sesi — login dulu';
      return;
    }

    try {
      final authSession = await AuthService(_supabase.client).fetch(user);
      session.value = authSession;

      final invites = await svc.pendingInvites();
      pendingInvites.value = invites;

      if (authSession.company == null || authSession.role == null) {
        // Baru diundang (belum join): hanya banner invite + roster kosong.
        members.value = const [];
        customRoles.value = const [];
        domains.value = const [];
        return;
      }

      await _rbac.load(authSession.role!);
      members.value = await svc.listMembers();
      domains.value = await svc.listDomains();
      if (canManageUser) {
        customRoles.value = await svc.listRoles();
      } else {
        customRoles.value = const [];
      }
    } on Exception catch (e) {
      error.value = _message(e);
    }
  }

  // ============ Undangan ============

  Future<void> invite(String email, String role) async {
    final svc = _service;
    if (svc == null) {
      error.value = 'Supabase belum siap (dev mode)';
      return;
    }
    await _guard(() async {
      await svc.inviteMember(email, role);
      success.value = 'Undangan $role terkirim ke $email';
    });
  }

  /// Terima invite → join company. Setelah sukses, refresh() memuat roster
  /// penuh (session.role berubah dari invite).
  Future<void> acceptInvite(String token) async {
    final svc = _service;
    if (svc == null) {
      error.value = 'Supabase belum siap (dev mode)';
      return;
    }
    await _guard(() async {
      await svc.acceptInvite(token);
      success.value = 'Kamu sudah join company ini';
      await refresh();
    });
  }

  // ============ Member ============

  Future<void> setRole(String userId, String role) async {
    final svc = _service;
    if (svc == null) {
      error.value = 'Supabase belum siap (dev mode)';
      return;
    }
    await _guard(() async {
      await svc.setMemberRole(userId, role);
      success.value = 'Role diubah ke $role';
      await refresh();
    });
  }

  Future<void> removeMember(String userId, String reason) async {
    final svc = _service;
    if (svc == null) {
      error.value = 'Supabase belum siap (dev mode)';
      return;
    }
    await _guard(() async {
      await svc.removeMember(userId, reason);
      success.value = 'Member dikeluarkan';
      await refresh();
    });
  }

  /// Resign → user keluar; session jadi tanpa company → balik onboarding.
  Future<void> resign(String reason) async {
    final svc = _service;
    if (svc == null) {
      error.value = 'Supabase belum siap (dev mode)';
      return;
    }
    await _guard(() async {
      await svc.resign(reason);
      _rbac.clear();
      success.value = 'Kamu sudah resign';
      await refresh();
    });
  }

  /// Transfer SA (wajib sebelum SA terakhir demote/resign — invariant DB).
  Future<void> transferSystemAdmin(String targetUserId) async {
    final svc = _service;
    if (svc == null) {
      error.value = 'Supabase belum siap (dev mode)';
      return;
    }
    await _guard(() async {
      await svc.transferSystemAdmin(targetUserId);
      success.value = 'System Admin ditransfer';
      await refresh();
    });
  }

  // ============ Role custom ============

  Future<void> createRole(String name, List<String> permissions) async {
    final svc = _service;
    final companyId = session.value?.company?.id;
    if (svc == null || companyId == null) {
      error.value = 'Supabase belum siap (dev mode)';
      return;
    }
    await _guard(() async {
      await svc.createRole(companyId, name, permissions);
      success.value = 'Role "$name" dibuat';
      await refresh();
    });
  }

  Future<void> updateRole(
      String roleId, String name, List<String> permissions) async {
    final svc = _service;
    if (svc == null) {
      error.value = 'Supabase belum siap (dev mode)';
      return;
    }
    await _guard(() async {
      await svc.updateRole(roleId, name: name, permissions: permissions);
      success.value = 'Role "$name" diperbarui';
      await refresh();
    });
  }

  /// Hapus → server menolak jika role masih dipakai member aktif.
  Future<void> deleteRole(String roleId) async {
    final svc = _service;
    if (svc == null) {
      error.value = 'Supabase belum siap (dev mode)';
      return;
    }
    await _guard(() async {
      await svc.deleteRole(roleId);
      success.value = 'Role dihapus';
      await refresh();
    });
  }

  // ============ Domain ============

  /// Klaim ownership (dev-simplifikasi) — hanya System Admin.
  Future<void> verifyDomain(String domain) async {
    final svc = _service;
    if (svc == null) {
      error.value = 'Supabase belum siap (dev mode)';
      return;
    }
    await _guard(() async {
      await svc.verifyDomain(domain);
      success.value = 'Domain $domain terverifikasi';
      await refresh();
    });
  }

  // ============ util ============

  Future<void> _guard(Future<void> Function() action) async {
    if (busy.value) return;
    busy.value = true;
    error.value = null;
    success.value = null;
    try {
      await action();
    } on Exception catch (e) {
      error.value = _message(e);
    }
    busy.value = false;
  }

  String _message(Object e) {
    if (e is PostgrestException) return e.message;
    return e.toString();
  }
}
