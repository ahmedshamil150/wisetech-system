import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth_controller.dart';
import '../common/flag_sheet.dart';
import '../common/pickers.dart';
import '../common/widgets.dart';
import '../data/data.dart';
import '../inventory/inventory_screen.dart';
import '../inventory/probe_placement_sheet.dart';
import '../old/basement_data.dart' show basementItemsProvider;
import '../old/move_item_sheet.dart'
    show refreshAfterReturn, showReturnDestinationSheet;
import '../old/old_data.dart' show workshopItemsProvider;
import '../old/old_item_form.dart' show itemFromRow;
import '../../core/layout.dart';

/// Every recorded move, newest first.
/// Both admins and viewers can record a movement; only admins can edit data.
class MovementsScreen extends ConsumerStatefulWidget {
  const MovementsScreen({super.key});

  @override
  ConsumerState<MovementsScreen> createState() => _MovementsScreenState();
}

const _filters = [
  'All',
  'Workshop',
  'Branch',
  'Dealer',
  'Customer',
  'Returned',
];

/// The items a send can carry: current stock plus basement stock (which
/// Inventory keeps off its own list). Missing rows stay in — a lost item
/// that has been found in the workshop or the basement must be sendable
/// without a separate "mark found" step.
List<InventoryItem> sendableItems(
  List<InventoryItem> items,
  List<Map<String, dynamic>> basementRows,
  Set<String> missingKeys,
) {
  final seen = {for (final item in items) item.key};
  return [
    ...items,
    for (final row in basementRows)
      if (seen.add('${row['kind']}:${row['id']}'))
        itemFromRow(
          row,
          isMissing: missingKeys.contains('${row['kind']}:${row['id']}'),
        ),
  ];
}

/// Which stock group an item is leaving from, when it is one of the lists
/// that normally keeps its own page. A send records this instead of a
/// stale current_location, so the history can say "from Workshop".
String? sendOriginFor(WidgetRef ref, InventoryItem item) {
  final missing = ref
      .read(missingItemKeysProvider)
      .maybeWhen(data: (keys) => keys, orElse: () => const <String>{});
  if (item.isMissing ||
      item.status == 'Missing' ||
      missing.contains(item.key)) {
    return 'Missing items';
  }
  bool inRows(FutureProvider<List<Map<String, dynamic>>> provider) => ref
      .read(provider)
      .maybeWhen(
        data: (rows) =>
            rows.any((row) => '${row['kind']}:${row['id']}' == item.key),
        orElse: () => false,
      );
  if (item.status == 'With Workshop' ||
      item.machineStatus == 'With Workshop' ||
      inRows(workshopItemsProvider)) {
    return 'Workshop';
  }
  if (isBasementLocation(item.location) || inRows(basementItemsProvider)) {
    return 'Basement';
  }
  return null;
}

class _MovementsScreenState extends ConsumerState<MovementsScreen> {
  String _filter = 'All';
  String _query = '';
  // Everything the Filters sheet decides, display form ('' / 'All' = off).
  String _party = 'All'; // customer or dealer name, or 'All'
  String _actor = 'All'; // who sent it, or 'All'
  String _kind = 'All'; // Machine / Probe / Printer / Part, or 'All'
  String _dateFrom = '';
  String _dateTo = '';
  String _demo = 'All'; // 'All' / 'Exclude demo' / 'Demo only'
  final _search = TextEditingController();

  // The counts and the per-item movement history are rebuilt only when
  // their inputs change, not on every frame of a scroll or a chip tap.
  List<Map<String, dynamic>>? _historySource;
  Map<String, List<Map<String, dynamic>>>? _historyCache;
  List<Map<String, dynamic>>? _countsRows;
  List<Map<String, dynamic>>? _countsHistory;
  Map<String, String>? _countsLabels;
  String _countsKey = '';
  Map<String, int> _countsCache = const {};

  Map<String, List<Map<String, dynamic>>> _historyFor(
    List<Map<String, dynamic>> fullHistory,
  ) {
    if (!identical(fullHistory, _historySource)) {
      _historySource = fullHistory;
      _historyCache = movementHistoryByItem(fullHistory);
    }
    return _historyCache!;
  }

  String get _countsInputKey =>
      [_party, _actor, _kind, _dateFrom, _dateTo, _demo, _query].join('\u0000');

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// Filters the sheet holds — the search box has its own count.
  int get _activeFilterCount {
    var n = 0;
    if (_filter != 'All') n++;
    if (_party != 'All') n++;
    if (_actor != 'All') n++;
    if (_kind != 'All') n++;
    if (_dateFrom.isNotEmpty) n++;
    if (_dateTo.isNotEmpty) n++;
    if (_demo != 'All') n++;
    return n;
  }

  bool get _hasFilters =>
      _party != 'All' ||
      _actor != 'All' ||
      _kind != 'All' ||
      _dateFrom.isNotEmpty ||
      _dateTo.isNotEmpty ||
      _demo != 'All' ||
      _query.isNotEmpty;

  void _clearFilters() {
    _search.clear();
    setState(() {
      _party = 'All';
      _actor = 'All';
      _kind = 'All';
      _dateFrom = '';
      _dateTo = '';
      _demo = 'All';
      _query = '';
    });
  }

