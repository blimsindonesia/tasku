import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:get/get.dart';

import '../../../../core/auth_service.dart';
import '../../../../core/rbac.dart';
import '../../../../core/rbac_provider.dart';
import '../../../../core/supabase_service.dart';
import '../../../../core/team_service.dart';

/// Modul Team (S2): kelola tim company & project, leader assign task.
/// Semua aksi server-enforced (RPC 0011/0012/0014 + RLS); controller hanya
/// orkestrasi + gating UI via [Rbac.hasPerm].
class TeamController extends GetxController {
  final SupabaseService _supabase = SupabaseService();
  final Rbac _rbac = Get.find<Rbac>();

  TeamService? get _service =>
      _supabase.isReady ? TeamService(_supabase.client) : null;

  // State
  final companyTeams = RxList<TeamRow>();
  final projectTeams = RxList<TeamRow>();
  final teamMembers = RxList<TeamMemberRow>();

  final pendingProjectId = Rxn<String>();
  final selectedTeamId = Rxn<String>();

  final busy = false.obs;
  final error = RxnString();
  final success = RxnString();

  final session = Rxn<AuthSession>();

  // ============ Permissions ============

  bool get canManageTeam => _rbac.hasPerm(TaskuPermissions.canManageTeam);
  bool get canAssignTask => _rbac.hasPerm(TaskuPermissions.canAssignTask);
  bool get isSystemAdmin => session.value?.role == TaskuRoles.systemAdmin;

  AuthSession? get currentSession => session.value;
  String get companyRole => session.value?.role ?? '';
  ActiveCompany? get company => session.value?.company;

  // ============ Lifecycle ============

  @override
  Future<void> onInit() async {
    super.onInit();
    // Don't auto-refresh here; CompanyController's refresh() sets _cachedSession
    // and we'll be called explicitly from CompanyView or HomeView navigation.
  }

  /// Fetch ulang tim company + project (jika projectId ada).
  /// Dipanggil setelah tiap mutasi atau saat navigasi ke TeamView.
  @override
  Future<void> refresh({String? projectId}) async {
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
      // Sync session with CompanyController
      final authSvc = AuthService(_supabase.client);
      final user = Supabase.instance.client.auth.currentUser;
      final authSession = await authSvc.fetch(user!);
      session.value = authSession;

      if (authSession.company == null || authSession.role == null) {
        // Belum join company — kosongkan state.
        companyTeams.value = const [];
        projectTeams.value = const [];
        teamMembers.value = const [];
        return;
      }

      await _rbac.load(authSession.role!);

      // Company teams (project_id NULL)
      companyTeams.value = await svc.listTeams();

      // Project teams (jika projectId diberikan atau ambil dari pending)
      final pid = projectId ?? pendingProjectId.value;
      if (pid != null) {
        projectTeams.value = await svc.listTeams(projectId: pid);
      }

      // Clear team members until a team is selected
      teamMembers.value = const [];
      selectedTeamId.value = null;
    } on Exception catch (e) {
      error.value = _message(e);
    }
  }

  /// Load members untuk tim yang dipilih.
  Future<void> loadTeamMembers(String teamId) async {
    final svc = _service;
    if (svc == null) {
      error.value = 'Supabase belum siap (dev mode)';
      return;
    }
    try {
      teamMembers.value = await svc.listTeamMembers(teamId);
      selectedTeamId.value = teamId;
    } on Exception catch (e) {
      error.value = _message(e);
    }
  }

  // ============ Company Team ============

  Future<void> createCompanyTeam(String name, String leaderId) async {
    final svc = _service;
    if (svc == null) {
      error.value = 'Supabase belum siap (dev mode)';
      return;
    }
    await _guard(() async {
      await svc.createTeam(name: name, leaderId: leaderId);
      success.value = 'Company team "$name" dibuat';
      await refresh();
    });
  }

  // ============ Project Team ============

  Future<void> createProjectTeam(String name, String projectId, String leaderId) async {
    final svc = _service;
    if (svc == null) {
      error.value = 'Supabase belum siap (dev mode)';
      return;
    }
    await _guard(() async {
      await svc.createTeam(name: name, projectId: projectId, leaderId: leaderId);
      success.value = 'Project team "$name" dibuat';
      await refresh(projectId: projectId);
    });
  }

  // ============ Members ============

  Future<void> addTeamMember(String userId, {bool makeLeader = false}) async {
    final teamId = selectedTeamId.value;
    if (teamId == null) {
      error.value = 'Pilih tim dulu';
      return;
    }
    final svc = _service;
    if (svc == null) {
      error.value = 'Supabase belum siap (dev mode)';
      return;
    }
    await _guard(() async {
      await svc.addTeamMember(teamId: teamId, userId: userId, makeLeader: makeLeader);
      success.value = 'Member ditambahkan';
      await loadTeamMembers(teamId);
    });
  }

  Future<void> removeTeamMember(String teamMemberId) async {
    final svc = _service;
    if (svc == null) {
      error.value = 'Supabase belum siap (dev mode)';
      return;
    }
    await _guard(() async {
      await svc.removeTeamMember(teamMemberId);
      success.value = 'Member dihapus';
      if (selectedTeamId.value != null) {
        await loadTeamMembers(selectedTeamId.value!);
      }
    });
  }

  Future<void> setTeamLeader(String teamMemberId, bool makeLeader) async {
    final svc = _service;
    if (svc == null) {
      error.value = 'Supabase belum siap (dev mode)';
      return;
    }
    await _guard(() async {
      await svc.setTeamLeader(teamMemberId, makeLeader);
      success.value = makeLeader ? 'Leader ditetapkan' : 'Leader dibatalkan';
      if (selectedTeamId.value != null) {
        await loadTeamMembers(selectedTeamId.value!);
      }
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
