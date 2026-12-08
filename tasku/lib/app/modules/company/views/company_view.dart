import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../app/routes/app_pages.dart';
import '../../../../core/company_service.dart';
import '../../../../core/rbac.dart';
import '../controllers/company_controller.dart';

class CompanyView extends GetView<CompanyController> {
  const CompanyView({super.key});

  @override
  Widget build(BuildContext context) {
    final tab = ValueNotifier<int>(0);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Company'),
        centerTitle: true,
        actions: [
          IconButton(
            onPressed: controller.refresh,
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
          ),
        ],
      ),
      body: Obx(
        () {
          final s = controller.current;
          final noCompany = s == null || s.company == null;
          final invite = controller.pendingInvites.firstOrNull;

          // Banner: user yang diundang tapi belum join.
          if (noCompany && invite != null) {
            return _InviteBanner(invite: invite);
          }

          if (noCompany) {
            return _EmptyState();
          }

          final hasRolesTab = controller.canManageUser;

          return Column(
            children: [
              if (controller.error.value != null)
                _Banner(text: controller.error.value!, color: Colors.redAccent),
              if (controller.success.value != null)
                _Banner(text: controller.success.value!, color: Colors.green),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Row(
                  children: [
                    _TabChip(
                      label: 'Anggota',
                      selected: tab.value == 0,
                      onTap: () => tab.value = 0,
                    ),
                    if (hasRolesTab)
                      _TabChip(
                        label: 'Roles',
                        selected: tab.value == 1,
                        onTap: () => tab.value = 1,
                      ),
                    _TabChip(
                      label: 'Domain',
                      selected: tab.value == (hasRolesTab ? 2 : 1),
                      onTap: () => tab.value = (hasRolesTab ? 2 : 1),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: AnimatedBuilder(
                  animation: tab,
                  builder: (context, _) {
                    // m1: clamp index bila tab Roles tak ada (mis. role
                    // berubah jadi tanpa CAN_MANAGE_USER setelah refresh).
                    final clamped = hasRolesTab
                        ? tab.value
                        : (tab.value > 1 ? 1 : tab.value);
                    if (clamped == 0) return _MembersTab();
                    if (hasRolesTab && clamped == 1) return _RolesTab();
                    if (!hasRolesTab && clamped == 1) return _DomainsTab();
                    return _DomainsTab();
                  },
                ),
              ),
            ],
          );
        },
      ),
      bottomNavigationBar: _bottomNav(tab),
    );
  }

  // bottomNav sederhana untuk navigasi global (kembali ke home).
  Widget _bottomNav(ValueNotifier<int> tab) {
    return BottomNavigationBar(
      type: BottomNavigationBarType.fixed,
      selectedLabelStyle: const TextStyle(fontSize: 12),
      unselectedLabelStyle: const TextStyle(fontSize: 12),
      items: const [
        BottomNavigationBarItem(icon: Icon(Icons.home_outlined), label: 'Beranda'),
        BottomNavigationBarItem(icon: Icon(Icons.business), label: 'Company'),
      ],
      currentIndex: 1,
      onTap: (i) {
        if (i == 0) {
          tab.value = 0;
          Get.offNamed(Routes.HOME);
        }
      },
    );
  }
}

class _InviteBanner extends StatelessWidget {
  final PendingInvite invite;
  const _InviteBanner({required this.invite});

