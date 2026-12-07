import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/auth_service.dart';
import '../../../../core/supabase_service.dart';

/// Onboarding (US-01): user yang `needs_company` → wizard create-company.
/// Auto-join domain & invite-acceptance terjadi di DB trigger saat signup;
/// view ini menampilkan hasilnya + alur create-company.
class OnboardingController extends GetxController {
  final SupabaseService _service = SupabaseService();

  AuthService? get _auth =>
      _service.isReady ? AuthService(_service.client) : null;

  final _busy = false.obs;
  final _error = RxnString();
  final _companyCreated = RxnString(); // id company baru
  final _session = Rxn<AuthSession>();

  bool get busy => _busy.value;
  RxnString get error => _error;
  RxnString get companyCreated => _companyCreated;
  Rxn<AuthSession> get session => _session;

  Future<AuthSession?> refreshSession() async {
    final auth = _auth;
    if (auth == null) return null;
    final current = Supabase.instance.client.auth.currentSession;
    if (current == null) return null;
    _session.value = await auth.fetch(current.user);
    return _session.value;
  }

  Future<void> createCompany({
    required String name,
    required List<String> domains,
  }) async {
    final auth = _auth;
    if (auth == null) {
      _error.value = 'Supabase belum dikonfigurasi (isi SUPABASE_ANON_KEY)';
      return;
    }
    _busy.value = true;
    _error.value = null;
    try {
      final id = await auth.createCompany(name, domains);
      _companyCreated.value = id;
    } on Exception catch (e) {
      _error.value = e.toString();
    }
    _busy.value = false;
  }

  Future<void> signOut() async {
    final auth = _auth;
    if (auth != null) await auth.logout();
  }
}