  /// The page's round add button: a new movement.
  Widget _newMovementFab(BuildContext context) => AppFab(
    tooltip: 'New movement',
    onPressed: () => showAppSheet<void>(
      context: context,
      title: 'New movement',
      heightFraction: 0.85,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
        ),
        child: const _NewMovementForm(),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final movements = ref.watch(movementsProvider);
    final labels = ref.watch(itemLabelsProvider);
    final rows = movements.maybeWhen(
      data: (value) => value,
      orElse: () => const <Map<String, dynamic>>[],
    );
    // counts decide Returned vs out from the latest movement of each
    // item, so they need the full history behind the filtered list
    final fullHistory = ref
        .watch(allMovementsProvider)
        .maybeWhen(
          data: (value) => value,
          orElse: () => const <Map<String, dynamic>>[],
        );
    final counts = _groupCounts(rows, fullHistory, labels);

    return Column(
      children: [
        // the kind chips and their counts show at every width — the
        // row scrolls sideways on a phone
        SizedBox(
          height: 44,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            itemCount: _filters.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (context, index) {
              final label = _filters[index];
              final selected = _filter == label;
              return ChoiceChip(
                label: Text('$label (${counts[label] ?? 0})'),
                selected: selected,
                onSelected: (_) => setState(() {
                  _filter = label;
                  _party = 'All';
                }),
                selectedColor: Theme.of(context).colorScheme.primary,
                labelStyle: TextStyle(
                  color: selected
                      ? Colors.white
                      : Theme.of(context).colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
                backgroundColor: context.colors.isDark
                    ? context.colors.quietFill
                    : Theme.of(context).colorScheme.surface,
                side: BorderSide(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: Row(
            children: [
              Expanded(
                child: SearchField(
                  controller: _search,
                  hint: 'Search by item, location or reference',
                  onChanged: (value) =>
                      setState(() => _query = value.trim().toLowerCase()),
                ),
              ),
              const SizedBox(width: 6),
              if (isPhoneLayout(context))
                IconButton(
                  tooltip: 'Filters',
                  onPressed: _openFilters,
                  icon: Badge(
                    isLabelVisible: _activeFilterCount > 0,
                    label: Text('$_activeFilterCount'),
                    child: const Icon(Icons.filter_list, size: 22),
                  ),
                )
              else
                OutlinedButton.icon(
                  onPressed: _openFilters,
                  icon: Badge(
                    isLabelVisible: _activeFilterCount > 0,
                    label: Text('$_activeFilterCount'),
                    child: const Icon(Icons.filter_list, size: 20),
                  ),
                  label: const Text('Filters'),
                ),
              if (_hasFilters)
                IconButton(
                  tooltip: 'Clear filters',
                  icon: Icon(
                    Icons.close,
                    size: 20,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  onPressed: _clearFilters,
                ),
            ],
          ),
        ),
        Expanded(
          child: movements.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, _) => EmptyState(
              icon: Icons.error_outline,
              message: errorMessage(error),
              onRetry: () => ref.invalidate(allMovementsProvider),
            ),
            data: (allRows) {
              // each item's own movement history decides whether a send
              // is back — computed from the full history, not the
              // display rows
              final fullHistory = ref
                  .watch(allMovementsProvider)
                  .maybeWhen(
                    data: (value) => value,
                    orElse: () => const <Map<String, dynamic>>[],
                  );
              final history = _historyFor(fullHistory);

              // Return rows are history, not cards — they show in the
              // item details instead. The date range is applied per card
              // below: a send by the day it went out, a returned item by
              // the day it came back.
              final sends = allRows
                  .where((row) => row['movement_type'] != 'Return')
                  .where((row) => _passes(row, skipDates: true))
                  .toList();

              // one card per movement: every send to the same party on the
              // same day reads as one delivery, however many sends it took
              final entries = <List<Map<String, dynamic>>>[];
              final byMovement = <String, List<Map<String, dynamic>>>{};
              for (final row in sends) {
                byMovement
                    .putIfAbsent(movementCardKey(row), () {
                      final members = <Map<String, dynamic>>[];
                      entries.add(members);
                      return members;
                    })
                    .add(row);
              }

              // one send shows in two places once only part of it came
              // back: the items still out stay on its card under the
              // send's own tab, the returned ones move to 'Returned',
              // where the card says only this item came back — a
              // returned item never sits on the send's card again. A row
              // a later send took with it stays on its own card too, but
              // marked 'Moved on', so it never reads as a live send.
              final visible =
                  <
                    ({
                      List<Map<String, dynamic>> rows,
                      int total,
                      int sends,
                      Set<int> movedOn,
                    })
                  >[];
              for (final members in entries) {
                final parts = partitionSendRows(members, history);
                final shown = _filter == 'Returned'
                    ? <Map<String, dynamic>>[
                        for (final row in parts.back)
                          if (_passesDate(_returnDateOf(row, history))) row,
                      ]
                    : <Map<String, dynamic>>[
                        for (final row in [...parts.out, ...parts.movedOn])
                          if (_passesDate('${row['movement_date'] ?? ''}')) row,
                      ];
                if (shown.isEmpty) continue;
                if (_filter != 'All' &&
                    _filter != 'Returned' &&
                    shown.first['movement_type'] != _filter) {
                  continue;
                }
                if (_query.isNotEmpty &&
                    !shown.any((row) => _searchMatches(row, labels))) {
                  continue;
                }
                visible.add((
                  rows: shown,
                  total: members.length,
                  sends: groupSendRows(members).length,
                  movedOn: {for (final row in parts.movedOn) row['id'] as int},
                ));
              }
              if (visible.isEmpty) {
                return Stack(
                  children: [
                    Positioned.fill(
                      child: EmptyState(
                        icon: Icons.alt_route_outlined,
                        message: _filter == 'Returned'
                            ? 'No items are back in inventory yet.'
                            : _hasFilters
                            ? 'No movements match these filters.'
                            : 'No movements recorded yet.',
                      ),
                    ),
                    Positioned(
                      right: 16,
                      bottom: 16,
                      child: _newMovementFab(context),
                    ),
                  ],
                );
              }
              for (final card in visible) {
                card.rows.sort(_mainItemFirst);
              }
              final shown = visible.fold<int>(
                0,
                (sum, card) => sum + card.rows.length,
              );
              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '${visible.length} movement${visible.length == 1 ? '' : 's'}'
                        ' · $shown item${shown == 1 ? '' : 's'}',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: AppRefresh(
                            child: ListView.builder(
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding: const EdgeInsets.fromLTRB(16, 8, 16, 84),
                              itemCount: visible.length,
                              itemBuilder: (context, index) {
                                final card = visible[index];
                                return _tile(
                                  context,
                                  card.rows,
                                  labels,
                                  back: _filter == 'Returned',
                                  sendTotal: card.total,
                                  sendCount: card.sends,
                                  movedOn: card.movedOn,
                                  returnedOn: _filter == 'Returned'
                                      ? _returnedDates(card.rows, history)
                                      : const <int, String>{},
                                );
                              },
                            ),
                          ),
                        ),
                        Positioned(
                          right: 16,
                          bottom: 16,
                          child: _newMovementFab(context),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  // -----------------------------------------------------------------------
  // filters
  // -----------------------------------------------------------------------

  /// How many send cards every tab would show with the other filters
  /// (party, actor, item kind, date, search) kept as they are.
  /// [fullHistory] is every current movement so the
  /// latest-movement check behind "Returned" is correct.
  Map<String, int> _groupCounts(
    List<Map<String, dynamic>> allRows,
    List<Map<String, dynamic>> fullHistory,
    Map<String, String> labels,
  ) {
    final key = _countsInputKey;
    if (identical(allRows, _countsRows) &&
        identical(fullHistory, _countsHistory) &&
        identical(labels, _countsLabels) &&
        key == _countsKey) {
      return _countsCache;
    }
    _countsRows = allRows;
    _countsHistory = fullHistory;
    _countsLabels = labels;
    _countsKey = key;
    return _countsCache = _computeGroupCounts(allRows, fullHistory, labels);
  }

  Map<String, int> _computeGroupCounts(
    List<Map<String, dynamic>> allRows,
    List<Map<String, dynamic>> fullHistory,
    Map<String, String> labels,
  ) {
    final history = _historyFor(fullHistory);

    // one card per movement, exactly as in the list
    final entries = <List<Map<String, dynamic>>>[];
    final byMovement = <String, List<Map<String, dynamic>>>{};
    for (final row in allRows) {
      if (row['movement_type'] == 'Return') continue;
      if (!_passes(row, skipDates: true)) continue;
      byMovement
          .putIfAbsent(movementCardKey(row), () {
            final members = <Map<String, dynamic>>[];
            entries.add(members);
            return members;
          })
          .add(row);
    }

    // each tab counts the part of a send it would actually show: what
    // is still out, or — under 'Returned' — what already came back
    final counts = <String, int>{for (final f in _filters) f: 0};
    for (final members in entries) {
      final parts = partitionSendRows(members, history);
      for (final filter in _filters) {
        final shown = filter == 'Returned'
            ? <Map<String, dynamic>>[
                for (final row in parts.back)
                  if (_passesDate(_returnDateOf(row, history))) row,
              ]
            : <Map<String, dynamic>>[
                for (final row in [...parts.out, ...parts.movedOn])
                  if (_passesDate('${row['movement_date'] ?? ''}')) row,
              ];
        if (shown.isEmpty) continue;
        if (filter != 'All' &&
            filter != 'Returned' &&
            shown.first['movement_type'] != filter) {
          continue;
        }
        if (_query.isNotEmpty &&
            !shown.any((row) => _searchMatches(row, labels))) {
          continue;
        }
        counts[filter] = counts[filter]! + 1;
      }
    }
    return counts;
  }

  /// The day each of these rows came back — the Return row that closed
  /// its send.
  Map<int, String> _returnedDates(
    List<Map<String, dynamic>> rows,
    Map<String, List<Map<String, dynamic>>> history,
  ) {
    final dates = <int, String>{};
    for (final row in rows) {
      final back = closingReturn(row, history);
      final date = (back?['movement_date'] ?? '').toString();
      if (date.isNotEmpty) dates[row['id'] as int] = date;
    }
    return dates;
  }

  /// The date a row is judged by in the range filter. A send is judged
  /// by the day it went out; a returned item under 'Returned' is judged
  /// by the day it came back — an October return of a September send
  /// still belongs to October.
  String? _returnDateOf(
    Map<String, dynamic> row,
    Map<String, List<Map<String, dynamic>>> history,
  ) {
    final back = closingReturn(row, history);
    if (back == null) return null;
    return (back['movement_date'] ?? '').toString();
  }

  bool _passesDate(String? raw) {
    if (_dateFrom.isEmpty && _dateTo.isEmpty) return true;
    // a row with no readable date cannot sit inside a range
    final date = _parseDateText(raw ?? '');
    if (date == null) return false;
    final from = _parseDateText(_dateFrom);
    if (from != null && date.isBefore(from)) return false;
    final to = _parseDateText(_dateTo);
    if (to != null && date.isAfter(to)) return false;
    return true;
  }

  bool _passes(Map<String, dynamic> row, {bool skipDates = false}) {
    if (_party != 'All' && (row['to_location'] ?? '').toString() != _party) {
      return false;
    }
    if (_actor != 'All' && _actorOf(row) != _actor) return false;
    if (_kind != 'All' && _kindOf(row) != _kind) return false;
    if (_demo == 'Demo only' && row['is_demo'] != true) return false;
    if (_demo == 'Exclude demo' && row['is_demo'] == true) return false;
    if (!skipDates && !_passesDate((row['movement_date'] ?? '').toString())) {
      return false;
    }
    return true;
  }

  bool _searchMatches(Map<String, dynamic> row, Map<String, String> labels) {
    if (_query.isEmpty) return true;
    final label = _labelFor(row, labels).toLowerCase();
    final to = (row['to_location'] ?? '').toString().toLowerCase();
    final refNumber = (row['reference'] ?? '').toString().toLowerCase();
    return label.contains(_query) ||
        to.contains(_query) ||
        refNumber.contains(_query);
  }

  String _actorOf(Map<String, dynamic> row) {
    final actor = row['profiles'];
    return actor is Map
        ? ((actor['display_name'] ?? actor['username'] ?? '').toString())
        : '';
  }

  String _kindOf(Map<String, dynamic> row) => switch (_rankOf(row)) {
    0 => 'Machine',
    1 => 'Printer',
    2 => 'Probe',
    3 => 'Part',
    _ => 'Other',
  };

  List<String> _partyOptions(List<Map<String, dynamic>> rows) {
    final names = <String>{};
    for (final row in rows) {
      if ((row['movement_type'] ?? '').toString() != _filter) continue;
      final name = (row['to_location'] ?? '').toString();
      if (name.isNotEmpty) names.add(name);
    }
    return names.toList()..sort(_byText);
  }

  List<String> _actorOptions(List<Map<String, dynamic>> rows) {
    final names = <String>{};
    for (final row in rows) {
      final name = _actorOf(row);
      if (name.isNotEmpty) names.add(name);
    }
    return names.toList()..sort(_byText);
  }

  List<String> _kindOptions(List<Map<String, dynamic>> rows) {
    final present = rows.map(_kindOf).toSet();
    return [
      for (final kind in ['Machine', 'Printer', 'Probe', 'Part', 'Other'])
        if (present.contains(kind)) kind,
    ];
  }

  /// Opens the Filters sheet — everything the old second chip row held,
  /// plus the date range and demo rows. The sheet only narrows the list
  /// already in memory; nothing is fetched or written.
  Future<void> _openFilters() async {
    final rows = ref
        .read(movementsProvider)
        .maybeWhen(
          data: (value) => value,
          orElse: () => const <Map<String, dynamic>>[],
        );
    final fullHistory = ref
        .read(allMovementsProvider)
        .maybeWhen(
          data: (value) => value,
          orElse: () => const <Map<String, dynamic>>[],
        );
    final labels = ref.read(itemLabelsProvider);
    final counts = _groupCounts(rows, fullHistory, labels);
    final showParty = _filter == 'Customer' || _filter == 'Dealer';
    // a choice from an earlier visit must still be selectable, even when
    // the rows behind it have changed
    final partyOptions = showParty ? _partyOptions(rows) : <String>[];
    if (_party != 'All' && !partyOptions.contains(_party)) {
      partyOptions.add(_party);
    }
    final actorOptions = _actorOptions(rows);
    if (_actor != 'All' && !actorOptions.contains(_actor)) {
      actorOptions.add(_actor);
    }
    final kindOptions = _kindOptions(rows);
    if (_kind != 'All' && !kindOptions.contains(_kind)) {
      kindOptions.add(_kind);
    }
    final result = await showAppSheet<_MovementFilterValues>(
      context: context,
      title: 'Filters',
      heightFraction: 0.85,
      builder: (sheetContext) => _MovementFilterSheet(
        show: _filter,
        showCounts: counts,
        showParty: showParty,
        partyLabel: _filter == 'Customer' ? 'Any customer' : 'Any dealer',
        party: _party,
        partyOptions: partyOptions,
        actor: _actor,
        actorOptions: actorOptions,
        kind: _kind,
        kindOptions: kindOptions,
        dateFrom: _dateFrom,
        dateTo: _dateTo,
        demo: _demo,
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      _filter = result.show;
      _party = result.party;
      _actor = result.actor;
      _kind = result.kind;
      _dateFrom = result.dateFrom;
      _dateTo = result.dateTo;
      _demo = result.demo;
    });
  }

  static DateTime? _parseDateText(String text) {
    final parts = text.split('-');
    if (parts.length != 3) return null;
    final day = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    final year = int.tryParse(parts[2]);
    if (day == null || month == null || year == null) return null;
    return DateTime(year, month, day);
  }

  String _labelFor(Map<String, dynamic> row, Map<String, String> labels) {
    final key = movementItemKey(row);
    if (key == null) return 'Unknown item';
    return labels['${key.key}:${key.value}'] ?? 'Unknown item';
  }

  List<Map<String, dynamic>>? _flagSource;
  Map<String, List<Map<String, dynamic>>> _flagCache = const {};

  Map<String, List<Map<String, dynamic>>> _flagBy(
    List<Map<String, dynamic>> flags,
  ) {
    if (!identical(flags, _flagSource)) {
      _flagSource = flags;
      _flagCache = flagIndex(flags);
    }
    return _flagCache;
  }

  Widget _tile(
    BuildContext context,
    List<Map<String, dynamic>> rows,
    Map<String, String> labels, {
    required bool back,
    int? sendTotal,
    int? sendCount,
    Set<int> movedOn = const {},
    Map<int, String> returnedOn = const {},
  }) {
    final row = rows.first;
    final kind = (row['movement_type'] ?? '').toString();
    final icon = switch (kind) {
      'Workshop' => Icons.build_outlined,
      'Branch' => Icons.storefront_outlined,
      'Dealer' => Icons.handshake_outlined,
      _ => Icons.person_outline,
    };
    final label = _labelFor(row, labels);
    final actor = row['profiles'];
    final actorName = actor is Map
        ? ((actor['display_name'] ?? actor['username'] ?? '').toString())
        : '';
    final reference = (row['reference'] ?? '').toString();
    final isDemo = row['is_demo'] == true;
    final phone = isPhoneLayout(context);

    // one card per movement; the sends it was recorded in are its groups
    final sends = groupSendRows(rows);
    for (final send in sends) {
      send.rows.sort(_mainItemFirst);
    }
    // the movement can hold more sends than this tab shows — a send that
    // is wholly back sits under 'Returned' — so the card counts the
    // movement, not just the rows on screen
    final multi = (sendCount ?? sends.length) > 1;
    final party = (row['to_location'] ?? '').toString();
    final partyLabel = multi ? party : '$label → $party';

    // any item of the movement may carry flags, and a send itself too —
    // the card shows the first target that has one
    final flagRows = ref
        .watch(flagsProvider)
        .maybeWhen(
          data: (value) => value,
          orElse: () => const <Map<String, dynamic>>[],
        );
    final flagBy = _flagBy(flagRows);
    List<Map<String, dynamic>> cardFlags = const [];
    for (final r in rows) {
      cardFlags = flagBy[flagRowKey(r['id'] as int)] ?? const [];
      if (cardFlags.isNotEmpty) break;
    }
    if (cardFlags.isEmpty) {
      for (final send in sends) {
        cardFlags = flagBy[flagSendKey(send.rows.first)] ?? const [];
        if (cardFlags.isNotEmpty) break;
      }
    }

    // the tags one group carries: back/moved on per item, sold/paid per
    // send — a group sold apart from the rest of the movement says so
    List<String> sendTags(List<Map<String, dynamic>> sendRows) {
      final tags = <String>[];
      final backDates = <String>{};
      var moved = false;
      for (final r in sendRows) {
        final date = returnedOn[r['id'] as int];
        if (date != null && date.isNotEmpty) backDates.add(date);
        if (movedOn.contains(r['id'] as int)) moved = true;
      }
      if (backDates.isNotEmpty) tags.add('Back ${backDates.join(', ')}');
      if (moved) tags.add('Moved on');
      Map<String, dynamic>? soldRow;
      for (final r in sendRows) {
        if (movementSold(r)) {
          soldRow = r;
          break;
        }
      }
      if (soldRow != null) {
        final by = movementSoldBy(soldRow);
        tags.add(by.isEmpty ? 'Sold' : 'Sold by $by');
        final amount = soldAmountOf(soldRow);
        if (amount != null) tags.add(_amountText(amount));
      }
      if (isOutboundKind(kind)) {
        tags.add(sendRows.any(movementPaid) ? 'Paid' : 'Unpaid');
      }
      return tags;
    }

    Widget itemLine(Map<String, dynamic> other, {required bool indented}) =>
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _openMovement(rows),
          child: Padding(
            padding: EdgeInsets.only(
              left: indented ? 28 : 16,
              right: 16,
              bottom: 8,
            ),
            child: Row(
              children: [
                Icon(
                  Icons.subdirectory_arrow_right,
                  size: 15,
                  color: Theme.of(context).colorScheme.outline,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _labelFor(other, labels),
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (other['is_demo'] == true)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Text(
                      'Demo',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Theme.of(context).colorScheme.outline,
                      ),
                    ),
                  ),
                if (movedOn.contains(other['id'] as int))
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Text(
                      'Moved on',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: Theme.of(context).colorScheme.outline,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AppCard(
        child: Column(
          children: [
            ListTile(
              leading: CircleAvatar(
                backgroundColor: context.colors.tintBlue,
                child: Icon(icon, color: Theme.of(context).colorScheme.primary),
              ),
              title: Row(
                children: [
                  if (cardFlags.isNotEmpty) ...[
                    Tooltip(
                      message: flagLabel(cardFlags),
                      child: Container(
                        width: 9,
                        height: 9,
                        decoration: BoxDecoration(
                          color: colorFromHex('${cardFlags.first['color']}'),
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: Text(
                      partyLabel,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: phone ? 13 : 14,
                      ),
                    ),
                  ),
                ],
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 2),
                  Text(
                    [
                      row['movement_date'] ?? '',
                      if (returnedOn.containsKey(row['id'] as int))
                        'Back ${returnedOn[row['id'] as int]}',
                      if (movedOn.contains(row['id'] as int)) 'Moved on',
                      if (multi) '${sendCount ?? sends.length} sends',
                      if (multi) '${sendTotal ?? rows.length} items',
                      kind,
                      if (!multi && movementSold(row))
                        movementSoldBy(row).isEmpty
                            ? 'Sold'
                            : 'Sold by ${movementSoldBy(row)}',
                      if (!multi && isOutboundKind(kind))
                        movementPaid(row) ? 'Paid' : 'Unpaid',
                      if (isDemo) 'Demo',
                      if (actorName.isNotEmpty) 'by $actorName',
                      if (reference.isNotEmpty) reference,
                    ].join(' · '),
                    style: TextStyle(fontSize: phone ? 11.5 : 12),
                  ),
                ],
              ),
              trailing: Icon(
                Icons.chevron_right,
                size: 20,
                color: Theme.of(context).colorScheme.outline,
              ),
              onTap: () => _openMovement(rows),
            ),
            if (back)
              Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Row(
                  children: [
                    Icon(
                      Icons.check_circle_outline,
                      size: 15,
                      color: context.colors.success,
                    ),
                    SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        // a partial return says how much of the movement
                        // came back, so one returned item reads as its
                        // own event rather than the whole movement
                        sendTotal == null
                            ? 'Back in inventory'
                            : returnedBannerText(rows.length, sendTotal),
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: context.colors.success,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (!multi)
              for (final other in sends.single.rows.skip(1))
                itemLine(other, indented: false)
            else
              for (final send in sends) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.subdirectory_arrow_right,
                            size: 16,
                            color: Theme.of(context).colorScheme.outline,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              _labelFor(send.rows.first, labels),
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      Builder(
                        builder: (context) {
                          final tags = sendTags(send.rows);
                          if (tags.isEmpty) return const SizedBox.shrink();
                          return Padding(
                            padding: const EdgeInsets.only(
                              left: 22,
                              top: 2,
                              bottom: 2,
                            ),
                            child: Text(
                              tags.join(' · '),
                              style: TextStyle(
                                fontSize: 11.5,
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
                for (final other in send.rows.skip(1))
                  itemLine(other, indented: true),
              ],
          ],
        ),
      ),
    );
  }

  /// Opens the same details sheet the inventory list uses — tappable from
  /// every movement, in every tab.
  void _openItem(Map<String, dynamic> row) {
    final key = movementItemKey(row);
    if (key == null) return;
    final items = ref
        .read(allItemsProvider)
        .maybeWhen(data: (rows) => rows, orElse: () => const <InventoryItem>[]);
    for (final item in items) {
      if (item.key == '${key.key}:${key.value}') {
        showItemDetails(context, ref, item);
        return;
      }
    }
    showSnack(context, 'This item is no longer in the inventory.', error: true);
  }

  /// The whole movement in one sheet: every send it was recorded in as a
  /// group, each with its own sold/return menu. Rows are re-resolved by
  /// send inside the sheet, so an item added there shows up straight away.
  void _openMovement(List<Map<String, dynamic>> rows) {
    final groupRefs = <String>{
      for (final row in rows)
        if ('${row['group_ref'] ?? ''}'.isNotEmpty) '${row['group_ref']}',
    };
    showAppSheet<void>(
      context: context,
      title: 'Movement details',
      heightFraction: 0.85,
      builder: (sheetContext) => _MovementDetails(
        state: this,
        cardKey: movementCardKey(rows.first),
        groupRefs: groupRefs,
        rowIds: {for (final row in rows) row['id'] as int},
      ),
    );
  }

  /// Erases one row of a send — the rest of the group stays and the item
  /// takes its status from the history that is left (0014).
  Future<void> _deleteRow(Map<String, dynamic> row) async {
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete this movement?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await deleteMovementRow(row['id'] as int);
      ref.invalidate(allMovementsProvider);
      ref.invalidate(inventoryProvider);
      ref.invalidate(oldStockItemsProvider);
      messenger.showSnackBar(
        const SnackBar(content: Text('Movement deleted.')),
      );
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(errorMessage(error))));
    }
  }

  /// Puts every item of this send back into stock. An item that moved on
  /// to a later send is left alone — only its own last movement decides.
  /// Asks whether the items come back to Main Inventory or the Workshop.
  Future<void> _returnGroup(List<Map<String, dynamic>> rows) async {
    final destination = await showReturnDestinationSheet(context);
    if (destination == null || !mounted) return;
    final allMovements = ref
        .read(allMovementsProvider)
        .maybeWhen(
          data: (value) => value,
          orElse: () => const <Map<String, dynamic>>[],
        );
    final items = ref
        .read(allItemsProvider)
        .maybeWhen(
          data: (value) => value,
          orElse: () => const <InventoryItem>[],
        );
    final groupIds = {for (final row in rows) row['id'] as int};

    final latest = <String, int>{}; // item key -> latest movement id
    for (final row in allMovements) {
      final key = movementItemKey(row);
      if (key == null) continue;
      final mapKey = '${key.key}:${key.value}';
      final id = row['id'] as int;
      final seen = latest[mapKey];
      if (seen == null || id > seen) latest[mapKey] = id;
    }

    var count = 0;
    final returned = <InventoryItem>[];
    String? failure;
    try {
      for (final row in rows) {
        final key = movementItemKey(row);
        if (key == null) continue;
        final mapKey = '${key.key}:${key.value}';
        if (!groupIds.contains(latest[mapKey])) continue;
        InventoryItem? item;
        for (final candidate in items) {
          if (candidate.key == mapKey) {
            item = candidate;
            break;
          }
        }
        if (item == null) continue;
        await returnToInventory(item, destination: destination);
        returned.add(item);
        count++;
      }
    } catch (error) {
      failure = errorMessage(error);
    } finally {
      refreshAfterReturn(ref);
    }
    if (!mounted) return;
    final where = destination == 'workshop' ? 'the workshop' : 'inventory';
    showSnack(
      context,
      failure ??
          (count == 0
              ? 'Nothing to return — these items moved on.'
              : '$count item${count == 1 ? '' : 's'} back in $where.'),
      error: failure != null,
    );
    // a returned probe still has to say where it is: box, machine or shelf
    if (failure == null &&
        destination == 'inventory' &&
        returned.length == 1 &&
        returned.single.kind == 'probe') {
      await showProbePlacementSheet(context, ref, returned.single);
    }
  }

  /// Adds an item to an open send: the new row joins the same group —
  /// same card, same date, same name, same paid flag — through the
  /// app's own create_movement, so it reads exactly like the rows the
  /// send was recorded with. A machine brings its probes and printer
  /// along, as in the new-movement form, minus what the send already
  /// holds. A send recorded before groups existed (old imported rows)
  /// takes the items under a fresh group of its own; its existing rows
  /// are never rewritten.
  Future<void> _addToSend(List<Map<String, dynamic>> rows) async {
    final messenger = ScaffoldMessenger.of(context);
    final first = rows.first;
    final kind = (first['movement_type'] ?? '').toString();
    final recorded = (first['group_ref'] ?? '').toString();
    final newGroup = recorded.isEmpty;
    final group = newGroup ? _freshGroupRef() : recorded;
    final inSend = <String>{};
    for (final row in rows) {
      final key = movementItemKey(row);
      if (key != null) inSend.add('${key.key}:${key.value}');
    }
    // await the list: the picker is opened from a sheet that does not
    // watch the inventory, so a plain read would still be loading
    final List<InventoryItem> available;
    try {
      final items = await ref.read(allItemsProvider.future);
      final missing = await ref.read(missingItemKeysProvider.future);
      // Basement rows are not part of allItemsProvider, so the picker
      // reads them separately — an item on the Basement page can be sent
      // to a dealer or customer like any other.
      List<Map<String, dynamic>> basement = const [];
      try {
        basement = await ref.read(basementItemsProvider.future);
      } catch (_) {
        // a failed basement read never blocks sending normal stock
      }
      available = sendableItems(
        [
          for (final item in items)
            if (item.status != 'Sold' &&
                item.status != 'Archived' &&
                !inSend.contains(item.key))
              item,
        ],
        basement,
        missing,
      );
    } catch (error) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text(errorMessage(error))));
      return;
    }
    final canCreate = ref.read(isAdminProvider);
    if (available.isEmpty && !canCreate) {
      if (!mounted) return;
      showSnack(context, 'Every item is already in this send.');
      return;
    }
    if (!mounted) return;
    final picked = await showPickItem(
      context,
      items: available,
      allowCreate: canCreate,
      searchAllStock: true,
      excludeKeys: inSend,
    );
    if (picked == null) return;
    if (!mounted) return;
    if (inSend.contains('${picked.kind}:${picked.id}')) {
      showSnack(context, 'That item is already in this send.');
      return;
    }
    var additions = picked.kind == 'machine'
        ? kitFor(available, picked)
        : [picked];
    // Picked from the server fallback: its kit is not in the loaded list,
    // so read the probes and printer from the database as well.
    if (picked.kind == 'machine' &&
        !available.any((item) => item.key == picked.key)) {
      try {
        additions = [picked, ...await attachedItemsForMachine(picked.id)];
      } catch (_) {
        // a failed kit read still lets the machine itself be sent
      }
    }
    try {
      for (final item in additions) {
        final origin = sendOriginFor(ref, item);
        await createMovement({
          'p_item_type': item.kind,
          'p_item_id': item.id,
          'p_kind': kind,
          if (first['dealer_id'] != null) 'p_dealer_id': first['dealer_id'],
          if (first['customer_id'] != null)
            'p_customer_id': first['customer_id'],
          if (first['workshop_id'] != null)
            'p_workshop_id': first['workshop_id'],
          if ('${first['movement_date'] ?? ''}'.isNotEmpty)
            'p_date': '${first['movement_date']}',
          if ('${first['notes'] ?? ''}'.isNotEmpty)
            'p_notes': '${first['notes']}',
          'p_demo': first['is_demo'] == true,
          'p_group_ref': group,
          'p_paid': movementPaid(first),
          if (origin != null) 'p_from_location': origin,
        });
        // an item that moved is no longer Missing
        await syncMissingFlag(item.kind, item.id, kind);
      }
      ref.invalidate(allMovementsProvider);
      ref.invalidate(inventoryProvider);
      ref.invalidate(oldStockItemsProvider);
      ref.invalidate(flagsProvider);
      if (!mounted) return;
      showSnack(
        context,
        '${additions.length} item${additions.length == 1 ? '' : 's'} '
        '${newGroup ? 'added as a new group' : 'added to this send'}.',
      );
    } catch (error) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text(errorMessage(error))));
    }
  }

  /// One Add item action for every movement: a single send goes straight
  /// to the picker, several sends ask which group the item belongs to.
  Future<void> _addItemToMovement(
    List<({String key, List<Map<String, dynamic>> rows})> sends,
  ) async {
    if (sends.length == 1) {
      await _addToSend(sends.first.rows);
      return;
    }
    final labels = ref.read(itemLabelsProvider);
    final picked = await showAppSheet<List<Map<String, dynamic>>>(
      context: context,
      title: 'Which group gets the item?',
      heightFraction: 0.55,
      builder: (sheetContext) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 16),
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Text(
              'Which group gets the item?',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
            ),
          ),
          for (final send in sends)
            ListTile(
              dense: true,
              leading: const Icon(Icons.subdirectory_arrow_right, size: 20),
              title: Text(
                _sendTitle(send.rows, labels),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                ),
              ),
              subtitle: Text(
                [
                  '${send.rows.length} item'
                      '${send.rows.length == 1 ? '' : 's'}',
                  if (send.rows.any(movementSold)) 'Sold',
                  if (isOutboundKind(
                    '${send.rows.first['movement_type'] ?? ''}',
                  ))
                    send.rows.any(movementPaid) ? 'Paid' : 'Unpaid',
                ].join(' · '),
                style: const TextStyle(fontSize: 12),
              ),
              onTap: () => Navigator.pop(sheetContext, send.rows),
            ),
        ],
      ),
    );
    if (picked == null) return;
    await _addToSend(picked);
  }

  /// Adds a group to an open movement: the new-movement form opens with
  /// this card's kind, party, date and notes already filled in, and the
  /// group is recorded as another send — same card, nothing retyped.
  /// Changing the kind, party or date records it on another card instead.
  Future<void> _addGroupToMovement(List<Map<String, dynamic>> rows) async {
    final first = rows.first;
    final kind = '${first['movement_type'] ?? ''}'.trim();
    final party = movementPartyMissing(first)
        ? ''
        : '${first['to_location'] ?? ''}'.trim();
    final notes = rows
        .map((row) => '${row['notes'] ?? ''}'.trim())
        .firstWhere((note) => note.isNotEmpty, orElse: () => '');
    await showAppSheet<void>(
      context: context,
      title: 'Add a group',
      heightFraction: 0.85,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
        ),
        child: _NewMovementForm(
          seedKind: kind.isEmpty ? null : kind,
          seedParty: party,
          seedDate: '${first['movement_date'] ?? ''}',
          seedNotes: notes,
        ),
      ),
    );
  }

  /// Opens the tick-list sheet for what came back: whole sends tick
  /// with their line, single items tick on their own. The rest stays out.
  void _showReturnSheet(List<Map<String, dynamic>> rows) {
    showAppSheet<void>(
      context: context,
      title: 'Back to inventory',
      heightFraction: 0.8,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
        ),
        child: _ReturnFromSendSheet(rows: rows),
      ),
    );
  }

  /// Erases this send completely: the movement history is gone, the
  /// items simply live in the inventory again, and a customer/dealer
  /// added with this send is deleted too when nothing else uses it.
  /// Returns whether the send was actually deleted.
  Future<bool> _deleteGroup(List<Map<String, dynamic>> rows) async {
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete this send?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return false;
    try {
      await deleteMovement(rows.first['id'] as int);
      ref.invalidate(allMovementsProvider);
      ref.invalidate(inventoryProvider);
      ref.invalidate(oldStockItemsProvider);
      ref.invalidate(customersProvider);
      ref.invalidate(dealersProvider);
      ref.invalidate(recentPartiesProvider);
      messenger.showSnackBar(const SnackBar(content: Text('Send deleted.')));
      return true;
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text(errorMessage(error))));
      return false;
    }
  }
}

