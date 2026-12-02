import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/mail.dart';
import 'core/workbook.dart';
import 'domain/reply.dart';
import 'domain/session.dart';

const _blue = Color(0xFF1F6FEB);
const _ink = Color(0xFF101828);
const _muted = Color(0xFF667085);
const _ground = Color(0xFFF2F4F7);
const _line = Color(0xFFE4E7EC);
const _green = Color(0xFF0F9D58);
const _amber = Color(0xFFD97706);

final Provider<WeeklySession> sessionProvider = Provider<WeeklySession>((ref) {
  final session = WeeklySession();
  ref.onDispose(session.dispose);
  unawaited(
    session.initialize().then((_) async {
      if (_router.routerDelegate.currentConfiguration.uri.path == '/') {
        await session.startIfDue();
      }
    }),
  );
  return session;
});

final _router = GoRouter(
  routes: [
    GoRoute(path: '/', builder: (_, _) => const _Home()),
    GoRoute(
      path: '/week/:week',
      builder: (_, state) => _WeekPage(
        int.tryParse(state.pathParameters['week']!) ?? 0,
        state.uri.queryParameters['account'],
      ),
    ),
    GoRoute(
      path: '/settings',
      builder: (_, _) => Consumer(
        builder: (context, ref, _) {
          final session = ref.watch(sessionProvider);
          return Scaffold(
            appBar: AppBar(title: const Text('设置')),
            body: ListenableBuilder(
              listenable: session,
              builder: (_, _) =>
                  _Settings(session, key: ValueKey(session.account?.cacheKey)),
            ),
          );
        },
      ),
    ),
    GoRoute(path: '/bind', builder: (_, _) => const _Bind()),
    GoRoute(
      path: '/task/:row',
      builder: (_, state) => _Detail(int.parse(state.pathParameters['row']!)),
    ),
    GoRoute(path: '/edit', builder: (_, _) => const _Editor()),
    GoRoute(path: '/review', builder: (_, _) => const _Review()),
  ],
);

void openNotifiedWeek(Map<String, dynamic> data) {
  _router.go(
    Uri(
      path: '/week/${data['week']}',
      queryParameters: {'account': data['account'] as String},
    ).toString(),
  );
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  Future<void> openArrival() async {
    final data = await WeeklySession.alerts.invokeMapMethod<String, dynamic>(
      'takeOpen',
    );
    if (data != null) openNotifiedWeek(data);
  }

  WeeklySession.alerts.setMethodCallHandler((call) async {
    if (call.method == 'open') await openArrival();
  });
  runApp(const ProviderScope(child: WeeklyApp()));
  WidgetsBinding.instance.addPostFrameCallback((_) => openArrival());
}

@pragma('vm:entry-point')
Future<void> weeklyBackground() => _runWorker(false);
@pragma('vm:entry-point')
Future<void> weeklyHistory() => _runWorker(true);
Future<void> _runWorker(bool history) async {
  WidgetsFlutterBinding.ensureInitialized();
  final session = WeeklySession();
  var ok = false;
  try {
    ok = await session.automaticSync(history: history);
  } finally {
    try {
      await session.closeCache();
    } finally {
      await WeeklySession.scheduleChannel.invokeMethod<void>('finished', ok);
    }
  }
}

class WeeklyApp extends StatelessWidget {
  const WeeklyApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp.router(
    title: '周任务',
    debugShowCheckedModeBanner: false,
    routerConfig: _router,
    theme: ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(seedColor: _blue).copyWith(
        primary: _blue,
        onSurface: _ink,
        surface: Colors.white,
        outlineVariant: _line,
      ),
      scaffoldBackgroundColor: _ground,
      appBarTheme: const AppBarTheme(
        backgroundColor: _ground,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          color: _ink,
          fontSize: 19,
          fontWeight: FontWeight.w700,
        ),
      ),
      navigationBarTheme: const NavigationBarThemeData(
        backgroundColor: Colors.white,
        indicatorColor: Color(0xFFE8F0FF),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: _line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: _line),
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 13,
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
    ),
  );
}

class _Home extends ConsumerStatefulWidget {
  const _Home();
  @override
  ConsumerState<_Home> createState() => _HomeState();
}

class _HomeState extends ConsumerState<_Home> {
  int tab = 0;
  Timer? clock;
  late final AppLifecycleListener lifecycle;
  @override
  void initState() {
    super.initState();
    clock = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
    lifecycle = AppLifecycleListener(
      onResume: () {
        if (ModalRoute.of(context)?.isCurrent == true && tab == 0) {
          final session = ref.read(sessionProvider);
          session.refreshAfterBackground().then((_) => session.startIfDue());
        }
      },
    );
  }

  @override
  void dispose() {
    clock?.cancel();
    lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          title: Text(['周任务', '历史', '设置'][tab]),
          actions: [
            if (tab == 0)
              FilledButton.tonalIcon(
                label: Text(
                  session.readingHeaders
                      ? '索引中 ${_count(session.indexed)} / ${_count(session.total)}'
                      : '检索邮件',
                ),
                onPressed:
                    session.readingHeaders ||
                        (!session.windowComplete && session.busy)
                    ? null
                    : () {
                        if (session.account == null) {
                          context.push('/bind');
                        } else {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => _SearchPage(session),
                            ),
                          );
                        }
                      },
                icon: const Icon(Icons.mark_email_unread_outlined),
              ),
          ],
          bottom: session.busy
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(3),
                  child: LinearProgressIndicator(
                    minHeight: 3,
                    value: session.indexing && session.total > 0
                        ? (session.indexed / session.total).clamp(0, 1)
                        : null,
                  ),
                )
              : null,
        ),
        body: !session.initialized
            ? const Center(child: CircularProgressIndicator())
            : switch (tab) {
                0 => _TaskList(session),
                1 => _History(session, () => setState(() => tab = 0)),
                _ => _Settings(
                  session,
                  key: ValueKey(session.account?.cacheKey),
                ),
              },
        bottomNavigationBar: NavigationBar(
          selectedIndex: tab,
          onDestinationSelected: (index) => setState(() => tab = index),
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.checklist_outlined),
              selectedIcon: Icon(Icons.checklist),
              label: '任务',
            ),
            NavigationDestination(icon: Icon(Icons.history), label: '历史'),
            NavigationDestination(
              icon: Icon(Icons.settings_outlined),
              selectedIcon: Icon(Icons.settings),
              label: '设置',
            ),
          ],
        ),
      ),
    );
  }
}

class _TaskList extends StatefulWidget {
  const _TaskList(this.session, {this.weekOnly = false});
  final bool weekOnly;
  final WeeklySession session;

  @override
  State<_TaskList> createState() => _TaskListState();
}

enum _TaskFilter { pending, done, all }

