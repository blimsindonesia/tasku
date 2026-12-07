import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../controllers/onboarding_controller.dart';

class OnboardingView extends GetView<OnboardingController> {
  const OnboardingView({super.key});

  @override
  Widget build(BuildContext context) {
    final nameCtrl = TextEditingController();
    final domainCtrl = TextEditingController();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Onboarding'),
        actions: [
          IconButton(
            onPressed: controller.signOut,
            icon: const Icon(Icons.logout),
            tooltip: 'Sign out',
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 32),
              const Text('Buat company kamu',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              const Text(
                'Skenario US-01: domain terdaftar → auto-join otomatis.\n'
                'Undangan → join sesuai role.\n'
                'Tidak ada → kamu di sini: buat company baru.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey),
              ),
              const SizedBox(height: 24),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Column(
                  children: [
                    TextField(
                      controller: nameCtrl,
                      decoration:
                          const InputDecoration(labelText: 'Nama company'),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: domainCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Domain (untuk auto-join tim)',
                        hintText: 'mis. contoh.com',
                      ),
                    ),
                    const SizedBox(height: 16),
                    Obx(
                      () => controller.error.value != null
                          ? Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text(
                                controller.error.value!,
                                style: const TextStyle(color: Colors.red),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                    Obx(
                      () => FilledButton(
                        onPressed: controller.busy
                            ? null
                            : () {
                                final domain = domainCtrl.text.trim();
                                controller.createCompany(
                                  name: nameCtrl.text.trim(),
                                  domains:
                                      domain.isEmpty ? [] : [domain],
                                );
                              },
                        child: controller.busy
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2))
                            : const Text('Buat Company'),
                      ),
                    ),
                    Obx(
                      () => controller.companyCreated.value != null
                          ? Padding(
                              padding: const EdgeInsets.only(top: 12),
                              child: Text(
                                'Company dibuat: ${controller.companyCreated.value}',
                                style: const TextStyle(color: Colors.green),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }
}
