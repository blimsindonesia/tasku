import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import 'package:tasku/core/rbac.dart';
import 'package:tasku/core/rbac_provider.dart';

void main() {
  setUpAll(() {
    Get.reset();
  });
  tearDownAll(() {
    Get.reset();
  });

  test('pm: 9 permission, tanpa CAN_MANAGE_USER', () {
    final perms = builtinPermissions(TaskuRoles.pm);
    expect(perms, isNot(contains(TaskuPermissions.canManageUser)));
    expect(perms.length, 9);
  });

  test('system_admin & admin = 10; member = 2; guest = 0', () {
    expect(builtinPermissions(TaskuRoles.systemAdmin).length, 10);
    expect(builtinPermissions(TaskuRoles.admin).length, 10);
    expect(builtinPermissions(TaskuRoles.member), {
      TaskuPermissions.canCreateTask,
      TaskuPermissions.canDeleteTask,
    });
    expect(builtinPermissions(TaskuRoles.guest), isEmpty);
  });

  test('effectivePermissions: built-in pakai matriks, custom pakai fetch', () {
    // built-in: hasil matriks, bukan customFetched.
    expect(
      effectivePermissions(TaskuRoles.pm, {TaskuPermissions.canManageUser}),
      builtinPermissions(TaskuRoles.pm),
    );
    // custom: pakai hasil fetch; null → empty.
    expect(
      effectivePermissions('viewer', {TaskuPermissions.canViewReports}),
      {TaskuPermissions.canViewReports},
    );
    expect(effectivePermissions('viewer', null), isEmpty);
    expect(effectivePermissions('tidak-dikenal', null), isEmpty);
  });

  test('Rbac.hasPerm: built-in tanpa fetch; custom client belum ready → empty', () async {
    final rbac = Get.put<Rbac>(Rbac());
    rbac.role.value = TaskuRoles.pm;
    await rbac.load(TaskuRoles.pm);
    expect(rbac.hasPerm(TaskuPermissions.canManageUser), isFalse);
    expect(rbac.hasPerm(TaskuPermissions.canViewReports), isTrue);

    rbac.role.value = 'viewer';
    await rbac.load('viewer'); // client tidak siap di unit test → empty
    expect(rbac.hasPerm(TaskuPermissions.canViewReports), isFalse);
  });
}
