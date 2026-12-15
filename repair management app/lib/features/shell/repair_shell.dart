import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme_controller.dart';
import '../auth/auth_controller.dart';
import '../repairs/repairs_screen.dart';
import 'profile_screen.dart';

/// The repair app's only page: every repair job, with the search,
/// filters and New repair button the screen carries.
class RepairShell extends ConsumerWidget {
  const RepairShell({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Repairs'),
        actions: const [_ProfileMenuButton()],
      ),
      body: const RepairsScreen(),
    );
  }
}

class _ProfileMenuButton extends ConsumerWidget {
  const _ProfileMenuButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile = ref.watch(profileProvider);
    final auth = ref.read(authControllerProvider);
    final themeMode = ref.watch(themeModeProvider);
    final name = profile.maybeWhen(
      data: (p) => (p?['display_name'] ?? p?['username'] ?? '') as String,
      orElse: () => '',
    );
    return PopupMenuButton<String>(
      onSelected: (value) {
        if (value == 'profile') {
          Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const ProfileScreen()),
          );
        } else if (value == 'theme') {
          ref.read(themeModeProvider.notifier).toggle();
        } else if (value == 'logout') {
          auth.signOut();
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem(
          enabled: false,
          child: Text(
            name.isEmpty ? 'Team member' : name,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        const PopupMenuItem(value: 'profile', child: Text('My profile')),
        PopupMenuItem(
          value: 'theme',
          child: Row(
            children: [
              Icon(
                themeMode == ThemeMode.dark
                    ? Icons.light_mode_outlined
                    : Icons.dark_mode_outlined,
                size: 20,
              ),
              const SizedBox(width: 10),
              Text(themeMode == ThemeMode.dark ? 'Light mode' : 'Dark mode'),
            ],
          ),
        ),
        const PopupMenuItem(value: 'logout', child: Text('Log out')),
      ],
      child: Padding(
        padding: const EdgeInsets.only(right: 12),
        child: CircleAvatar(
          backgroundColor: Theme.of(context).colorScheme.primary,
          child: Text(
            name.isEmpty ? '?' : name.characters.first.toUpperCase(),
            style: const TextStyle(color: Colors.white),
          ),
        ),
      ),
    );
  }
}