class _TaskListState extends State<_TaskList> {
  var filter = _TaskFilter.pending;

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final rows = session.workbook?.rows ?? [];
    final week = session.chosenWeek;
    final mine = session.myRows;
    final pending = mine
        .where((r) => !session.repliedRows.contains(r.number))
        .length;
    final visible = rows.where((row) {
      final done = session.repliedRows.contains(row.number);
      return switch (filter) {
        _TaskFilter.pending => !done || !session.isMyRow(row),
        _TaskFilter.done => done && session.isMyRow(row),
        _TaskFilter.all => true,
      };
    }).toList();
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 22),
      children: [
        if (!widget.weekOnly) ...[
          Text(
            session.latestWeek == null
                ? '当前最新：尚无周表'
                : '当前最新：第${session.latestWeek}周 · 来源 ${session.latestSource} · ${_monthDay(session.latestDate!)}',
          ),
          if (session.indexing)
            ExpansionTile(
              title: Text(
                '已同步 ${_count(session.indexed)} / ${_count(session.total)} 封',
              ),
              children: [
                ListTile(
                  title: Text(session.syncFolder),
                  trailing: TextButton(
                    onPressed: session.cancelSync,
                    child: const Text('取消同步'),
                  ),
                ),
              ],
            ),
          if (session.account != null && !session.busy)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => session.sync(),
                icon: const Icon(Icons.sync),
                label: Text(
                  session.notice?.contains('可继续') == true ? '继续同步' : '同步新增邮件',
                ),
              ),
            ),
          if (session.missingThisWeek(DateTime.now()))
            _Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('本周任务表尚未收到'),
                  Wrap(
                    children: [
                      TextButton(
                        onPressed: session.busy
                            ? null
                            : () => _import(context, session),
                        child: const Text('手动导入'),
                      ),
                      TextButton(
                        onPressed: session.busy
                            ? null
                            : () => _chooseWeek(context, session),
                        child: const Text('指定周次'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          if (!session.missingThisWeek(DateTime.now()))
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: session.busy
                    ? null
                    : () => _chooseWeek(context, session),
                child: const Text('指定周次'),
              ),
            ),
        ],
        if (week != null && session.manualNotes.containsKey(week))
          TextFormField(
            key: ValueKey('notes-$week'),
            initialValue: session.manualNotes[week],
            maxLines: 3,
            decoration: InputDecoration(labelText: '第 $week 周记事'),
            onChanged: (value) => session.saveWeekNote(week, value),
          ),
        if (!widget.weekOnly)
          Row(
            children: [
              PopupMenuButton<int>(
                enabled: !session.busy && session.weeks.isNotEmpty,
                onSelected: session.selectWeek,
                itemBuilder: (context) => [
                  for (final week in session.weeks)
                    PopupMenuItem(value: week, child: Text('第 $week 周')),
                ],
                child: _Chip(
                  week == null ? '本周' : '第 $week 周',
                  _blue,
                  icon: Icons.keyboard_arrow_down,
                ),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: session.busy
                    ? null
                    : () => _import(context, session),
                icon: const Icon(Icons.file_open_outlined, size: 17),
                label: const Text('导入周表'),
              ),
            ],
          ),
        const SizedBox(height: 22),
        const Text(
          '周任务列表',
          style: TextStyle(
            fontSize: 30,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.6,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          session.workbook == null
              ? '从企业邮箱同步，或导入本地周表'
              : '待答复 $pending · 我的任务共 ${mine.length} 条',
          style: const TextStyle(color: _muted),
        ),
        const SizedBox(height: 16),
        if (session.notice case final notice?) _Notice(notice),
        if (session.workbook == null) ...[
          const SizedBox(height: 28),
          const Icon(Icons.assignment_outlined, size: 42, color: _muted),
          const SizedBox(height: 12),
          const Center(
            child: Text(
              '暂无周任务表',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          if (session.account == null) ...[
            const SizedBox(height: 16),
            FilledButton(
              onPressed: session.busy ? null : () => context.push('/bind'),
              child: const Text('绑定企业邮箱'),
            ),
          ],
        ] else if (rows.isEmpty)
          const _Notice('本周你无承担任务')
        else ...[
          Wrap(
            spacing: 8,
            children: [
              for (final option in _TaskFilter.values)
                ChoiceChip(
                  label: Text(switch (option) {
                    _TaskFilter.pending => '待答复 $pending',
                    _TaskFilter.done => '已答复',
                    _TaskFilter.all => '全部',
                  }),
                  selected: filter == option,
                  showCheckmark: false,
                  onSelected: (_) => setState(() => filter = option),
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (visible.isEmpty) const _Notice('当前分类暂无任务'),
          for (final row in visible)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _Panel(
                padding: EdgeInsets.zero,
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 15,
                    vertical: 8,
                  ),
                  title: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 6, right: 7),
                        child: Tooltip(
                          message: row.history.isNotEmpty
                              ? '有历史进度'
                              : row.progress.isEmpty
                              ? '暂无进度'
                              : '本周已有进度',
                          child: Icon(
                            Icons.circle,
                            size: 7,
                            color: row.history.isNotEmpty
                                ? _green
                                : row.progress.isEmpty
                                ? _muted
                                : _amber,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          row.title,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ),
                  subtitle: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          [
                            row.dateLabel ?? '第 ${row.number} 行',
                            '共 ${row.owners.length} 人',
                            row.owners
                                .map(
                                  (name) =>
                                      session.isMyOwner(name) ? '我' : name,
                                )
                                .join('、'),
                          ].join(' · '),
                          style: const TextStyle(color: _muted, fontSize: 12),
                        ),
                        if (!session.isMyRow(row)) _UnmatchedOwner(),
                      ],
                    ),
                  ),
                  trailing: !session.isMyRow(row)
                      ? null
                      : _Chip(
                          session.repliedRows.contains(row.number)
                              ? '已答复'
                              : '待答复',
                          session.repliedRows.contains(row.number)
                              ? _green
                              : _amber,
                        ),
                  onTap: () => context.push('/task/${row.number}'),
                ),
              ),
            ),
          const SizedBox(height: 6),
          FilledButton.icon(
            onPressed: session.busy || mine.isEmpty
                ? null
                : () => context.push('/edit'),
            icon: const Icon(Icons.edit_note),
            label: const Text('写本周答复'),
          ),
        ],
      ],
    );
  }
}

Future<void> _import(BuildContext context, WeeklySession session) async {
  try {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx'],
    );
    final path = result.singleOrNull?.path;
    if (path != null) await session.importWorkbook(path);
  } on Exception {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('无法读取所选文件')));
    }
  }
}

String _count(int n) =>
    n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
String _monthDay(DateTime date) =>
    '${date.month.toString().padLeft(2, '0')}/${date.day.toString().padLeft(2, '0')}';
Future<void> _chooseWeek(BuildContext context, WeeklySession session) async {
  var number = '';
  final selected = await showDialog<int>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('指定行政周次'),
      content: TextField(
        keyboardType: TextInputType.number,
        autofocus: true,
        decoration: const InputDecoration(labelText: '周次（1–53）'),
        onChanged: (v) => number = v,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, int.tryParse(number) ?? 0),
          child: const Text('保存'),
        ),
      ],
    ),
  );
  if (selected != null) await session.makeWeek(selected);
}

class _WeekPage extends ConsumerStatefulWidget {
  const _WeekPage(this.week, this.account);
  final int week;
  final String? account;
  @override
  ConsumerState<_WeekPage> createState() => _WeekPageState();
}

