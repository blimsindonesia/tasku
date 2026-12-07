/// Tier limits — mirror dari master plan §2 (enforcement di DB/RLS mulai S1;
/// app memakai ini untuk gate UI).
class PlanLimits {
  final int maxProjects;
  final int maxMembers;
  final int maxGuests;
  final int maxStorageMb;
  final bool realtimeChat;

  const PlanLimits({
    required this.maxProjects,
    required this.maxMembers,
    required this.maxGuests,
    required this.maxStorageMb,
    required this.realtimeChat,
  });
}

class TaskuTiers {
  static const Map<String, PlanLimits> limits = {
    'free': PlanLimits(
      maxProjects: 1,
      maxMembers: 3,
      maxGuests: 0,
      maxStorageMb: 100,
      realtimeChat: false,
    ),
    'pro': PlanLimits(
      maxProjects: 10,
      maxMembers: 20,
      maxGuests: 5,
      maxStorageMb: 2048,
      realtimeChat: true,
    ),
    'business': PlanLimits(
      maxProjects: -1, // unlimited
      maxMembers: 100,
      maxGuests: 50,
      maxStorageMb: 10240,
      realtimeChat: true,
    ),
  };

  static bool withinLimit(String plan, String metric, int current) {
    final l = limits[plan] ?? limits['free']!;
    final cap = switch (metric) {
      'projects' => l.maxProjects,
      'members' => l.maxMembers,
      'guests' => l.maxGuests,
      'storage_mb' => l.maxStorageMb,
      _ => -1,
    };
    return cap < 0 || current < cap;
  }
}