  @override
  Widget build(BuildContext context) {
    final controller = Get.find<CompanyController>();
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.mail_outline, size: 40, color: Colors.grey[600]),
              const SizedBox(height: 12),
              Text('Undangan dari ${invite.companyName}',
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Text('Role: ${invite.role}', style: const TextStyle(color: Colors.grey)),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: () => controller.acceptInvite(invite.token),
                icon: const Icon(Icons.login),
                label: const Text('Terima Undangan'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();
  @override
  Widget build(BuildContext context) {
    final controller = Get.find<CompanyController>();
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (controller.error.value != null)
              Text(controller.error.value!,
                  style: const TextStyle(color: Colors.red), textAlign: TextAlign.center),
            const SizedBox(height: 16),
            Text('Belum ada company aktif',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            const Text('Buat company atau terima undangan untuk melanjutkan.',
                style: TextStyle(color: Colors.grey), textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () => Get.toNamed(Routes.ONBOARDING),
              icon: const Icon(Icons.add_business),
              label: const Text('Onboarding'),
            ),
          ],
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  final String text;
  final Color color;
  const _Banner({required this.text, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: color.withValues(alpha: 0.12),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Icon(color == Colors.redAccent ? Icons.error_outline : Icons.check_circle_outline,
              color: color, size: 18),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: TextStyle(color: color, fontSize: 13))),
        ],
      ),
    );
  }
}

class _TabChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _TabChip({required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => onTap(),
      ),
    );
  }
}

// ============ Tab: Anggota ============

class _MembersTab extends StatelessWidget {
  const _MembersTab();

  @override
  Widget build(BuildContext context) {
    final controller = Get.find<CompanyController>();

    return Obx(
      () {
        final members = controller.members;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            // Form invite â€” hanya bila user boleh mengundang.
            if (controller.canInvite) _InviteForm(),
            const SizedBox(height: 8),
            const Text('Anggota', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            if (members.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('Belum ada anggota.'),
              )
            else
              ...members.map((m) => _MemberCard(member: m)),
            // Resign — selalu tersedia (alasan via dialog); server tetap
            // menolak bila caller System Admin terakhir (invariant DB).
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: controller.busy.value
                  ? null
                  : () => _reasonDialog(
                        context,
                        title: 'Resign dari company',
                        positive: 'Resign',
                        onConfirm: (reason) => controller.resign(reason),
                      ),
              icon: const Icon(Icons.exit_to_app),
              label: const Text('Resign'),
              style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.red),
            ),
          ],
        );
      },
    );
  }
}

class _InviteForm extends StatefulWidget {
  const _InviteForm();

  @override
  State<_InviteForm> createState() => _InviteFormState();
}

class _InviteFormState extends State<_InviteForm> {
  // m2: controller di-hoist ke State supaya input user tidak hilang saat
  // parent Obx rebuild (mis. banner error/success berubah).
  final emailCtrl = TextEditingController();
  final roleCtrl = TextEditingController();

