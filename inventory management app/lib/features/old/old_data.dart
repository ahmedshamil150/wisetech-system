import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/data.dart'
    show allMovementsProvider, fetchAllPages, flagsProvider, kOldBatchId;

export '../data/data.dart' show kOldBatchId;

SupabaseClient get _db => Supabase.instance.client;

/// Rows for one page plus the total matching count, so the list can show
/// "50 of 2449" and page through thousands of imported rows.
typedef OldPage = ({List<Map<String, dynamic>> rows, int total});

/// One page of the 50 rows shown at a time in every old-data table.
typedef OldArgs = ({
  int page,
  String search,
  String status,
  Set<String> flagFilters,
});

/// Runs [build] as a paged select: applies the filters, orders newest
/// first, takes one page of 50, and fetches the total count in parallel.
Future<OldPage> _paged(
  PostgrestFilterBuilder<PostgrestList> Function() build, {
  required int page,
  required Future<int> Function() countSource,
  String orderBy = 'id',
}) async {
  final results = await Future.wait<dynamic>([
    build().order(orderBy, ascending: false).range(page * 50, page * 50 + 49),
    countSource(),
  ]);
  final rows = (results[0] as PostgrestList).cast<Map<String, dynamic>>();
  final total = results[1] as int;
  return (rows: rows, total: total);
}

// ---------------------------------------------------------------------------
// Old stock: BATCH-OLD machines, probes and printers. Parts are shared
// between the two sides and are listed in both.
// ---------------------------------------------------------------------------

final oldMachinesProvider = FutureProvider.family<OldPage, OldArgs>((
  ref,
  args,
) async {
  final missingIds = await _oldMachineFlagIds(ref, {'note:Missing'});
  final flaggedIds = args.flagFilters.isEmpty
      ? null
      : await _oldMachineFlagIds(ref, args.flagFilters);
  return _paged(
    () {
      PostgrestFilterBuilder<PostgrestList> query = _db
          .from('machines')
          .select(
            'id, machine_id, model, serial_number, status, current_location, notes, '
            'acquisition_date, purchase_price, vendor_id, condition',
          )
          .eq('batch_id', kOldBatchId);
      if (args.status == 'SoldAndBranch') {
        query = query.inFilter('status', const ['Sold', 'With Branch']);
      } else if (args.status != 'All') {
        query = query.eq('status', args.status);
      } else if (missingIds.isEmpty) {
        query = query.eq('status', 'Sold');
      } else {
        query = query.or('status.eq.Sold,id.in.(${missingIds.join(',')})');
      }
      if (flaggedIds != null) {
        query = query.inFilter('id', flaggedIds);
      }
      if (args.search.isNotEmpty) {
        final t = args.search;
        query = query.or(
          'machine_id.ilike.%$t%,model.ilike.%$t%,serial_number.ilike.%$t%',
        );
      }
      return query;
    },
    page: args.page,
    countSource: () async {
      PostgrestFilterBuilder<PostgrestList> query = _db
          .from('machines')
          .select('id')
          .eq('batch_id', kOldBatchId);
      if (args.status == 'SoldAndBranch') {
        query = query.inFilter('status', const ['Sold', 'With Branch']);
      } else if (args.status != 'All') {
        query = query.eq('status', args.status);
      } else if (missingIds.isEmpty) {
        query = query.eq('status', 'Sold');
      } else {
        query = query.or('status.eq.Sold,id.in.(${missingIds.join(',')})');
      }
      if (flaggedIds != null) {
        query = query.inFilter('id', flaggedIds);
      }
      final res = await query.count(CountOption.exact);
      return res.count;
    },
  );
});

Future<List<int>> _oldMachineFlagIds(Ref ref, Set<String> filters) async {
  final flags = await ref.watch(flagsProvider.future);
  final byItem = <int, Set<String>>{};
  for (final flag in flags) {
    if (flag['item_kind'] != 'machine' || flag['item_id'] is! int) {
      continue;
    }
    final itemId = flag['item_id'] as int;
    final note = '${flag['note'] ?? ''}'.trim();
    final color = '${flag['color'] ?? ''}';
    final itemFilters = byItem[itemId] ??= <String>{};
    itemFilters.add('any');
    if (note.isNotEmpty) {
      itemFilters.add('note:$note');
    } else {
      itemFilters.add('color:$color');
    }
  }
  return [
    for (final entry in byItem.entries)
      if (filters.every(entry.value.contains)) entry.key,
  ];
}