class _WeekPageState extends ConsumerState<_WeekPage> {
  (int, String?)? attempted;
  bool failed = false;
  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    final target = (widget.week, widget.account);
    return ListenableBuilder(
      listenable: session,
      builder: (ctx, _) {
        if (session.indexing && attempted != target) session.cancelSync();
        if (session.initialized && !session.busy && attempted != target) {
          attempted = target;
          failed = false;
          WidgetsBinding.instance.addPostFrameCallback((_) async {
            if (!mounted) return;
            final opened = await session.openStoredWeek(target.$1, target.$2);
            if (mounted && attempted == target) {
              setState(() => failed = !opened);
            }
          });
        }
        final valid =
            attempted == target &&
            !failed &&
            widget.account == (session.account?.cacheKey ?? 'manual');
        return Scaffold(
          appBar: AppBar(
            title: Text('第${widget.week}周任务列表'),
            leading: BackButton(onPressed: () => context.go('/')),
          ),
          body:
              valid &&
                  session.chosenWeek == widget.week &&
                  session.workbook != null
              ? _TaskList(session, weekOnly: true)
              : Center(child: Text(failed ? '当前邮箱没有该周表' : '正在读取该周任务…')),
        );
      },
    );
  }
}

class _SearchPage extends StatefulWidget {
  const _SearchPage(this.session);
  final WeeklySession session;
  @override
  State<_SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<_SearchPage> {
  String query = '';
  List<MailHeader> books = [];
  List<(String, String)> excerpts = [];
  int request = 0;
  bool ready = false;
  @override
  void initState() {
    super.initState();
    _search('');
  }

  Future<void> _search(String text) async {
    final id = ++request;
    final hits = await widget.session.searchBooks(text);
    if (!mounted || id != request) return;
    setState(() {
      query = text;
      books = hits;
      excerpts = [];
      ready = false;
    });
    final materials = await widget.session.searchIndexed(text);
    if (mounted && id == request) {
      setState(() {
        excerpts = materials;
        ready = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    return Scaffold(
      appBar: AppBar(title: const Text('检索邮件')),
      body: ListenableBuilder(
        listenable: s,
        builder: (_, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              decoration: const InputDecoration(labelText: '邮件主题、附件名或素材关键词'),
              onChanged: _search,
            ),
            for (final h in books)
              ListTile(
                leading: const Icon(Icons.table_chart_outlined),
                title: Text(h.subject),
                subtitle: Text(h.attachments.join(' · ')),
                onTap: s.busy
                    ? null
                    : () async {
                        if (await s.openCandidate(h) && context.mounted) {
                          Navigator.pop(context);
                        }
                      },
              ),
            for (final e in excerpts)
              ListTile(title: Text(e.$1), subtitle: Text(e.$2)),
            if (ready && books.isEmpty && excerpts.isEmpty)
              Text(s.windowComplete ? '已检索，确无匹配' : '该时间段尚未索引'),
            TextButton(
              onPressed: s.busy || s.backfilling
                  ? null
                  : () async {
                      await s.expandHistory();
                      if (mounted) await _search(query);
                    },
              child: Text(
                s.backfilling
                    ? '正在回填历史邮件…'
                    : s.expanded
                    ? '已包含历史索引 · 继续扩大范围'
                    : '仅检索最近 21 天 · 扩大范围',
              ),
            ),
            if (s.notice != null) _Notice(s.notice!),
          ],
        ),
      ),
    );
  }
}

class _History extends StatelessWidget {
  const _History(this.session, this.onSelected);
  final WeeklySession session;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(20),
    children: [
      if (session.weeks.isEmpty) const _Notice('目前没有已发现的周次'),
      for (final week in session.weeks)
        ListTile(
          leading: const Icon(Icons.calendar_today_outlined),
          title: Text('第 $week 周'),
          trailing: const Icon(Icons.chevron_right),
          onTap: session.busy
              ? null
              : () async {
                  if (await session.selectWeek(week)) onSelected();
                },
        ),
    ],
  );
}

class _UnmatchedOwner extends StatelessWidget {
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: () => context.push('/settings'),
    child: const Padding(
      padding: EdgeInsets.symmetric(vertical: 5),
      child: Text(
        '未识别为你的任务 · 去设置别名',
        style: TextStyle(color: _muted, fontSize: 12),
      ),
    ),
  );
}

class _Settings extends StatefulWidget {
  const _Settings(this.session, {super.key});
  final WeeklySession session;
  @override
  State<_Settings> createState() => _SettingsState();
}

class _SettingsState extends State<_Settings> {
  late final _aliases = TextEditingController(
    text: widget.session.manualAliases.join('、'),
  );
  late final _limit = TextEditingController(
    text: '${widget.session.characterLimit}',
  );
  late int _interval = widget.session.intervalMinutes;
  late bool _cloud = widget.session.checkCloud;

  late Set<String> off = {...widget.session.excludedAliases},
      deleted = {...widget.session.deletedAliases};
  Set<String> get names => _aliases.text
      .split(RegExp(r'[、，,；;\n]+'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toSet();
  bool _saving = false;
  Future<bool> _save({bool clear = false}) async {
    if (_saving) return false;
    final session = widget.session;
    final limit = int.tryParse(_limit.text.trim());
    if (limit == null || limit < 1 || limit > 32767) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请输入 1 至 32767 的字数上限')));
      return false;
    }
    final removed = {
      ...deleted,
      if (clear) ...session.ownerDirectory.counts.keys,
    };
    _saving = true;
    try {
      final ok = await session.saveSettings(
        clear ? {} : names,
        limit,
        _cloud,
        interval: _interval,
        excluded: off,
        deleted: removed,
      );
      if (mounted) {
        if (ok && clear) {
          _aliases.clear();
          setState(() => deleted = removed);
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(ok ? '设置已保存' : session.notice ?? '设置保存失败，请重试'),
          ),
        );
      }
      return ok;
    } finally {
      _saving = false;
    }
  }

