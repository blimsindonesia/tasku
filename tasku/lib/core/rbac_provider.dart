import 'package:get/get.dart';

import 'rbac.dart';
import 'supabase_service.dart';

/// RBAC client — mirror [my_permissions] (0006).
/// DB tetap sumber kebenaran; provider ini hanya untuk gating UI.
class Rbac extends GetxService {
  /// Role membership aktif user saat ini (di-set saat login/company aktif).
  final Rxn<String> role = Rxn<String>();

  /// Hasil resolve permission:
  /// - role built-in → matriks [builtinPermissions];
  /// - role custom → hasil RPC `my_permissions()`.
  final Rxn<Set<String>> activePerms = Rxn<Set<String>>();

  Future<void> load(String role) async {
    this.role.value = role;

    if (TaskuRoles.builtIn.contains(role)) {
      activePerms.value = builtinPermissions(role);
      return;
    }

    // Role custom: sumber kebenaran = DB (RPC my_permissions, 0006).
    final svc = SupabaseService();
    if (!svc.isReady) {
      activePerms.value = const {};
      return;
    }

    try {
      final res = await svc.client.rpc('my_permissions');
      activePerms.value = Set<String>.from(res.data?.cast<String>() ?? []);
    } catch (_) {
      // Gagal fetch ≠ grant: treat sebagai tanpa permission (UI gating only).
      activePerms.value = const {};
    }
  }

  bool hasPerm(String code) {
    final role = this.role.value;
    if (role == null) return false;
    return effectivePermissions(role, activePerms.value).contains(code);
  }

  void clear() {
    role.value = null;
    activePerms.value = null;
  }
}