final oldProbesProvider = FutureProvider.family<OldPage, OldArgs>((ref, args) {
  return _paged(
    () {
      PostgrestFilterBuilder<PostgrestList> query = _db
          .from('probes')
          .select(
            'id, internal_id, model, serial_number, status, current_location, notes, '
            'acquisition_date, purchase_price, vendor_id, condition',
          )
          .eq('batch_id', kOldBatchId)
          // a probe sitting in a box belongs to the box sheet, not the
          // stock list — unboxing puts it back here
          .isFilter('box_id', null);
      if (args.status == 'SoldAndBranch') {
        query = query.inFilter('status', const ['Sold', 'With Branch']);
      } else if (args.status != 'All') {
        query = query.eq('status', args.status);
      }
      if (args.search.isNotEmpty) {
        final t = args.search;
        query = query.or(
          'internal_id.ilike.%$t%,model.ilike.%$t%,serial_number.ilike.%$t%',
        );
      }
      return query;
    },
    page: args.page,
    countSource: () async {
      final res = await _db
          .from('probes')
          .select('id')
          .eq('batch_id', kOldBatchId)
          .isFilter('box_id', null)
          .count(CountOption.exact);
      return res.count;
    },
  );
});

final oldPrintersProvider = FutureProvider.family<OldPage, OldArgs>((
  ref,
  args,
) {
  return _paged(
    () {
      PostgrestFilterBuilder<PostgrestList> query = _db
          .from('printers')
          .select(
            'id, internal_id, name_model, serial_number, status, current_location, notes, '
            'acquisition_date, purchase_price, vendor_id, condition',
          )
          .eq('batch_id', kOldBatchId);
      if (args.status == 'SoldAndBranch') {
        query = query.inFilter('status', const ['Sold', 'With Branch']);
      } else if (args.status != 'All') {
        query = query.eq('status', args.status);
      }
      if (args.search.isNotEmpty) {
        final t = args.search;
        query = query.or(
          'internal_id.ilike.%$t%,name_model.ilike.%$t%,serial_number.ilike.%$t%',
        );
      }
      return query;
    },
    page: args.page,
    countSource: () async {
      final res = await _db
          .from('printers')
          .select('id')
          .eq('batch_id', kOldBatchId)
          .count(CountOption.exact);
      return res.count;
    },
  );
});

/// Workshop items: every machine the app holds in the workshop (status
/// With Workshop) plus every send the app has recorded to the workshop,
/// in both imported and current data. The PDF room flags only say which
/// room a machine sits in — nothing is filtered out by them any more,
/// so a machine the user recorded in the workshop always shows here.
/// Probes and printers ride along: a kit member whose machine is on this
/// page shows with it even when it never got its own workshop send.
final workshopItemsProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final movements = await ref.watch(allMovementsProvider.future);
  final movedWorkshopKeys = <String>{};
  for (final movement in movements) {
    if (movement['movement_type'] != 'Workshop') continue;
    for (final kind in const ['machine', 'probe', 'printer', 'part']) {
      final id = movement['${kind}_id'];
      if (id is int) movedWorkshopKeys.add('$kind:$id');
    }
  }
  const kitCols =
      'id, internal_id, serial_number, status, current_location, '
      'notes, acquisition_date, purchase_price, vendor_id, condition, '
      'assigned_machine_id';
  // The four tables are independent — load them together so the page
  // costs one round trip instead of four in a row.
  final pages = await Future.wait([
    fetchAllPages(
      () => _db
          .from('machines')
          .select(
            'id, machine_id, model, serial_number, status, current_location, '
            'notes, acquisition_date, purchase_price, vendor_id, condition',
          )
          .eq('status', 'With Workshop')
          .order('id', ascending: false),
    ),
    fetchAllPages(
      () => _db
          .from('probes')
          .select('$kitCols, model')
          .inFilter('status', const ['With Workshop', 'With Machine'])
          .order('id', ascending: false),
    ),
    fetchAllPages(
      () => _db
          .from('printers')
          .select('$kitCols, name_model')
          .inFilter('status', const ['With Workshop', 'With Machine'])
          .order('id', ascending: false),
    ),
    fetchAllPages(
      () => _db
          .from('parts')
          .select('$kitCols, name_model')
          .inFilter('status', const ['With Workshop', 'With Machine'])
          .order('id', ascending: false),
    ),
  ]);
  final rows = pages[0];
  final probeRows = pages[1];
  final printerRows = pages[2];
  final partRows = pages[3];
  final workshopMachines = <Map<String, dynamic>>[
    for (final row in rows) {...row, 'kind': 'machine'},
  ];
  final workshopMachineIds = {
    for (final machine in workshopMachines) machine['id'] as int,
  };

  /// A kit member belongs on the page when it was sent to the workshop
  /// itself, carries the With Workshop status, or is linked to a machine
  /// that is already up here.
  bool ridesAlong(Map<String, dynamic> row, String kind) =>
      movedWorkshopKeys.contains('$kind:${row['id']}') ||
      row['status'] == 'With Workshop' ||
      workshopMachineIds.contains(row['assigned_machine_id']);

  return [
    ...workshopMachines,
    for (final row in probeRows)
      if (ridesAlong(row, 'probe')) {...row, 'kind': 'probe'},
    for (final row in printerRows)
      if (ridesAlong(row, 'printer')) {...row, 'kind': 'printer'},
    for (final row in partRows)
      if (ridesAlong(row, 'part')) {...row, 'kind': 'part'},
  ];
});

