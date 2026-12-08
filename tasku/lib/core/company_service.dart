import 'package:supabase_flutter/supabase_flutter.dart';

/// Model tipis untuk modul company (S1). Data datang dari RPC 0006
/// atau tabel ber-RLS — DB tetap sumber kebenaran.

class MemberRow {
  final String userId;
  final String email;
  final String role;
  final String status; // active | inactive
  final String? joinedAt;
  final String? leftAt;
  final String? leaveReason;

  const MemberRow({
    required this.userId,
    required this.email,
    required this.role,
    required this.status,
    this.joinedAt,
    this.leftAt,
    this.leaveReason,
  });

  bool get isActive => status == 'active';

  factory MemberRow.fromJson(Map<String, dynamic> json) => MemberRow(
        userId: json['user_id'] as String,
        email: (json['email'] as String?) ?? '',
        role: json['role'] as String,
        status: json['status'] as String,
        joinedAt: json['joined_at'] as String?,
        leftAt: json['left_at'] as String?,
        leaveReason: json['leave_reason'] as String?,
      );
}

class PendingInvite {
  final String inviteId;
  final String companyName;
  final String role;
  final String token;
  final String? createdAt;

  const PendingInvite({
    required this.inviteId,
    required this.companyName,
    required this.role,
    required this.token,
    this.createdAt,
  });

  factory PendingInvite.fromJson(Map<String, dynamic> json) => PendingInvite(
        inviteId: json['invite_id'] as String,
        companyName: json['company_name'] as String,
        role: json['role'] as String,
        token: json['token'] as String,
        createdAt: json['created_at'] as String?,
      );
}

class CustomRole {
  final String id;
  final String name;
  final List<String> permissions;

  const CustomRole({
    required this.id,
    required this.name,
    required this.permissions,
  });

  factory CustomRole.fromJson(Map<String, dynamic> json) => CustomRole(
        id: json['id'] as String,
        name: json['name'] as String,
        permissions: (json['permissions'] as List<dynamic>? ?? [])
            .cast<String>()
            .toList(),
      );
}

class DomainRow {
  final String id;
  final String domain;
  final bool verified;

  const DomainRow({required this.id, required this.domain, required this.verified});

  factory DomainRow.fromJson(Map<String, dynamic> json) => DomainRow(
        id: json['id'] as String,
        domain: json['domain'] as String,
        verified: json['verified'] as bool? ?? false,
      );
}

/// Wrapper tipis RPC 0006 + CRUD `roles`/`company_domains` (di-gate RLS).
/// Semua error (PostgrestException) diteruskan ke caller — UI menampilkan.
class CompanyService {
  final SupabaseClient _client;
  CompanyService(this._client);

  // ============ RPC (0006) ============

  Future<List<MemberRow>> listMembers() async {
    final res = await _client.rpc('list_members');
    final List<Map<String, dynamic>> rows =
        res is List ? res.cast<Map<String, dynamic>>() : <Map<String, dynamic>>[];
    return rows.map(MemberRow.fromJson).toList();
  }

  Future<List<PendingInvite>> pendingInvites() async {
    final res = await _client.rpc('pending_invites');
    final List<Map<String, dynamic>> rows =
        res is List ? res.cast<Map<String, dynamic>>() : <Map<String, dynamic>>[];
    return rows.map(PendingInvite.fromJson).toList();
  }

  /// Return: invite id. SA/role lain → error dari DB.
  Future<String> inviteMember(String email, String role) async {
    final res = await _client.rpc('invite_member',
        params: {'p_email': email, 'p_role': role});
    return res as String;
  }

  /// Return: company id. User dgn membership aktif → ditolak DB.
  Future<String> acceptInvite(String token) async {
    final res =
        await _client.rpc('accept_invite', params: {'p_token': token});
    return res as String;
  }

  Future<void> setMemberRole(String userId, String role) =>
      _client.rpc('set_member_role',
          params: {'p_user': userId, 'p_role': role});

  Future<void> removeMember(String userId, String reason) =>
      _client.rpc('remove_member',
          params: {'p_user': userId, 'p_reason': reason});

  Future<void> resign(String reason) =>
      _client.rpc('resign', params: {'p_reason': reason});

  Future<void> transferSystemAdmin(String targetUserId) =>
      _client.rpc('transfer_system_admin', params: {'p_target': targetUserId});

  Future<void> verifyDomain(String domain) =>
      _client.rpc('verify_domain', params: {'p_domain': domain});

  // ============ Tabel ber-RLS (0001, grant 0008) ============

  Future<List<CustomRole>> listRoles() async {
    final rows = await _client.from('roles').select();
    return (rows as List<dynamic>)
        .cast<Map<String, dynamic>>()
        .map(CustomRole.fromJson)
        .toList();
  }

  Future<String> createRole(
      String companyId, String name, List<String> permissions) async {
    final res = await _client
        .from('roles')
        .insert(
            {'company_id': companyId, 'name': name, 'permissions': permissions})
        .select()
        .single();
    final row = res as Map;
    return row['id'] as String;
  }

  Future<void> updateRole(
      String roleId, {String? name, List<String>? permissions}) {
    final data = <String, dynamic>{};
    if (name != null) data['name'] = name;
    if (permissions != null) data['permissions'] = permissions;
    return _client.from('roles').update(data).eq('id', roleId);
  }

  Future<void> deleteRole(String roleId) =>
      _client.from('roles').delete().eq('id', roleId);

  Future<List<DomainRow>> listDomains() async {
    final rows = await _client.from('company_domains').select();
    return (rows as List<dynamic>)
        .cast<Map<String, dynamic>>()
        .map(DomainRow.fromJson)
        .toList();
  }
}
