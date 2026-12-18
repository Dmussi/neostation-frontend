import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../logger_service.dart';
import 'app_sources.dart';

/// Why a downloaded APK can't be installed, as the native check reports it.
enum ApkProblem { invalid, unsigned, self, older, signer, wrongPackage }

class ApkProblemException implements Exception {
  const ApkProblemException(this.problem, [this.packageName]);
  final ApkProblem problem;
  final String? packageName;

  @override
  String toString() => 'ApkProblemException($problem, $packageName)';
}

/// A downloaded APK that passed the checks, ready for Android's installer.
class ReadyApk {
  const ReadyApk(this.file, this.packageName, this.versionCode);
  final File file;
  final String packageName;
  final int versionCode;
}

/// An installed app's version, as Android reports it.
class InstalledVersion {
  const InstalledVersion(this.name, this.code);
  final String name;
  final int code;
}

/// Get Apps: emulators and other Android apps installed and updated from
/// inside NeoSlot, the way Obtainium does, from JSON lists in Obtainium's
/// export format (the Obtainium Emulation Pack by default). Each app's
/// newest APK is found where its entry says: GitHub or Codeberg/Forgejo
/// releases, F-Droid or IzzyOnDroid, or a web page's links.
class AppStore {
  AppStore._();
  static final AppStore instance = AppStore._();

  static final _log = LoggerService.instance;
  static const _channel = MethodChannel('com.neogamelab.neostation/game');
  static const _prefix = 'neoslot_get_apps_';
  static const _maxList = 4 * 1024 * 1024;
  static const _maxPage = 3 * 1024 * 1024;
  static const _maxApk = 1024 * 1024 * 1024;
  static const _userAgent = 'Obtainium/1.0 (NeoSlot)';

  final http.Client _client = http.Client();
  List<String>? _abis;

  /// Every listed app after [load]; Add app and package discoveries update it.
  List<StoreApp> apps = const [];

  /// Newest releases found so far, by [releaseKey].
  final Map<String, StoreRelease> found = {};

  /// Lists that failed to load in the last [load] and had no kept copy.
  List<String> failedLists = const [];

  /// Two entries may be one app from two places (RetroArch's release and
  /// its nightly): each keeps its own newest release.
  static String releaseKey(StoreApp app) => '${app.id}|${app.url}';

  // ---- Lists -------------------------------------------------------------

  Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  Future<List<String>> sources() async {
    final saved = (await _prefs).getStringList('${_prefix}sources');
    return saved ?? const [AppSources.emulationPack];
  }

  Future<void> _setSources(List<String> list) async =>
      (await _prefs).setStringList('${_prefix}sources', list.toSet().toList());

  /// Follows the list at [raw]; false when it is no list address.
  Future<bool> addSource(String raw) async {
    final url = AppSources.listUrl(raw);
    if (url == null) return false;
    await _setSources([...await sources(), url]);
    return true;
  }

  Future<void> removeSource(String url) async =>
      _setSources([...await sources()]..remove(url));

  Future<File> _cacheFile(String url) async {
    final dir = Directory(
      p.join((await getApplicationSupportDirectory()).path, 'get-apps'),
    );
    await dir.create(recursive: true);
    final name = base64Url.encode(utf8.encode(url)).replaceAll('=', '');
    final short = name.length > 120 ? name.substring(name.length - 120) : name;
    return File(p.join(dir.path, '$short.json'));
  }

  // ---- My apps: added by their address ----------------------------------

  Future<List<Map<String, dynamic>>> _custom() async {
    final raw = (await _prefs).getString('${_prefix}custom');
    if (raw == null) return [];
    try {
      final list = jsonDecode(raw);
      if (list is List) {
        return list
            .whereType<Map>()
            .map((m) => m.cast<String, dynamic>())
            .toList();
      }
    } catch (_) {}
    return [];
  }

  Future<void> _saveCustom(List<Map<String, dynamic>> entries) async =>
      (await _prefs).setString('${_prefix}custom', jsonEncode(entries));

