import 'dart:convert';

import 'package:neostation/services/get_apps/app_sources.dart';
import 'package:test/test.dart';

void main() {
  group('parse', () {
    test('reads an Obtainium export with string settings', () {
      final apps = AppSources.parse(
        jsonEncode({
          'apps': [
            {
              'id': 'org.ppsspp.ppsspp',
              'url': 'https://github.com/hrydgard/ppsspp',
              'name': 'PPSSPP',
              'author': 'hrydgard',
              'overrideSource': 'GitHub',
              'categories': ['Emulator'],
              'additionalSettings': jsonEncode({
                'apkFilterRegEx': 'gold',
                'invertAPKFilter': true,
                'requestHeader': [
                  {'requestHeader': 'User-Agent: test'},
                ],
              }),
            },
            {'name': 'no url'},
          ],
        }),
      );
      expect(apps, hasLength(1));
      final app = apps.single;
      expect(app.id, 'org.ppsspp.ppsspp');
      expect(app.kind, 'GitHub');
      expect(app.categories, ['Emulator']);
      expect(app.apkFilter, 'gold');
      expect(app.invertFilter, isTrue);
      expect(app.headers, [('User-Agent', 'test')]);
    });

    test('the built-in nightly entry parses', () {
      final app = AppSources.parse(AppSources.builtIn).single;
      expect(app.id, 'com.retroarch.aarch64');
      expect(app.kind, 'HTML');
      expect(
        AppSources.version(
          app,
          'https://x/2026-12-01-RetroArch_aarch64.apk',
        ),
        '2026-12-01',
      );
    });
  });

  test('listUrl turns a GitHub file page into its raw file', () {
    expect(
      AppSources.listUrl('github.com/a/b/blob/main/list.json'),
      'https://raw.githubusercontent.com/a/b/main/list.json',
    );
    expect(AppSources.listUrl('http://x.com/list.json'), isNull);
    expect(AppSources.listUrl('not a url'), isNull);
  });

  test('customEntry understands GitHub, F-Droid and plain pages', () {
    final gh = AppSources.customEntry('github.com/owner/app/releases')!;
    expect(gh['url'], 'https://github.com/owner/app');
    expect(gh['overrideSource'], 'GitHub');
    final fd = AppSources.customEntry(
      'https://f-droid.org/packages/org.example.app/',
    )!;
    expect(fd['id'], 'org.example.app');
    final page = AppSources.customEntry('example.com/download')!;
    expect(page['overrideSource'], 'HTML');
    expect(AppSources.customEntry(''), isNull);
    expect(AppSources.customEntry('github.com/only'), isNull);
  });

  test('pickApk prefers this device ABI, then a universal APK', () {
    const files = [
      ('app-armeabi-v7a.apk', 'v7'),
      ('app-arm64-v8a.apk', 'v8'),
      ('app-universal.apk', 'all'),
      ('notes.txt', 'txt'),
    ];
    expect(AppSources.pickApk(files, abis: ['arm64-v8a']), 'v8');
    expect(AppSources.pickApk(files, abis: ['x86_64']), 'all');
    expect(AppSources.pickApk(files, filter: 'universal'), 'all');
    expect(
      AppSources.pickApk(files, filter: 'arm', invert: true),
      'all',
    );
    expect(AppSources.pickApk(const [('a.zip', 'z')]), isNull);
  });

  test('links resolve against the page and keep https only', () {
    const html =
        '<a href="/files/a.apk">A</a> <a href="http://x/b.apk">B</a> '
        '<script>"https:\\/\\/cdn.x\\/c.apk"</script>';
    final base = 'https://site.org/dl/';
    expect(AppSources.links(html, base).map((l) => l.$1), [
      'https://site.org/files/a.apk',
    ]);
    expect(
      AppSources.links(html, base, outsideTags: true).map((l) => l.$1),
      contains('https://cdn.x/c.apk'),
    );
  });

  test('order sorts numbers naturally, newest last', () {
    expect(
      AppSources.order(['v1.10.apk', 'v1.9.apk', 'v1.2.apk']),
      ['v1.2.apk', 'v1.9.apk', 'v1.10.apk'],
    );
  });

  test('newer compares version numbers in turn', () {
    expect(AppSources.newer('v2.1', '2.0.3-abc'), isTrue);
    expect(AppSources.newer('1.17.1', '1.17.1'), isFalse);
    expect(AppSources.newer('1.17', '1.17.1'), isFalse);
    expect(AppSources.newer('nightly', '1.0'), isFalse);
  });
}