int _byText(String a, String b) => a.toLowerCase().compareTo(b.toLowerCase());

/// Within one group the machine comes first, then its printer and probes,
/// then the loose parts.
int _mainItemFirst(Map<String, dynamic> a, Map<String, dynamic> b) {
  final byRank = _rankOf(a).compareTo(_rankOf(b));
  if (byRank != 0) return byRank;
  return (a['id'] as int).compareTo(b['id'] as int);
}

int _rankOf(Map<String, dynamic> row) {
  if (row['machine_id'] != null) return 0;
  if (row['printer_id'] != null) return 1;
  if (row['probe_id'] != null) return 2;
  if (row['part_id'] != null) return 3;
  return 4;
}

/// One line of a PopupMenuButton: icon + label.
Widget _menuRow(IconData icon, String label, {Color? color}) => Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    Icon(icon, size: 18, color: color),
    const SizedBox(width: 10),
    Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
  ],
);

/// A fresh send id, so every item of one group travels together and a
/// group added later never collides with the ones already recorded.
String _freshGroupRef() {
  final time = DateTime.now().microsecondsSinceEpoch.toRadixString(16);
  final salt = Random.secure().nextInt(0xFFFFFF).toRadixString(16);
  return '$time$salt';
}

/// A sale amount as it reads on a card — whole numbers without '.0'.
String _amountText(double? amount) {
  if (amount == null) return '';
  return amount == amount.roundToDouble()
      ? amount.toStringAsFixed(0)
      : '$amount';
}

