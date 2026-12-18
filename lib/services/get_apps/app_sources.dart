import 'dart:convert';

/// An Obtainium HTML source's intermediate page: which link leads on.
class StoreLink {
  const StoreLink({
    required this.filter,
    required this.byText,
    required this.lastSegment,
    required this.reverse,
    required this.skipSort,
  });

  final String filter;
  final bool byText;
  final bool lastSegment;
  final bool reverse;
  final bool skipSort;
}

/// One app of an Obtainium list, with the settings Get Apps follows.
class StoreApp {
  const StoreApp({
    required this.id,
    required this.name,
    required this.author,
    required this.url,
    required this.kind,
    required this.categories,
    required this.about,
    required this.apkFilter,
    required this.invertFilter,
    required this.prereleases,
    required this.titleFilter,
    required this.trackOnly,
    required this.versionPattern,
    required this.matchGroup,
    required this.versionFromPage,
    required this.linkFilter,
    required this.linksOutsideTags,
    required this.lastSegment,
    required this.reverseSort,
    required this.skipSort,
    required this.intermediate,
    required this.headers,
    required this.apkIndex,
  });

  final String id;
  final String name;
  final String author;
  final String url;

  /// Obtainium's overrideSource: GitHub, Codeberg, HTML, or empty.
  final String kind;
  final List<String> categories;
  final String about;
  final String apkFilter;
  final bool invertFilter;
  final bool prereleases;
  final String titleFilter;
  final bool trackOnly;
  final String versionPattern;
  final String matchGroup;
  final bool versionFromPage;
  final String linkFilter;
  final bool linksOutsideTags;
  final bool lastSegment;
  final bool reverseSort;
  final bool skipSort;
  final List<StoreLink> intermediate;
  final List<(String, String)> headers;
  final int apkIndex;

  /// What the app goes by: its package, or its address while an app added
  /// by address has not yet shown which package it is.
  String get key => id.isEmpty ? url : id;

  StoreApp withId(String newId) => StoreApp(
    id: newId,
    name: name,
    author: author,
    url: url,
    kind: kind,
    categories: categories,
    about: about,
    apkFilter: apkFilter,
    invertFilter: invertFilter,
    prereleases: prereleases,
    titleFilter: titleFilter,
    trackOnly: trackOnly,
    versionPattern: versionPattern,
    matchGroup: matchGroup,
    versionFromPage: versionFromPage,
    linkFilter: linkFilter,
    linksOutsideTags: linksOutsideTags,
    lastSegment: lastSegment,
    reverseSort: reverseSort,
    skipSort: skipSort,
    intermediate: intermediate,
    headers: headers,
    apkIndex: apkIndex,
  );
}

/// An app's newest release: its version, APK (null: only tracked) and page.
class StoreRelease {
  const StoreRelease(this.version, this.apk, this.page);

  final String version;
  final String? apk;
  final String page;
}

/// Get Apps' parts that need no Android or network: Obtainium lists, the
/// APK a release offers this device, versions and page links.
abstract final class AppSources {
  /// The Obtainium Emulation Pack, the list Get Apps follows by default.
  static const emulationPack =
      'https://raw.githubusercontent.com/RJNY/Obtainium-Emulation-Pack/main/'
      'obtainium-emulation-pack-latest.json';

  /// The category of the apps the player added by their address.
  static const myApps = 'My apps';

  /// RetroArch's nightly build, always offered: the Android releases up to
  /// 1.22.2 are built without the network command interface, the nightly
  /// has it. Its dated files give the version; the newest sorts last.
  static const nightlyPage = 'https://buildbot.libretro.com/nightly/android/';
  static const nightlyApk = '${nightlyPage}RetroArch_aarch64.apk';

  static String get builtIn => jsonEncode([
    {
      'id': 'com.retroarch.aarch64',
      'url': nightlyPage,
      'author': 'buildbot.libretro.com',
      'name': 'RetroArch Nightly (AArch64)',
      'overrideSource': 'HTML',
      'categories': ['Emulator'],
      'additionalSettings': jsonEncode({
        'about':
            "RetroArch's daily build. Installs over a RetroArch from "
            'retroarch.com and keeps its settings',
        'customLinkFilterRegex': r'/\d{4}-\d{2}-\d{2}-RetroArch_aarch64\.apk$',
        'versionExtractionRegEx': r'(\d{4}-\d{2}-\d{2})-RetroArch',
        'matchGroupToUse': r'$1',
        'sortByLastLinkSegment': true,
      }),
    },
  ]);