/// Locations that mean our own Lahore branch. A person or dealer whose
/// name merely mentions Lahore ("jahangir sb lahore",
/// "MUBASHER DEALER LAHORE") is not the branch and stays where it is.
bool _isBranchLocation(Object? raw) {
  final text = '${raw ?? ''}'.trim().toUpperCase();
  return text == 'LAHORE' ||
      text == 'LAHORE BRANCH' ||
      text == 'LAHORE OFFICE(WTS)BRANCH';
}

/// Stock recorded as sitting at the Lahore branch. Sold and retired rows
/// never count, so an old sold machine cannot come back as branch stock.
bool _atBranchByLocation(Map<String, dynamic> row) {
  final status = '${row['status'] ?? ''}';
  return status != 'Sold' &&
      status != 'Archived' &&
      _isBranchLocation(row['current_location']);
}

/// Everything that sits at the Lahore branch, shaped like the Workshop
/// list — each row carries its `kind`, and the kit keeps
/// `assigned_machine_id` so the Branch page can tuck a machine's probes,
/// printer and parts right under it.
///
/// Two groups share the page: the machines sent there through the app
/// (status With Branch, newest first), then whatever is recorded at a
/// Lahore location. Rows in the second group carry `viaLocation: true`
/// so the screen can list them last.
final branchItemsProvider = FutureProvider<List<Map<String, dynamic>>>((
  ref,
) async {
  final movements = await ref.watch(allMovementsProvider.future);
  final movedBranchKeys = <String>{};
  for (final movement in movements) {
    if ('${movement['movement_type'] ?? ''}' != 'Branch') continue;
    for (final kind in const ['machine', 'probe', 'printer', 'part']) {
      final id = movement['${kind}_id'];
      if (id is int) movedBranchKeys.add('$kind:$id');
    }
  }

  const machineCols =
      'id, machine_id, model, serial_number, status, current_location, '
      'notes, acquisition_date, purchase_price, vendor_id, condition';
  // The two machine lists are independent, and the three kit tables are
  // independent too: fetch each group together instead of one after the
  // other, which used to cost a dozen sequential round trips.
  final machinePages = await Future.wait([
    fetchAllPages(
      () => _db
          .from('machines')
          .select(machineCols)
          .eq('status', 'With Branch')
          .order('id', ascending: false),
    ),
    fetchAllPages(
      () => _db
          .from('machines')
          .select(machineCols)
          .ilike('current_location', '%lahore%')
          .order('id', ascending: false),
    ),
  ]);
  final sentRows = machinePages[0];
  final locatedRows = machinePages[1];
  final sentMachines = <Map<String, dynamic>>[
    for (final row in sentRows) {...row, 'kind': 'machine'},
  ];
  final sentMachineIds = {
    for (final machine in sentMachines) machine['id'] as int,
  };
  final locatedMachines = <Map<String, dynamic>>[];
  for (final row in locatedRows) {
    final id = row['id'] as int;
    if (sentMachineIds.contains(id) || !_atBranchByLocation(row)) continue;
    locatedMachines.add({...row, 'kind': 'machine', 'viaLocation': true});
  }

  Future<List<Map<String, dynamic>>> kit(
    String table,
    String kind,
    String nameColumn,
  ) async {
    const cols =
        'id, internal_id, serial_number, status, current_location, notes, '
        'acquisition_date, purchase_price, vendor_id, condition, '
        'assigned_machine_id';
    final pages = await Future.wait([
      fetchAllPages(
        () => _db
            .from(table)
            .select('$cols, $nameColumn')
            .inFilter('status', const ['With Branch', 'With Machine'])
            .order('id', ascending: false),
      ),
      fetchAllPages(
        () => _db
            .from(table)
            .select('$cols, $nameColumn')
            .ilike('current_location', '%lahore%')
            .order('id', ascending: false),
      ),
    ]);
    final statusRows = pages[0];
    final locatedKit = pages[1];
    final seen = <int>{};
    final out = <Map<String, dynamic>>[];
    for (final row in [...statusRows, ...locatedKit]) {
      if (!seen.add(row['id'] as int)) continue;
      final machineId = row['assigned_machine_id'];
      final sent =
          movedBranchKeys.contains('$kind:${row['id']}') ||
          row['status'] == 'With Branch' ||
          (machineId is int &&
              sentMachineIds.contains(machineId) &&
              _isBranchLocation(row['current_location']));
      if (sent) {
        out.add({...row, 'kind': kind});
      } else if (_atBranchByLocation(row)) {
        out.add({...row, 'kind': kind, 'viaLocation': true});
      }
    }
    return out;
  }

  final kits = await Future.wait([
    kit('probes', 'probe', 'model'),
    kit('printers', 'printer', 'name_model'),
    kit('parts', 'part', 'name_model'),
  ]);
  return [
    ...sentMachines,
    ...locatedMachines,
    for (final rows in kits) ...rows,
  ];
});

