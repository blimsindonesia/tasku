import 'package:supabase_flutter/supabase_flutter.dart';

class UserProfile {
  final String id;
  final bool needsCompany;
  const UserProfile({required this.id, required this.needsCompany});

  factory UserProfile.fromJson(Map<String, dynamic> json) => UserProfile(
        id: json['id'] as String,
        needsCompany: json['needs_company'] as bool? ?? true,
      );
}

class ActiveCompany {
  final String id;
  final String name;
  final String plan;
  const ActiveCompany({
    required this.id,
    required this.name,
    required this.plan,
  });

  factory ActiveCompany.fromJson(Map<String, dynamic> json) => ActiveCompany(
        id: json['id'] as String,
        name: json['name'] as String,
        plan: json['plan'] as String,
      );
}

/// State auth + company aktif user (Strict 1-active-company).
class AuthSession {
  final String userId;
  final String email;
  final bool needsCompany;
  final ActiveCompany? company;
  final String? role;

  const AuthSession({
    required this.userId,
    required this.email,
    required this.needsCompany,
    this.company,
    this.role,
  });

  /// Benar saat user harus lewat onboarding (belum punya company aktif).
  bool get needsOnboarding => needsCompany || company == null;
}

/// Membaca profil + company aktif user dari Supabase.
class AuthService {
  final SupabaseClient _client;
  AuthService(this._client);

  Future<AuthSession> fetch(User user) async {
    final Map<String, dynamic>? profileData =
        await _client.from('user_profiles').select().eq('id', user.id).maybeSingle();
    final profile = profileData != null
        ? UserProfile.fromJson(profileData)
        : UserProfile(id: user.id, needsCompany: true);

    ActiveCompany? company;
    String? role;
    final activeId = await _client.rpc('active_company') as String?;
    if (activeId != null && activeId.isNotEmpty) {
      final Map<String, dynamic>? companyData =
          await _client.from('companies').select().eq('id', activeId).maybeSingle();
      if (companyData != null) {
        company = ActiveCompany.fromJson(companyData);
        final Map<String, dynamic>? memberData = await _client
            .from('company_members')
            .select()
            .eq('user_id', user.id)
            .eq('company_id', activeId)
            .eq('status', 'active')
            .maybeSingle();
        if (memberData != null) {
          role = memberData['role'] as String?;
        }
      }
    }

    return AuthSession(
      userId: user.id,
      email: user.email ?? '',
      needsCompany: profile.needsCompany,
      company: company,
      role: role,
    );
  }

  /// Onboarding: buat company baru (2 argumen, post-0005: owner = auth.uid()).
  Future<String> createCompany(String name, List<String> domains) async {
    final res = await _client.rpc('create_company',
        params: {'p_name': name, 'p_domains': domains});
    return res as String;
  }

  Future<void> logout() => _client.auth.signOut();
}
