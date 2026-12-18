import 'package:intl/intl.dart';

import 'package:material_ui/material_ui.dart';

import '../app_services.dart';
import '../l10n/app_localizations.dart';
import '../platform/file_access.dart';
import 'history_repository.dart';

typedef OpenHistoryDocument = Future<void> Function(PickedDocument document);

class HistoryPage extends StatefulWidget {
  const HistoryPage({
    super.key,
    required this.services,
    required this.onOpen,
    this.initialTab = 0,
    this.onContentChanged,
    this.onHistoryChanged,
    this.revision = 0,
    this.initialFavoritesOnly = false,
  });

  final AppServices services;
  final OpenHistoryDocument onOpen;
  final int initialTab;
  final ValueChanged<bool?>? onContentChanged;
  final VoidCallback? onHistoryChanged;
  final int revision;
  bool get embedded => onContentChanged != null;
  final bool initialFavoritesOnly;

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage>
    with AutomaticKeepAliveClientMixin<HistoryPage> {
  @override
  bool get wantKeepAlive => widget.embedded;
  AppLocalizations get l10n => AppLocalizations.of(context);

  static const _pageSize = 40;
  final _scroll = ScrollController();
  final _searchController = TextEditingController();
  late bool _favorites = widget.initialFavoritesOnly;
  bool _searchVisible = false;
  String _query = '';
  List<HistoryEntry> _timeline = [];
  Map<int, int> _counts = {};
  List<HistoryEntry> _dayEntries = [];
  late DateTime _month;
  int? _day;
  int _timelineRequest = 0;
  int _calendarRequest = 0;
  bool _loading = false;
  bool _more = true;
  bool _timelineError = false;
  bool _calendarError = false;
  bool _calendarLoading = true;

  @override
  void didUpdateWidget(HistoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.revision != oldWidget.revision) _refresh();
  }

  HistoryRepository get _history => widget.services.history;
  bool get _filtered => _favorites || _query.isNotEmpty;

  String get _emptyText =>
      _favorites && _query.isEmpty ? l10n.noFavorites : l10n.noHistory;