/// Every item the app holds that is Missing — flagged Missing or
/// carrying the Missing status — across machines, probes, printers and
/// parts. One list so the Missing tab and its printout read the same
/// rows; each row carries its `kind`, `code` and `name`.
final missingItemsProvider =
    FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final flags = await ref.watch(flagsProvider.future);
  final flagged = <String, Set<int>>{};
  for (final flag in flags) {
    if (flag['item_id'] is! int) continue;
    if ('${flag['note'] ?? ''}'.trim() != 'Missing') continue;
    final kind = '${flag['item_kind'] ?? ''}';
    (flagged[kind] ??= {}).add(flag['item_id'] as int);
  }
  const cols = <String, (String, String, String)>{
    'machine': ('machines', 'machine_id', 'model'),
    'probe': ('probes', 'internal_id', 'model'),
    'printer': ('printers', 'internal_id', 'name_model'),
    'part': ('parts', 'internal_id', 'name_model'),
  };
  final out = <Map<String, dynamic>>[];
  // One request per kind, all at once: the Missing tab and every search
  // that touches it used to wait for four requests in a row.
  Future<List<Map<String, dynamic>>> kindRows(
    String kind,
    String table,
    String codeCol,
    String nameCol,
  ) async {
    final ids = flagged[kind] ?? const <int>{};
    // machines carry no assigned_machine_id — asking for it would fail
    // the whole request, so each kind asks only for what it has
    final shared = 'id, status, current_location, notes, acquisition_date, '
        'created_at, purchase_price, vendor_id, condition, serial_number, '
        '$codeCol, $nameCol';
    final select = kind == 'machine'
        ? shared
        : '$shared, assigned_machine_id';
    List<Map<String, dynamic>> rows;
    try {
      rows = await fetchAllPages(
        () => _db
            .from(table)
            .select(select)
            .or(
              'status.eq.Missing'
              '${ids.isEmpty ? '' : ',id.in.(${ids.join(',')})'}',
            )
            .order('id', ascending: false),
      );
    } catch (_) {
      // one kind failing never blanks the whole Missing list
      return const [];
    }
    final found = <Map<String, dynamic>>[];
    for (final row in rows) {
      // stock sitting at the Lahore branch is not missing — it is on the
      // Branch page, last section, and must stay out of this list and its
      // PDF even when an old audit left a Missing flag on it
      if (_atBranchByLocation(row)) continue;
      found.add({
        ...row,
        'kind': kind,
        'code': '${row[codeCol] ?? ''}',
        'name': '${row[nameCol] ?? ''}',
      });
    }
    return found;
  }

  final groups = await Future.wait([
    for (final entry in cols.entries)
      kindRows(entry.key, entry.value.$1, entry.value.$2, entry.value.$3),
  ]);
  for (final group in groups) {
    out.addAll(group);
  }
  // newest row first across all four kinds, so a freshly flagged item
  // is at the top of the Missing tab (and of its PDF) where it is seen
  out.sort((a, b) {
    final byDate = '${b['created_at'] ?? ''}'.compareTo(
      '${a['created_at'] ?? ''}',
    );
    if (byDate != 0) return byDate;
    return (b['id'] as int).compareTo(a['id'] as int);
  });
  return out;
});

