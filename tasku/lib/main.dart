import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';

import 'package:get/get.dart';

import 'app/routes/app_pages.dart';
import 'core/notification_service.dart';
import 'core/supabase_service.dart';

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
      initialRoute: AppPages.INITIAL,
      getPages: AppPages.routes,
    ),
  );
}