  /// A list's address; GitHub's page of a file becomes its raw file. Null
  /// when it is no https address.
  static String? listUrl(String raw) {
    final text = raw.trim();
    final url = text.startsWith('http://') || text.startsWith('https://')
        ? text
        : 'https://$text';
    if (!url.startsWith('https://')) return null;
    final m = RegExp(
      r'^https://github\.com/([^/]+)/([^/]+)/blob/(.+)$',
    ).firstMatch(url);
    final fixed = m != null
        ? 'https://raw.githubusercontent.com/${m[1]}/${m[2]}/${m[3]}'
        : url;
    final valid = RegExp(
      r'^https://[\w.-]+\.[a-z]{2,}(/\S*)?$',
      caseSensitive: false,
    ).hasMatch(fixed);
    return valid ? fixed : null;
  }

  /// An app the player adds by its address, as an entry of Obtainium's
  /// format: a GitHub or Codeberg project, an F-Droid or IzzyOnDroid page,
  /// or any page with a link to the APK. Null for no address.
  static Map<String, dynamic>? customEntry(String raw) {
    final text = raw.trim();
    final url = text.startsWith('http://') || text.startsWith('https://')
        ? text
        : 'https://$text';
    if (!url.startsWith('https://') || url.contains(RegExp(r'\s'))) {
      return null;
    }
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return null;
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
    if (!RegExp(r'^[\w-]+(\.[\w-]+)+$').hasMatch(host)) return null;
    final parts = uri.pathSegments.where((p) => p.trim().isNotEmpty).toList();
    final entry = <String, dynamic>{
      'id': '',
      'author': '',
      'categories': [myApps],
      'additionalSettings': '{}',
    };
    switch (host) {
      case 'github.com' || 'codeberg.org':
        if (parts.length < 2) return null;
        entry
          ..['url'] = 'https://$host/${parts[0]}/${parts[1]}'
          ..['name'] = parts[1]
          ..['author'] = parts[0]
          ..['overrideSource'] = host == 'github.com' ? 'GitHub' : 'Codeberg';
      case 'f-droid.org' || 'apt.izzysoft.de':
        final id = parts.lastWhere(
          (p) => RegExp(r'^[A-Za-z]\w*(\.\w+)+$').hasMatch(p),
          orElse: () => '',
        );
        if (id.isEmpty) return null;
        entry
          ..['url'] = url
          ..['name'] = id
          ..['id'] = id;
      default:
        entry
          ..['url'] = url
          ..['name'] = host
          ..['overrideSource'] = 'HTML';
    }
    return entry;
  }

  /// Obtainium's export ({"apps": [...]}) or a bare array of its apps.
  /// Entries that can't be read are skipped.
  static List<StoreApp> parse(String text) {
    final decoded = jsonDecode(text.trim());
    final list = decoded is List
        ? decoded
        : (decoded is Map ? decoded['apps'] : null);
    if (list is! List) throw const FormatException('Not an Obtainium list');
    final apps = <StoreApp>[];
    for (final item in list) {
      if (item is! Map) continue;
      try {
        apps.add(_app(item.cast<String, dynamic>()));
      } catch (_) {
        // One broken entry doesn't cost the list.
      }
    }
    return apps;
  }

  static Map<String, dynamic> _settings(Map<String, dynamic> o) {
    final s = o['additionalSettings'];
    if (s is Map) return s.cast<String, dynamic>();
    if (s is String) {
      try {
        final d = jsonDecode(s);
        if (d is Map) return d.cast<String, dynamic>();
      } catch (_) {}
    }
    return const {};
  }

  static String _str(Object? v) => v is String && v != 'null' ? v : '';
  static bool _bool(Object? v) => v == true;