/// One page of the Missing tab: the shared [missingItemsProvider] list
/// narrowed by the search box and the flag chips (the "Arrived 2026"
/// chip), then cut into pages of 50.
final missingMachinesProvider = FutureProvider.family<OldPage, OldArgs>((
  ref,
  args,
) async {
  final rows = await ref.watch(missingItemsProvider.future);
  final flags = await ref.watch(flagsProvider.future);
  final arrived = <String>{};
  for (final flag in flags) {
    if ('${flag['note'] ?? ''}'.trim() == 'Arrived 2026' &&
        flag['item_id'] is int) {
      arrived.add('${flag['item_kind']}:${flag['item_id']}');
    }
  }
  var list = rows;
  if (args.flagFilters.contains('note:Arrived 2026')) {
    list = [
      for (final row in list)
        if (arrived.contains('${row['kind']}:${row['id']}')) row,
    ];
  }
  if (args.search.isNotEmpty) {
    final t = args.search.toLowerCase();
    list = [
      for (final row in list)
        if ([row['code'], row['name'], row['serial_number']].any(
          (value) => '${value ?? ''}'.toLowerCase().contains(t),
        ))
          row,
    ];
  }
  final total = list.length;
  final start = args.page * 50;
  final end = start + 50 > list.length ? list.length : start + 50;
  return (
    rows: start >= list.length
        ? <Map<String, dynamic>>[]
        : list.sublist(start, end),
    total: total,
  );
});

/// The whole missing list, unpaged — what the PDF printout reads. It keeps
/// the shared list's newest-first order.
final missingAllProvider = FutureProvider<List<Map<String, dynamic>>>((
  ref,
) async {
  return ref.watch(missingItemsProvider.future);
});

// ---------------------------------------------------------------------------
// Old movements: the imported Legacy rows.
// ---------------------------------------------------------------------------

typedef OldMovementsArgs = ({int page, String search});

final oldMovementsProvider = FutureProvider.family<OldPage, OldMovementsArgs>((
  ref,
  args,
) {
  return _paged(
    () {
      PostgrestFilterBuilder<PostgrestList> query = _db
          .from('movements')
          .select(
            'id, movement_type, movement_date, from_location, to_location, reason, reference, notes, '
            'machine_id, probe_id, printer_id, part_id, old_source_id, '
            'machines(machine_id, model), probes(internal_id, model), '
            'printers(internal_id, name_model), parts(internal_id, name_model)',
          );
      query = query.eq('movement_type', 'Legacy');
      if (args.search.isNotEmpty) {
        final t = args.search;
        query = query.or(
          'from_location.ilike.%$t%,to_location.ilike.%$t%,notes.ilike.%$t%',
        );
      }
      return query;
    },
    page: args.page,
    countSource: () async {
      final res = await _db
          .from('movements')
          .select('id')
          .eq('movement_type', 'Legacy')
          .count(CountOption.exact);
      return res.count;
    },
  );
});

// ---------------------------------------------------------------------------
// Old sales: every imported sale with its line items.
//
// PostgREST can't mix embedded columns (customers.name, sale_items.*) into
// one or() tree, so free-text search runs two cheap id lookups first
// (matching sale_items and customers) and folds the results into the main
// query as id.in./customer_id.in. filters.
// ---------------------------------------------------------------------------