  @override
  void dispose() {
    emailCtrl.dispose();
    roleCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = Get.find<CompanyController>();

    return Obx(
      () {
        final roles = controller.inviteableRoles;
        final selectedRole = roleCtrl.text.isNotEmpty ? roleCtrl.text : roles.firstOrNull;
        return Card(
          margin: const EdgeInsets.only(bottom: 16),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                const Text('Undang anggota',
                    style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                TextField(
                  controller: emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(
                      labelText: 'Email', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 8),
                DropdownButtonHideUnderline(
                  child: DropdownButtonFormField<String>(
                    initialValue: selectedRole,
                    items: [
                      ...TaskuRoles.builtIn
                          .where((r) => r != TaskuRoles.systemAdmin)
                          .map((r) => DropdownMenuItem(value: r, child: Text(r))),
                      ...controller.customRoles
                          .map((r) => DropdownMenuItem(
                              value: r.name,
                              child: Text('${r.name} (custom)'))),
                    ],
                    onChanged: (v) => roleCtrl.text = v ?? '',
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    onPressed: controller.busy.value
                        ? null
                        : () {
                            final email = emailCtrl.text.trim();
                            final role = roleCtrl.text;
                            if (email.isEmpty || role.isEmpty) {
                              Get.snackbar('Kosong', 'Isi email dan pilih role dulu');
                              return;
                            }
                            controller.invite(email, role);
                            emailCtrl.clear();
                          },
                    icon: const Icon(Icons.send),
                    label: const Text('Kirim'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _MemberCard extends StatelessWidget {
  final MemberRow member;
  const _MemberCard({required this.member});

  @override
  Widget build(BuildContext context) {
    final controller = Get.find<CompanyController>();
    final canManage = controller.canManageUser;
    final isActive = member.isActive;
    final isSA = controller.isSystemAdmin;

    return Obx(
      () {
        return Card(
          margin: const EdgeInsets.only(bottom: 8),
          child: ListTile(
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            leading: CircleAvatar(
              child: Text(member.email.isEmpty
                  ? '?'
                  : member.email.characters.first.toUpperCase()),
            ),
            title: Text(member.email,
                style: TextStyle(
                    color: isActive ? null : Colors.grey,
                    fontWeight: FontWeight.w600)),
            subtitle: Text(
              isActive
                  ? 'Role: ${member.role}'
                  : 'Keluar (${member.leaveReason ?? '-'})',
              style: TextStyle(color: isActive ? null : Colors.grey),
            ),
            isThreeLine: true,
            trailing: isActive
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Ubah role â€” hanya CAN_MANAGE_USER.
                      if (canManage)
                        PopupMenuButton<String>(
                          icon: const Icon(Icons.swap_horiz),
                          tooltip: 'Ubah role',
                          onSelected: (v) =>
                              controller.setRole(member.userId, v),
                          itemBuilder: (_) => [
                                ...TaskuRoles.builtIn
                                    .where((r) => r != TaskuRoles.systemAdmin)
                                     .map((r) => PopupMenuItem(value: r, child: Text(r))),
                                ...controller.customRoles.map((r) =>
                                        PopupMenuItem(
                                            value: r.name,
                                            child:
                                                Text('${r.name} (custom)'))),
                              ],
                        ),
                      // Transfer SA â€” hanya SA, target bukan SA.
                      if (isSA && member.role != TaskuRoles.systemAdmin)
                        IconButton(
                          icon: const Icon(Icons.workspace_premium,
                              size: 20),
                          tooltip: 'Transfer System Admin',
                          onPressed: () => _confirm(
                            context,
                            'Transfer System Admin',
                            'System Admin akan dipindah ke anggota ini. Lanjutkan?',
                            () => controller.transferSystemAdmin(member.userId),
                          ),
                        ),
                      // Hapus â€” hanya CAN_MANAGE_USER.
                      if (canManage)
                        IconButton(
                          icon: const Icon(Icons.person_remove, size: 20),
                          tooltip: 'Keluarkan anggota',
                          onPressed: () => _reasonDialog(
                            context,
                            title: 'Keluarkan anggota',
                            positive: 'Keluarkan',
                            onConfirm: (reason) =>
                                controller.removeMember(member.userId, reason),
                          ),
                        ),
                    ],
                  )
                : null,
          ),
        );
      },
    );
  }
}

// ============ Dialog helpers (top-level: dipakai _MembersTab & _MemberCard) ============

void _confirm(
    BuildContext context, String title, String msg, VoidCallback onOk) {
  showDialog(
    context: context,
    builder: (_) => AlertDialog(
      title: Text(title),
      content: Text(msg),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Batal')),
        FilledButton(onPressed: () {
          Navigator.pop(context);
          onOk();
        }, child: const Text('Ya')),
      ],
    ),
  );
}

Future<void> _reasonDialog(BuildContext context,
    {required String title, required String positive,
    required Future<void> Function(String reason) onConfirm}) async {
  final ctrl = TextEditingController();
  final reason = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctrl,
        decoration: const InputDecoration(labelText: 'Alasan (opsional)'),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx), child: const Text('Batal')),
        FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: Text(positive)),
      ],
    ),
  );
  if (reason != null) await onConfirm(reason);
}

// ============ Tab: Roles ============

class _RolesTab extends StatelessWidget {
  const _RolesTab();

