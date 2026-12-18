import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localization/flutter_localization.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/app_locale.dart';
import '../../services/android_service.dart';
import '../../services/gamepad/gamepad_navigation_manager.dart';
import '../../services/sfx_service.dart';
import '../../models/sync_models.dart';
import '../../sync/providers/syncthing_provider.dart';
import '../../sync/sync_manager.dart';
import '../../utils/gamepad_nav.dart';
import '../../widgets/tv_directory_picker.dart';
import '../app_screen.dart';

/// The Saves tab while Syncthing owns save sync (NeoSlot, in place of
/// NeoSync): the Syncthing folder, Sync Now, and the Syncthing app.
class SyncthingContent extends StatefulWidget {
  const SyncthingContent({super.key, this.onBack});

  final VoidCallback? onBack;

  @override
  State<SyncthingContent> createState() => _SyncthingContentState();
}

class _SyncthingContentState extends State<SyncthingContent> {
  static const _layerId = 'syncthing_content';
  static const _rows = 3;
  late final GamepadNavigation _gamepadNav;
  int _selected = 0;
  String? _syncthingApp;
  String? _message;

  SyncthingSyncProvider? get _provider =>
      SyncManager.instance.provider(SyncthingSyncProvider.kProviderId)
          as SyncthingSyncProvider?;

