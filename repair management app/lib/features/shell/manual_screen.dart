import 'package:flutter/material.dart';

import '../common/widgets.dart';

/// How the repair app works, in short sections. Open from My profile.
class ManualScreen extends StatelessWidget {
  const ManualScreen({super.key});

  static const _sections =
      <({IconData icon, String title, List<String> lines})>[
    (
      icon: Icons.login_outlined,
      title: 'Signing in',
      lines: [
        'Use the username given to you and its password.',
        'Admins can edit everything. Every member can record and update repairs.',
        'Ask an admin to reset a forgotten password.',
      ],
    ),
    (
      icon: Icons.build_outlined,
      title: 'Repairs',
      lines: [
        'New repair: who sent it, the received date, the items and the problem.',
        'Items come from our stock or are typed in from outside.',
        'Choose a machine from stock and its probes come along automatically.',
        'Status follows the job: received, in repair, returned.',
        'Sending it back records the return date, who collected it and notes.',
        'Money: estimated cost, final cost, money received and who received it.',
        'Search and filter by state, item type, money, date or flagged jobs.',
      ],
    ),
    (
      icon: Icons.flag_outlined,
      title: 'Flags',
      lines: [
        'Admins flag a repair with a colour and an optional note.',
        'Saved flags from the library can be applied in one tap.',
        'The flag dot on a job shows it is flagged without opening it.',
      ],
    ),
    (
      icon: Icons.person_outline,
      title: 'My profile',
      lines: [
        'Shows your name, role and the date you joined.',
        'The menu in the top-right holds the theme switch and log out.',
      ],
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Manual')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          for (final section in _sections) ...[
            AppCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(section.icon, size: 20, color: scheme.primary),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          section.title,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  for (final line in section.lines)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('•  ', style: TextStyle(color: scheme.outline)),
                          Expanded(
                            child: Text(
                              line,
                              style: const TextStyle(
                                fontSize: 13.5,
                                height: 1.35,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }
}