  static StoreApp _app(Map<String, dynamic> o) {
    final s = _settings(o);
    final raw = o['url'];
    if (raw is! String || raw.isEmpty) throw const FormatException('No url');
    final stable =
        raw.replaceFirst(RegExp(r'/+$'), '') ==
            'https://buildbot.libretro.com/stable' &&
        _str(s['customLinkFilterRegex']).contains('RetroArch_aarch64');
    final url = stable ? '${raw.replaceFirst(RegExp(r'/+$'), '')}/' : raw;
    final cats = (o['categories'] is List)
        ? (o['categories'] as List).whereType<String>().toList()
        : <String>[];
    final steps = <StoreLink>[
      if (s['intermediateLink'] is List)
        for (final step in (s['intermediateLink'] as List).whereType<Map>())
          StoreLink(
            filter: _str(step['customLinkFilterRegex']),
            byText: _bool(step['filterByLinkText']),
            lastSegment: _bool(step['sortByLastLinkSegment']),
            reverse: _bool(step['reverseSort']),
            skipSort: _bool(step['skipSort']),
          ),
    ];
    final headers = <(String, String)>[
      if (s['requestHeader'] is List)
        for (final h in (s['requestHeader'] as List).whereType<Map>())
          if (_header(_str(h['requestHeader'])) case final pair?) pair,
    ];
    final name = _str(o['name']).isNotEmpty
        ? _str(o['name'])
        : (_str(s['appName']).isNotEmpty ? _str(s['appName']) : url);
    final author = _str(o['author']).isNotEmpty
        ? _str(o['author'])
        : _str(s['appAuthor']);
    final index = o['preferredApkIndex'];
    return StoreApp(
      id: stable ? 'com.retroarch.aarch64' : _str(o['id']),
      name: name.trim(),
      author: author.trim(),
      url: url,
      kind: _str(o['overrideSource']),
      categories: cats,
      about: _str(s['about']),
      apkFilter: _str(s['apkFilterRegEx']),
      invertFilter: _bool(s['invertAPKFilter']),
      prereleases: _bool(s['includePrereleases']),
      titleFilter: _str(s['filterReleaseTitlesByRegEx']),
      trackOnly: _bool(s['trackOnly']),
      versionPattern: _str(s['versionExtractionRegEx']),
      matchGroup: _str(s['matchGroupToUse']),
      versionFromPage: _bool(s['versionExtractWholePage']),
      linkFilter: _str(s['customLinkFilterRegex']),
      linksOutsideTags: _bool(s['matchLinksOutsideATags']),
      lastSegment: _bool(s['sortByLastLinkSegment']),
      reverseSort: _bool(s['reverseSort']),
      skipSort: _bool(s['skipSort']),
      intermediate: steps,
      headers: headers,
      apkIndex: index is int ? index : 0,
    );
  }

  static (String, String)? _header(String line) {
    final at = line.indexOf(':');
    if (at <= 0) return null;
    final key = line.substring(0, at).trim();
    if (key.isEmpty) return null;
    return (key, line.substring(at + 1).trim());
  }

  static const _abiWords = {
    'arm64-v8a': ['arm64', 'aarch64', 'v8a', 'armv8'],
    'armeabi-v7a': ['armeabi', 'v7a', 'armv7', 'arm32'],
    'x86_64': ['x86_64', 'x64', 'amd64'],
    'x86': ['x86'],
  };

  static String? _abiOf(String name) {
    final n = name.toLowerCase();
    for (final e in _abiWords.entries) {
      if (e.value.any(n.contains)) return e.key;
    }
    return null;
  }

  /// The APK among a release's (name, url) files: Obtainium's filter, then
  /// this device's ABI (or a universal one), then the list's preferred index.
  static String? pickApk(
    List<(String, String)> files, {
    String filter = '',
    bool invert = false,
    int index = 0,
    List<String> abis = const [],
  }) {
    var apks = files.where((f) => f.$1.toLowerCase().endsWith('.apk')).toList();
    if (filter.isNotEmpty) {
      final r = RegExp(filter);
      apks = apks.where((f) => r.hasMatch(f.$1) != invert).toList();
    }
    if (apks.isNotEmpty && abis.isNotEmpty) {
      final fits = apks.where((f) {
        final abi = _abiOf(f.$1);
        return abi == null || abis.contains(abi);
      }).toList();
      List<(String, String)>? best;
      for (final abi in abis) {
        final match = fits.where((f) => _abiOf(f.$1) == abi).toList();
        if (match.isNotEmpty) {
          best = match;
          break;
        }
      }
      apks = best ?? fits.where((f) => _abiOf(f.$1) == null).toList();
    }
    if (apks.isEmpty) return null;
    return (index >= 0 && index < apks.length ? apks[index] : apks.first).$2;
  }

