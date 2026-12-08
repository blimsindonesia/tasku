import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../controllers/team_controller.dart';

class TeamView extends GetView<TeamController> {
  const TeamView({super.key});

  @override
  Widget build(BuildContext context) {
    final tab = ValueNotifier<int>(0);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Tim'),
        centerTitle: true,
      ),
      body: Obx(() {
        if (controller.busy.value) return const Center(child: CircularProgressIndicator());
        
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  _TabChip(label: 'Company', selected: tab.value == 0, onTap: () => tab.value = 0),
                  _TabChip(label: 'Project', selected: tab.value == 1, onTap: () => tab.value = 1),
                ],
              ),
            ),
            Expanded(child: AnimatedBuilder(
              animation: tab,
              builder: (ctx, _) => tab.value == 0 ? _TeamList(isProject: false) : _TeamList(isProject: true),
            ))
          ],
        );
      }),
    );
  }
}

class _TabChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _TabChip({required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) => ChoiceChip(label: Text(label), selected: selected, onSelected: (_) => onTap());
}

class _TeamList extends StatelessWidget {
  final bool isProject;
  const _TeamList({required this.isProject});

  @override
  Widget build(BuildContext context) {
    final controller = Get.find<TeamController>();
    return Obx(() {
      final teams = isProject ? controller.projectTeams : controller.companyTeams;
      return ListView.builder(
        itemCount: teams.length,
        itemBuilder: (_, i) => ListTile(
          title: Text(teams[i].teamName),
          subtitle: Text('${teams[i].memberCount} member'),
          onTap: () => controller.loadTeamMembers(teams[i].id),
          trailing: controller.selectedTeamId.value == teams[i].id ? const Icon(Icons.check) : null,
        ),
      );
    });
  }
}
