import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';

import 'package:get/get.dart';

import 'app/routes/app_pages.dart';
import 'core/notification_service.dart';
import 'core/rbac_provider.dart';
import 'core/supabase_service.dart';

/// Registrasi service global (Rbac) saat app mulai.
class InitialBindings extends Bindings {
  @override
  void dependencies() {
    Get.lazyPut<Rbac>(() => Rbac());
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Inisialisasi Supabase (no-op safe saat anon key masih placeholder).
  await SupabaseService().init();

  // FCM + local notification hanya di platform mobile;
  // web memakai Supabase Realtime (S3+) sehingga service tidak di-init.
  if (!kIsWeb) {
    await Get.put(NotificationService()).init();
  }

  runApp(
    GetMaterialApp(
      title: 'Tasku',
      debugShowCheckedModeBanner: false,
      initialRoute: AppPages.INITIAL,
      getPages: AppPages.routes,
      initialBinding: InitialBindings(),
    ),
  );
}