  Future<void> removeCustom(StoreApp app) async {
    await _saveCustom(
      (await _custom()).where((e) => e['url'] != app.url).toList(),
    );
    apps = apps.where((a) => a.url != app.url).toList();
  }

  /// An app added by address turned out to be [packageName].
  Future<StoreApp> _learnId(StoreApp app, String packageName) async {
    final entries = await _custom();
    for (final e in entries) {
      if (e['url'] == app.url) e['id'] = packageName;
    }
    await _saveCustom(entries);
    final named = app.withId(packageName);
    apps = [for (final a in apps) identical(a, app) ? named : a];
    return named;
  }

  /// Every list's apps, from the network, else the copy kept last time.
  Future<List<StoreApp>> load() async {
    final byKey = <String, StoreApp>{};
    final failed = <String>[];
    for (final url in await sources()) {
      final file = await _cacheFile(url);
      String? text;
      try {
        text = await fetch(url, _maxList);
        await file.writeAsString(text);
      } catch (e) {
        _log.w('Get Apps: list $url failed: $e');
        if (await file.exists()) text = await file.readAsString();
      }
      if (text == null) {
        failed.add(url);
        continue;
      }
      try {
        for (final app in AppSources.parse(text)) {
          byKey.putIfAbsent(app.key, () => app);
        }
      } catch (_) {
        failed.add(url);
      }
    }
    for (final app in AppSources.parse(jsonEncode(await _custom()))) {
      byKey.putIfAbsent(app.key, () => app);
    }
    for (final app in AppSources.parse(AppSources.builtIn)) {
      byKey.putIfAbsent('built-in:${app.url}', () => app);
    }
    failedLists = failed;
    apps = byKey.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return apps;
  }

  /// Adds the app at the address [raw] to My apps after finding its newest
  /// release, so a wrong address says so at once. Null: no app address.
  Future<StoreApp?> addCustom(String raw) async {
    final entry = AppSources.customEntry(raw);
    if (entry == null) return null;
    final app = AppSources.parse(jsonEncode([entry])).firstOrNull;
    if (app == null) return null;
    final release = await latest(app);
    if (release.apk == null) {
      throw const ApkProblemException(ApkProblem.invalid);
    }
    await _saveCustom([
      ...(await _custom()).where((e) => e['url'] != app.url),
      entry,
    ]);
    found[releaseKey(app)] = release;
    apps = [...apps.where((a) => a.url != app.url), app]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return app;
  }

  // ---- Network -----------------------------------------------------------

  /// Opens [url] following up to six https redirects. [headers] go only to
  /// the host the list named.
  Future<http.StreamedResponse> _open(
    String url, {
    List<(String, String)> headers = const [],
  }) async {
    if (!url.startsWith('https://')) throw const FormatException('Only https');
    final origin = Uri.parse(url);
    var current = origin;
    for (var i = 0; i < 6; i++) {
      final request = http.Request('GET', current)
        ..followRedirects = false
        ..headers['User-Agent'] = _userAgent;
      if (current.host == origin.host && current.port == origin.port) {
        for (final (k, v) in headers) {
          request.headers[k] = v;
        }
      }
      final response = await _client
          .send(request)
          .timeout(const Duration(seconds: 20));
      if (response.statusCode >= 300 && response.statusCode < 400) {
        final next = response.headers['location'];
        await response.stream.drain<void>();
        if (next == null) throw const HttpException('Redirect without a place');
        current = current.resolve(next);
        if (current.scheme != 'https') {
          throw const FormatException('Only https');
        }
        continue;
      }
      if (response.statusCode != 200) {
        await response.stream.drain<void>();
        throw HttpException('HTTP ${response.statusCode}');
      }
      return response;
    }
    throw const HttpException('Too many redirects');
  }

