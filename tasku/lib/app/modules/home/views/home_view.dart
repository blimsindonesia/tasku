import 'package:flutter/material.dart';

import 'package:get/get.dart';

import '../../../../app/routes/app_pages.dart';
import '../../../../core/supabase_service.dart';
import '../controllers/home_controller.dart';

class HomeView extends GetView<HomeController> {
  const HomeView({super.key});

  @override
  Widget build(BuildContext context) {
    final supabaseReady = SupabaseService().isReady;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Tasku'),
        centerTitle: true,
      ),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Tasku ${supabaseReady ? 'online' : 'offline (dev)'}',
              style: const TextStyle(fontSize: 22),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () => Get.toNamed(Routes.ONBOARDING),
              icon: const Icon(Icons.business),
              label: const Text('Onboarding / Company'),
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              // Modul company hanya bermakna saat client supabase siap
              // (dev mode tanpa key: tombol tetap tampil, view akan
              // menampilkan empty state).
              onPressed: () => Get.toNamed(Routes.COMPANY),
              icon: const Icon(Icons.manage_accounts),
              label: const Text('Company'),
            ),
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              onPressed: () => Get.toNamed(Routes.TEAM),
              icon: const Icon(Icons.groups),
              label: const Text('Tim'),
            ),
          ],
        ),
      ),
    );
  }
}