/// One movement, opened from its card: every send to that party on that
/// day. One compact action row on top — back to inventory, Edit, and a
/// ⋮ for the missing name — then Add item and Add group, and each send
/// keeps its own edit, add, flag and delete menu next to its items. The
/// rows are re-read from the provider on every change, so the sheet
/// always shows what the last action did.
class _MovementDetails extends ConsumerWidget {
  const _MovementDetails({
    required this.state,
    required this.cardKey,
    required this.groupRefs,
    required this.rowIds,
  });

  final _MovementsScreenState state;

  /// The movement card this sheet was opened from, as the list grouped it.
  final String cardKey;

  /// The sends the card was built from: rows are re-resolved by them, so
  /// an item added while the sheet is open shows up without reopening.
  final Set<String> groupRefs;

  /// Fallback anchor for legacy rows that travelled without a group.
  final Set<int> rowIds;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final labels = ref.watch(itemLabelsProvider);
    final isAdmin = ref.watch(isAdminProvider);
    final myId = ref.read(authControllerProvider).currentUser?.id;
    final all = ref
        .watch(allMovementsProvider)
        .maybeWhen(
          data: (value) => value,
          orElse: () => const <Map<String, dynamic>>[],
        );
    final flagRows = ref
        .watch(flagsProvider)
        .maybeWhen(
          data: (value) => value,
          orElse: () => const <Map<String, dynamic>>[],
        );
    final flagBy = flagIndex(flagRows);
    // every send of this movement, however it was recorded: by the group
    // it travelled in, by the rows the card was opened with, or by the
    // movement key the list itself grouped on
    final rows = [
      for (final row in all)
        if (row['movement_type'] != 'Return' &&
            (rowIds.contains(row['id'] as int) ||
                groupRefs.contains('${row['group_ref'] ?? ''}') ||
                movementCardKey(row) == cardKey))
          row,
    ]..sort(_mainItemFirst);
    if (rows.isEmpty) {
      return Center(
        child: Text(
          'This movement was deleted.',
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      );
    }

    // the item's own history decides where each send row stands
    final history = movementHistoryByItem(all);
    SendRowState stateOf(Map<String, dynamic> row) =>
        sendRowState(row, history);

    // the movement's sends, each its own group: a send sold apart from
    // the rest of the movement keeps its own sold and paid marks
    final sends = groupSendRows(rows);
    for (final send in sends) {
      send.rows.sort(_mainItemFirst);
    }
    final oneSend = sends.length == 1;

    // what already came back is kept apart from what is still out, and
    // from what a later send took with it: each gets its own section
    // here, and the returned ones leave the movement's card in the list
    final parts = partitionSendRows(rows, history);
    final outRows = parts.out;
    final backRows = parts.back;
    final movedRows = parts.movedOn;
    final mixed =
        [
          outRows,
          movedRows,
          backRows,
        ].where((groupRows) => groupRows.isNotEmpty).length >
        1;

    String labelOf(Map<String, dynamic> row) {
      final key = movementItemKey(row);
      if (key == null) return 'Unknown item';
      return labels['${key.key}:${key.value}'] ?? 'Unknown item';
    }

    final back = outRows.isEmpty && movedRows.isEmpty; // all of it is back
    final canManage = isAdmin || rows.any((r) => r['actor_id'] == myId);
    // Returning an item is a normal stock operation for every member.
    // It does not edit or delete the send, so it should not require
    // sender/admin ownership.
    const canReturnSend = true;
    final missing = rows.where(movementPartyMissing).toList();
    final canFixParty =
        missing.isNotEmpty &&
        (isAdmin || missing.any((r) => r['actor_id'] == myId));
    final first = rows.first;
    final kind = (first['movement_type'] ?? '').toString();
    final outbound = isOutboundKind(kind);
    final icon = switch (kind) {
      'Workshop' => Icons.build_outlined,
      'Branch' => Icons.storefront_outlined,
      'Dealer' => Icons.handshake_outlined,
      _ => Icons.person_outline,
    };
    final actor = first['profiles'];
    final actorName = actor is Map
        ? ((actor['display_name'] ?? actor['username'] ?? '').toString())
        : '';
    final reference = (first['reference'] ?? '').toString();
    final party = (first['to_location'] ?? '').toString().trim();
    // one send reads by its main item; a movement of several sends reads
    // by the party they all went to
    final title = oneSend
        ? _sendTitle(rows, labels)
        : party.isEmpty
        ? '$kind movement'
        : party;
    final notes = rows
        .map((row) => '${row['notes'] ?? ''}'.trim())
        .firstWhere((note) => note.isNotEmpty, orElse: () => '');
    final subtitle = [
      first['movement_date'] ?? '',
      kind,
      if (!oneSend) '${sends.length} sends',
      if (!oneSend) '${rows.length} items',
      if (oneSend && rows.any(movementSold))
        movementSoldBy(first).isEmpty
            ? 'Sold'
            : 'Sold by ${movementSoldBy(first)}',
      if (oneSend && outbound) rows.any(movementPaid) ? 'Paid' : 'Unpaid',
      if (rows.any((r) => r['is_demo'] == true)) 'Demo',
      if (actorName.isNotEmpty) 'by $actorName',
      if (reference.isNotEmpty) reference,
    ].join(' · ');

    // one send's own marks — a send sold apart from the rest of the
    // movement says so on its own line
    List<String> sendTags(List<Map<String, dynamic>> sendRows) {
      final sendFirst = sendRows.first;
      final tags = <String>[];
      if (sendRows.any(movementSold)) {
        final by = movementSoldBy(sendFirst);
        tags.add(by.isEmpty ? 'Sold' : 'Sold by $by');
        final amount = soldAmountOf(sendFirst);
        if (amount != null) tags.add(_amountText(amount));
      }
      if (isOutboundKind('${sendFirst['movement_type'] ?? ''}')) {
        tags.add(sendRows.any(movementPaid) ? 'Paid' : 'Unpaid');
      }
      return tags;
    }

    // only the missing party name sits behind the sheet's own ⋮ — every
    // send carries its own edit, add, flag and delete menu
    final topMenu = <PopupMenuEntry<String>>[
      if (canFixParty)
        PopupMenuItem(
          value: 'party',
          child: _menuRow(
            Icons.edit_note,
            'Add the ${kind.toLowerCase()} name',
          ),
        ),
    ];
    final hasActions = canManage || isAdmin || topMenu.isNotEmpty;

    Widget itemTile(Map<String, dynamic> row) {
      final rowState = stateOf(row);
      final canReturn = canReturnSend && rowState == SendRowState.out;
      final canDelete = isAdmin || row['actor_id'] == myId;
      final hasRowActions = isAdmin || canReturn || canDelete;
      final rowFlags = flagBy[flagRowKey(row['id'] as int)] ?? const [];
      final dotFlags = rowFlags.isNotEmpty
          ? rowFlags
          : flagBy[flagSendKey(row)] ?? const [];
      // the day it came back, read off the Return row that closed it
      var returnedOn = '';
      if (rowState == SendRowState.back) {
        returnedOn = (closingReturn(row, history)?['movement_date'] ?? '')
            .toString();
      }
      final origin = movementOriginLabel(row['from_location']);
      final meta = [
        row['movement_date'] ?? '',
        if (origin != null) 'from $origin',
        if (rowState == SendRowState.back)
          returnedOn.isEmpty
              ? 'Back in inventory'
              : 'Back in inventory $returnedOn',
        if (rowState == SendRowState.movedOn) 'Moved on',
        if (row['is_demo'] == true) 'Demo',
      ].join(' · ');
      return ListTile(
        dense: true,
        leading: Icon(icon, size: 20, color: scheme.primary),
        title: Row(
          children: [
            if (dotFlags.isNotEmpty) ...[
              Tooltip(
                message: flagLabel(dotFlags),
                child: Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: colorFromHex('${dotFlags.first['color']}'),
                    shape: BoxShape.circle,
                  ),
                ),
              ),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: Text(
                labelOf(row),
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13.5,
                ),
              ),
            ),
          ],
        ),
        subtitle: Text(
          meta,
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
        // one ⋮ instead of a row of buttons — flag, back to inventory
        // and delete live in the menu; the item itself opens on tap
        trailing: hasRowActions
            ? PopupMenuButton<String>(
                tooltip: 'Item actions',
                icon: Icon(Icons.more_vert, size: 20, color: scheme.outline),
                itemBuilder: (menuContext) => [
                  if (isAdmin)
                    PopupMenuItem(
                      value: 'flag',
                      child: _menuRow(
                        Icons.flag_outlined,
                        rowFlags.isEmpty
                            ? 'Flag this item'
                            : 'Flags (${rowFlags.length})',
                        color: rowFlags.isEmpty
                            ? null
                            : colorFromHex('${rowFlags.first['color']}'),
                      ),
                    ),
                  if (canReturn)
                    PopupMenuItem(
                      value: 'return',
                      child: _menuRow(
                        Icons.login_outlined,
                        'Back to inventory',
                        color: scheme.primary,
                      ),
                    ),
                  if (canDelete)
                    PopupMenuItem(
                      value: 'delete',
                      child: _menuRow(
                        Icons.delete_outline,
                        'Delete this movement',
                        color: scheme.error,
                      ),
                    ),
                ],
                onSelected: (value) {
                  if (value == 'flag') {
                    showFlagSheet(
                      context,
                      ref,
                      target: {'movement_id': row['id']},
                    );
                  } else if (value == 'return') {
                    state._returnGroup([row]);
                  } else if (value == 'delete') {
                    state._deleteRow(row);
                  }
                },
              )
            : Icon(Icons.chevron_right, size: 18, color: scheme.outline),
        onTap: () => state._openItem(row),
      );
    }

    // one send's card: its own actions in its own ⋮, then its items
    Widget sendCard(String sendKey, List<Map<String, dynamic>> shownRows) {
      final full = sends.firstWhere((s) => s.key == sendKey).rows;
      final sendFirst = full.first;
      final canManageSend = isAdmin || full.any((r) => r['actor_id'] == myId);
      final sendOut = [
        for (final row in full)
          if (stateOf(row) == SendRowState.out) row,
      ];
      final sendFlags =
          flagBy[flagSendKey(sendFirst)] ?? const <Map<String, dynamic>>[];
      final tags = sendTags(full);
      final sendMenu = <PopupMenuEntry<String>>[
        if (isAdmin)
          PopupMenuItem(
            value: 'edit',
            child: _menuRow(Icons.edit_outlined, 'Edit this send'),
          ),
        if (canManageSend)
          PopupMenuItem(
            value: 'add',
            child: _menuRow(Icons.add, 'Add item to this send'),
          ),
        if (canReturnSend && sendOut.isNotEmpty)
          PopupMenuItem(
            value: 'return',
            child: _menuRow(
              Icons.login_outlined,
              'Back to inventory',
              color: scheme.primary,
            ),
          ),
        if (isAdmin)
          PopupMenuItem(
            value: 'flag',
            child: _menuRow(
              Icons.flag_outlined,
              sendFlags.isEmpty
                  ? 'Flag this send'
                  : 'Flags (${sendFlags.length})',
              color: sendFlags.isEmpty
                  ? null
                  : colorFromHex('${sendFlags.first['color']}'),
            ),
          ),
        if (canManageSend)
          PopupMenuItem(
            value: 'delete',
            child: _menuRow(
              Icons.delete_outline,
              'Delete this send',
              color: scheme.error,
            ),
          ),
      ];
      return AppCard(
        padding: const EdgeInsets.all(4),
        child: Column(
          children: [
            // a caption per send — how many items it holds and its own
            // marks, with the send's actions in its own ⋮; no item name
            // here, the items below are the content
            if (!oneSend)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 0, 2),
                child: Row(
                  children: [
                    Icon(
                      Icons.subdirectory_arrow_right,
                      size: 15,
                      color: scheme.outline,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        [
                          '${full.length} item${full.length == 1 ? '' : 's'}',
                          ...tags,
                        ].join(' · '),
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (sendMenu.isNotEmpty)
                      PopupMenuButton<String>(
                        tooltip: 'Send actions',
                        icon: Icon(
                          Icons.more_vert,
                          size: 20,
                          color: scheme.outline,
                        ),
                        itemBuilder: (menuContext) => sendMenu,
                        onSelected: (value) async {
                          if (value == 'edit') {
                            await showEditSendSheet(context, full);
                          } else if (value == 'add') {
                            await state._addToSend(full);
                          } else if (value == 'return') {
                            // one whole send back: a single item returns
                            // straight away, a send of several opens the
                            // tick list with all of it already ticked
                            if (sendOut.length > 1) {
                              state._showReturnSheet(sendOut);
                            } else {
                              await state._returnGroup(sendOut);
                            }
                          } else if (value == 'flag') {
                            showFlagSheet(
                              context,
                              ref,
                              target: {
                                'movement_id': sendFirst['id'],
                                'group_ref': sendGroupValue(sendFirst),
                              },
                            );
                          } else if (value == 'delete') {
                            final gone = await state._deleteGroup(full);
                            if (!context.mounted) return;
                            if (gone && oneSend) Navigator.pop(context);
                          }
                        },
                      ),
                  ],
                ),
              ),
            for (final row in shownRows) itemTile(row),
          ],
        ),
      );
    }

    Widget section(String title, List<Map<String, dynamic>> sectionRows) {
      final ids = {for (final row in sectionRows) row['id'] as int};
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 8),
          // one card per send, in the order the movement holds them
          for (final send in sends)
            if (send.rows.any((row) => ids.contains(row['id'] as int)))
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: sendCard(send.key, [
                  for (final row in send.rows)
                    if (ids.contains(row['id'] as int)) row,
                ]),
              ),
          const SizedBox(height: 4),
        ],
      );
    }

    // a send with every fate in it reads as three lists, not one
    final sections = <(String, List<Map<String, dynamic>>)>[];
    if (mixed) {
      if (outRows.isNotEmpty) {
        sections.add(('Still out (${outRows.length})', outRows));
      }
      if (movedRows.isNotEmpty) {
        sections.add((
          'Moved on with a later send (${movedRows.length})',
          movedRows,
        ));
      }
      if (backRows.isNotEmpty) {
        sections.add(('Returned (${backRows.length})', backRows));
      }
    } else {
      sections.add((
        back ? 'Returned items (${rows.length})' : 'Items (${rows.length})',
        rows,
      ));
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        Row(
          children: [
            Icon(icon, size: 20, color: scheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
        ),
        if (notes.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            notes,
            style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
          ),
        ],
        if (back) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(
                Icons.check_circle_outline,
                size: 15,
                color: context.colors.success,
              ),
              const SizedBox(width: 6),
              Text(
                'Back in inventory',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: context.colors.success,
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        // one primary action, one Edit, everything else behind ⋮ —
        // the old row of seven buttons crowded the items below
        if (hasActions) ...[
          Row(
            children: [
              if (canReturnSend && outRows.isNotEmpty) ...[
                Expanded(
                  child: FilledButton.icon(
                    onPressed: outRows.length > 1
                        ? () => state._showReturnSheet(outRows)
                        : () => state._returnGroup(outRows),
                    icon: const Icon(Icons.login_outlined, size: 18),
                    label: const Text('Back to inventory'),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              if (isAdmin)
                TextButton.icon(
                  onPressed: () => showEditSendSheet(context, rows),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('Edit'),
                ),
              if (topMenu.isNotEmpty)
                PopupMenuButton<String>(
                  tooltip: 'More actions',
                  icon: const Icon(Icons.more_vert),
                  itemBuilder: (menuContext) => topMenu,
                  onSelected: (value) async {
                    if (value == 'party') {
                      await showAddPartySheet(context, ref, rows);
                    }
                  },
                ),
            ],
          ),
          // adding to the movement is its own row, out in the open —
          // items into an existing group, or a whole new group
          if (canManage) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      await state._addItemToMovement(sends);
                    },
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Add item'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      await state._addGroupToMovement(rows);
                    },
                    icon: const Icon(Icons.playlist_add, size: 18),
                    label: const Text('Add group'),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
        ],
        // each fate gets its own list: a single returned item leaves
        // this list and shows under 'Returned'
        for (final (title, sectionRows) in sections)
          section(title, sectionRows),
      ],
    );
  }
}