  Future<String> fetch(
    String url,
    int limit, {
    List<(String, String)> headers = const [],
  }) async {
    final response = await _open(url, headers: headers);
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 30),
    )) {
      if (bytes.length + chunk.length > limit) {
        throw const HttpException('Too large');
      }
      bytes.add(chunk);
    }
    return utf8.decode(bytes.takeBytes(), allowMalformed: true);
  }

  // ---- Releases ----------------------------------------------------------

  Future<List<String>> _deviceAbis() async {
    if (_abis != null) return _abis!;
    try {
      final list = await _channel.invokeListMethod<String>('getAppsAbis');
      return _abis = list ?? const [];
    } catch (_) {
      return _abis = const [];
    }
  }

  /// The app's newest release and the APK it offers this device.
  Future<StoreRelease> latest(StoreApp app) async {
    final release = await _latest(app);
    found[releaseKey(app)] = release;
    return release;
  }

  Future<StoreRelease> _latest(StoreApp app) async {
    final u = Uri.parse(app.url);
    if (u.scheme == 'https' && u.path.toLowerCase().endsWith('.apk')) {
      return StoreRelease(
        u.pathSegments.isEmpty ? 'APK' : u.pathSegments.last,
        app.url,
        app.url,
      );
    }
    final host = u.host.toLowerCase();
    final parts = u.pathSegments.where((s) => s.isNotEmpty).toList();
    final kind = app.kind.toLowerCase();
    if (kind == 'github' || host == 'github.com') {
      if (parts.length < 2) throw const FormatException('Not a repository');
      return _forge(
        app,
        'https://api.github.com/repos/${parts[0]}/${parts[1]}/releases?per_page=25',
        'https://github.com/${parts[0]}/${parts[1]}/releases',
      );
    }
    if (kind == 'codeberg' ||
        kind == 'forgejo' ||
        kind == 'gitea' ||
        host == 'codeberg.org') {
      if (parts.length < 2) throw const FormatException('Not a repository');
      return _forge(
        app,
        'https://$host/api/v1/repos/${parts[0]}/${parts[1]}/releases?limit=25',
        'https://$host/${parts[0]}/${parts[1]}/releases',
      );
    }
    if (host == 'f-droid.org' || host == 'apt.izzysoft.de') {
      return _fdroid(app, host);
    }
    if (app.url == AppSources.nightlyPage) {
      try {
        return await _html(app);
      } catch (_) {
        // The page's list may not be readable; this file is always newest.
        return const StoreRelease(
          'nightly',
          AppSources.nightlyApk,
          AppSources.nightlyPage,
        );
      }
    }
    return _html(app);
  }

  Future<StoreRelease> _forge(StoreApp app, String api, String page) async {
    final releases = jsonDecode(await fetch(api, _maxPage));
    if (releases is! List) throw const FormatException('No releases');
    final title = app.titleFilter.isEmpty ? null : RegExp(app.titleFilter);
    final abis = await _deviceAbis();
    for (final r in releases.whereType<Map>()) {
      if (r['draft'] == true) continue;
      if (r['prerelease'] == true && !app.prereleases) continue;
      final name = r['name'] is String ? r['name'] as String : '';
      if (title != null && !title.hasMatch(name)) continue;
      final assets = r['assets'] is List ? r['assets'] as List : const [];
      final files = [
        for (final a in assets.whereType<Map>())
          if (a['name'] is String && a['browser_download_url'] is String)
            (a['name'] as String, a['browser_download_url'] as String),
      ];
      final apk = AppSources.pickApk(
        files,
        filter: app.apkFilter,
        invert: app.invertFilter,
        index: app.apkIndex,
        abis: abis,
      );
      if (apk == null && !app.trackOnly) continue;
      final tag =
          r['tag_name'] is String && (r['tag_name'] as String).isNotEmpty
          ? r['tag_name'] as String
          : name;
      final htmlUrl = r['html_url'] is String ? r['html_url'] as String : page;
      return StoreRelease(AppSources.version(app, tag) ?? tag, apk, htmlUrl);
    }
    throw const FormatException('No release with an APK');
  }

  Future<StoreRelease> _fdroid(StoreApp app, String host) async {
    final segments = Uri.parse(app.url).pathSegments.where((s) => s.isNotEmpty);
    final id = app.id.isNotEmpty ? app.id : (segments.lastOrNull ?? '');
    final base = host == 'f-droid.org'
        ? 'https://f-droid.org'
        : 'https://apt.izzysoft.de/fdroid';
    final info = jsonDecode(await fetch('$base/api/v1/packages/$id', _maxPage));
    if (info is! Map || info['suggestedVersionCode'] is! int) {
      throw const FormatException('No F-Droid package');
    }
    final code = info['suggestedVersionCode'] as int;
    String? name;
    if (info['packages'] is List) {
      for (final pkg in (info['packages'] as List).whereType<Map>()) {
        if (pkg['versionCode'] == code && pkg['versionName'] is String) {
          name = pkg['versionName'] as String;
          break;
        }
      }
    }
    return StoreRelease(name ?? '$code', '$base/repo/${id}_$code.apk', app.url);
  }

  Future<StoreRelease> _html(StoreApp app) async {
    var page = app.url;
    var text = await fetch(page, _maxPage, headers: app.headers);
    for (final step in app.intermediate) {
      final filter = RegExp(step.filter);
      final links = AppSources.links(
        text,
        page,
        outsideTags: app.linksOutsideTags,
      ).where((l) => filter.hasMatch(step.byText ? l.$2 : l.$1));
      final ordered = AppSources.order(
        links.map((l) => l.$1).toList(),
        lastSegment: step.lastSegment,
        reverse: step.reverse,
        skip: step.skipSort,
      );
      if (ordered.isEmpty) throw const FormatException('No link to follow');
      page = ordered.last;
      text = await fetch(page, _maxPage, headers: app.headers);
    }
    final linkFilter = RegExp(
      app.linkFilter.isEmpty ? r'\.apk(\?|$)' : app.linkFilter,
    );
    final apkFilter = app.apkFilter.isEmpty ? null : RegExp(app.apkFilter);
    List<String> matching(bool outsideTags) =>
        AppSources.links(text, page, outsideTags: outsideTags)
            .map((l) => l.$1)
            .where(linkFilter.hasMatch)
            .where(
              (l) =>
                  apkFilter == null ||
                  apkFilter.hasMatch(l) != app.invertFilter,
            )
            .toList();
    // The page's links; when none fits, any address written on the page.
    var links = matching(app.linksOutsideTags);
    if (links.isEmpty) links = matching(true);
    final ordered = AppSources.order(
      links,
      lastSegment: app.lastSegment,
      reverse: app.reverseSort,
      skip: app.skipSort,
    );
    final apk = ordered.lastOrNull;
    if (apk == null && !app.trackOnly) {
      throw const FormatException('No APK link on the page');
    }
    final version =
        AppSources.version(app, app.versionFromPage ? text : (apk ?? '')) ??
        apk?.split('/').last ??
        '?';
    return StoreRelease(version, apk, page);
  }

  // ---- This device -------------------------------------------------------

  Future<InstalledVersion?> installed(String id) async {
    if (id.isEmpty || !Platform.isAndroid) return null;
    try {
      final info = await _channel.invokeMapMethod<String, dynamic>(
        'getAppsPackageInfo',
        {'packageName': id},
      );
      if (info == null) return null;
      return InstalledVersion(
        info['versionName'] as String? ?? '',
        (info['versionCode'] as num?)?.toInt() ?? -1,
      );
    } on PlatformException {
      return null;
    }
  }

  /// Whether [release] is newer than what is installed. An app Get Apps
  /// installed compares by the release it came from, as Obtainium does,
  /// since many apps' version names don't match their release tags.
  Future<bool> updateAvailable(StoreApp app, StoreRelease release) async {
    final have = await installed(app.id);
    if (have == null) return false;
    final prefs = await _prefs;
    final from = prefs.getString('${_prefix}from_${app.id}');
    final code = prefs.getInt('${_prefix}code_${app.id}');
    if (from != null && code == have.code) return from != release.version;
    return AppSources.newer(release.version, have.name);
  }

  /// An install Get Apps started that went through remembers its release.
  Future<void> noteInstalls() async {
    final prefs = await _prefs;
    for (final key in prefs.getKeys().where(
      (k) => k.startsWith('${_prefix}pending_'),
    )) {
      final id = key.substring('${_prefix}pending_'.length);
      final code = prefs.getInt('${_prefix}pendingcode_$id');
      if ((await installed(id))?.code == code) {
        await prefs.setString('${_prefix}from_$id', prefs.getString(key) ?? '');
        if (code != null) await prefs.setInt('${_prefix}code_$id', code);
        await prefs.remove(key);
        await prefs.remove('${_prefix}pendingcode_$id');
      }
    }
  }

  /// Downloads [release]'s APK and checks it: a real, signed APK of the
  /// expected package, not older than the installed app and from the same
  /// signer. [progress] gets 0..1, or a negative byte count without a size.
  Future<ReadyApk> download(
    StoreApp app,
    StoreRelease release, {
    required bool Function() cancelled,
    void Function(double progress)? progress,
  }) async {
    final url = release.apk;
    if (url == null) throw const ApkProblemException(ApkProblem.invalid);
    final dir = Directory(
      p.join((await getTemporaryDirectory()).path, 'get-apps'),
    );
    await dir.create(recursive: true);
    final dayAgo = DateTime.now().subtract(const Duration(days: 1));
    await for (final old in dir.list()) {
      if (old is File && (await old.lastModified()).isBefore(dayAgo)) {
        await old.delete();
      }
    }
    final file = File(
      p.join(dir.path, 'get-${DateTime.now().microsecondsSinceEpoch}.apk'),
    );
    try {
      final sameHost = Uri.parse(url).host == Uri.parse(app.url).host;
      final response = await _open(
        url,
        headers: sameHost ? app.headers : const [],
      );
      final length = response.contentLength ?? -1;
      if (length > _maxApk) throw const HttpException('Too large');
      final sink = file.openWrite();
      var total = 0;
      try {
        await for (final chunk in response.stream.timeout(
          const Duration(seconds: 60),
        )) {
          if (cancelled()) throw const HttpException('Cancelled');
          total += chunk.length;
          if (total > _maxApk) throw const HttpException('Too large');
          sink.add(chunk);
          progress?.call(length > 0 ? total / length : -total.toDouble());
        }
      } finally {
        await sink.close();
      }
      if (length >= 0 && total != length) {
        throw const HttpException('Incomplete download');
      }
      final info = await _channel.invokeMapMethod<String, dynamic>(
        'getAppsApkInfo',
        {'filePath': file.path},
      );
      final packageName = info?['packageName'] as String?;
      final error = info?['error'] as String?;
      if (info == null || error != null || packageName == null) {
        throw ApkProblemException(
          ApkProblem.values.firstWhere(
            (problem) => problem.name == error,
            orElse: () => ApkProblem.invalid,
          ),
          packageName,
        );
      }
      if (app.id.isNotEmpty && app.id != packageName) {
        throw ApkProblemException(ApkProblem.wrongPackage, packageName);
      }
      return ReadyApk(
        file,
        packageName,
        (info['versionCode'] as num?)?.toInt() ?? -1,
      );
    } catch (_) {
      if (await file.exists()) await file.delete();
      rethrow;
    }
  }

  /// Opens Android's installer for [apk]. Returns the app as it is known
  /// now (an app added by address learns its package here).
  Future<StoreApp> install(
    StoreApp app,
    StoreRelease release,
    ReadyApk apk,
  ) async {
    await _channel.invokeMethod('installApk', {'filePath': apk.file.path});
    final prefs = await _prefs;
    await prefs.setString(
      '${_prefix}pending_${apk.packageName}',
      release.version,
    );
    await prefs.setInt(
      '${_prefix}pendingcode_${apk.packageName}',
      apk.versionCode,
    );
    if (app.id.isEmpty) return _learnId(app, apk.packageName);
    return app;
  }
}
