import 'package:flutter/material.dart';

class ParentBottomNavigation extends StatelessWidget {
  const ParentBottomNavigation({
    required this.selectedIndex,
    required this.onDestinationSelected,
    required this.newEmergencyCount,
    super.key,
  });

  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final int newEmergencyCount;

  @override
  Widget build(BuildContext context) {
    return NavigationBar(
      selectedIndex: selectedIndex,
      onDestinationSelected: onDestinationSelected,
      destinations: [
        const NavigationDestination(
          icon: Icon(Icons.home_outlined),
          selectedIcon: Icon(Icons.home_rounded),
          label: 'Home',
        ),
        const NavigationDestination(
          icon: Icon(Icons.notifications_none_rounded),
          selectedIcon: Icon(Icons.notifications_rounded),
          label: 'Updates',
        ),
        NavigationDestination(
          icon: Badge(
            isLabelVisible: newEmergencyCount > 0,
            label: Text('$newEmergencyCount'),
            child: const Icon(Icons.health_and_safety_outlined),
          ),
          selectedIcon: Badge(
            isLabelVisible: newEmergencyCount > 0,
            label: Text('$newEmergencyCount'),
            child: const Icon(Icons.health_and_safety_rounded),
          ),
          label: 'Emergency',
        ),
        const NavigationDestination(
          icon: Icon(Icons.history_rounded),
          selectedIcon: Icon(Icons.history_rounded),
          label: 'History',
        ),
      ],
    );
  }
}