  @override
  void initState() {
    super.initState();
    final now = widget.services.clock();
    _month = DateTime(now.year, now.month);
    _scroll.addListener(_loadNearEnd);
    _refresh();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _loadNearEnd() {
    if (_scroll.position.extentAfter < 240 &&
        !_loading &&
        _more &&
        !_timelineError) {
      _loadTimeline();
    }
  }

  Future<void> _refresh() async {
    await Future.wait([_loadTimeline(reset: true), _loadCalendar()]);
  }

  Future<void> _loadTimeline({bool reset = false}) async {
    final request = ++_timelineRequest;
    final previous = reset ? <HistoryEntry>[] : _timeline;
    final limit = _filtered ? previous.length + _pageSize : _pageSize;
    setState(() {
      _loading = true;
      _timelineError = false;
      if (reset) _timeline = [];
    });
    try {
      final List<HistoryEntry> rows;
      if (_filtered) {
        rows = await _history.search(
          query: _query,
          favoritesOnly: _favorites,
          limit: limit,
        );
      } else if (previous.isEmpty) {
        rows = await _history.timeline(limit: limit);
      } else {
        final cursor = previous.last;
        rows = await _history.timelineAfter(
          openId: cursor.openId,
          openedMs: cursor.openedMs,
          limit: limit,
        );
      }
      if (!mounted || request != _timelineRequest) return;
      setState(() {
        _timeline = _filtered ? rows : [...previous, ...rows];
        _more = rows.length == limit;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || request != _timelineRequest) return;
      setState(() {
        _loading = false;
        _timelineError = true;
      });
    }
  }

  Future<void> _loadCalendar() async {
    final request = ++_calendarRequest;
    setState(() => _calendarLoading = true);
    final month = _month;
    final day = _day;
    try {
      final days = await _history.calendarMonth(
        year: month.year,
        month: month.month,
      );
      final entries = day == null
          ? <HistoryEntry>[]
          : await _history.entriesOnDay(
              year: month.year,
              month: month.month,
              day: day,
            );
      if (!mounted || request != _calendarRequest) return;
      setState(() {
        _calendarLoading = false;
        _calendarError = false;
        _counts = {for (final day in days) day.day: day.count};
        _dayEntries = entries
            .where(
              (entry) =>
                  (!_favorites || entry.favorite) &&
                  entry.displayName.toLowerCase().contains(
                    _query.toLowerCase(),
                  ),
            )
            .toList();
      });
    } catch (_) {
      if (!mounted || request != _calendarRequest) return;
      setState(() {
        _calendarLoading = false;
        _calendarError = true;
      });
    }
  }

  Future<void> _change(Future<void> Function() write) async {
    try {
      await write();
      if (!mounted) return;
      if (widget.onHistoryChanged case final notify?) {
        notify();
      } else {
        await _refresh();
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l10n.historyUpdateFailed)));
      }
    }
  }

  Future<void> _open(HistoryEntry entry) async {
    await widget.onOpen(
      PickedDocument(documentKey: entry.docKey, displayName: entry.displayName),
    );
    if (mounted) await _refresh();
  }

  Future<void> _delete(HistoryEntry entry) async {
    final all = await showModalBottomSheet<bool>(
      context: context,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.delete_outline),
                title: Text(l10n.deleteHistoryEntry),
                onTap: () => Navigator.pop(context, false),
              ),
              ListTile(
                leading: const Icon(Icons.delete_sweep_outlined),
                title: Text(l10n.deleteFileHistory),
                subtitle: Text(l10n.deleteFileBookmarksAlso),
                onTap: () => Navigator.pop(context, true),
              ),
            ],
          ),
        ),
      ),
    );
    if (all == null || !mounted) return;
    await _change(
      () => all
          ? _history.deleteDocument(docKey: entry.docKey)
          : _history.deleteOpen(openId: entry.openId),
    );
  }

  Future<void> _recording() async {
    await _change(() async {
      final enabled = await _history.recordingEnabled();
      if (!mounted) return;
      final selected = await showDialog<bool>(
        context: context,
        builder: (context) => _RecordingDialog(enabled: enabled),
      );
      if (selected != null) {
        await _history.setRecordingEnabled(enabled: selected);
      }
    });
  }

  Future<void> _retention() async {
    await _change(() async {
      final current = await _history.retentionDays();
      if (!mounted) return;
      final days = await showDialog<int>(
        context: context,
        builder: (context) => SimpleDialog(
          insetPadding: _dialogInsetPadding(context),
          title: Text(l10n.historyRetention),
          children: [
            for (final value in [0, 30, 90, 365])
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, value),
                child: ListTile(
                  title: Text(
                    value == 0
                        ? l10n.keepHistoryIndefinitely
                        : l10n.historyRetentionDays(value),
                  ),
                  trailing: (current ?? 0) == value
                      ? const Icon(Icons.check)
                      : null,
                ),
              ),
          ],
        ),
      );
      if (days == null) return;
      await _history.setRetentionDays(days: days == 0 ? null : days);
      await _history.applyRetention(
        nowMs: widget.services.clock().millisecondsSinceEpoch,
      );
    });
  }

  Future<void> _clear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        insetPadding: _dialogInsetPadding(context),
        scrollable: true,
        title: Text(l10n.clearHistoryConfirm),
        content: Text(l10n.clearHistoryDetails),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await _change(_history.clearAll);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (widget.embedded) {
      final content = _loading || (widget.initialTab == 1 && _calendarLoading)
          ? null
          : !_timelineError &&
                _timeline.isNotEmpty &&
                (widget.initialTab != 1 || !_calendarError);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onContentChanged?.call(content);
      });
    }
    final largeText = MediaQuery.textScalerOf(context).scale(20) >= 30;
    return DefaultTabController(
      length: 2,
      initialIndex: widget.initialTab,
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: !widget.embedded,
          toolbarHeight: largeText ? 80 : null,
          titleTextStyle: Theme.of(context).textTheme.titleMedium,
          title: _searchVisible
              ? TextField(
                  controller: _searchController,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: l10n.searchFileNames,
                    isDense: true,
                  ),
                  onChanged: (value) {
                    _query = value;
                    _refresh();
                  },
                )
              : Text(
                  !widget.embedded
                      ? l10n.readingHistory
                      : widget.initialFavoritesOnly
                      ? l10n.favorites
                      : widget.initialTab == 1
                      ? l10n.calendar
                      : l10n.timeline,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
          actions: [
            IconButton(
              tooltip: _searchVisible ? l10n.closeSearch : l10n.search,
              icon: Icon(_searchVisible ? Icons.close : Icons.search),
              onPressed: () {
                setState(() => _searchVisible = !_searchVisible);
                if (!_searchVisible) {
                  _searchController.clear();
                  _query = '';
                  _refresh();
                }
              },
            ),
            PopupMenuButton<Future<void> Function()>(
              tooltip: l10n.historySettings,
              onSelected: (action) => action(),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: _recording,
                  child: Text(l10n.historyRecording),
                ),
                PopupMenuItem(
                  value: _retention,
                  child: Text(l10n.historyRetention),
                ),
                PopupMenuItem(value: _clear, child: Text(l10n.deleteAll)),
              ],
            ),
          ],
          bottom: widget.embedded
              ? null
              : TabBar(
                  tabs: [
                    Tab(
                      height: largeText ? 88 : 56,
                      child: Text(l10n.timeline, textAlign: TextAlign.center),
                    ),
                    Tab(
                      height: largeText ? 88 : 56,
                      child: Text(l10n.calendar, textAlign: TextAlign.center),
                    ),
                  ],
                ),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 800),
              child: Column(
                children: [
                  if (!widget.initialFavoritesOnly || !widget.embedded)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 4,
                        ),
                        child: FilterChip(
                          label: Text(l10n.favoritesOnly),
                          selected: _favorites,
                          onSelected: (selected) {
                            _favorites = selected;
                            _refresh();
                          },
                        ),
                      ),
                    ),
                  Expanded(
                    child: widget.embedded
                        ? (widget.initialTab == 1
                              ? _calendar()
                              : _timelineView())
                        : TabBarView(children: [_timelineView(), _calendar()]),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _row(HistoryEntry entry) {
    final time = entry.localTime;
    return Dismissible(
      key: ValueKey(entry.openId),
      direction: DismissDirection.endToStart,
      background: const ColoredBox(
        color: Colors.red,
        child: Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: EdgeInsets.all(16),
            child: Icon(Icons.delete_outline, color: Colors.white),
          ),
        ),
      ),
      confirmDismiss: (_) async {
        await _delete(entry);
        return false;
      },
      child: ListTile(
        title: Text(entry.displayName),
        subtitle: Text(
          '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}',
        ),
        onTap: () => _open(entry),
        onLongPress: () => _delete(entry),
        trailing: IconButton(
          tooltip: entry.favorite ? l10n.removeFavorite : l10n.addFavorite,
          onPressed: () => _change(
            () => _history.setFavorite(
              docKey: entry.docKey,
              favorite: !entry.favorite,
            ),
          ),
          icon: Icon(entry.favorite ? Icons.star : Icons.star_border),
        ),
      ),
    );
  }

  Widget _timelineView() {
    final groups = <DateTime, List<HistoryEntry>>{};
    for (final entry in _timeline) {
      final time = entry.localTime;
      final day = DateTime.utc(time.year, time.month, time.day);
      groups.putIfAbsent(day, () => []).add(entry);
    }
    final days = groups.keys.toList()..sort((a, b) => b.compareTo(a));
    final rows = [
      for (final day in days) ...[day, ...groups[day]!],
    ];
    return ListView.builder(
      key: const PageStorageKey('history-timeline'),
      controller: _scroll,
      itemCount: rows.length + 1,
      itemBuilder: (context, index) {
        if (index == rows.length) {
          if (_timelineError) {
            return TextButton(
              onPressed: () => _loadTimeline(reset: rows.isEmpty),
              child: Text(l10n.reloadHistory),
            );
          }
          if (_loading) return const Center(child: CircularProgressIndicator());
          return rows.isEmpty
              ? Center(child: Text(_emptyText))
              : const SizedBox.shrink();
        }
        return switch (rows[index]) {
          final HistoryEntry entry => _row(entry),
          final DateTime day => Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text(
              DateFormat.yMMMd(l10n.localeName).format(day),
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          _ => const SizedBox.shrink(),
        };
      },
    );
  }

  void _changeMonth(int delta) {
    setState(() {
      _month = DateTime(_month.year, _month.month + delta);
      _day = null;
      _counts = {};
      _dayEntries = [];
    });
    _loadCalendar();
  }

  Widget _calendar() {
    final offset = _month.weekday - DateTime.monday;
    final lastDay = DateTime(_month.year, _month.month + 1, 0).day;
    return ListView(
      key: const PageStorageKey('history-calendar'),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            IconButton(
              tooltip: l10n.previousMonth,
              onPressed: () => _changeMonth(-1),
              icon: const Icon(Icons.chevron_left),
            ),
            Expanded(
              child: Text(
                DateFormat.yMMMM(l10n.localeName).format(_month),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            IconButton(
              tooltip: l10n.nextMonth,
              onPressed: () => _changeMonth(1),
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            const minimumWeekWidth = 7 * 48.0;
            final width = constraints.maxWidth < minimumWeekWidth
                ? minimumWeekWidth
                : constraints.maxWidth;
            return SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: width,
                child: Column(
                  children: [
                    Row(
                      children: [
                        for (var day = 5; day <= 11; day++)
                          Expanded(
                            child: Center(
                              child: Text(
                                DateFormat.E(l10n.localeName)
                                    .format(DateTime(1970, 1, day)),
                              ),
                            ),
                          ),
                      ],
                    ),
                    for (var start = 1 - offset; start <= lastDay; start += 7)
                      Row(
                        children: [
                          for (var day = start; day < start + 7; day++)
                            Expanded(
                              child: day < 1 || day > lastDay
                                  ? const SizedBox.shrink()
                                  : _dayCell(day),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            );
          },
        ),
        if (_calendarError)
          TextButton(
            onPressed: _loadCalendar,
            child: Text(l10n.reloadCalendar),
          ),
        if (_day != null) ...[
          const Divider(),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              l10n.historyForDate(
                DateFormat.MMMd(l10n.localeName)
                    .format(DateTime(_month.year, _month.month, _day!)),
              ),
            ),
          ),
          for (final entry in _dayEntries) _row(entry),
          if (_dayEntries.isEmpty)
            Padding(padding: const EdgeInsets.all(8), child: Text(_emptyText)),
        ],
      ],
    );
  }

  Widget _dayCell(int day) {
    final count = _counts[day];
    final scheme = Theme.of(context).colorScheme;
    final selected = _day == day;
    final date = DateFormat.MMMd(l10n.localeName)
        .format(DateTime(_month.year, _month.month, day));
    final number = NumberFormat.decimalPattern(l10n.localeName);
    final badgeHeight = MediaQuery.textScalerOf(context).scale(18) + 2;
    return Semantics(
      selected: selected,
      button: true,
      label: count == null ? date : l10n.historyCountForDate(date, count),
      child: InkWell(
        key: ValueKey('calendar-day-$day'),
        onTap: () {
          setState(() {
            _day = day;
            _dayEntries = [];
          });
          _loadCalendar();
        },
        child: ColoredBox(
          color: selected ? scheme.secondaryContainer : Colors.transparent,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: ExcludeSemantics(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        number.format(day),
                        maxLines: 1,
                        style: TextStyle(
                          color: selected
                              ? scheme.onSecondaryContainer
                              : scheme.onSurface,
                          fontWeight: selected ? FontWeight.bold : null,
                        ),
                      ),
                    ),
                    SizedBox(
                      height: badgeHeight,
                      child: count == null
                          ? null
                          : FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Badge(label: Text(number.format(count))),
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RecordingDialog extends StatefulWidget {
  const _RecordingDialog({required this.enabled});
  final bool enabled;

  @override
  State<_RecordingDialog> createState() => _RecordingDialogState();
}

class _RecordingDialogState extends State<_RecordingDialog> {
  AppLocalizations get l10n => AppLocalizations.of(context);

  late bool _enabled = widget.enabled;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      insetPadding: _dialogInsetPadding(context),
      scrollable: true,
      title: Text(l10n.historyRecording),
      content: SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(l10n.recordReadingHistory),
        value: _enabled,
        onChanged: (value) => setState(() => _enabled = value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _enabled),
          child: Text(l10n.save),
        ),
      ],
    );
  }
}

EdgeInsets _dialogInsetPadding(BuildContext context) {
  final width = MediaQuery.sizeOf(context).width;
  return EdgeInsets.symmetric(horizontal: width < 400 ? 16 : 40, vertical: 24);
}
