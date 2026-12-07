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
          ],
        ),
      ),
    );
  }
}
