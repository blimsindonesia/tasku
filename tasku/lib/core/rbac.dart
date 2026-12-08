/// RBAC mirror — 10 permission code (PERSIS dengan has_perm() di 0001)
/// + matrix built-in role. Custom role diresolve dari tabel `roles`.
library;

/// Kesepuluh permission code (global constraint — jangan tambah/kurangi).
class TaskuPermissions {
  static const String canCreateProject = 'CAN_CREATE_PROJECT';
  static const String canManageUser = 'CAN_MANAGE_USER';
  static const String canCreateTask = 'CAN_CREATE_TASK';
  static const String canAssignTask = 'CAN_ASSIGN_TASK';
  static const String canApproveTask = 'CAN_APPROVE_TASK';
  static const String canViewReports = 'CAN_VIEW_REPORTS';
  static const String canInviteGuest = 'CAN_INVITE_GUEST';
  static const String canManageTeam = 'CAN_MANAGE_TEAM';
  static const String canDeleteTask = 'CAN_DELETE_TASK';
  static const String canArchiveProject = 'CAN_ARCHIVE_PROJECT';

  static const List<String> all = [
    canCreateProject,
    canManageUser,
    canCreateTask,
    canAssignTask,
    canApproveTask,
    canViewReports,
    canInviteGuest,
    canManageTeam,
    canDeleteTask,
    canArchiveProject,
  ];
}

class TaskuRoles {
  static const String systemAdmin = 'system_admin';
  static const String admin = 'admin';
  static const String pm = 'pm';
  static const String member = 'member';
  static const String guest = 'guest';

  /// Role built-in (di luar role = nama custom dari tabel `roles`).
  static const Set<String> builtIn = {systemAdmin, admin, pm, member, guest};
}

/// Permisi per role built-in (mirror has_perm() 0001 — sumber kebenaran tetap DB).
Map<String, Set<String>> _builtInMatrix() {
  return {
    TaskuRoles.systemAdmin: {...TaskuPermissions.all},
    TaskuRoles.admin: {...TaskuPermissions.all},
    TaskuRoles.pm: {...TaskuPermissions.all}
      ..remove(TaskuPermissions.canManageUser),
    TaskuRoles.member: {
      TaskuPermissions.canCreateTask,
      TaskuPermissions.canDeleteTask,
    },
    TaskuRoles.guest: {},
  };
}

/// Permisi role built-in; role tak dikenal → empty set.
Set<String> builtinPermissions(String role) =>
    _builtInMatrix()[role] ?? const {};

/// Effective permission murni:
/// - role built-in → matriks (mengabaikan [customFetched]);
/// - role custom → hasil fetch `my_permissions()` ([customFetched]) ?? empty.
Set<String> effectivePermissions(String role, Set<String>? customFetched) {
  if (TaskuRoles.builtIn.contains(role)) {
    return builtinPermissions(role);
  }
  return customFetched ?? const {};
}

bool hasRolePermission(String role, String code) =>
    effectivePermissions(role, null).contains(code);
