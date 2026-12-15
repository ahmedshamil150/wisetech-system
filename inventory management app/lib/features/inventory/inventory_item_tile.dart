import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../common/flag_sheet.dart';
import '../common/widgets.dart';
import '../data/data.dart';

/// One item drawn exactly the way the Inventory list draws it: code on
/// top, name below, the status chip, the badges and flag dot under that,
/// and the location (plus date) on the right.
///
/// The Inventory page and the Workshop / Missing / Basement views all use
/// this tile, so the same item looks the same wherever it is opened.
class InventoryItemTile extends StatelessWidget {
  const InventoryItemTile({
    super.key,
    required this.item,
    this.indented = false,
    this.onTap,
    this.trailing,
    this.groupTag,
  });

  final InventoryItem item;
  final bool indented;

  /// Opens the shared details sheet. Pass the page's own handler so the
  /// tile does not drag the whole Inventory screen into every view.
  final VoidCallback? onTap;

  /// Replaces the chevron when a page needs its own quick action.
  final Widget? trailing;

  /// Marks a row found by an Inventory search that really lives on the
  /// Workshop, Missing or Basement page.
  final String? groupTag;

  @override
  Widget build(BuildContext context) {
    final phone = isPhoneLayout(context);
    return Padding(
      padding: EdgeInsets.only(bottom: 8, left: indented ? 32 : 0),
      child: AppCard(
        child: ListTile(
          onTap: onTap,
          leading: CircleAvatar(
            backgroundColor: context.colors.tintBlue,
            child: Icon(
              inventoryKindIcon(item.kind),
              color: context.colors.brandText,
            ),
          ),
          title: Text(
            item.code.isNotEmpty ? item.code : (item.serial ?? item.title),
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: phone ? 13.5 : 14,
            ),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(item.title, style: TextStyle(fontSize: phone ? 12 : 13)),
              const SizedBox(height: 4),
              LayoutBuilder(
                builder: (context, constraints) {
                  final chips = Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (groupTag != null) _GroupTag(label: groupTag!),
                      StatusChip(status: item.displayStatus),
                      if (item.kind == 'probe') _probeBadge(context, item),
                      if (item.kind == 'part' && _partIsMoved(item))
                        _movedBadge(context),
                      if (item.needsReview) _reviewDot(context, item),
                      FlagDot(targetKey: flagItemKey(item.kind, item.id)),
                    ],
                  );
                  final place = Text(
                    '${item.location}${item.date == null ? '' : ' · ${item.date}'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: phone ? 11.5 : 12,
                      color: Theme.of(context).colorScheme.outline,
                    ),
                  );
                  // A long status pill plus the probe badge does not fit
                  // beside the location on a narrow phone tile. Wrap the
                  // chips and drop the location to its own line instead of
                  // letting the row overflow.
                  if (constraints.maxWidth < 330) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [chips, const SizedBox(height: 4), place],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(flex: 3, child: chips),
                      const SizedBox(width: 8),
                      Flexible(flex: 2, child: place),
                    ],
                  );
                },
              ),
            ],
          ),
          trailing: trailing ?? const Icon(Icons.chevron_right, size: 20),
        ),
      ),
    );
  }
}

IconData inventoryKindIcon(String kind) => switch (kind) {
  'machine' => Icons.monitor_outlined,
  'probe' => Icons.cable_outlined,
  'printer' => Icons.print_outlined,
  _ => Icons.settings_outlined,
};

Widget _probeBadge(BuildContext context, InventoryItem item) {
  // The badge says how the probe is held: attached to a machine, in a box,
  // or independent. The status chip carries the location (With Customer,
  // With Workshop, Basement, In Stock, etc.).
  final (label, color) = item.assignedMachineId != null
      ? ('With machine', context.colors.brandText)
      : item.boxId != null
      ? ('In box', context.colors.info)
      : ('Independent', context.colors.success);
  if (label.isEmpty) return const SizedBox.shrink();
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Text(
      label,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        color: color,
      ),
    ),
  );
}

/// Where a search hit really lives: the Workshop, the Missing list or the
/// Basement. The groups keep their own pages; the tag only explains why a
/// row that is not on Inventory's normal list showed up in a search.
class _GroupTag extends StatelessWidget {
  const _GroupTag({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final color = switch (label) {
      'Workshop' => context.colors.warning,
      'Missing' || 'Missing items' => Theme.of(context).colorScheme.error,
      'Basement' => context.colors.brandText,
      _ => Theme.of(context).colorScheme.outline,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w800,
          color: color,
        ),
      ),
    );
  }
}

/// A part is moved once it left the company — sold or sitting with a
/// dealer/customer. Those stay in the list so history stays reachable.
bool _partIsMoved(InventoryItem item) =>
    item.status != 'Available' && item.status != 'In Stock';

/// Small red pill marking a part that has left the company.
Widget _movedBadge(BuildContext context) {
  final color = Theme.of(context).colorScheme.error;
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Text(
      'Moved',
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        color: color,
      ),
    ),
  );
}

/// Small dot marking an item flagged for review: red when the serial
/// could not be found in the old stock, green for every other flag (e.g.
/// a boxed probe whose serial also turns up in the old sales records).
Widget _reviewDot(BuildContext context, InventoryItem item) {
  final isSerial = item.reviewKind == 'serial';
  final color = isSerial
      ? Theme.of(context).colorScheme.error
      : context.colors.success;
  return Tooltip(
    message: isSerial
        ? 'Serial not found in the old stock — verify by hand'
        : 'Needs review — check against the old sales records',
    child: Container(
      width: 9,
      height: 9,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    ),
  );
}