  @override
  void dispose() {
    _aliases.dispose();
    _limit.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    if (!session.settingsReady) {
      return Center(child: Text(session.notice ?? '正在读取此账号的本地设置…'));
    }
    final counts = session.ownerDirectory.counts;
    final available = counts.keys.where((n) => !deleted.contains(n));
    final hasName = names.isNotEmpty || available.any((n) => !off.contains(n));
    final dirty =
        !setEquals(names, session.manualAliases) ||
        !setEquals(off, session.excludedAliases) ||
        !setEquals(deleted, session.deletedAliases) ||
        _interval != session.intervalMinutes ||
        _cloud != session.checkCloud ||
        int.tryParse(_limit.text.trim()) != session.characterLimit;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        _Panel(
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(session.account?.email ?? '尚未绑定企业邮箱'),
            subtitle: Text(
              session.account == null
                  ? '企业邮箱'
                  : 'IMAP ${session.account!.imapHost} · 已绑定',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: session.busy ? null : () => context.push('/bind'),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.notifications_outlined),
          title: const Text('开启通知'),
          subtitle: const Text('新周表采集成功时通知'),
          onTap: () => WeeklySession.alerts.invokeMethod('settings'),
        ),
        const SizedBox(height: 20),
        const Text(
          '负责人别名',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        Text('已从 ${session.ownerDirectory.scanned} 封邮件学到 ${counts.length} 个称呼'),
        if (available.isNotEmpty)
          Wrap(
            spacing: 7,
            runSpacing: 4,
            children: [
              for (final name in available)
                InputChip(
                  label: Text('$name ${counts[name]} 次'),
                  selected: !off.contains(name),
                  onSelected: (selected) => setState(() {
                    if (selected) {
                      off.remove(name);
                    } else {
                      off.add(name);
                    }
                  }),
                  onDeleted: () async {
                    if (_saving) return;
                    _saving = true;
                    try {
                      final ok = await session.saveSettings(
                        session.manualAliases,
                        session.characterLimit,
                        session.checkCloud,
                        deleted: {...session.deletedAliases, name},
                      );
                      if (context.mounted) {
                        if (ok) setState(() => deleted = {...deleted, name});
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              ok ? '已删除候选称呼' : session.notice ?? '删除失败，请重试',
                            ),
                          ),
                        );
                      }
                    } finally {
                      _saving = false;
                    }
                  },
                ),
            ],
          ),
        if (deleted.any(counts.containsKey))
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() {
                off.removeAll(deleted);
                deleted = {};
              }),
              child: const Text('恢复已删除候选'),
            ),
          ),
        const SizedBox(height: 10),
        TextField(
          controller: _aliases,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            labelText: '负责人姓名和别名',
            helperText: '多个姓名以顿号分隔',
          ),
        ),
        FilledButton(
          onPressed: hasName && dirty ? () => _save() : null,
          child: const Text('保存设置'),
        ),
        if (!hasName || !dirty)
          Text(
            !hasName ? '填写姓名或别名后可保存' : '无未保存的修改',
            style: const TextStyle(color: _muted),
          ),
        if (session.aliases.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () async {
                final clear = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('清空姓名和别名？'),
                    content: const Text('周表仍会显示，可随时重新填写姓名。'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, false),
                        child: const Text('取消'),
                      ),
                      TextButton(
                        onPressed: () => Navigator.pop(ctx, true),
                        child: const Text('清空'),
                      ),
                    ],
                  ),
                );
                if (clear == true && mounted) await _save(clear: true);
              },
              child: const Text('清空姓名和别名'),
            ),
          ),
        const SizedBox(height: 14),
        TextField(
          controller: _limit,
          onChanged: (_) => setState(() {}),
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: '答复字数提示上限'),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('云附件判空'),
          subtitle: const Text('用云附件识别已有进度'),
          value: _cloud,
          onChanged: (value) => setState(() => _cloud = value),
        ),
        const Divider(height: 24),
        DropdownButtonFormField<int>(
          initialValue: _interval,
          decoration: const InputDecoration(
            labelText: '自动检索邮件',
            helperText: 'Android 在有网络时执行，省电模式下可能延后',
          ),
          items: const [
            DropdownMenuItem(value: 0, child: Text('关闭')),
            DropdownMenuItem(value: 15, child: Text('每 15 分钟')),
            DropdownMenuItem(value: 60, child: Text('每小时')),
            DropdownMenuItem(value: 360, child: Text('每 6 小时')),
            DropdownMenuItem(value: 1440, child: Text('每天')),
          ],
          onChanged: (value) {
            if (value != null) setState(() => _interval = value);
          },
        ),
        if (session.lastRetrieved case final last?)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('上次检索完成'),
            subtitle: Text(last.replaceFirst('T', ' ').split('.').first),
          ),
        const ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('大附件阈值'),
          trailing: Text('25 MB 提示 Wi-Fi', style: TextStyle(color: _muted)),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('附件缓存'),
          trailing: TextButton(
            onPressed: session.busy || session.cachedAttachmentBytes == 0
                ? null
                : () async {
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: const Text('清理附件缓存？'),
                        content: const Text('从邮件下载的周表将从手机移除，下次同步时可以重新下载。'),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(context, false),
                            child: const Text('取消'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(context, true),
                            child: const Text('清理'),
                          ),
                        ],
                      ),
                    );
                    if (confirmed == true) await session.clearAttachmentCache();
                  },
            child: Text(
              '${(session.cachedAttachmentBytes / (1024 * 1024)).toStringAsFixed(1)} MB · 清理',
            ),
          ),
        ),
        if (session.knownGroups.isNotEmpty) ...[
          const SizedBox(height: 14),
          const Text('已确认的抄送组', style: TextStyle(fontWeight: FontWeight.w700)),
          for (final group in session.knownGroups.entries.where(
            (item) => item.value,
          ))
            Text(group.key),
        ],
        const SizedBox(height: 12),
        if (session.notice case final notice?) _Notice(notice),
      ],
    );
  }
}

class _Bind extends ConsumerStatefulWidget {
  const _Bind();
  @override
  ConsumerState<_Bind> createState() => _BindState();
}

class _BindState extends ConsumerState<_Bind> {
  final email = TextEditingController();
  final password = TextEditingController();
  final imap = TextEditingController(text: 'imap.qiye.163.com');
  final smtp = TextEditingController(text: 'smtp.qiye.163.com');
  final imapPort = TextEditingController(text: '993');
  final smtpPort = TextEditingController(text: '465');
  var provider = 0;
  var showPassword = false;

  @override
  void initState() {
    super.initState();
    final current = ref.read(sessionProvider).account;
    if (current != null) {
      email.text = current.email;
      imap.text = current.imapHost;
      smtp.text = current.smtpHost;
      imapPort.text = '${current.imapPort}';
      smtpPort.text = '${current.smtpPort}';
      provider = 3;
    }
  }

