import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';

/// Inisialisasi Supabase client (dipanggil sekali di main()).
class SupabaseService {
  Future<void> init() async {
    if (AppConfig.supabaseAnonKey == 'REPLACE_ME') {
      // Dev mode: lanjut tanpa supabase agar app tetap bisa di-build/di-test.
      return;
    }
    await Supabase.initialize(
      url: AppConfig.supabaseUrl,
      publishableKey: AppConfig.supabaseAnonKey,
      debug: AppConfig.isDev,
    );
  }

  SupabaseClient get client => Supabase.instance.client;

  bool get isReady {
    if (AppConfig.supabaseAnonKey == 'REPLACE_ME') return false;
    try {
      return Supabase.instance.isInitialized;
    } catch (_) {
      // StateError saat client belum diinit (unit test / pre-init) → tidak ready.
      return false;
    }
  }
}