  @override
  Widget build(BuildContext context) {
    final controller = Get.find<CompanyController>();
    return Obx(
      () {
        final roles = controller.customRoles;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: controller.busy.value ? null : () => _roleEditor(context, null),
                icon: const Icon(Icons.add),
                label: const Text('Buat Role'),
              ),
            ),
            const SizedBox(height: 8),
            const Text('Custom Roles', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            if (roles.isEmpty)
              const Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('Belum ada role custom.'))
            else
              ...roles.map((r) => _RoleCard(role: r)),
          ],
        );
      },
    );
  }

  static Future<void> _roleEditor(BuildContext context, CustomRole? existing) async {
    final controller = Get.find<CompanyController>();
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final perms = <String>{};
    if (existing != null) {
      perms.addAll(existing.permissions);
    }

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(existing == null ? 'Buat Role' : 'Edit Role'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration:
                      const InputDecoration(labelText: 'Nama role',
                          hintText: 'mis. viewer'),
                  onChanged: (v) => setLocal(() {}),
                ),
                const SizedBox(height: 8),
                ...TaskuPermissions.all.map((code) => CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: perms.contains(code),
                      title: Text(code,
                          style: const TextStyle(fontSize: 13)),
                      onChanged: (on) {
                        setLocal(() {
                          if (on!) {
                            perms.add(code);
                          } else {
                            perms.remove(code);
                          }
                        });
                      },
                    )),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Batal')),
            FilledButton(
              onPressed: () {
                final name = nameCtrl.text.trim();
                if (name.isEmpty) {
                  Get.snackbar('Kosong', 'Nama role wajib diisi');
                  return;
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('Simpan'),
            ),
          ],
        ),
      ),
    );

    if (saved == true) {
      final name = nameCtrl.text.trim();
      if (existing == null) {
        await controller.createRole(name, perms.toList());
      } else {
        await controller.updateRole(existing.id, name, perms.toList());
      }
    }
  }
}

class _RoleCard extends StatelessWidget {
  final CustomRole role;
  const _RoleCard({required this.role});

  @override
  Widget build(BuildContext context) {
    final controller = Get.find<CompanyController>();
    return Obx(
      () => Card(
        margin: const EdgeInsets.only(bottom: 8),
        child: ListTile(
          title: Text(role.name),
          subtitle: Text(
              role.permissions.isEmpty
                  ? 'Tanpa permission'
                  : '${role.permissions.length} permission: ${role.permissions.join(', ')}'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.edit, size: 20),
                tooltip: 'Edit role',
                onPressed: () => _RolesTab._roleEditor(context, role),
              ),
              IconButton(
                icon: const Icon(Icons.delete_outline, size: 20),
                tooltip: 'Hapus role',
                onPressed: () => showDialog(
                  context: context,
                  builder: (_) => AlertDialog(
                    title: const Text('Hapus role'),
                    content: Text(
                        'Role "${role.name}" akan dihapus. '
                        'Gagal jika masih dipakai member aktif.'),
                    actions: [
                      TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('Batal')),
                      FilledButton(
                          onPressed: () {
                            Navigator.pop(context);
                            controller.deleteRole(role.id);
                          },
                          child: const Text('Hapus')),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ============ Tab: Domain ============

class _DomainsTab extends StatelessWidget {
  const _DomainsTab();

  @override
  Widget build(BuildContext context) {
    final controller = Get.find<CompanyController>();
    return Obx(
      () {
        final domains = controller.domains;
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text('Domain', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            if (domains.isEmpty)
              const Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('Belum ada domain terdaftar.'))
            else
              ...domains.map((d) => _DomainCard(domain: d)),
          ],
        );
      },
    );
  }
}

class _DomainCard extends StatelessWidget {
  final DomainRow domain;
  const _DomainCard({required this.domain});

  @override
  Widget build(BuildContext context) {
    final controller = Get.find<CompanyController>();
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: Icon(domain.verified
            ? Icons.domain_verification
            : Icons.public,
            color: domain.verified ? Colors.green : Colors.grey),
        title: Text(domain.domain),
        subtitle: Text(domain.verified
            ? 'Terverifikasi'
            : 'Belum terverifikasi'),
        trailing: !domain.verified && controller.isSystemAdmin
            ? FilledButton(
                onPressed: controller.busy.value
                    ? null
                    : () => controller.verifyDomain(domain.domain),
                child: const Text('Verifikasi'),
              )
            : null,
      ),
    );
  }
}