  @override
  void dispose() {
    for (final controller in [
      email,
      password,
      imap,
      smtp,
      imapPort,
      smtpPort,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: const Text('绑定企业邮箱')),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Text(
              '连接邮箱',
              style: TextStyle(fontSize: 29, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 6),
            const Text(
              '请填写邮箱客户端授权码。授权码保存在手机安全存储中。',
              style: TextStyle(color: _muted),
            ),
            const SizedBox(height: 22),
            TextField(
              controller: email,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: '邮箱地址'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: password,
              obscureText: !showPassword,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: '客户端授权码',
                suffixIcon: IconButton(
                  tooltip: showPassword ? '隐藏授权码' : '显示授权码',
                  icon: Icon(
                    showPassword ? Icons.visibility_off : Icons.visibility,
                  ),
                  onPressed: () => setState(() => showPassword = !showPassword),
                ),
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<int>(
              initialValue: provider,
              decoration: const InputDecoration(labelText: '邮箱服务'),
              items: const [
                DropdownMenuItem(value: 0, child: Text('网易企业邮箱')),
                DropdownMenuItem(value: 1, child: Text('网易 163 邮箱')),
                DropdownMenuItem(value: 2, child: Text('腾讯企业邮箱')),
                DropdownMenuItem(value: 3, child: Text('自定义 TLS 服务器')),
              ],
              onChanged: session.busy
                  ? null
                  : (value) => setState(() {
                      provider = value!;
                      if (provider == 3) return;
                      final suffix = [
                        'qiye.163.com',
                        '163.com',
                        'exmail.qq.com',
                      ][provider];
                      imap.text = 'imap.$suffix';
                      smtp.text = 'smtp.$suffix';
                      imapPort.text = '993';
                      smtpPort.text = '465';
                    }),
            ),
            if (provider == 3) ...[
              const SizedBox(height: 12),
              _ServerFields('IMAP', imap, imapPort),
              const SizedBox(height: 12),
              _ServerFields('SMTP', smtp, smtpPort),
            ],
            const SizedBox(height: 20),
            if (session.notice case final notice?) _Notice(notice),
            if (session.busy) const LinearProgressIndicator(),
            FilledButton(
              onPressed: session.busy
                  ? null
                  : () async {
                      final candidate = MailAccount(
                        email.text.trim(),
                        imap.text.trim(),
                        smtp.text.trim(),
                        imapPort: int.tryParse(imapPort.text.trim()) ?? 0,
                        smtpPort: int.tryParse(smtpPort.text.trim()) ?? 0,
                      );
                      if (await session.bind(candidate, password.text) &&
                          context.mounted) {
                        password.clear();
                        context.pop();
                        unawaited(session.afterBind());
                      }
                    },
              child: Text(session.busy ? '正在验证邮箱…' : '验证并绑定'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ServerFields extends StatelessWidget {
  const _ServerFields(this.label, this.host, this.port);
  final String label;
  final TextEditingController host;
  final TextEditingController port;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: TextField(
          controller: host,
          decoration: InputDecoration(labelText: '$label 主机'),
        ),
      ),
      const SizedBox(width: 10),
      SizedBox(
        width: 90,
        child: TextField(
          controller: port,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: '端口'),
        ),
      ),
    ],
  );
}

class _AttachmentPicker extends StatelessWidget {
  const _AttachmentPicker(this.session, {this.imagesOnly = false});
  final WeeklySession session;
  final bool imagesOnly;
  Future<void> _pick(BuildContext context, bool image) async {
    try {
      final selected = await FilePicker.pickFiles(
        type: image ? FileType.image : FileType.any,
      );
      if (selected.isEmpty) return;
      if (selected.any((f) => f.path == null)) throw const FormatException();
      final ok = await session.addExtras([
        for (final f in selected) (f.path!, f.name),
      ]);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(ok ? '已加入本周草稿，确认发送时上传' : session.notice ?? '文件读取失败'),
          ),
        );
      }
    } on Exception {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('无法读取所选文件，请重新选择')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => _Panel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          imagesOnly ? '本周答复图片' : '随周表发送的图片和附件',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        Wrap(
          spacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: session.busy ? null : () => _pick(context, true),
              icon: const Icon(Icons.add_photo_alternate_outlined),
              label: const Text('上传图片'),
            ),
            if (!imagesOnly)
              TextButton.icon(
                onPressed: session.busy ? null : () => _pick(context, false),
                icon: const Icon(Icons.attach_file),
                label: const Text('添加附件'),
              ),
          ],
        ),
        for (final file in session.extraFiles)
          if (!imagesOnly || _AttachmentTile.isPhoto(file))
            _AttachmentTile(
              file,
              onRemove: session.busy ? null : () => session.removeExtra(file),
            ),
      ],
    ),
  );
}

class _AttachmentTile extends StatelessWidget {
  const _AttachmentTile(this.file, {this.onRemove});
  final File file;
  final VoidCallback? onRemove;
  static bool isPhoto(File file) => RegExp(
    r'\.(?:png|jpe?g|gif|bmp|webp|heic|heif|avif)$',
    caseSensitive: false,
  ).hasMatch(file.path);
  @override
  Widget build(BuildContext context) {
    final photo = isPhoto(file);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: photo
          ? Image.file(
              file,
              width: 54,
              height: 54,
              cacheWidth: 128,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => const Icon(Icons.image_outlined),
            )
          : const Icon(Icons.attach_file),
      title: Text(
        file.uri.pathSegments.last,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: !photo
          ? null
          : () => showDialog<void>(
              context: context,
              builder: (ctx) => Dialog(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: InteractiveViewer(
                        child: Image.file(
                          file,
                          cacheWidth: 1600,
                          fit: BoxFit.contain,
                          errorBuilder: (_, _, _) =>
                              const Text('当前设备无法预览此格式，仍可随信发送'),
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('关闭预览'),
                    ),
                  ],
                ),
              ),
            ),
      trailing: onRemove == null
          ? null
          : IconButton(
              onPressed: onRemove,
              tooltip: '移除附件',
              icon: const Icon(Icons.close),
            ),
    );
  }
}

