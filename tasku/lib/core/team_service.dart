import 'package:supabase_flutter/supabase_flutter.dart';

/// Model tipis untuk modul Team (S2). Data dari RPC 0011 + 0012/0014.
/// DB tetap sumber kebenaran.

class TeamRow {
  final String id;
  final String teamName;
  final String? projectId;
  final String? leaderUserId;
  final int memberCount;

  const TeamRow({
    required this.id,
    required this.teamName,
    this.projectId,
    this.leaderUserId,
    required this.memberCount,
  });

  factory TeamRow.fromJson(Map<String, dynamic> json) => TeamRow(
        id: json['id'] as String? ?? '',
        teamName: json['team_name'] as String? ?? '',
        projectId: json['project_id'] as String?,
        leaderUserId: json['leader_user_id'] as String?,
        memberCount: (json['member_count'] as num?)?.toInt() ?? 0,
      );
}

class TeamMemberRow {
  final String teamMemberId;
  final String userId;
  final String email;
  final bool isLeader;

  const TeamMemberRow({
    required this.teamMemberId,
    required this.userId,
    required this.email,
    required this.isLeader,
  });

  factory TeamMemberRow.fromJson(Map<String, dynamic> json) => TeamMemberRow(
        teamMemberId: json['team_member_id'] as String? ?? '',
        userId: json['user_id'] as String? ?? '',
        email: (json['email'] as String?) ?? '',
        isLeader: json['is_leader'] as bool? ?? false,
      );
}

/// Wrapper tipis RPC 0011/0012/0014.
/// Semua error (PostgrestException) diteruskan ke caller — UI menampilkan.
class TeamService {
  final SupabaseClient _client;
  TeamService(this._client);

  // ============ RPC 0011 ============

  /// Buat tim (company-level bila projectId null, project-level bila terisi).
  /// Return: team_member_id (leader row).
  Future<String> createTeam(
      {required String name, String? projectId, required String leaderId}) async {
    final res = await _client.rpc('create_team', params: {
      'p_name': name,
      'p_project_id': projectId,
      'p_leader_id': leaderId,
    });
    return res as String;
  }

  /// Tambah member ke tim (p_team_id = team_member_id salah satu anggota untuk
  /// mengidentifikasi tim). makeLeader=true hanya bila tim belum punya leader.
  Future<void> addTeamMember({
    required String teamId,
    required String userId,
    bool makeLeader = false,
  }) async {
    await _client.rpc('add_team_member', params: {
      'p_team_id': teamId,
      'p_user_id': userId,
      'p_make_leader': makeLeader,
    });
  }

  /// Hapus member (p_team_member_id = id baris team_members). Leader tidak
  /// bisa dihapus (harus transfer dulu via setTeamLeader).
  Future<void> removeTeamMember(String teamMemberId) async {
    await _client.rpc('remove_team_member', params: {'p_team_member_id': teamMemberId});
  }

  /// Daftar tim di scope company (projectId null) atau project (projectId terisi).
  Future<List<TeamRow>> listTeams({String? projectId}) async {
    final res = await _client.rpc('list_teams',
        params: {'p_project_id': projectId});
    final List<Map<String, dynamic>> rows =
        res is List ? res.cast<Map<String, dynamic>>() : <Map<String, dynamic>>[];
    return rows.map(TeamRow.fromJson).toList();
  }

  /// Daftar member tim (p_team_id = team_member_id salah satu anggota).
  Future<List<TeamMemberRow>> listTeamMembers(String teamId) async {
    final res = await _client.rpc('list_team_members',
        params: {'p_team_id': teamId});
    final List<Map<String, dynamic>> rows =
        res is List ? res.cast<Map<String, dynamic>>() : <Map<String, dynamic>>[];
    return rows.map(TeamMemberRow.fromJson).toList();
  }

  // ============ RPC 0012/0014 ============

  /// Set/unset leader tim (p_team_member_id = id baris team_members).
  /// Butuh CAN_MANAGE_TEAM di company tsb (server-enforced).
  Future<void> setTeamLeader(String teamMemberId, bool makeLeader) async {
    await _client.rpc('set_team_leader', params: {
      'p_team_member_id': teamMemberId,
      'p_make_leader': makeLeader,
    });
  }
}
