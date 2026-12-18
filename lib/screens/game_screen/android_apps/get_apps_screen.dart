import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localization/flutter_localization.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../l10n/app_locale.dart';
import '../../../services/android_service.dart';
import '../../../services/gamepad/gamepad_navigation_manager.dart';
import '../../../services/get_apps/app_sources.dart';
import '../../../services/get_apps/app_store.dart';
import '../../../services/permission_service.dart';
import '../../../services/sfx_service.dart';
import '../../../utils/gamepad_nav.dart';
import '../../../widgets/core_footer.dart';
import '../../collections_screen/collection_name_dialog.dart';

/// Where the screen's cursor is: the app list, one app's page, or the
/// lists Get Apps follows.
enum _Mode { list, app, lists }

/// What a row of an app's page does.
enum _AppAction { download, open, page, remove }

/// What a row of the App lists page does.
enum _ListsAction { remove, add, pack }

/// Get Apps: emulators and other Android apps from Obtainium lists,
/// installed and updated from inside NeoSlot. L1/R1 step through the
/// categories, X checks installed apps for updates, Y adds an app by its
/// address and Start manages the lists.
class GetAppsScreen extends StatefulWidget {
  const GetAppsScreen({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => const GetAppsScreen()));

  @override
  State<GetAppsScreen> createState() => _GetAppsScreenState();
}