/// Everything about a send that can be corrected after it was recorded,
/// in one sheet: the date, the notes, and — each with a line saying
/// exactly what it means — the Paid and Sold marks. Admins only; the
/// detail sheet's Edit button opens it. Given a whole movement it edits
/// every send in it, each send keeping its own marks.
Future<void> showEditSendSheet(
  BuildContext context,
  List<Map<String, dynamic>> rows,
) {
  return showAppSheet<void>(
    context: context,
    title: groupSendRows(rows).length > 1 ? 'Edit movement' : 'Edit send',
    heightFraction: 0.8,
    builder: (sheetContext) => Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
      ),
      child: _EditSendSheet(rows: rows),
    ),
  );
}

class _EditSendSheet extends ConsumerStatefulWidget {
  const _EditSendSheet({required this.rows});

  final List<Map<String, dynamic>> rows;

  @override
  ConsumerState<_EditSendSheet> createState() => _EditSendSheetState();
}

class _EditSendSheetState extends ConsumerState<_EditSendSheet> {
  late final TextEditingController _date;
  late final TextEditingController _notes;
  late final TextEditingController _amount;
  late final TextEditingController _soldBy;
  late final TextEditingController _target;
  late String _kind;
  late bool _demo;
  late bool _paid;
  late bool _sold;
  // what the sheet opened with — a save only writes the sold fields when
  // one of them actually changed, so a plain notes edit never wipes the
  // amount or seller of another send in the movement
  late final bool _initialPaid;
  late final bool _initialSold;
  late final double? _initialAmount;
  late final String _initialSoldBy;
  late final String _initialKind;
  late final String _initialParty;
  late final bool _initialDemo;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final first = widget.rows.first;
    var date = (first['movement_date'] ?? '').toString();
    // a few legacy rows are stored as yyyy-MM-dd — show them the app way
    final iso = DateTime.tryParse(date);
    if (iso != null) date = DateField.format(iso);
    _date = TextEditingController(text: date);
    _notes = TextEditingController(text: (first['notes'] ?? '').toString());
    // where it went: the party name as the send reads it; an unnamed
    // send starts blank so a name can be typed now
    _kind = '${first['movement_type'] ?? ''}';
    _initialKind = _kind;
    _initialDemo = first['is_demo'] == true;
    _demo = _initialDemo;
    _initialParty = movementPartyMissing(first)
        ? ''
        : '${first['to_location'] ?? ''}'.trim();
    _target = TextEditingController(text: _initialParty);
    // a mixed movement opens on a sold send's figures, so the fields read
    // what the sold part of the movement carries
    final soldRow = widget.rows.firstWhere(movementSold, orElse: () => first);
    final amount = soldAmountOf(soldRow);
    _initialAmount = amount;
    _initialSoldBy = movementSoldBy(soldRow);
    _amount = TextEditingController(
      text: amount == null
          ? ''
          : amount == amount.roundToDouble()
          ? amount.toStringAsFixed(0)
          : '$amount',
    );
    _soldBy = TextEditingController(text: _initialSoldBy);
    _initialPaid = widget.rows.any(movementPaid);
    _initialSold = widget.rows.any(movementSold);
    _paid = _initialPaid;
    _sold = _initialSold;
  }

  @override
  void dispose() {
    for (final c in [_date, _notes, _amount, _soldBy, _target]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final date = _date.text.trim();
    final parts = date.split('-');
    final usable =
        parts.length == 3 &&
        int.tryParse(parts[0]) != null &&
        int.tryParse(parts[1]) != null &&
        int.tryParse(parts[2]) != null;
    if (!usable) {
      showSnack(context, 'Type the date as DD-MM-YYYY.', error: true);
      return;
    }
    final rows = widget.rows;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _saving = true);
    try {
      // where it went, when that is what changed: the kind and the party
      // are corrected send by send, and the items follow in the database
      // while this send is still the last thing that happened to them
      final partyName = _target.text.trim();
      final kindChanged = _kind != _initialKind;
      final partyChanged = partyName != _initialParty;
      final destinationChanged =
          kindChanged || partyChanged || _demo != _initialDemo;
      var newParty = false;
      if (destinationChanged) {
        int? partyId;
        final named = _kind == 'Dealer' || _kind == 'Customer';
        if (named && partyName.isNotEmpty) {
          if (!kindChanged && !partyChanged) {
            // only the demo mark moved — the party record on the send
            // stays the one it already points at
            partyId =
                widget.rows.first[_kind == 'Dealer'
                        ? 'dealer_id'
                        : 'customer_id']
                    as int?;
          } else {
            final (id, created) = await findOrCreateParty(
              _kind == 'Dealer' ? 'dealers' : 'customers',
              partyName,
            );
            partyId = id;
            newParty = created;
          }
        }
        for (final send in groupSendRows(rows)) {
          await setSendDestination(
            send.rows,
            kind: _kind,
            partyId: partyId,
            demo: _demo,
          );
        }
      }
      // date and notes are the whole movement's — every row takes them,
      // the way the new-movement form writes one date and one note
      await setMovementDate([for (final row in rows) row['id'] as int], date);
      // a movement holds several sends and every send write lands on one
      // group, so paid and sold are applied send by send
      final amount = parseSaleAmount(_amount.text);
      final soldBy = _soldBy.text.trim();
      final soldToggled = _sold != _initialSold;
      final soldDetailsChanged =
          amount != _initialAmount || soldBy != _initialSoldBy;
      for (final send in groupSendRows(rows)) {
        final sendRows = send.rows;
        await setMovementNotes(sendRows, _notes.text.trim());
        if (_paid != _initialPaid) await setSendPaid(sendRows, _paid);
        // the sold mark carries the sale amount and the seller with it.
        // An untouched switch on a mixed movement leaves the unsold sends
        // alone and a plain notes edit never rewrites what a sold send
        // already carries — only a real change reaches them
        if (soldToggled) {
          await setSendSold(
            sendRows,
            _sold,
            amount: _sold ? amount : null,
            soldBy: soldBy,
          );
        } else if (_sold && soldDetailsChanged) {
          await setSendSold(sendRows, true, amount: amount, soldBy: soldBy);
        }
      }
      ref
        ..invalidate(allMovementsProvider)
        ..invalidate(inventoryProvider)
        ..invalidate(oldStockItemsProvider);
      if (newParty) {
        ref
          ..invalidate(_kind == 'Dealer' ? dealersProvider : customersProvider)
          ..invalidate(recentPartiesProvider);
      }
      if (!mounted) return;
      Navigator.pop(context);
      messenger.showSnackBar(const SnackBar(content: Text('Send updated.')));
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      messenger.showSnackBar(SnackBar(content: Text(errorMessage(error))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final kind = '${widget.rows.first['movement_type'] ?? ''}';
    final outbound = isOutboundKind(kind);
    final soldKind = isSoldKind(kind);
    final noun = groupSendRows(widget.rows).length > 1 ? 'movement' : 'send';
    final dealerNames = ref
        .watch(dealersProvider)
        .maybeWhen(
          data: (rows) => rows.map((r) => r['name'].toString()).toList(),
          orElse: () => const <String>[],
        );
    final customerNames = ref
        .watch(customersProvider)
        .maybeWhen(
          data: (rows) => rows.map((r) => r['name'].toString()).toList(),
          orElse: () => const <String>[],
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Edit $noun',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Sent to',
                    style: TextStyle(
                      fontSize: 13,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                  SendKindGrid(
                    selected: _kind,
                    onSelected: (value) {
                      if (value == _kind) return;
                      // a dealer name is not a customer record, so the
                      // party starts blank and is picked again
                      setState(() {
                        _kind = value;
                        _target.clear();
                        _demo = false;
                      });
                    },
                  ),
                  const SizedBox(height: 8),
                  if (_kind == 'Dealer' || _kind == 'Customer') ...[
                    PickyField(
                      controller: _target,
                      label: _kind == 'Dealer' ? 'Dealer' : 'Customer',
                      hint: 'Optional',
                      options: _kind == 'Dealer' ? dealerNames : customerNames,
                      pickTitle: _kind == 'Dealer' ? 'dealers' : 'customers',
                    ),
                    SwitchListTile.adaptive(
                      value: _demo,
                      onChanged: (value) => setState(() => _demo = value),
                      dense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                      ),
                      title: const Text(
                        'Send as demo',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13.5,
                        ),
                      ),
                    ),
                  ],
                  DateField(controller: _date, label: 'Date'),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _notes,
                    maxLines: 3,
                    decoration: const InputDecoration(labelText: 'Notes'),
                  ),
                  if (outbound) ...[
                    const SizedBox(height: 12),
                    Container(
                      decoration: BoxDecoration(
                        color: _paid
                            ? context.colors.success.withValues(alpha: 0.07)
                            : context.colors.quietFill,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: _paid
                              ? context.colors.success
                              : scheme.outlineVariant,
                        ),
                      ),
                      child: SwitchListTile.adaptive(
                        value: _paid,
                        onChanged: (value) => setState(() => _paid = value),
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 2,
                        ),
                        title: const Text(
                          'Paid',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (soldKind) ...[
                    const SizedBox(height: 12),
                    Container(
                      decoration: BoxDecoration(
                        color: _sold
                            ? scheme.primary.withValues(alpha: 0.07)
                            : context.colors.quietFill,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: _sold ? scheme.primary : scheme.outlineVariant,
                        ),
                      ),
                      child: SwitchListTile.adaptive(
                        value: _sold,
                        onChanged: (value) => setState(() => _sold = value),
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 2,
                        ),
                        title: const Text(
                          'Sold',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (soldKind && _sold) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: _amount,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Sale amount (optional)',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _soldBy,
                      textCapitalization: TextCapitalization.words,
                      decoration: const InputDecoration(
                        labelText: 'Sold by (optional)',
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Save'),
          ),
        ],
      ),
    );
  }
}

/// Partial (or full) return from a send — a customer sends one or two
/// machines back while the others stay with them. Everything still out
/// is ticked by default; untick what is not coming, set the date and
/// notes, and only the ticked items go back to stock.
class _ReturnFromSendSheet extends ConsumerStatefulWidget {
  const _ReturnFromSendSheet({required this.rows});

  final List<Map<String, dynamic>> rows;

  @override
  ConsumerState<_ReturnFromSendSheet> createState() =>
      _ReturnFromSendSheetState();
}

class _ReturnFromSendSheetState extends ConsumerState<_ReturnFromSendSheet> {
  final _date = TextEditingController();
  final _notes = TextEditingController();
  final _selected = <int>{}; // movement-row ids ticked to come back
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _date.text = DateField.format(DateTime.now());
    // everything still out with this send starts ticked, so a plain
    // "everything is back" case is one tap like it always was
    final history = _historyByItem();
    for (final row in widget.rows) {
      if (sendRowState(row, history) == SendRowState.out) {
        _selected.add(row['id'] as int);
      }
    }
  }

  @override
  void dispose() {
    for (final c in [_date, _notes]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Every item's movement history, as the list reads it.
  Map<String, List<Map<String, dynamic>>> _historyByItem() =>
      movementHistoryByItem(
        ref
            .read(allMovementsProvider)
            .maybeWhen(
              data: (value) => value,
              orElse: () => const <Map<String, dynamic>>[],
            ),
      );

  Future<void> _returnSelected(Map<String, InventoryItem> itemsByKey) async {
    final destination = await showReturnDestinationSheet(context);
    if (destination == null || !mounted) return;
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    var count = 0;
    final returned = <InventoryItem>[];
    String? failure;
    try {
      for (final row in widget.rows) {
        if (!_selected.contains(row['id'] as int)) continue;
        final key = movementItemKey(row);
        if (key == null) continue;
        final item = itemsByKey['${key.key}:${key.value}'];
        if (item == null) continue;
        await returnToInventory(
          item,
          date: _date.text.trim(),
          notes: _notes.text.trim(),
          destination: destination,
        );
        returned.add(item);
        count++;
      }
    } catch (error) {
      failure = errorMessage(error);
    } finally {
      refreshAfterReturn(ref);
    }
    if (!mounted) return;
    // one probe came back to Main Inventory: ask where it sits before
    // closing the sheet
    if (failure == null &&
        destination == 'inventory' &&
        returned.length == 1 &&
        returned.single.kind == 'probe') {
      await showProbePlacementSheet(context, ref, returned.single);
      if (!mounted) return;
    }
    Navigator.pop(context);
    final where = destination == 'workshop' ? 'the workshop' : 'inventory';
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          failure ?? '$count item${count == 1 ? '' : 's'} back in $where.',
        ),
      ),
    );
  }

  /// The tick line above a send's items: one tap marks the whole send
  /// for return, another leaves all of it out.
  Widget _sendTickHeader(
    int index,
    List<Map<String, dynamic>> sendRows,
    String Function(Map<String, dynamic>) labelOf, {
    required bool onlySend,
  }) {
    final ids = [for (final row in sendRows) row['id'] as int];
    final ticked = ids.where(_selected.contains).length;
    return CheckboxListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      value: ticked == ids.length,
      onChanged: _saving
          ? null
          : (value) => setState(() {
              if (value == true) {
                _selected.addAll(ids);
              } else {
                _selected.removeAll(ids);
              }
            }),
      title: Text(
        sendRows.length == 1
            ? labelOf(sendRows.first)
            : onlySend
            ? 'This send · ${sendRows.length} items'
            : 'Send ${index + 1} · ${sendRows.length} items',
        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
      ),
      subtitle: Text(
        '$ticked of ${ids.length} ticked',
        style: TextStyle(
          fontSize: 12,
          color: Theme.of(context).colorScheme.outline,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = ref
        .watch(allItemsProvider)
        .maybeWhen(
          data: (value) => value,
          orElse: () => const <InventoryItem>[],
        );
    final itemsByKey = {for (final item in items) item.key: item};
    final labels = ref.watch(itemLabelsProvider);

    String labelOf(Map<String, dynamic> row) {
      final key = movementItemKey(row);
      if (key == null) return 'Unknown item';
      return labels['${key.key}:${key.value}'] ?? 'Unknown item';
    }

    final history = _historyByItem();
    SendRowState stateOf(Map<String, dynamic> row) =>
        sendRowState(row, history);
    final outRows = widget.rows
        .where((r) => stateOf(r) == SendRowState.out)
        .toList();
    final sendGroups = groupSendRows(outRows);
    final backRows = widget.rows
        .where((r) => stateOf(r) == SendRowState.back)
        .toList();
    final movedRows = widget.rows
        .where((r) => stateOf(r) == SendRowState.movedOn)
        .toList();

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.8,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Back to inventory',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            // a tick on the send's line takes all of it back at once;
            // single items still tick on their own underneath
            for (final (index, send) in sendGroups.indexed) ...[
              _sendTickHeader(
                index,
                send.rows,
                labelOf,
                onlySend: sendGroups.length == 1,
              ),
              for (final row in send.rows)
                CheckboxListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.only(left: 36),
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _selected.contains(row['id'] as int),
                  onChanged: _saving
                      ? null
                      : (_) => setState(() {
                          final id = row['id'] as int;
                          if (!_selected.remove(id)) _selected.add(id);
                        }),
                  title: Text(
                    labelOf(row),
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
            for (final row in backRows)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  Icons.check_circle,
                  size: 20,
                  color: context.colors.success,
                ),
                title: Text(
                  labelOf(row),
                  style: TextStyle(
                    fontSize: 14,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                subtitle: Text(
                  'Already back in inventory',
                  style: TextStyle(fontSize: 12, color: context.colors.success),
                ),
              ),
            for (final row in movedRows)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  Icons.swap_horiz,
                  size: 20,
                  color: Theme.of(context).colorScheme.outline,
                ),
                title: Text(
                  labelOf(row),
                  style: TextStyle(
                    fontSize: 14,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                subtitle: Text(
                  'Moved on with a later movement',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.outline,
                  ),
                ),
              ),
            const SizedBox(height: 8),
            DateField(controller: _date, label: 'Date they came back'),
            const SizedBox(height: 12),
            TextField(
              controller: _notes,
              autocorrect: false,
              decoration: const InputDecoration(labelText: 'Notes (optional)'),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: (_saving || _selected.isEmpty)
                  ? null
                  : () => _returnSelected(itemsByKey),
              child: _saving
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      'Return ${_selected.length} item'
                      '${_selected.length == 1 ? '' : 's'}',
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// new movement
// ---------------------------------------------------------------------------

/// One group of a new movement: a machine with its kit, or a few loose
/// items. It is recorded as its own send on the same day for the same
/// party, so it keeps its own sold, amount and paid marks.
class _GroupDraft {
  final List<InventoryItem> items = [];
  bool sold = false;
  bool paid = false;
  final amount = TextEditingController();
  final soldBy = TextEditingController();

  void dispose() {
    amount.dispose();
    soldBy.dispose();
  }
}

Future<void> showWorkshopMovement(BuildContext context, InventoryItem item) {
  return showAppSheet<void>(
    context: context,
    title: 'Move workshop item',
    heightFraction: 0.85,
    builder: (sheetContext) => Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
      ),
      child: _NewMovementForm(initialItems: [item]),
    ),
  );
}

class _NewMovementForm extends ConsumerStatefulWidget {
  const _NewMovementForm({
    this.seedKind,
    this.seedParty,
    this.seedDate,
    this.seedNotes,
    this.initialItems = const [],
  });

  /// Opened from a movement card: the send's own kind, party, date and
  /// notes come prefilled, so the group lands on that card with
  /// nothing retyped.
  final String? seedKind;
  final String? seedParty;
  final String? seedDate;
  final String? seedNotes;
  final List<InventoryItem> initialItems;

  @override
  ConsumerState<_NewMovementForm> createState() => _NewMovementFormState();
}

class _NewMovementFormState extends ConsumerState<_NewMovementForm> {
  /// What leaves, group by group. The party, date and notes are typed
  /// once; each group becomes its own send, so the card holds one
  /// movement with a group per machine, sold and paid on their own.
  final List<_GroupDraft> _groups = [_GroupDraft()];
  String _kind = 'Workshop';
  String? _workshopRoom;
  bool _demo = false;
  final _target = TextEditingController();
  final _date = TextEditingController();
  final _notes = TextEditingController();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final widget = this.widget;
    if (widget.seedKind != null) _kind = widget.seedKind!;
    if (widget.seedParty != null) _target.text = widget.seedParty!;
    if (widget.seedNotes != null) _notes.text = widget.seedNotes!;
    final date = widget.seedDate?.trim() ?? '';
    _date.text = date.isNotEmpty ? date : DateField.format(DateTime.now());
    _groups.first.items.addAll(widget.initialItems);
    if (widget.initialItems.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        try {
          final items = await ref.read(allItemsProvider.future);
          if (!mounted) return;
          final kit = <InventoryItem>[];
          for (final item in widget.initialItems) {
            final additions = item.kind == 'machine'
                ? kitFor(items, item)
                : <InventoryItem>[item];
            for (final addition in additions) {
              if (kit.every((existing) => existing.key != addition.key)) {
                kit.add(addition);
              }
            }
          }
          setState(() {
            _groups.first.items
              ..clear()
              ..addAll(kit);
          });
        } catch (_) {
          // Keep the explicitly initial item if the kit cannot be loaded.
        }
      });
    }
  }

  @override
  void dispose() {
    for (final c in [_target, _date, _notes]) {
      c.dispose();
    }
    for (final group in _groups) {
      group.dispose();
    }
    super.dispose();
  }

  int get _itemCount =>
      _groups.fold(0, (sum, group) => sum + group.items.length);

  /// Stock a picker may offer right now: current stock, Workshop, Missing
  /// and Basement, minus sold/archived. Read fresh when the form opened
  /// before the shared lists had resolved, so the first tap never claims
  /// every item is already in the movement.
  Future<List<InventoryItem>> _sendableItemsNow() async {
    final all = await ref.read(allItemsProvider.future);
    final missing = await ref.read(missingItemKeysProvider.future);
    List<Map<String, dynamic>> basement = const [];
    try {
      basement = await ref.read(basementItemsProvider.future);
    } catch (_) {
      // a failed basement read never blocks normal stock
    }
    return sendableItems(
      [
        for (final item in all)
          if (item.status != 'Sold' && item.status != 'Archived') item,
      ],
      basement,
      missing,
    );
  }

  /// Picking a machine also brings its probes and printer along, into
  /// the group it was picked for.
  Future<void> _pickGroupItems(
    _GroupDraft group,
    List<InventoryItem> items,
  ) async {
    var source = items;
    if (source.isEmpty) {
      try {
        source = await _sendableItemsNow();
      } catch (error) {
        if (!mounted) return;
        showSnack(context, errorMessage(error), error: true);
        return;
      }
      if (!mounted) return;
    }
    final chosen = {
      for (final other in _groups)
        for (final item in other.items) item.key,
    };
    final offered = [
      for (final item in source)
        if (!chosen.contains(item.key)) item,
    ];
    final canCreate = ref.read(isAdminProvider);
    if (offered.isEmpty && !canCreate) {
      showSnack(context, 'Every item is already in this movement.');
      return;
    }
    final picked = await showPickItem(
      context,
      items: offered,
      selectedKey: group.items.isEmpty ? null : group.items.first.key,
      allowCreate: canCreate,
      searchAllStock: true,
      excludeKeys: chosen,
    );
    if (picked == null) return;
    var additions = picked.kind == 'machine'
        ? kitFor(source, picked)
        : [picked];
    // Picked from the server fallback rather than the loaded list: read
    // its probes and printer straight from the database too.
    if (picked.kind == 'machine' &&
        !source.any((item) => item.key == picked.key)) {
      try {
        additions = [picked, ...await attachedItemsForMachine(picked.id)];
      } catch (_) {
        // a failed kit read still lets the machine itself be sent
      }
    }
    if (!mounted) return;
    setState(() {
      for (final item in additions) {
        if (chosen.add(item.key)) group.items.add(item);
      }
    });
  }

  void _removeGroup(int index) {
    final group = _groups[index];
    setState(() => _groups.removeAt(index));
    // its fields are still mounted for the rest of this frame
    WidgetsBinding.instance.addPostFrameCallback((_) => group.dispose());
  }

  /// One group's card in the new-movement form: its items, and the sold
  /// and paid marks this send keeps on its own.
  Widget _groupCard(
    BuildContext context,
    int index,
    List<InventoryItem> items,
    bool isAdmin, {
    required bool soldKind,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final group = _groups[index];
    final multi = _groups.length > 1;
    return AppCard(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 4, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    multi ? 'Group ${index + 1}' : 'Items',
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                    ),
                  ),
                ),
                if (multi)
                  IconButton(
                    tooltip: 'Remove this group',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => _removeGroup(index),
                  ),
              ],
            ),
          ),
          if (group.items.isEmpty)
            ListTile(
              dense: true,
              leading: const Icon(Icons.search),
              title: Text(
                'Choose an item',
                style: TextStyle(color: scheme.outline),
              ),
              onTap: () => _pickGroupItems(group, items),
            )
          else ...[
            for (final item in group.items)
              ListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                title: Text(
                  '${item.code}  ${item.title}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                  ),
                ),
                subtitle: Text('${item.kindLabel} · ${item.status}'),
                trailing: IconButton(
                  tooltip: 'Remove',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => setState(() => group.items.remove(item)),
                ),
              ),
            ListTile(
              dense: true,
              visualDensity: VisualDensity.compact,
              leading: const Icon(Icons.add, size: 20),
              title: Text(
                multi ? 'Add another item to this group' : 'Add another item',
                style: const TextStyle(fontSize: 14),
              ),
              onTap: () => _pickGroupItems(group, items),
            ),
          ],
          if (soldKind && isAdmin) ...[
            const SizedBox(height: 6),
            SwitchListTile.adaptive(
              value: group.sold,
              onChanged: (value) => setState(() => group.sold = value),
              dense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 0,
              ),
              title: const Text(
                'Sold',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
              ),
            ),
            if (group.sold)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                child: Column(
                  children: [
                    TextField(
                      controller: group.amount,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: 'Sale amount (optional)',
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: group.soldBy,
                      textCapitalization: TextCapitalization.words,
                      decoration: const InputDecoration(
                        labelText: 'Sold by (optional)',
                        isDense: true,
                      ),
                    ),
                  ],
                ),
              ),
          ],
          if (isOutboundKind(_kind))
            SwitchListTile.adaptive(
              value: group.paid,
              onChanged: (value) => setState(() => group.paid = value),
              dense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 0,
              ),
              title: const Text(
                'Paid',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _save() async {
    // empty group cards are left behind — a movement only records what
    // it actually carries
    final groups = [
      for (final group in _groups)
        if (group.items.isNotEmpty) group,
    ];
    if (groups.isEmpty) {
      showSnack(context, 'Choose at least one item to send.', error: true);
      return;
    }
    final isAdmin = ref.read(isAdminProvider);
    final soldKind = isSoldKind(_kind);
    setState(() => _saving = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      // the name is optional: an unnamed send lands on 'Dealer' /
      // 'Customer' and the name can be added later. A name typed here
      // that is not in the records yet is added to them on save —
      // any member may add a customer/dealer (see 0011 migration).
      final target = _target.text.trim();
      final destination = <String, dynamic>{};
      var newParty = false;
      if (_kind == 'Dealer' && target.isNotEmpty) {
        final (id, created) = await findOrCreateParty('dealers', target);
        destination['p_dealer_id'] = id;
        newParty = created;
      } else if (_kind == 'Customer' && target.isNotEmpty) {
        final (id, created) = await findOrCreateParty('customers', target);
        destination['p_customer_id'] = id;
        newParty = created;
      }

      // every group is one send: its own group_ref, so its items travel
      // together and keep their own sold, amount and paid marks
      var soldGroups = 0;
      var paidGroups = 0;
      for (final group in groups) {
        final groupRef = _freshGroupRef();
        for (final item in group.items) {
          // Workshop / Missing / Basement stock records the page it
          // leaves from, not a stale location string.
          final origin = sendOriginFor(ref, item);
          await createMovement({
            'p_item_type': item.kind,
            'p_item_id': item.id,
            'p_kind': _kind,
            ...destination,
            if (_date.text.trim().isNotEmpty) 'p_date': _date.text.trim(),
            if (_notes.text.trim().isNotEmpty) 'p_notes': _notes.text.trim(),
            'p_demo': _demo,
            'p_paid': group.paid,
            'p_group_ref': groupRef,
            if (origin != null) 'p_from_location': origin,
          });
          if (_kind == 'Workshop' && _workshopRoom != null) {
            await setWorkshopRoom(
              kind: item.kind,
              id: item.id,
              room: _workshopRoom!,
            );
          }
          // an item that moved is no longer Missing
          await syncMissingFlag(item.kind, item.id, _kind);
        }
        if (group.paid) paidGroups++;
        // the sold mark is an admin-only write, so it is applied after
        // the send exists. Other members record the send and an admin
        // marks it sold later, the way Sales works everywhere else
        if (soldKind && group.sold && isAdmin) {
          await setSendSold(
            [
              {'group_ref': groupRef, 'movement_type': _kind, 'is_demo': _demo},
            ],
            true,
            amount: parseSaleAmount(group.amount.text),
            soldBy: group.soldBy.text.trim(),
          );
          soldGroups++;
        }
      }

      ref
        ..invalidate(allMovementsProvider)
        ..invalidate(inventoryProvider)
        ..invalidate(oldStockItemsProvider)
        ..invalidate(flagsProvider);
      if (newParty) {
        ref
          ..invalidate(_kind == 'Dealer' ? dealersProvider : customersProvider)
          ..invalidate(recentPartiesProvider);
      }
      if (!mounted) return;
      Navigator.pop(context);
      final where = _kind == 'Workshop'
          ? 'the workshop'
          : _kind == 'Branch'
          ? 'the Lahore branch'
          : target.isEmpty
          ? (_kind == 'Dealer' ? 'a dealer' : 'a customer')
          : target;
      final added = newParty ? ' — $target added to the records' : '';
      final pending = target.isEmpty && _kind != 'Workshop' && _kind != 'Branch'
          ? ' — add the name later'
          : '';
      final groupText = groups.length == 1 ? '' : ' in ${groups.length} groups';
      final paidText = paidGroups == 0
          ? ''
          : paidGroups == groups.length
          ? ' — paid'
          : ' — $paidGroups of ${groups.length} paid';
      final soldText = soldGroups == 0
          ? ''
          : soldGroups == groups.length
          ? ' — sold'
          : ' — $soldGroups of ${groups.length} sold';
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '$_itemCount item(s)$groupText sent to $where$added$pending'
            '${_demo ? ' (demo)' : ''}$paidText$soldText.',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      showSnack(context, errorMessage(error), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isAdmin = ref.watch(isAdminProvider);
    final soldKind = isSoldKind(_kind);
    // Every item that can leave the shop — current stock, Workshop,
    // Missing and Basement included. Sold and archived rows stay out.
    final missingKeys = ref
        .watch(missingItemKeysProvider)
        .maybeWhen(data: (keys) => keys, orElse: () => const <String>{});
    final basementRows = ref
        .watch(basementItemsProvider)
        .maybeWhen(
          data: (rows) => rows,
          orElse: () => const <Map<String, dynamic>>[],
        );
    final items = sendableItems(
      ref
          .watch(allItemsProvider)
          .maybeWhen(
            data: (rows) => rows
                .where((i) => i.status != 'Sold' && i.status != 'Archived')
                .toList(),
            orElse: () => const <InventoryItem>[],
          ),
      basementRows,
      missingKeys,
    );
    final dealerNames = ref
        .watch(dealersProvider)
        .maybeWhen(
          data: (rows) => rows.map((r) => r['name'].toString()).toList(),
          orElse: () => const <String>[],
        );
    final customerNames = ref
        .watch(customersProvider)
        .maybeWhen(
          data: (rows) => rows.map((r) => r['name'].toString()).toList(),
          orElse: () => const <String>[],
        );

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.seedKind == null ? 'New movement' : 'Add a group',
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'What is going out *',
                    style: TextStyle(
                      fontSize: 13,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                  for (var i = 0; i < _groups.length; i++) ...[
                    if (i > 0) const SizedBox(height: 8),
                    _groupCard(context, i, items, isAdmin, soldKind: soldKind),
                  ],
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () => setState(() => _groups.add(_GroupDraft())),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Add another group'),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Sent to *',
                    style: TextStyle(
                      fontSize: 13,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                  SendKindGrid(
                    selected: _kind,
                    onSelected: (value) => setState(() {
                      _kind = value;
                      _target.clear();
                      _demo = false;
                      _workshopRoom = null;
                    }),
                  ),
                  if (_kind == 'Workshop') ...[
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String>(
                      initialValue: _workshopRoom,
                      decoration: const InputDecoration(
                        labelText: 'Workshop room (optional)',
                      ),
                      items: [
                        for (final room in kWorkshopRooms)
                          DropdownMenuItem(value: room, child: Text(room)),
                      ],
                      onChanged: (value) =>
                          setState(() => _workshopRoom = value),
                    ),
                  ],
                  if (_kind == 'Dealer' || _kind == 'Customer') ...[
                    const SizedBox(height: 8),
                    Container(
                      decoration: BoxDecoration(
                        color: _demo
                            ? Theme.of(
                                context,
                              ).colorScheme.primary.withValues(alpha: 0.07)
                            : context.colors.quietFill,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: _demo
                              ? Theme.of(context).colorScheme.primary
                              : Theme.of(context).colorScheme.outlineVariant,
                        ),
                      ),
                      child: SwitchListTile.adaptive(
                        value: _demo,
                        onChanged: (value) => setState(() => _demo = value),
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 2,
                        ),
                        title: const Text(
                          'Send as demo',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  if (_kind == 'Dealer')
                    PickyField(
                      controller: _target,
                      label: 'Dealer',
                      hint: 'Optional',
                      options: dealerNames,
                      pickTitle: 'dealers',
                    )
                  else if (_kind == 'Customer')
                    PickyField(
                      controller: _target,
                      label: 'Customer',
                      hint: 'Optional',
                      options: customerNames,
                      pickTitle: 'customers',
                    ),
                  const SizedBox(height: 12),
                  DateField(controller: _date, label: 'Date'),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _notes,
                    maxLines: 3,
                    decoration: const InputDecoration(labelText: 'Notes'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Record movement'),
          ),
        ],
      ),
    );
  }
}

/// Fills in the dealer/customer name of sends that were recorded without
/// one (0010_optional_movement_party.sql). One tap names a whole send —
/// every row that shares its group. Used by the movement cards and by
/// the dashboard's "add now" alert.
Future<void> showAddPartySheet(
  BuildContext context,
  WidgetRef ref,
  List<Map<String, dynamic>> rows,
) async {
  final myId = ref.read(authControllerProvider).currentUser?.id;
  final isAdmin = ref.read(isAdminProvider);
  final labels = ref.read(itemLabelsProvider);
  final pending = rows
      .where(
        (row) =>
            movementPartyMissing(row) && (isAdmin || row['actor_id'] == myId),
      )
      .toList();
  if (pending.isEmpty) return;

  // one entry per send: rows sharing a group are named in a single tap
  final groups = <String, List<Map<String, dynamic>>>{};
  for (final row in pending) {
    final group = (row['group_ref'] ?? '').toString();
    groups
        .putIfAbsent(group.isEmpty ? row['id'].toString() : group, () => [])
        .add(row);
  }

  await showAppSheet<void>(
    context: context,
    title: 'Add the name',
    heightFraction: 0.6,
    builder: (sheetContext) => StatefulBuilder(
      builder: (sheetContext, setSheetState) {
        return Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
          ),
          child: SizedBox(
            height: MediaQuery.of(sheetContext).size.height * 0.6,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Add the missing name',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(sheetContext),
                        child: const Text('Close'),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    children: [
                      for (final entry in groups.entries)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: AppCard(
                            padding: const EdgeInsets.all(4),
                            child: ListTile(
                              dense: true,
                              leading: CircleAvatar(
                                radius: 18,
                                backgroundColor:
                                    context.colors.warningContainer,
                                child: Icon(
                                  Icons.person_add_alt_outlined,
                                  size: 20,
                                  color: kAmber,
                                ),
                              ),
                              title: Text(
                                _sendTitle(entry.value, labels),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                ),
                              ),
                              subtitle: Text(
                                [
                                  '${entry.value.length} item(s)',
                                  entry.value.first['movement_date'] ?? '',
                                  entry.value.first['movement_type'] ?? '',
                                ].join(' · '),
                              ),
                              trailing: Icon(
                                Icons.chevron_right,
                                size: 20,
                                color: Theme.of(context).colorScheme.outline,
                              ),
                              onTap: () async {
                                final groupRows = entry.value;
                                final isDealer =
                                    groupRows.first['movement_type'] ==
                                    'Dealer';
                                final table = isDealer
                                    ? 'dealers'
                                    : 'customers';
                                final options = await db
                                    .from(table)
                                    .select('id, name')
                                    .order('name');
                                if (!sheetContext.mounted) return;
                                const addNew = 'Add a new name…';
                                final picked = await showPickFromList(
                                  context: sheetContext,
                                  title: isDealer
                                      ? 'Choose dealer'
                                      : 'Choose customer',
                                  options: [
                                    addNew,
                                    for (final r in options)
                                      r['name'].toString(),
                                  ],
                                );
                                if (picked == null || !sheetContext.mounted) {
                                  return;
                                }
                                int id;
                                if (picked == addNew) {
                                  // the name is not in the records yet —
                                  // add it here (any member may)
                                  final typed = await _askForNewName(
                                    sheetContext,
                                    isDealer ? 'dealer' : 'customer',
                                  );
                                  if (typed == null || !sheetContext.mounted) {
                                    return;
                                  }
                                  try {
                                    final found = await db
                                        .from(table)
                                        .select('id')
                                        .eq('name', typed)
                                        .order('id')
                                        .limit(1);
                                    if (found.isNotEmpty) {
                                      id = found.first['id'] as int;
                                    } else {
                                      final inserted = await db
                                          .from(table)
                                          .insert({'name': typed})
                                          .select('id')
                                          .single();
                                      id = inserted['id'] as int;
                                      ref
                                        ..invalidate(
                                          isDealer
                                              ? dealersProvider
                                              : customersProvider,
                                        )
                                        ..invalidate(recentPartiesProvider);
                                    }
                                  } catch (error) {
                                    if (sheetContext.mounted) {
                                      showSnack(
                                        sheetContext,
                                        errorMessage(error),
                                        error: true,
                                      );
                                    }
                                    return;
                                  }
                                } else {
                                  id =
                                      options.firstWhere(
                                            (r) => r['name'] == picked,
                                          )['id']
                                          as int;
                                }
                                String? failure;
                                for (final row in groupRows) {
                                  try {
                                    await setMovementParty(
                                      row['id'] as int,
                                      dealerId: isDealer ? id : null,
                                      customerId: isDealer ? null : id,
                                    );
                                  } catch (error) {
                                    failure ??= errorMessage(error);
                                  }
                                }
                                ref
                                  ..invalidate(allMovementsProvider)
                                  ..invalidate(inventoryProvider)
                                  ..invalidate(oldStockItemsProvider);
                                if (!sheetContext.mounted) return;
                                if (failure != null) {
                                  showSnack(sheetContext, failure, error: true);
                                }
                                setSheetState(() {
                                  for (final row in groupRows) {
                                    pending.remove(row);
                                  }
                                  groups.remove(entry.key);
                                });
                                if (pending.isEmpty) {
                                  Navigator.pop(sheetContext);
                                }
                              },
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// Small dialog for naming a send when the name is not in the records yet.
Future<String?> _askForNewName(BuildContext context, String kind) async {
  final controller = TextEditingController();
  final name = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('New $kind name'),
      content: TextField(
        controller: controller,
        autofocus: true,
        textCapitalization: TextCapitalization.words,
        decoration: const InputDecoration(hintText: 'Type the name'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
          child: const Text('Add'),
        ),
      ],
    ),
  );
  controller.dispose();
  return (name == null || name.isEmpty) ? null : name;
}

/// `<main item> → <destination>` for one send entry.
String _sendTitle(List<Map<String, dynamic>> rows, Map<String, String> labels) {
  for (final row in rows) {
    final key = movementItemKey(row);
    final label = key == null ? null : labels['${key.key}:${key.value}'];
    if (label != null) {
      return '$label → ${row['to_location'] ?? ''}';
    }
  }
  return 'Sent to ${rows.first['to_location'] ?? ''}';
}

// ---------------------------------------------------------------------------
// filters sheet
// ---------------------------------------------------------------------------

/// What the Filters sheet hands back � display form, '' / 'All' meaning
/// "off".
typedef _MovementFilterValues = ({
  String show,
  String party,
  String actor,
  String kind,
  String dateFrom,
  String dateTo,
  String demo,
});

/// Every movement filter in one sheet: which sends to show, who they
/// went to, who sent them, the item kind, the date range and whether
/// demo rows are wanted.
class _MovementFilterSheet extends StatefulWidget {
  const _MovementFilterSheet({
    required this.show,
    required this.showCounts,
    required this.showParty,
    required this.partyLabel,
    required this.party,
    required this.partyOptions,
    required this.actor,
    required this.actorOptions,
    required this.kind,
    required this.kindOptions,
    required this.dateFrom,
    required this.dateTo,
    required this.demo,
  });

  /// Only customer and dealer sends have a "sent to" name to pick.
  final String show;
  final Map<String, int> showCounts;
  final bool showParty;
  final String partyLabel;
  final String party;
  final List<String> partyOptions;
  final String actor;
  final List<String> actorOptions;
  final String kind;
  final List<String> kindOptions;
  final String dateFrom;
  final String dateTo;
  final String demo;

  @override
  State<_MovementFilterSheet> createState() => _MovementFilterSheetState();
}

class _MovementFilterSheetState extends State<_MovementFilterSheet> {
  late final TextEditingController _from;
  late final TextEditingController _to;
  late String _show;
  late String _party;
  late String _actor;
  late String _kind;
  late String _demo;

  static const _demoOptions = ['All', 'Exclude demo', 'Demo only'];

  @override
  void initState() {
    super.initState();
    _from = TextEditingController(text: widget.dateFrom);
    _to = TextEditingController(text: widget.dateTo);
    _show = widget.show;
    _party = widget.party;
    _actor = widget.actor;
    _kind = widget.kind;
    _demo = widget.demo;
  }

  @override
  void dispose() {
    _from.dispose();
    _to.dispose();
    super.dispose();
  }

  void _apply() {
    Navigator.pop(context, (
      show: _show,
      party: widget.showParty ? _party : widget.party,
      actor: _actor,
      kind: _kind,
      dateFrom: _from.text.trim(),
      dateTo: _to.text.trim(),
      demo: _demo,
    ));
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 13,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // the sheet does not lift for the keyboard — pad it so the Apply row
    // stays above it while a field is being typed in
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 12, 16, 24 + keyboard),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Filters',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
            ],
          ),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // on phone the send-kind chips live here instead of a
                  // row above the list
                  if (isPhoneLayout(context)) ...[
                    _label('Show'),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final option in _filters)
                          ChoiceChip(
                            label: Text(
                              '$option (${widget.showCounts[option] ?? 0})',
                            ),
                            selected: _show == option,
                            onSelected: (_) => setState(() {
                              _show = option;
                              _party = 'All';
                            }),
                            selectedColor: scheme.primary,
                            labelStyle: TextStyle(
                              color: _show == option
                                  ? Colors.white
                                  : scheme.onSurfaceVariant,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                            backgroundColor: context.colors.isDark
                                ? context.colors.quietFill
                                : scheme.surface,
                            side: BorderSide(color: scheme.outlineVariant),
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (widget.showParty) ...[
                    _label('Sent to'),
                    DropdownButtonFormField<String>(
                      key: ValueKey('filter-party-$_party'),
                      initialValue: _party,
                      items: [
                        DropdownMenuItem(
                          value: 'All',
                          child: Text(widget.partyLabel),
                        ),
                        for (final name in widget.partyOptions)
                          DropdownMenuItem(value: name, child: Text(name)),
                      ],
                      onChanged: (v) => setState(() => _party = v ?? 'All'),
                    ),
                    const SizedBox(height: 16),
                  ],
                  _label('Sent by'),
                  DropdownButtonFormField<String>(
                    key: ValueKey('filter-actor-$_actor'),
                    initialValue: _actor,
                    items: [
                      const DropdownMenuItem(
                        value: 'All',
                        child: Text('Anyone'),
                      ),
                      for (final name in widget.actorOptions)
                        DropdownMenuItem(value: name, child: Text(name)),
                    ],
                    onChanged: (v) => setState(() => _actor = v ?? 'All'),
                  ),
                  const SizedBox(height: 16),
                  _label('Item'),
                  DropdownButtonFormField<String>(
                    key: ValueKey('filter-kind-$_kind'),
                    initialValue: _kind,
                    items: [
                      const DropdownMenuItem(
                        value: 'All',
                        child: Text('Any item'),
                      ),
                      for (final kind in widget.kindOptions)
                        DropdownMenuItem(value: kind, child: Text('${kind}s')),
                    ],
                    onChanged: (v) => setState(() => _kind = v ?? 'All'),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: DateField(controller: _from, label: 'Date from'),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: DateField(controller: _to, label: 'Date to'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _label('Demo'),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final option in _demoOptions)
                        ChoiceChip(
                          label: Text(option),
                          selected: _demo == option,
                          onSelected: (_) => setState(() => _demo = option),
                          selectedColor: scheme.primary,
                          labelStyle: TextStyle(
                            color: _demo == option
                                ? Colors.white
                                : scheme.onSurfaceVariant,
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                          ),
                          backgroundColor: context.colors.isDark
                              ? context.colors.quietFill
                              : scheme.surface,
                          side: BorderSide(color: scheme.outlineVariant),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              TextButton(
                onPressed: () => Navigator.pop(context, (
                  show: 'All',
                  party: 'All',
                  actor: 'All',
                  kind: 'All',
                  dateFrom: '',
                  dateTo: '',
                  demo: 'All',
                )),
                child: const Text('Clear all'),
              ),
              const Spacer(),
              FilledButton(onPressed: _apply, child: const Text('Apply')),
            ],
          ),
        ],
      ),
    );
  }
}
