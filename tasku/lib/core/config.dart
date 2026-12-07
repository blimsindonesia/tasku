/// Konfigurasi runtime Tasku.
/// Nilai asli diisi via --dart-define (CI) atau .env lokal (gitignored).
/// Placeholder di bawah HANYA untuk build dev; jangan commit nilai production.
class AppConfig {
  static const String supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://kgecahyhzgdwedqenwgj.supabase.co',
  );

  static const String supabaseAnonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: 'REPLACE_ME',
  );

  /// true hanya untuk environment dev.
  static const bool isDev = bool.fromEnvironment('IS_DEV', defaultValue: false);
}