class _Detail extends ConsumerWidget {
  const _Detail(this.row);
  final int row;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(sessionProvider);
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final item = session.workbook?.rows
            .where((r) => r.number == row)
            .firstOrNull;
        return Scaffold(
          appBar: AppBar(title: const Text('任务详情')),
          bottomNavigationBar: item == null || !session.isMyRow(item)
              ? null
              : _Bottom(
                  FilledButton(
                    onPressed: () => context.push('/edit'),
                    child: const Text('写答复'),
                  ),
                ),
          body: item == null
              ? const Center(child: Text('任务不存在'))
              : ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    Text(
                      item.title,
                      style: const TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      [
                        item.dateLabel ?? '第 $row 行',
                        '第 ${session.chosenWeek} 周',
                        if (item.completion?.isNotEmpty == true)
                          item.completion!,
                      ].join(' · '),
                      style: const TextStyle(color: _muted),
                    ),
                    const SizedBox(height: 9),
                    Wrap(
                      spacing: 7,
                      runSpacing: 4,
                      children: [
                        for (final name in item.owners)
                          _Chip(
                            session.isMyOwner(name) ? '我 · $name' : name,
                            session.isMyOwner(name) ? _blue : _muted,
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    if (session.isMyRow(item))
                      _AttachmentPicker(session, imagesOnly: true)
                    else
                      _UnmatchedOwner(),
                    const SizedBox(height: 18),
                    const Text(
                      '历史进度',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    for (final entry in item.history.entries)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _Panel(
                          padding: EdgeInsets.zero,
                          child: ExpansionTile(
                            title: Text('第 ${entry.key} 周进度'),
                            children: [
                              Padding(
                                padding: const EdgeInsets.all(14),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(entry.value),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    _Panel(
                      padding: EdgeInsets.zero,
                      child: ExpansionTile(
                        title: const Text('表内已有进度'),
                        children: [
                          Padding(
                            padding: const EdgeInsets.all(16),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Text(
                                item.progress.isEmpty ? '此行未填写' : item.progress,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        const Text(
                          '邮件素材',
                          style: TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: session.busy || !session.isMyRow(item)
                              ? null
                              : () => session.loadMaterials(item),
                          child: const Text('查找素材'),
                        ),
                      ],
                    ),
                    const Text(
                      '检索正文及 TXT、CSV、MD、Word、Excel、PPT 附件（编码后 8 MB 以内）。',
                      style: TextStyle(color: _muted, fontSize: 12),
                    ),
                    if (session.busy) const LinearProgressIndicator(),
                    if (session.notice case final notice?) _Notice(notice),
                    if (session.materialRow == row && session.isMyRow(item))
                      for (final material in session.materials)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _Panel(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(material.text),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        material.source,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: _muted,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                    TextButton(
                                      onPressed: () {
                                        _startBlock(session, material);
                                        context.push('/edit', extra: true);
                                      },
                                      child: const Text('起稿'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                    if (session.materialRow == row &&
                        session.materials.isNotEmpty)
                      const Text(
                        '可按邮件主题和附件名核对素材原文。',
                        style: TextStyle(color: _muted, fontSize: 12),
                      ),
                  ],
                ),
        );
      },
    );
  }
}

void _startBlock(WeeklySession session, MaterialExcerpt material) {
  final blocks = session.blocks.toList();
  final part = AnswerBlock(
    material.text,
    origin: material.text,
    source: material.source,
  );
  if (blocks.isNotEmpty && blocks.last.text.trim().isEmpty) {
    blocks[blocks.length - 1] = part;
  } else {
    blocks.add(part);
  }
  session.updateDraft(newBlocks: blocks);
}

class _Editor extends ConsumerStatefulWidget {
  const _Editor();
  @override
  ConsumerState<_Editor> createState() => _EditorState();
}

class _EditorState extends ConsumerState<_Editor> {
  final controllers = <TextEditingController>[];
  final focus = <FocusNode>[];
  late final TextEditingController heading;
  var started = false;

  @override
  void initState() {
    super.initState();
    final session = ref.read(sessionProvider);
    heading = TextEditingController(text: session.heading);
    for (final block in session.blocks) {
      controllers.add(TextEditingController(text: block.text));
      focus.add(FocusNode());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!started &&
        GoRouterState.of(context).extra == true &&
        focus.isNotEmpty) {
      started = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusLast();
      });
    }
  }

  void _focusLast() {
    final last = controllers.last;
    last.selection = TextSelection.collapsed(offset: last.text.length);
    focus.last.requestFocus();
  }

  void _replace(
    WeeklySession session,
    List<AnswerBlock> blocks, {
    SplitMode? mode,
  }) {
    for (final node in focus) {
      node.unfocus();
    }
    final oldControllers = controllers.toList();
    final oldFocus = focus.toList();
    controllers.clear();
    focus.clear();
    for (final block in blocks) {
      controllers.add(TextEditingController(text: block.text));
      focus.add(FocusNode());
    }
    session.updateDraft(newBlocks: blocks, mode: mode);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final controller in oldControllers) {
        controller.dispose();
      }
      for (final node in oldFocus) {
        node.dispose();
      }
    });
  }

  @override
  void dispose() {
    heading.dispose();
    for (final controller in controllers) {
      controller.dispose();
    }
    for (final node in focus) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final blocks = session.blocks;
        final count = characterCount(blocks);
        final rows = session.myRows;
        final hasText = blocks.any((block) => block.text.trim().isNotEmpty);
        return Scaffold(
          appBar: AppBar(
            title: const Text('写答复'),
            actions: [
              Padding(
                padding: const EdgeInsets.only(right: 20),
                child: Text(
                  '$count/${session.characterLimit}',
                  style: TextStyle(
                    color: count > session.characterLimit
                        ? Colors.red.shade800
                        : _muted,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              if (rows.isNotEmpty)
                Text(
                  rows.length == 1
                      ? rows.first.title
                      : '第 ${session.workbook!.week} 周 · ${rows.length} 行共用一份答复',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              const SizedBox(height: 12),
              TextField(
                controller: heading,
                decoration: const InputDecoration(labelText: '抬头（选填）'),
                onChanged: (title) => session.updateDraft(title: title),
              ),
              const SizedBox(height: 14),
              ReorderableListView(
                buildDefaultDragHandles: false,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                onReorderItem: (oldIndex, newIndex) {
                  final edited = blocks.toList();
                  edited.insert(newIndex, edited.removeAt(oldIndex));
                  final movedController = controllers.removeAt(oldIndex);
                  controllers.insert(newIndex, movedController);
                  final movedFocus = focus.removeAt(oldIndex);
                  focus.insert(newIndex, movedFocus);
                  session.updateDraft(
                    newBlocks: edited,
                    mode: SplitMode.manual,
                  );
                },
                children: [
                  for (final (i, block) in blocks.indexed)
                    Padding(
                      key: ObjectKey(controllers[i]),
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _Panel(
                        padding: const EdgeInsets.fromLTRB(8, 4, 7, 4),
                        accent: switch (block.state) {
                          BlockState.draft => const Color(0xFFF0B429),
                          BlockState.edited => _blue,
                          BlockState.manual => const Color(0xFFCFD4DC),
                        },
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            ReorderableDelayedDragStartListener(
                              index: i,
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(2, 13, 7, 9),
                                child: Text(
                                  '${i + 1}',
                                  style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    color: switch (block.state) {
                                      BlockState.draft => _amber,
                                      BlockState.edited => _blue,
                                      _ => _muted,
                                    },
                                  ),
                                ),
                              ),
                            ),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  TextField(
                                    controller: controllers[i],
                                    focusNode: focus[i],
                                    minLines: 2,
                                    maxLines: 10,
                                    decoration: const InputDecoration(
                                      hintText: '填写进度',
                                      border: InputBorder.none,
                                      enabledBorder: InputBorder.none,
                                      contentPadding: EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 10,
                                      ),
                                    ),
                                    onChanged: (value) {
                                      final edited = blocks.toList();
                                      edited[i] = block.edit(value);
                                      session.updateDraft(newBlocks: edited);
                                    },
                                  ),
                                  if (block.source case final source?)
                                    TextButton(
                                      onPressed: () => _showOriginal(
                                        context,
                                        session,
                                        i,
                                        block,
                                      ),
                                      child: Text(
                                        source,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            PopupMenuButton<String>(
                              tooltip: '段落选项',
                              onSelected: (choice) {
                                final edited = blocks.toList();
                                if (choice == 'delete') {
                                  edited.removeAt(i);
                                } else {
                                  final parts = block.text
                                      .split(RegExp(r'\n+'))
                                      .where((line) => line.trim().isNotEmpty)
                                      .toList();
                                  if (parts.length < 2) return;
                                  edited.replaceRange(
                                    i,
                                    i + 1,
                                    parts.map(AnswerBlock.new),
                                  );
                                }
                                _replace(
                                  session,
                                  edited.isEmpty
                                      ? [const AnswerBlock('')]
                                      : edited,
                                  mode: SplitMode.manual,
                                );
                              },
                              itemBuilder: (context) => const [
                                PopupMenuItem(
                                  value: 'split',
                                  child: Text('换行拆分'),
                                ),
                                PopupMenuItem(
                                  value: 'delete',
                                  child: Text('删除段落'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  TextButton.icon(
                    onPressed: session.materials.isEmpty
                        ? null
                        : () => _showMaterials(context, session),
                    icon: const Icon(Icons.notes, size: 17),
                    label: Text('素材（${session.materials.length}）'),
                  ),
                  PopupMenuButton<SplitMode>(
                    child: const Padding(
                      padding: EdgeInsets.all(12),
                      child: Text('拆分 ▾', style: TextStyle(color: _blue)),
                    ),
                    onSelected: (mode) => _split(session, mode),
                    itemBuilder: (context) => const [
                      PopupMenuItem(value: SplitMode.single, child: Text('单段')),
                      PopupMenuItem(
                        value: SplitMode.structural,
                        child: Text('按编号或分号分条'),
                      ),
                      PopupMenuItem(
                        value: SplitMode.semantic,
                        child: Text('现象 / 数据 / 遗留'),
                      ),
                    ],
                  ),
                  TextButton(
                    onPressed: () {
                      final compressed = blocks
                          .map(
                            (block) => block.edit(
                              block.text
                                  .trim()
                                  .replaceAll(RegExp(r'[ \t]+'), ' ')
                                  .replaceAll(RegExp(r'\n{2,}'), '\n'),
                            ),
                          )
                          .toList();
                      _replace(session, compressed);
                    },
                    child: const Text('压缩'),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      _replace(session, [
                        ...blocks,
                        const AnswerBlock(''),
                      ], mode: SplitMode.manual);
                      _focusLast();
                    },
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('加一段'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '回填周表 · ${rows.length} 行',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 8),
                    for (final row in rows)
                      Row(
                        children: [
                          Expanded(
                            child: Text('${row.title}（第 ${row.number} 行）'),
                          ),
                          DropdownButton<WriteMode>(
                            value:
                                session.writeModes[row.number] ??
                                row.defaultMode,
                            onChanged: (mode) {
                              if (mode != null) {
                                session.overrideMode(row.number, mode);
                              }
                            },
                            items: [
                              for (final mode in WriteMode.values)
                                DropdownMenuItem(
                                  value: mode,
                                  child: Text(_modeLabel(mode, row.progress)),
                                ),
                            ],
                          ),
                        ],
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              _AttachmentPicker(session),
              if (session.notice case final notice?) _Notice(notice),
            ],
          ),
          bottomNavigationBar: _Bottom(
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: Text(
                    '下一步核对回填结果，确认后才发送',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: _muted, fontSize: 11),
                  ),
                ),
                FilledButton(
                  onPressed: session.busy || !hasText || rows.isEmpty
                      ? null
                      : () async {
                          FocusScope.of(context).unfocus();
                          if (await session.prepareReview() &&
                              context.mounted) {
                            context.push('/review');
                          }
                        },
                  child: Text(session.busy ? '正在生成…' : '生成回填预览'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _split(WeeklySession session, SplitMode mode) {
    final text = session.blocks.map((block) => block.text).join('\n');
    if (mode == SplitMode.semantic) {
      final blocks = session.blocks
          .where((block) => block.text.trim().isNotEmpty)
          .toList();
      _replace(session, [
        ...blocks,
        ...['现象', '数据', '遗留'].map((name) => AnswerBlock('$name：')),
      ], mode: mode);
      return;
    }
    final chunks = splitAnswer(text, mode);
    if (session.blocks.length == 1 && chunks.length == 1) {
      session.updateDraft(mode: mode);
    } else {
      _replace(session, chunks.map(AnswerBlock.new).toList(), mode: mode);
    }
  }

  Future<void> _showMaterials(
    BuildContext context,
    WeeklySession session,
  ) async {
    final chosen = await showModalBottomSheet<MaterialExcerpt>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(16),
          children: [
            for (final material in session.materials)
              ListTile(
                title: Text(material.text),
                subtitle: Text(material.source),
                trailing: TextButton(
                  onPressed: () => Navigator.pop(context, material),
                  child: const Text('起稿'),
                ),
              ),
          ],
        ),
      ),
    );
    if (!mounted || chosen == null) return;
    final blocks = session.blocks.toList();
    if (blocks.isNotEmpty && blocks.last.text.trim().isEmpty) {
      blocks.removeLast();
    }
    _replace(session, [
      ...blocks,
      AnswerBlock(chosen.text, origin: chosen.text, source: chosen.source),
    ]);
    _focusLast();
  }

  Future<void> _showOriginal(
    BuildContext context,
    WeeklySession session,
    int index,
    AnswerBlock block,
  ) async {
    final restore = await showModalBottomSheet<bool>(
      context: context,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                block.source!,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              Text(block.origin!),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('还原为原文'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || restore != true) return;
    final edited = session.blocks.toList()..[index] = block.edit(block.origin!);
    controllers[index].text = edited[index].text;
    session.updateDraft(newBlocks: edited);
  }
}

class _Review extends ConsumerStatefulWidget {
  const _Review();
  @override
  ConsumerState<_Review> createState() => _ReviewState();
}

class _ReviewState extends ConsumerState<_Review> {
  bool bodyOnly = false;
  var acknowledged = false;
  var sent = false;

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final draft = session.review;
        final plan = draft?.recipients;
        return Scaffold(
          appBar: AppBar(title: const Text('核对与发送')),
          body: draft == null
              ? const Center(child: Text('请先生成回填预览'))
              : ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    const Text(
                      '核对答复',
                      style: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (session.notice case final notice?) _Notice(notice),
                    if (plan != null)
                      _Panel(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              '收件人',
                              style: TextStyle(fontWeight: FontWeight.w800),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '收件  ${plan.to.personalName ?? plan.to.email}',
                            ),
                            if (plan.to.personalName != null)
                              Text(
                                plan.to.email,
                                style: const TextStyle(
                                  color: _muted,
                                  fontSize: 12,
                                ),
                              ),
                            for (final participant in plan.cc)
                              if (!session.removedRecipients.contains(
                                    participant.address.email.toLowerCase(),
                                  ) &&
                                  ((session.knownGroups[participant
                                                  .address
                                                  .email
                                                  .toLowerCase()] ??
                                              participant.group) ==
                                          false ||
                                      participant.messages * 2 >=
                                          participant.threadSize))
                                Padding(
                                  padding: const EdgeInsets.only(top: 8),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              participant
                                                      .address
                                                      .personalName ??
                                                  participant.address.email,
                                            ),
                                            if (session.knownGroups[participant
                                                    .address
                                                    .email
                                                    .toLowerCase()] ??
                                                participant.group)
                                              Text(
                                                '〔惯例〕${participant.threadSize} 封中 ${participant.messages} 封带此组',
                                                style: const TextStyle(
                                                  color: _amber,
                                                  fontSize: 12,
                                                ),
                                              ),
                                            if (participant.needsConfirmation &&
                                                !session.knownGroups
                                                    .containsKey(
                                                      participant.address.email
                                                          .toLowerCase(),
                                                    ))
                                              TextButton(
                                                onPressed: session.busy || sent
                                                    ? null
                                                    : () async {
                                                        final isGroup = await showDialog<bool>(
                                                          context: context,
                                                          builder: (context) => AlertDialog(
                                                            title: const Text(
                                                              '确认抄送地址类型',
                                                            ),
                                                            content: Text(
                                                              participant
                                                                  .address
                                                                  .email,
                                                            ),
                                                            actions: [
                                                              TextButton(
                                                                onPressed: () =>
                                                                    Navigator.pop(
                                                                      context,
                                                                      false,
                                                                    ),
                                                                child:
                                                                    const Text(
                                                                      '个人地址',
                                                                    ),
                                                              ),
                                                              FilledButton(
                                                                onPressed: () =>
                                                                    Navigator.pop(
                                                                      context,
                                                                      true,
                                                                    ),
                                                                child:
                                                                    const Text(
                                                                      '邮件组',
                                                                    ),
                                                              ),
                                                            ],
                                                          ),
                                                        );
                                                        if (isGroup != null) {
                                                          await session
                                                              .confirmGroup(
                                                                participant
                                                                    .address
                                                                    .email,
                                                                isGroup,
                                                              );
                                                        }
                                                      },
                                                child: const Text('确认是否为邮件组'),
                                              ),
                                          ],
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: '移除抄送',
                                        icon: const Icon(Icons.close, size: 18),
                                        onPressed: session.busy || sent
                                            ? null
                                            : () => session.removeRecipient(
                                                participant.address.email,
                                              ),
                                      ),
                                    ],
                                  ),
                                ),
                          ],
                        ),
                      )
                    else
                      const _Notice('导入的周表可导出。绑定邮箱并同步原始周表邮件后可回复。'),
                    const SizedBox(height: 12),
                    _Panel(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (draft.origin case final original?) ...[
                            Text(
                              '主题  Re: ${original.subject.replaceFirst(RegExp(r"^(?:re\s*[:：]\s*)+", caseSensitive: false), "")}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 10),
                          ],
                          Text(
                            '写入周表的进度 · ${characterCount(session.blocks)} 字',
                            style: const TextStyle(color: _muted, fontSize: 12),
                          ),
                          const SizedBox(height: 7),
                          Text(
                            draft.answer,
                            style: const TextStyle(height: 1.55),
                          ),
                        ],
                      ),
                    ),
                    if (draft.output case final output?) ...[
                      const SizedBox(height: 8),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.table_chart_outlined),
                        title: Text(output.uri.pathSegments.last),
                        subtitle: Text(
                          '回填 ${draft.changes.where((change) => change.mode != WriteMode.skip).length} 行 · ${(output.lengthSync() / 1048576).toStringAsFixed(1)} MB',
                        ),
                      ),
                      if (!bodyOnly)
                        for (final file in session.extraFiles)
                          _AttachmentTile(file),
                      if ([
                        output,
                        ...session.extraFiles,
                      ].any((f) => f.lengthSync() > 50 * 1024 * 1024))
                        SwitchListTile(
                          title: const Text('附件超过 50 MB，可只发正文'),
                          value: bodyOnly,
                          onChanged: sent || session.busy
                              ? null
                              : (v) => setState(() => bodyOnly = v),
                        ),
                      Text(
                        bodyOnly
                            ? '邮件正文：${draft.answer}'
                            : '邮件正文：$workbookCoverNote',
                      ),
                      ...[
                        if ([
                          output,
                          ...session.extraFiles,
                        ].any((f) => f.lengthSync() > 25 * 1024 * 1024))
                          const _Notice('附件超过 25 MB，建议连接 Wi-Fi 后发送。'),
                        if (draft.bodyNote case final note?) _Notice(note),
                        for (final change in draft.changes)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _Panel(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '第 ${change.row.number} 行 · ${_modeLabel(change.mode, change.before)}',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w800,
                                      color: change.mode == WriteMode.append
                                          ? _amber
                                          : _ink,
                                    ),
                                  ),
                                  if (change.before.isNotEmpty)
                                    Text(
                                      change.before,
                                      style: const TextStyle(color: _muted),
                                    ),
                                  if (change.mode != WriteMode.skip)
                                    Text(change.after),
                                ],
                              ),
                            ),
                          ),
                      ],
                      OutlinedButton.icon(
                        onPressed: session.busy
                            ? null
                            : () => _export(context, output),
                        icon: const Icon(Icons.download_outlined),
                        label: const Text('导出回填表格'),
                      ),
                    ],
                    if (draft.requiresConfirmation && plan != null)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('我已核对字数和素材原文'),
                        value: acknowledged,
                        onChanged: session.busy || sent
                            ? null
                            : (value) =>
                                  setState(() => acknowledged = value == true),
                      ),
                    if (session.uploadFraction case final value?) ...[
                      LinearProgressIndicator(value: value),
                      Text(
                        value >= 1
                            ? '已上传，等待邮箱确认'
                            : '正在上传邮件及附件 ${(value * 100).floor()}%',
                      ),
                    ] else if (session.busy)
                      const LinearProgressIndicator(),
                  ],
                ),
          bottomNavigationBar: plan == null
              ? null
              : _Bottom(
                  Row(
                    children: [
                      OutlinedButton(
                        onPressed: session.busy ? null : () => context.pop(),
                        child: const Text('存草稿'),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          icon: const Icon(Icons.send_outlined, size: 17),
                          onPressed:
                              session.busy ||
                                  sent ||
                                  (draft!.requiresConfirmation && !acknowledged)
                              ? null
                              : () async {
                                  final confirmed = await showDialog<bool>(
                                    context: context,
                                    builder: (context) => AlertDialog(
                                      title: const Text('确认发送邮件？'),
                                      content: Text(
                                        bodyOnly
                                            ? '本次只发送答复正文，周表可另行导出。'
                                            : '将回填后的 Excel 周表及所选附件发至已核对的收件人。',
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () =>
                                              Navigator.pop(context, false),
                                          child: const Text('返回核对'),
                                        ),
                                        FilledButton(
                                          onPressed: () =>
                                              Navigator.pop(context, true),
                                          child: const Text('确认发送'),
                                        ),
                                      ],
                                    ),
                                  );
                                  if (confirmed != true || !mounted) return;
                                  final ok = await session.send(
                                    bodyOnly: bodyOnly,
                                  );
                                  if (ok && mounted) {
                                    setState(() => sent = true);
                                  }
                                },
                          label: Text(
                            sent
                                ? '已发送'
                                : session.busy
                                ? '正在发送…'
                                : '发送邮件',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
        );
      },
    );
  }