class _GetAppsScreenState extends State<GetAppsScreen>
    with WidgetsBindingObserver {
  static const _layerId = 'get_apps_screen';
  static const _all = '\u0000all';
  static const _installedTab = '\u0000installed';
  static const _updatesTab = '\u0000updates';

  final _store = AppStore.instance;
  final _scroll = ScrollController();
  late final GamepadNavigation _gamepadNav;

  bool _loading = true;
  bool _checking = false;
  _Mode _mode = _Mode.list;
  String _category = _all;
  int _focus = 0;
  final Map<String, InstalledVersion?> _installed = {};

  // The open app's page.
  StoreApp? _app;
  StoreRelease? _release;
  bool _releaseFailed = false;
  bool _downloading = false;
  double? _progress;
  ReadyApk? _ready;
  String? _message;
  bool _messageIsError = false;
  bool _cancelDownload = false;
  int _actionFocus = 0;

  // The App lists page.
  List<String> _lists = const [];
  int _listsFocus = 0;

  double get _rowExtent => 52.r;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _gamepadNav = GamepadNavigation(
      onNavigateUp: () => _move(-1),
      onNavigateDown: () => _move(1),
      onSelectItem: _activate,
      onBack: _back,
      onPreviousTab: () => _stepCategory(-1),
      onNextTab: () => _stepCategory(1),
      onLeftBumper: () => _stepCategory(-1),
      onRightBumper: () => _stepCategory(1),
      onXButton: () => unawaited(_checkUpdates()),
      onFavorite: () => unawaited(_addApp()),
      onSettings: () => unawaited(_openLists()),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _gamepadNav.initialize();
      GamepadNavigationManager.pushLayer(
        _layerId,
        onActivate: () => _gamepadNav.activate(),
        onDeactivate: () => _gamepadNav.deactivate(),
      );
    });
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancelDownload = true;
    GamepadNavigationManager.popLayer(_layerId);
    _gamepadNav.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from Android's installer: an install that went through shows.
    if (state == AppLifecycleState.resumed) unawaited(_refreshInstalled());
  }

  Future<void> _load() async {
    await _store.noteInstalls();
    _lists = await _store.sources();
    await _store.load();
    await _refreshInstalled();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _refreshInstalled() async {
    await _store.noteInstalls();
    for (final app in _store.apps) {
      if (app.id.isNotEmpty) {
        _installed[app.id] = await _store.installed(app.id);
      }
    }
    if (mounted) setState(() {});
  }

  bool _isInstalled(StoreApp app) => _installed[app.id] != null;

  final Map<String, bool> _updates = {};

  List<String> get _categories => [
    _all,
    _installedTab,
    _updatesTab,
    ...({for (final a in _store.apps) ...a.categories}.toList()..sort()),
  ];

  List<StoreApp> get _shown => switch (_category) {
    _all => _store.apps,
    _installedTab => _store.apps.where(_isInstalled).toList(),
    _updatesTab =>
      _store.apps
          .where((a) => _updates[AppStore.releaseKey(a)] == true)
          .toList(),
    final c => _store.apps.where((a) => a.categories.contains(c)).toList(),
  };

  String _categoryLabel(String c) => switch (c) {
    _all => AppLocale.getAppsAll.getString(context),
    _installedTab => AppLocale.getAppsInstalled.getString(context),
    _updatesTab => AppLocale.getAppsUpdates.getString(context),
    AppSources.myApps => AppLocale.getAppsMyApps.getString(context),
    final other => other,
  };

  // ---- Input -------------------------------------------------------------

  bool _move(int delta) {
    switch (_mode) {
      case _Mode.list:
        final count = _shown.length;
        if (count == 0) return false;
        final next = (_focus + delta).clamp(0, count - 1);
        if (next == _focus) return false;
        setState(() => _focus = next);
        _scrollTo(next);
      case _Mode.app:
        final count = _actions.length;
        final next = (_actionFocus + delta).clamp(0, count - 1);
        if (next == _actionFocus) return false;
        setState(() => _actionFocus = next);
      case _Mode.lists:
        final count = _listsRows.length;
        final next = (_listsFocus + delta).clamp(0, count - 1);
        if (next == _listsFocus) return false;
        setState(() => _listsFocus = next);
    }
    return true;
  }

  void _scrollTo(int index) {
    if (!_scroll.hasClients) return;
    final view = _scroll.position.viewportDimension;
    final top = index * _rowExtent;
    final offset = _scroll.offset;
    double? target;
    if (top < offset) target = top;
    if (top + _rowExtent > offset + view) target = top + _rowExtent - view;
    if (target != null) {
      _scroll.animateTo(
        target.clamp(0, _scroll.position.maxScrollExtent),
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
      );
    }
  }

  void _stepCategory(int delta) {
    if (_mode != _Mode.list || _loading) return;
    final cats = _categories;
    final at = cats.indexOf(_category).clamp(0, cats.length - 1);
    final next = (at + delta) % cats.length;
    setState(() {
      _category = cats[next < 0 ? next + cats.length : next];
      _focus = 0;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _back() {
    switch (_mode) {
      case _Mode.list:
        Navigator.of(context).maybePop();
      case _Mode.app:
        _cancelDownload = true;
        setState(() {
          _mode = _Mode.list;
          _app = null;
        });
      case _Mode.lists:
        setState(() => _mode = _Mode.list);
        unawaited(_reload());
    }
  }

  void _activate() {
    switch (_mode) {
      case _Mode.list:
        final shown = _shown;
        if (_focus < shown.length) unawaited(_openApp(shown[_focus]));
      case _Mode.app:
        final actions = _actions;
        if (_actionFocus < actions.length) {
          unawaited(_runAction(actions[_actionFocus]));
        }
      case _Mode.lists:
        final rows = _listsRows;
        if (_listsFocus < rows.length) {
          unawaited(_runListsRow(rows[_listsFocus]));
        }
    }
  }

  // ---- An app's page -----------------------------------------------------

  Future<void> _openApp(StoreApp app) async {
    SfxService().playEnterSound();
    setState(() {
      _mode = _Mode.app;
      _app = app;
      _release = _store.found[AppStore.releaseKey(app)];
      _releaseFailed = false;
      _ready = null;
      _downloading = false;
      _progress = null;
      _message = null;
      _cancelDownload = false;
      _actionFocus = 0;
    });
    try {
      final release = await _store.latest(app);
      final update = await _store.updateAvailable(app, release);
      if (!mounted || _app != app) return;
      setState(() {
        _release = release;
        _updates[AppStore.releaseKey(app)] = update;
      });
    } catch (_) {
      if (!mounted || _app != app) return;
      setState(() => _releaseFailed = true);
    }
  }

  bool get _canDownload {
    final r = _release;
    final app = _app;
    return app != null &&
        r != null &&
        !app.trackOnly &&
        (r.apk?.startsWith('https://') ?? false) &&
        Platform.isAndroid;
  }

  List<_AppAction> get _actions {
    final app = _app;
    if (app == null) return const [];
    return [
      _AppAction.download,
      if (_isInstalled(app)) _AppAction.open,
      _AppAction.page,
      if (app.categories.contains(AppSources.myApps)) _AppAction.remove,
    ];
  }

  String _actionLabel(_AppAction action) {
    final app = _app!;
    switch (action) {
      case _AppAction.download:
        if (_ready != null) return AppLocale.getAppsInstall.getString(context);
        if (_downloading) {
          final p = _progress;
          final amount = p == null
              ? ''
              : p >= 0
              ? '${(p * 100).round()}%'
              : '${(-p / 1048576).round()} MB';
          return AppLocale.getAppsDownloading
              .getString(context)
              .replaceFirst('{progress}', amount);
        }
        final r = _release;
        if (r == null && !_releaseFailed) {
          return AppLocale.getAppsCheckingRelease.getString(context);
        }
        if (!_canDownload) return AppLocale.getAppsNoApk.getString(context);
        final key = !_isInstalled(app)
            ? AppLocale.getAppsDownload
            : _updates[AppStore.releaseKey(app)] == true
            ? AppLocale.getAppsUpdateTo
            : AppLocale.getAppsDownloadAgain;
        return key.getString(context).replaceFirst('{version}', r!.version);
      case _AppAction.open:
        return AppLocale.getAppsOpenApp.getString(context);
      case _AppAction.page:
        return AppLocale.getAppsReleasePage.getString(context);
      case _AppAction.remove:
        return AppLocale.getAppsRemoveMyApp.getString(context);
    }
  }

  IconData _actionIcon(_AppAction action) => switch (action) {
    _AppAction.download =>
      _ready != null
          ? Symbols.install_mobile_rounded
          : Symbols.download_rounded,
    _AppAction.open => Symbols.play_arrow_rounded,
    _AppAction.page => Symbols.open_in_new_rounded,
    _AppAction.remove => Symbols.delete_rounded,
  };

  Future<void> _runAction(_AppAction action) async {
    final app = _app;
    if (app == null) return;
    switch (action) {
      case _AppAction.download:
        if (_ready != null) return _install();
        if (_downloading || !_canDownload) return;
        await _download(app, _release!);
      case _AppAction.open:
        await AndroidService.launchPackage(app.id);
      case _AppAction.page:
        final page = _release?.page ?? app.url;
        if (page.startsWith('https://')) {
          await launchUrl(
            Uri.parse(page),
            mode: LaunchMode.externalApplication,
          );
        }
      case _AppAction.remove:
        await _store.removeCustom(app);
        if (!mounted) return;
        setState(() {
          _mode = _Mode.list;
          _app = null;
          _focus = 0;
        });
    }
  }

  void _say(String text, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _message = text;
      _messageIsError = error;
    });
  }

  Future<void> _download(StoreApp app, StoreRelease release) async {
    setState(() {
      _downloading = true;
      _progress = null;
      _message = null;
      _cancelDownload = false;
    });
    var lastShown = 0.0;
    try {
      final ready = await _store.download(
        app,
        release,
        cancelled: () => _cancelDownload || !mounted || _app != app,
        progress: (p) {
          if ((p - lastShown).abs() < 0.02 && p >= 0) return;
          lastShown = p;
          if (mounted && _app == app) setState(() => _progress = p);
        },
      );
      if (!mounted || _app != app) {
        if (await ready.file.exists()) await ready.file.delete();
        return;
      }
      setState(() {
        _downloading = false;
        _ready = ready;
        _actionFocus = 0;
      });
      await _install();
    } on ApkProblemException catch (e) {
      if (!mounted || _app != app) return;
      setState(() => _downloading = false);
      _say(_problemText(e), error: true);
    } catch (_) {
      if (!mounted || _app != app) return;
      setState(() => _downloading = false);
      _say(AppLocale.getAppsDownloadFailed.getString(context), error: true);
    }
  }

  String _problemText(ApkProblemException e) {
    final key = switch (e.problem) {
      ApkProblem.invalid => AppLocale.getAppsProblemInvalid,
      ApkProblem.unsigned => AppLocale.getAppsProblemUnsigned,
      ApkProblem.self => AppLocale.getAppsProblemSelf,
      ApkProblem.older => AppLocale.getAppsProblemOlder,
      ApkProblem.signer => AppLocale.getAppsProblemSigner,
      ApkProblem.wrongPackage => AppLocale.getAppsProblemWrong,
    };
    return key
        .getString(context)
        .replaceFirst('{package}', e.packageName ?? '');
  }

  Future<void> _install() async {
    final app = _app;
    final release = _release;
    final ready = _ready;
    if (app == null || release == null || ready == null) return;
    if (!await PermissionService.hasInstallPermission()) {
      final granted = await PermissionService.requestInstallPermission();
      if (!mounted) return;
      if (!granted) {
        _say(AppLocale.getAppsAllowInstalls.getString(context), error: true);
        return;
      }
    }
    try {
      final known = await _store.install(app, release, ready);
      if (!mounted) return;
      setState(() => _app = known);
      _say(AppLocale.getAppsFinishInstall.getString(context));
    } on PlatformException {
      if (!mounted) return;
      _say(AppLocale.getAppsAllowInstalls.getString(context), error: true);
    }
  }

  // ---- Updates, adding, lists --------------------------------------------

  Future<void> _checkUpdates() async {
    if (_loading || _checking || _mode != _Mode.list) return;
    setState(() => _checking = true);
    for (final app in _store.apps.where(_isInstalled)) {
      try {
        final release = await _store.latest(app);
        _updates[AppStore.releaseKey(app)] = await _store.updateAvailable(
          app,
          release,
        );
      } catch (_) {
        // An app whose source can't be read keeps its last state.
      }
    }
    if (!mounted) return;
    setState(() {
      _checking = false;
      _category = _updatesTab;
      _focus = 0;
    });
  }

  Future<void> _addApp() async {
    if (_loading || _mode != _Mode.list) return;
    final address = await CollectionNameDialog.show(
      context,
      title: AppLocale.getAppsAddAppTitle.getString(context),
      initialValue: '',
      confirmLabel: AppLocale.getAppsAddApp.getString(context),
      hintText: AppLocale.getAppsAddAppHint.getString(context),
    );
    if (address == null || !mounted) return;
    final entry = AppSources.customEntry(address);
    if (entry == null) {
      _sayInList(AppLocale.getAppsAddFailed.getString(context));
      return;
    }
    if (_store.apps.any((a) => a.url == entry['url'])) {
      _sayInList(
        AppLocale.getAppsAlreadyListed
            .getString(context)
            .replaceFirst('{name}', '${entry['name']}'),
      );
      return;
    }
    setState(() => _checking = true);
    try {
      final app = await _store.addCustom(address);
      if (!mounted) return;
      setState(() {
        _checking = false;
        _category = AppSources.myApps;
        _focus = 0;
      });
      if (app != null) await _openApp(app);
    } catch (_) {
      if (!mounted) return;
      setState(() => _checking = false);
      _sayInList(AppLocale.getAppsAddFailed.getString(context));
    }
  }

  String? _listNote;

  void _sayInList(String text) {
    if (!mounted) return;
    setState(() => _listNote = text);
  }

  Future<void> _openLists() async {
    if (_loading || _mode != _Mode.list) return;
    final lists = await _store.sources();
    if (!mounted) return;
    setState(() {
      _lists = lists;
      _listsFocus = 0;
      _mode = _Mode.lists;
      _listNote = null;
    });
  }

  List<(_ListsAction, String?)> get _listsRows => [
    for (final url in _lists) (_ListsAction.remove, url),
    (_ListsAction.add, null),
    if (!_lists.contains(AppSources.emulationPack)) (_ListsAction.pack, null),
  ];

  Future<void> _runListsRow((_ListsAction, String?) row) async {
    switch (row.$1) {
      case _ListsAction.remove:
        await _store.removeSource(row.$2!);
      case _ListsAction.add:
        final url = await CollectionNameDialog.show(
          context,
          title: AppLocale.getAppsAddList.getString(context),
          initialValue: '',
          confirmLabel: AppLocale.getAppsAddList.getString(context),
          hintText: AppLocale.getAppsListHint.getString(context),
        );
        if (url == null || !mounted) return;
        final added = await _store.addSource(url);
        if (!mounted) return;
        if (!added) {
          _sayInList(AppLocale.getAppsBadList.getString(context));
          return;
        }
      case _ListsAction.pack:
        await _store.addSource(AppSources.emulationPack);
    }
    final lists = await _store.sources();
    if (!mounted) return;
    setState(() {
      _lists = lists;
      _listsFocus = _listsFocus.clamp(0, _listsRows.length - 1);
      _listNote = null;
    });
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    await _load();
  }

  // ---- Drawing -----------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: _mode == _Mode.list,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        backgroundColor: scheme.surface,
        body: SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(20.r, 14.r, 20.r, 10.r),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(context),
                SizedBox(height: 10.r),
                Expanded(
                  child: _loading
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const CircularProgressIndicator(),
                              SizedBox(height: 12.r),
                              Text(
                                AppLocale.getAppsLoading.getString(context),
                                style: TextStyle(
                                  fontSize: 13.r,
                                  color: scheme.onSurface,
                                ),
                              ),
                            ],
                          ),
                        )
                      : switch (_mode) {
                          _Mode.lists => _buildLists(context),
                          _ => Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(flex: 5, child: _buildList(context)),
                              SizedBox(width: 16.r),
                              Expanded(flex: 6, child: _buildDetail(context)),
                            ],
                          ),
                        },
                ),
                SizedBox(height: 8.r),
                _buildFooter(context),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final cats = _loading ? const <String>[] : _categories;
    return Row(
      children: [
        Icon(Symbols.storefront_rounded, size: 26.r, color: scheme.primary),
        SizedBox(width: 10.r),
        Text(
          _mode == _Mode.lists
              ? AppLocale.getAppsLists.getString(context)
              : AppLocale.getApps.getString(context),
          style: TextStyle(
            fontSize: 20.r,
            fontWeight: FontWeight.w800,
            color: scheme.onSurface,
          ),
        ),
        SizedBox(width: 16.r),
        if (_mode != _Mode.lists)
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final c in cats)
                    Padding(
                      padding: EdgeInsets.only(right: 6.r),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16.r),
                        onTap: _mode == _Mode.list
                            ? () => setState(() {
                                _category = c;
                                _focus = 0;
                              })
                            : null,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: 12.r,
                            vertical: 5.r,
                          ),
                          decoration: BoxDecoration(
                            color: c == _category
                                ? scheme.primary
                                : scheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(16.r),
                          ),
                          child: Text(
                            _categoryLabel(c),
                            style: TextStyle(
                              fontSize: 12.r,
                              fontWeight: FontWeight.w700,
                              color: c == _category
                                  ? scheme.onPrimary
                                  : scheme.onSurface,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          )
        else
          const Spacer(),
        if (_checking)
          SizedBox(
            width: 18.r,
            height: 18.r,
            child: const CircularProgressIndicator(strokeWidth: 2),
          ),
      ],
    );
  }

  Widget _buildList(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shown = _shown;
    final failed = _store.failedLists.length;
    final note = [
      ?_listNote,
      if (failed > 0)
        AppLocale.getAppsListsFailed
            .getString(context)
            .replaceFirst('{count}', '$failed'),
    ].join(' ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          AppLocale.getAppsCount
              .getString(context)
              .replaceFirst('{count}', '${shown.length}')
              .replaceFirst('{lists}', '${_lists.length}'),
          style: TextStyle(
            fontSize: 11.r,
            color: scheme.onSurface.withValues(alpha: 0.6),
          ),
        ),
        if (note.isNotEmpty)
          Text(
            note,
            style: TextStyle(fontSize: 11.r, color: scheme.error),
          ),
        SizedBox(height: 6.r),
        Expanded(
          child: shown.isEmpty
              ? Center(
                  child: Text(
                    AppLocale.getAppsEmpty.getString(context),
                    style: TextStyle(
                      fontSize: 13.r,
                      color: scheme.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                )
              : ListView.builder(
                  controller: _scroll,
                  itemExtent: _rowExtent,
                  itemCount: shown.length,
                  itemBuilder: (context, i) {
                    final app = shown[i];
                    final selected = i == _focus && _mode == _Mode.list;
                    final open = _mode == _Mode.app && _app?.url == app.url;
                    final update = _updates[AppStore.releaseKey(app)] == true;
                    final badge = update
                        ? AppLocale.getAppsUpdateBadge.getString(context)
                        : _isInstalled(app)
                        ? AppLocale.getAppsInstalled.getString(context)
                        : null;
                    return Padding(
                      padding: EdgeInsets.only(bottom: 4.r),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10.r),
                        onTap: () {
                          setState(() => _focus = i);
                          unawaited(_openApp(app));
                        },
                        child: Container(
                          padding: EdgeInsets.symmetric(horizontal: 12.r),
                          decoration: BoxDecoration(
                            color: selected || open
                                ? scheme.primary
                                : scheme.surfaceContainerHighest.withValues(
                                    alpha: 0.6,
                                  ),
                            borderRadius: BorderRadius.circular(10.r),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      app.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13.r,
                                        fontWeight: FontWeight.w700,
                                        color: selected || open
                                            ? scheme.onPrimary
                                            : scheme.onSurface,
                                      ),
                                    ),
                                    if (app.author.isNotEmpty)
                                      Text(
                                        app.author,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 10.r,
                                          color:
                                              (selected || open
                                                      ? scheme.onPrimary
                                                      : scheme.onSurface)
                                                  .withValues(alpha: 0.7),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              if (badge != null)
                                Container(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: 8.r,
                                    vertical: 2.r,
                                  ),
                                  decoration: BoxDecoration(
                                    color: update
                                        ? scheme.tertiary
                                        : scheme.secondaryContainer,
                                    borderRadius: BorderRadius.circular(8.r),
                                  ),
                                  child: Text(
                                    badge,
                                    style: TextStyle(
                                      fontSize: 10.r,
                                      fontWeight: FontWeight.w700,
                                      color: update
                                          ? scheme.onTertiary
                                          : scheme.onSecondaryContainer,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildDetail(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shown = _shown;
    final app =
        _app ??
        (_focus < shown.length && shown.isNotEmpty ? shown[_focus] : null);
    if (app == null) return const SizedBox.shrink();
    final have = _installed[app.id];
    final release = _app == null ? null : _release;
    return Container(
      padding: EdgeInsets.all(16.r),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(14.r),
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              app.name,
              style: TextStyle(
                fontSize: 18.r,
                fontWeight: FontWeight.w800,
                color: scheme.onSurface,
              ),
            ),
            if (app.author.isNotEmpty)
              Text(
                AppLocale.getAppsBy
                    .getString(context)
                    .replaceFirst('{author}', app.author),
                style: TextStyle(
                  fontSize: 12.r,
                  color: scheme.onSurface.withValues(alpha: 0.7),
                ),
              ),
            SizedBox(height: 8.r),
            if (app.about.isNotEmpty)
              Text(
                app.about.trim(),
                style: TextStyle(fontSize: 12.r, color: scheme.onSurface),
              ),
            SizedBox(height: 8.r),
            Text(
              have == null
                  ? AppLocale.getAppsNotInstalled.getString(context)
                  : AppLocale.getAppsInstalledVersion
                        .getString(context)
                        .replaceFirst(
                          '{version}',
                          have.name.isEmpty ? '${have.code}' : have.name,
                        ),
              style: TextStyle(
                fontSize: 12.r,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface.withValues(alpha: 0.8),
              ),
            ),
            if (release?.apk != null)
              Text(
                Uri.parse(release!.apk!).host,
                style: TextStyle(
                  fontSize: 11.r,
                  color: scheme.onSurface.withValues(alpha: 0.6),
                ),
              ),
            if (_mode == _Mode.app) ...[
              SizedBox(height: 14.r),
              for (var i = 0; i < _actions.length; i++)
                _buildRow(
                  context,
                  icon: _actionIcon(_actions[i]),
                  label: _actionLabel(_actions[i]),
                  selected: i == _actionFocus,
                  onTap: () {
                    setState(() => _actionFocus = i);
                    unawaited(_runAction(_actions[i]));
                  },
                ),
              if (_message != null)
                Padding(
                  padding: EdgeInsets.only(top: 6.r),
                  child: Text(
                    _message!,
                    style: TextStyle(
                      fontSize: 12.r,
                      color: _messageIsError ? scheme.error : scheme.onSurface,
                    ),
                  ),
                ),
              if (_canDownload && _ready == null && !_downloading)
                Padding(
                  padding: EdgeInsets.only(top: 6.r),
                  child: Text(
                    AppLocale.getAppsAndroidAsks.getString(context),
                    style: TextStyle(
                      fontSize: 11.r,
                      color: scheme.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRow(
    BuildContext context, {
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.only(bottom: 6.r),
      child: InkWell(
        borderRadius: BorderRadius.circular(10.r),
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 14.r, vertical: 10.r),
          decoration: BoxDecoration(
            color: selected
                ? scheme.primary
                : scheme.surfaceContainerHighest.withValues(alpha: 0.7),
            borderRadius: BorderRadius.circular(10.r),
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: 18.r,
                color: selected ? scheme.onPrimary : scheme.onSurface,
              ),
              SizedBox(width: 10.r),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.r,
                    fontWeight: FontWeight.w700,
                    color: selected ? scheme.onPrimary : scheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLists(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final rows = _listsRows;
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 620.r),
        child: ListView(
          children: [
            Text(
              AppLocale.getAppsListsIntro.getString(context),
              style: TextStyle(
                fontSize: 12.r,
                color: scheme.onSurface.withValues(alpha: 0.75),
              ),
            ),
            if (_listNote != null)
              Padding(
                padding: EdgeInsets.only(top: 6.r),
                child: Text(
                  _listNote!,
                  style: TextStyle(fontSize: 12.r, color: scheme.error),
                ),
              ),
            SizedBox(height: 12.r),
            for (var i = 0; i < rows.length; i++)
              _buildRow(
                context,
                icon: switch (rows[i].$1) {
                  _ListsAction.remove => Symbols.remove_circle_rounded,
                  _ListsAction.add => Symbols.add_rounded,
                  _ListsAction.pack => Symbols.playlist_add_rounded,
                },
                label: switch (rows[i].$1) {
                  _ListsAction.remove =>
                    '${AppLocale.getAppsRemoveList.getString(context)}  '
                        '${rows[i].$2!.replaceFirst('https://', '')}',
                  _ListsAction.add => AppLocale.getAppsAddList.getString(
                    context,
                  ),
                  _ListsAction.pack =>
                    AppLocale.getAppsAddEmulationPack.getString(context),
                },
                selected: i == _listsFocus,
                onTap: () {
                  setState(() => _listsFocus = i);
                  unawaited(_runListsRow(rows[i]));
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFooter(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final inList = _mode == _Mode.list && !_loading;
    return Wrap(
      alignment: WrapAlignment.end,
      spacing: 8.r,
      runSpacing: 6.r,
      children: [
        GamepadControl(
          iconPath: 'assets/images/gamepad/Xbox_B_button.png',
          label: AppLocale.hintBack.getString(context),
          onTap: _back,
          backgroundColor: scheme.tertiaryFixed,
          textColor: scheme.onTertiaryFixed,
        ),
        if (inList) ...[
          GamepadControl(
            iconPath: 'assets/images/gamepad/Xbox_X_button.png',
            label: AppLocale.getAppsCheckUpdates.getString(context),
            onTap: () => unawaited(_checkUpdates()),
            backgroundColor: scheme.secondary,
            textColor: scheme.onSecondary,
          ),
          GamepadControl(
            iconPath: 'assets/images/gamepad/Xbox_Y_button.png',
            label: AppLocale.getAppsAddApp.getString(context),
            onTap: () => unawaited(_addApp()),
            backgroundColor: scheme.secondary,
            textColor: scheme.onSecondary,
          ),
          GamepadControl(
            iconPath: 'assets/images/gamepad/Xbox_Menu_button.png',
            label: AppLocale.getAppsLists.getString(context),
            onTap: () => unawaited(_openLists()),
            backgroundColor: scheme.secondary,
            textColor: scheme.onSecondary,
          ),
        ],
        GamepadControl(
          iconPath: 'assets/images/gamepad/Xbox_A_button.png',
          label: AppLocale.hintSelect.getString(context),
          onTap: _activate,
          textColor: scheme.onTertiary,
          backgroundColor: scheme.tertiary,
        ),
      ],
    );
  }
}