  @override
  void initState() {
    super.initState();
    _gamepadNav = GamepadNavigation(
      onNavigateUp: () => _move(-1),
      onNavigateDown: () => _move(1),
      onSelectItem: _activate,
      onBack: () => widget.onBack?.call(),
      onPreviousTab: AppNavigation.previousTab,
      onNextTab: AppNavigation.nextTab,
      onLeftBumper: AppNavigation.previousTab,
      onRightBumper: AppNavigation.nextTab,
      allowRepeat: false,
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
    unawaited(_findSyncthingApp());
  }

  @override
  void dispose() {
    GamepadNavigationManager.popLayer(_layerId);
    _gamepadNav.dispose();
    super.dispose();
  }

  Future<void> _findSyncthingApp() async {
    if (!Platform.isAndroid) return;
    for (final package in SyncthingSyncProvider.syncthingPackages) {
      if (await AndroidService.isPackageInstalled(package)) {
        if (mounted) setState(() => _syncthingApp = package);
        return;
      }
    }
  }

  bool _move(int delta) {
    final next = (_selected + delta).clamp(0, _rows - 1);
    if (next == _selected) return false;
    setState(() => _selected = next);
    return true;
  }

  void _activate() {
    switch (_selected) {
      case 0:
        unawaited(_chooseFolder());
      case 1:
        unawaited(_syncNow());
      case 2:
        unawaited(_openSyncthing());
    }
  }

  Future<void> _chooseFolder() async {
    final provider = _provider;
    if (provider == null) return;
    final path = await TvDirectoryPicker.pickDirectory(
      context,
      dialogTitle: AppLocale.syncthingChooseFolder.getString(context),
      initialDirectory: provider.folder,
    );
    if (path == null || !mounted) return;
    await provider.setFolder(path);
    if (mounted) setState(() => _message = null);
  }

  Future<void> _syncNow() async {
    final provider = _provider;
    if (provider == null) return;
    if (provider.folder == null) {
      await _chooseFolder();
      return;
    }
    final result = await provider.fullSync();
    if (!mounted) return;
    setState(() => _message = result.success ? null : result.message);
  }

  Future<void> _openSyncthing() async {
    final app = _syncthingApp;
    if (app != null && await AndroidService.launchPackage(app)) return;
    await launchUrl(
      Uri.parse('https://syncthing.net/downloads/'),
      mode: LaunchMode.externalApplication,
    );
  }

  @override
  Widget build(BuildContext context) {
    context.watch<SyncManager>();
    final provider = _provider;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final folder = provider?.folder;
    final missing =
        folder != null && provider?.status == SyncProviderStatus.error;
    final lastSync = provider?.lastSync;
    final status = provider?.busy == true
        ? AppLocale.syncthingSyncing.getString(context)
        : lastSync == null
        ? AppLocale.syncthingNeverSynced.getString(context)
        : AppLocale.syncthingLastSync
              .getString(context)
              .replaceFirst(
                '{time}',
                TimeOfDay.fromDateTime(lastSync).format(context),
              )
              .replaceFirst('{count}', '${provider?.lastCopied ?? 0}');

    Widget row(int index, IconData icon, String label, VoidCallback onTap) {
      final selected = index == _selected;
      return Padding(
        padding: EdgeInsets.only(bottom: 10.r),
        child: InkWell(
          borderRadius: BorderRadius.circular(12.r),
          onTap: () {
            SfxService().playEnterSound();
            setState(() => _selected = index);
            onTap();
          },
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: 16.r, vertical: 12.r),
            decoration: BoxDecoration(
              color: selected
                  ? scheme.primary
                  : scheme.surfaceContainerHighest.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(12.r),
            ),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 20.r,
                  color: selected ? scheme.onPrimary : scheme.onSurface,
                ),
                SizedBox(width: 12.r),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 14.r,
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

    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 520.r),
        child: SingleChildScrollView(
          padding: EdgeInsets.all(24.r),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Symbols.sync_rounded, size: 28.r, color: scheme.primary),
                  SizedBox(width: 10.r),
                  Text(
                    AppLocale.syncthingTitle.getString(context),
                    style: TextStyle(
                      fontSize: 22.r,
                      fontWeight: FontWeight.w800,
                      color: scheme.onSurface,
                    ),
                  ),
                ],
              ),
              SizedBox(height: 8.r),
              Text(
                AppLocale.syncthingIntro.getString(context),
                style: TextStyle(
                  fontSize: 13.r,
                  color: scheme.onSurface.withValues(alpha: 0.75),
                ),
              ),
              SizedBox(height: 18.r),
              Text(
                AppLocale.syncthingFolder.getString(context),
                style: TextStyle(
                  fontSize: 11.r,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurface.withValues(alpha: 0.6),
                ),
              ),
              SizedBox(height: 4.r),
              Text(
                folder ?? AppLocale.syncthingNoFolder.getString(context),
                style: TextStyle(
                  fontSize: 14.r,
                  fontWeight: FontWeight.w600,
                  color: missing ? scheme.error : scheme.onSurface,
                ),
              ),
              if (missing)
                Padding(
                  padding: EdgeInsets.only(top: 4.r),
                  child: Text(
                    AppLocale.syncthingFolderMissing.getString(context),
                    style: TextStyle(fontSize: 12.r, color: scheme.error),
                  ),
                ),
              SizedBox(height: 4.r),
              Text(
                _message ?? status,
                style: TextStyle(
                  fontSize: 12.r,
                  color: _message != null
                      ? scheme.error
                      : scheme.onSurface.withValues(alpha: 0.6),
                ),
              ),
              SizedBox(height: 18.r),
              row(
                0,
                Symbols.folder_open_rounded,
                AppLocale.syncthingChooseFolder.getString(context),
                () => unawaited(_chooseFolder()),
              ),
              row(
                1,
                Symbols.sync_rounded,
                AppLocale.syncthingSyncNow.getString(context),
                () => unawaited(_syncNow()),
              ),
              row(
                2,
                Symbols.open_in_new_rounded,
                (_syncthingApp != null
                        ? AppLocale.syncthingOpenApp
                        : AppLocale.syncthingGetApp)
                    .getString(context),
                () => unawaited(_openSyncthing()),
              ),
              SizedBox(height: 8.r),
              Text(
                AppLocale.syncthingHowTo.getString(context),
                style: TextStyle(
                  fontSize: 12.r,
                  color: scheme.onSurface.withValues(alpha: 0.6),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