  Future<void> _export(BuildContext context, File source) async {
    try {
      // Android's file picker save API requires a byte buffer. Keep large XLSX
      // files on disk and use the platform's streaming document export channel.
      final location = await workbookExport(source.path);
      if (!context.mounted || !location) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('周表已导出')));
    } on Exception {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('周表导出失败')));
      }
    }
  }
}

String _modeLabel(WriteMode mode, String previous) => switch (mode) {
  WriteMode.overwrite => previous.isEmpty ? '写入' : '覆盖',
  WriteMode.append => '追加',
  WriteMode.skip => '跳过',
};

class _Panel extends StatelessWidget {
  const _Panel({
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.accent,
  });

  final Widget child;
  final EdgeInsets padding;
  final Color? accent;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.white,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: const BorderSide(color: _line),
    ),
    clipBehavior: Clip.antiAlias,
    child: Stack(
      children: [
        if (accent case final color?)
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: 4,
            child: ColoredBox(color: color),
          ),
        Padding(padding: padding, child: child),
      ],
    ),
  );
}

class _Chip extends StatelessWidget {
  const _Chip(this.text, this.color, {this.icon});
  final String text;
  final Color color;
  final IconData? icon;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.09),
      borderRadius: BorderRadius.circular(40),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            text,
            style: TextStyle(
              color: color,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (icon != null) Icon(icon, size: 15, color: color),
        ],
      ),
    ),
  );
}

class _Notice extends StatelessWidget {
  const _Notice(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.symmetric(vertical: 7),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: const Color(0xFFFFF4DD),
      borderRadius: BorderRadius.circular(9),
    ),
    child: Text(text, style: const TextStyle(color: Color(0xFF815006))),
  );
}

class _Bottom extends StatelessWidget {
  const _Bottom(this.child);
  final Widget child;
  @override
  Widget build(BuildContext context) => SafeArea(
    minimum: const EdgeInsets.fromLTRB(20, 10, 20, 14),
    child: SizedBox(width: double.infinity, child: child),
  );
}

Future<bool> workbookExport(String path) async =>
    await const MethodChannel(
      'weekly_task/export',
    ).invokeMethod<bool>('save', path) ??
    false;