  /// The version a pattern pulls out, with Obtainium's "$1.$2" groups.
  static String? version(StoreApp app, String text) {
    if (app.versionPattern.isEmpty) return null;
    RegExpMatch? m;
    try {
      m = RegExp(app.versionPattern).firstMatch(text);
    } on FormatException {
      return null;
    }
    if (m == null) return null;
    final match = m;
    final template = app.matchGroup.isEmpty ? r'$0' : app.matchGroup;
    final out = template
        .replaceAllMapped(RegExp(r'\$(\d+)'), (g) {
          final i = int.parse(g[1]!);
          return i <= match.groupCount ? (match.group(i) ?? '') : '';
        })
        .trim();
    return out.isEmpty ? null : out;
  }

  /// A page's https links, absolute, with their text.
  static List<(String, String)> links(
    String html,
    String base, {
    bool outsideTags = false,
  }) {
    final found = <(String, String)>[];
    for (final m in RegExp(
      r'''<a\s[^>]*?href\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>''',
      caseSensitive: false,
      dotAll: true,
    ).allMatches(html)) {
      found.add((m[1]!, m[2]!.replaceAll(RegExp(r'<[^>]+>'), '').trim()));
    }
    if (outsideTags) {
      // Also addresses with escaped slashes, as scripts and JSON write them.
      for (final m in RegExp(
        r'''https?:(?:\\?/){2}[^\s"'<>\\]+(?:\\/[^\s"'<>\\]+)*''',
      ).allMatches(html)) {
        found.add((m[0]!.replaceAll(r'\/', '/'), ''));
      }
    }
    final root = Uri.parse(base);
    final seen = <String>{};
    final out = <(String, String)>[];
    for (final (href, text) in found) {
      Uri resolved;
      try {
        resolved = root.resolve(href.replaceAll('&amp;', '&'));
      } on FormatException {
        continue;
      }
      final s = resolved.toString();
      if (s.startsWith('https://') && seen.add(s)) out.add((s, text));
    }
    return out;
  }

  /// Obtainium's link order: newest last.
  static List<String> order(
    List<String> links, {
    bool lastSegment = false,
    bool reverse = false,
    bool skip = false,
  }) {
    if (skip) return reverse ? links.reversed.toList() : links;
    String key(String s) => lastSegment
        ? s.replaceFirst(RegExp(r'/+$'), '').split('/').last
        : s;
    final sorted = [...links]..sort((a, b) => _natural(key(a), key(b)));
    return reverse ? sorted.reversed.toList() : sorted;
  }

  static int _natural(String a, String b) {
    final split = RegExp(r'\d+|\D+');
    final x = split.allMatches(a).map((m) => m[0]!).toList();
    final y = split.allMatches(b).map((m) => m[0]!).toList();
    final digit = RegExp(r'^\d');
    for (var i = 0; i < x.length && i < y.length; i++) {
      final p = x[i];
      final q = y[i];
      int c;
      if (digit.hasMatch(p) && digit.hasMatch(q)) {
        final pp = p.replaceFirst(RegExp(r'^0+'), '');
        final qq = q.replaceFirst(RegExp(r'^0+'), '');
        c = pp.length.compareTo(qq.length);
        if (c == 0) c = pp.compareTo(qq);
      } else {
        c = p.compareTo(q);
      }
      if (c != 0) return c;
    }
    return x.length.compareTo(y.length);
  }

  /// Whether a release's version is past the installed one's: their numbers
  /// compared in turn ("v2.1" against "2.0.3-abc").
  static bool newer(String release, String installed) {
    List<BigInt> nums(String s) =>
        RegExp(r'\d+').allMatches(s).map((m) => BigInt.parse(m[0]!)).toList();
    final a = nums(release);
    final b = nums(installed);
    if (a.isEmpty || b.isEmpty) return false;
    for (var i = 0; i < a.length || i < b.length; i++) {
      if (i >= a.length) return false;
      if (i >= b.length) return true;
      if (a[i] != b[i]) return a[i] > b[i];
    }
    return false;
  }
}