typedef OldSalesArgs = ({
  int page,
  String search,
  String dateFrom, // dd-MM-yyyy display, or ''
  String dateTo, // dd-MM-yyyy display, or ''
  String buyerType, // All | Customer | Dealer | Branch
  String itemType, // All | machine | probe | printer | part
  String invoicePresence, // All | With invoice | Without invoice
});

/// The `party:kind:NAME` notes line that records a sale's buyer when the
/// buyer is not a customers row — the exact format the sales list parses
/// back into a name and chip, and what the legacy import wrote too.
String oldSalePartyNote(String kind, String name) => 'party:$kind:$name';

/// `dd-MM-yyyy` → `yyyy-MM-dd` for the database.
String oldDisplayToIso(String display) {
  final parts = display.split('-');
  if (parts.length != 3) return display;
  return '${parts[2]}-${parts[1]}-${parts[0]}';
}

/// Builds the shared where-clause for both the page query and its count.
PostgrestFilterBuilder<PostgrestList> _salesQuery(
  OldSalesArgs args, {
  required String select,
  List<int> itemSaleIds = const [],
  List<int> customerIds = const [],
}) {
  PostgrestFilterBuilder<PostgrestList> query = _db
      .from('sales')
      .select(select);
  if (args.dateFrom.isNotEmpty) {
    query = query.gte('sale_date', oldDisplayToIso(args.dateFrom));
  }
  if (args.dateTo.isNotEmpty) {
    query = query.lte('sale_date', oldDisplayToIso(args.dateTo));
  }
  switch (args.buyerType) {
    case 'Customer':
      query = query.not('customer_id', 'is', null);
    case 'Dealer':
      query = query.like('notes', 'party:dealer:%');
    case 'Branch':
      query = query.like('notes', 'party:branch:%');
  }
  if (args.itemType != 'All') {
    // sale_items must be in select for this embedded filter to parse.
    query = query.eq('sale_items.item_type', args.itemType);
  }
  switch (args.invoicePresence) {
    case 'With invoice':
      query = query.not('old_trno', 'is', null);
    case 'Without invoice':
      query = query.filter('old_trno', 'is', null);
  }
  final t = args.search.trim();
  if (t.isNotEmpty) {
    final parts = <String>[
      'old_trno.ilike.%$t%',
      'notes.ilike.%$t%',
      'invoice_reference.ilike.%$t%',
      if (itemSaleIds.isNotEmpty) 'id.in.(${itemSaleIds.join(',')})',
      if (customerIds.isNotEmpty) 'customer_id.in.(${customerIds.join(',')})',
    ];
    query = query.or(parts.join(','));
  }
  return query;
}

final oldSalesProvider = FutureProvider.family<OldPage, OldSalesArgs>((
  ref,
  args,
) async {
  final t = args.search.trim();
  var itemSaleIds = <int>[];
  var customerIds = <int>[];
  if (t.isNotEmpty) {
    final lookups = await Future.wait<dynamic>([
      _db
          .from('sale_items')
          .select('sale_id')
          .or('item_description.ilike.%$t%,item_serial.ilike.%$t%')
          .limit(1000),
      _db.from('customers').select('id').ilike('name', '%$t%').limit(500),
    ]);
    itemSaleIds = ((lookups[0] as PostgrestList)
        .map((r) => r['sale_id'] as int)
        .toSet()
        .toList());
    customerIds = ((lookups[1] as PostgrestList)
        .map((r) => r['id'] as int)
        .toSet()
        .toList());
  }
  return _paged(
    () => _salesQuery(
      args,
      select:
          'id, sale_date, invoice_reference, sale_price, notes, old_trno, '
          'old_source_id, customer_id, customers(name), '
          'sale_items(item_description, item_serial, item_price, item_type, '
          'is_main_item)',
      itemSaleIds: itemSaleIds,
      customerIds: customerIds,
    ),
    page: args.page,
    orderBy: 'sale_date',
    countSource: () async {
      final res = await _salesQuery(
        args,
        select: 'id${args.itemType != 'All' ? ', sale_items(id)' : ''}',
        itemSaleIds: itemSaleIds,
        customerIds: customerIds,
      ).count(CountOption.exact);
      return res.count;
    },
  );
});
