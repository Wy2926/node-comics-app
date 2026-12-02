import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
// The plugin's platform interface lets the test exercise real vault failures.
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mangayomi/modules/webview/browser_library_store.dart';
import 'package:mangayomi/modules/webview/browser_session_store.dart';
import 'package:mangayomi/modules/webview/browser_url.dart';
import 'package:mangayomi/services/nodelane_private_storage.dart';
import 'package:image/image.dart' as image;

import 'fixtures.dart';

class _FailingStorage extends TestFlutterSecureStoragePlatform {
  _FailingStorage([Map<String, String>? seed]) : super(seed ?? {});
  bool fail = true, failRead = false;
  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) {
    if (failRead) throw PlatformException(code: 'unavailable');
    return super.read(key: key, options: options);
  }

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) async {
    if (fail) throw PlatformException(code: 'unavailable');
    await super.write(key: key, value: value, options: options);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('clip and captured frame survive tab closure, restart and a failed replacement', () async {
    final files = WebImageTestDirectory();
    await files.setUp();
    addTearDown(files.tearDown);
    final jpeg = image.encodeJpg(image.Image(width: 8, height: 6));
    const url = 'https://reader.example/chapter';
    final vault = _FailingStorage({
      BrowserLibraryStore.storageKey: jsonEncode({
        'history': [],
        'bookmarks': [
          {'url': url, 'title': 'Old bookmark', 'time': '2026-01-01'},
        ],
      }),
    })..fail = false;
    FlutterSecureStoragePlatform.instance = vault;
    final library = BrowserLibraryStore(), tabs = BrowserSessionStore();
    await library.load();
    expect(library.reading, isEmpty);
    expect(library.isBookmarked(url), isTrue);
    const anchor = {'slot': 3, 'fraction': 0.72, 'x': 0, 'y': 2980, 'page': 4};
    await library.saveReading(
      url,
      'Chapter four',
      anchor: {...anchor, 'src': 'not retained'},
      thumbnail: jpeg,
    );
    expect(library.bookmarks.single.anchor, isNull);
    expect(library.reading.single.anchor, anchor);
    final original = (await library.reading.single.thumbnail)!;
    expect(await original.readAsBytes(), jpeg);
    await tabs.save([
      {'id': 'clip', 'url': url},
    ]);
    await tabs.close('clip');
    vault.fail = true;
    await expectLater(
      library.saveReading(
        url,
        'Moved',
        anchor: {'x': 0, 'y': 1},
        thumbnail: jpeg,
      ),
      throwsA(isA<PlatformException>()),
    );
    expect(library.reading.single.anchor, anchor);
    final reopened = BrowserLibraryStore();
    await reopened.load();
    expect(reopened.reading.single.anchor, anchor);
    expect((await reopened.reading.single.thumbnail)!.path, original.path);
    expect(await original.parent.list().map((f) => f.uri).toList(), [
      original.uri,
    ]);
    expect(
      BrowserPageEntry.fromJson({
        ...reopened.reading.single.toJson(),
        'thumbnail': '../other-file',
      })?.thumbnail,
      isNull,
    );
    vault.fail = false;
    final newer = image.encodeJpg(image.Image(width: 6, height: 8));
    await reopened.saveReading(
      url,
      'Moved',
      anchor: {'x': 0, 'y': 1},
      thumbnail: Future.value(newer),
    );
    await reopened.setBookmarked('https://other.example', 'Other', true);
    expect(reopened.reading.single.anchor, {'x': 0, 'y': 1});
    final replacement = (await reopened.reading.single.thumbnail)!;
    expect(await replacement.readAsBytes(), newer);
    expect(await original.exists(), isFalse);
    await reopened.clearHistory();
    expect(await replacement.exists(), isTrue);
    await reopened.setBookmarked(url, 'Moved', false);
    expect(await replacement.exists(), isTrue);
    expect(reopened.reading.single.url, url);
    await reopened.removeReading(url);
    expect(reopened.reading, isEmpty);
    expect(await replacement.exists(), isFalse);
    await reopened.saveReading(
      url,
      'No capture',
      anchor: anchor,
      thumbnail: Future<Uint8List?>.value(null),
    );
    expect(reopened.reading.single.anchor, anchor);
    expect(reopened.reading.single.thumbnail, isNull);
    expect(reopened.isBookmarked(url), isFalse);
  });

  test('legacy positions start both lists without linking later progress, removal or thumbnail ownership', () async {
    final files = WebImageTestDirectory();
    await files.setUp();
    addTearDown(files.tearDown);
    const url = 'https://reader.example/legacy',
        id = '12345678-1234-1234-1234-123456789abc';
    const saved = {'x': 0, 'y': 17};
    final legacy = {
      'url': url,
      'title': 'Marked chapter',
      'time': '2026-01-01',
      'anchor': saved,
      'thumbnail': id,
    };
    FlutterSecureStorage.setMockInitialValues({
      BrowserLibraryStore.storageKey: jsonEncode({
        'history': [],
        'bookmarks': [legacy],
      }),
    });
    final first = BrowserLibraryStore();
    await first.load();
    final photo = (await first.reading.single.thumbnail)!;
    await photo.parent.create(recursive: true);
    await photo.writeAsBytes(image.encodeJpg(image.Image(width: 5, height: 5)));
    // Removing a legacy bookmark as the very first write still keeps its reading position.
    await first.setBookmarked(url, '', false);
    final reopened = BrowserLibraryStore();
    await reopened.load();
    expect(reopened.bookmarks, isEmpty);
    expect(reopened.reading.single.anchor, saved);
    expect(await photo.exists(), isTrue);
    await reopened.saveReading(url, 'Further on', anchor: {'x': 0, 'y': 610});
    expect(reopened.reading.single.thumbnailId, id);
    await reopened.setBookmarked(url, 'Favorite', true);
    await reopened.removeReading(url);
    final restored = BrowserLibraryStore();
    await restored.load();
    expect(restored.reading, isEmpty);
    expect(restored.bookmarks.single.title, 'Favorite');
    expect(await photo.exists(), isFalse);
  });
  test('tab snapshots recover read/write failures and round-trip twenty long histories', () async {
    final old = {'id': 'old', 'url': 'https://example.org/old', 'title': 'old'};
    final vault = _FailingStorage({
      BrowserSessionStore.storageKey: jsonEncode([old]),
    })..failRead = true;
    FlutterSecureStoragePlatform.instance = vault;
    final store = BrowserSessionStore();
    await expectLater(store.load(), throwsA(isA<PlatformException>()));
    await expectLater(store.save([]), throwsA(isA<PlatformException>()));
    vault.failRead = false;
    await store.load();
    await expectLater(store.close('old'), throwsA(isA<PlatformException>()));
    await expectLater(
      store.createTab(url: 'https://example.org/old'),
      throwsA(isA<PlatformException>()),
    );
    expect(store.entries.single['id'], 'old');
    vault.fail = false;
    final entries = [
      for (var i = 0; i < 20; i++)
        {
          'id': 't$i',
          'url': 'https://example.org/$i',
          'active': i == 19,
          'y': 732,
          'history': [
            for (var j = 0; j < 20; j++)
              'https://example.org/$i/$j?q=${'x' * 1100}',
          ],
        },
    ];
    await store.save(entries);
    expect(await store.createTab(), isNull);
    final reopened = BrowserSessionStore();
    await reopened.load();
    expect(reopened.entries.last['history'], entries.last['history']);
    await reopened.close('t19');
    await reopened.undoClose();
    expect(reopened.entries.length, 20);
    expect(reopened.entries.last['y'], 732);
    expect(
      reopened.entries.where((e) => e['active'] == true).single['id'],
      't19',
    );
  });

  test(
    'six packaged logos and website ICO files decode without a network service',
    () async {
      expect(BrowserSearchEngine.values.length, greaterThanOrEqualTo(6));
      for (final engine in BrowserSearchEngine.values) {
        final data = await rootBundle.load(engine.logoAsset);
        final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
        final frame = await codec.getNextFrame();
        expect(frame.image.width, greaterThan(0));
        frame.image.dispose();
        codec.dispose();
      }
      final ico = image.encodeIco(image.Image(width: 32, height: 32));
      final codec = await ui.instantiateImageCodec(ico);
      final frame = await codec.getNextFrame();
      expect(frame.image.width, 32);
      frame.image.dispose();
      codec.dispose();
    },
  );

  test(
    'favicon metadata persists and old or unsafe values use the site origin',
    () async {
      final store = BrowserLibraryStore();
      await store.visit(
        'https://example.org/read',
        'Read',
        iconUrl: 'https://cdn.example.org/icon.png',
      );
      await store.setBookmarked(
        'https://example.org/read',
        'Read',
        true,
        iconUrl: store.history.single.iconUrl,
      );
      final restored = BrowserLibraryStore();
      await restored.load();
      expect(
        restored.history.single.faviconUrl,
        'https://cdn.example.org/icon.png',
      );
      expect(
        restored.bookmarks.single.iconUrl,
        restored.history.single.iconUrl,
      );
      for (final icon in [
        null,
        'file:///private/icon',
        'https://user:secret@example.org/icon',
      ]) {
        final entry = BrowserPageEntry.fromJson({
          'url': 'https://example.org:8443/read?q=chapter',
          'title': 'Old',
          'time': '2026-11-14',
          'iconUrl': icon,
        })!;
        expect(entry.faviconUrl, 'https://example.org:8443/favicon.ico');
        expect(entry.toJson().containsKey('iconUrl'), isFalse);
      }
      store.dispose();
      restored.dispose();
    },
  );

  test('omnibox distinguishes addresses, queries and unsafe inputs', () {
    for (final input in [
      ' example.org/read ',
      'localhost:8080/a',
      '[::1]:8080/a',
    ]) {
      expect(resolveBrowserInput(input), 'https://${input.trim()}');
    }
    expect(
      resolveBrowserInput('https://example.org/read'),
      'https://example.org/read',
    );
    expect(
      resolveBrowserInput('http://127.0.0.1:8080/a'),
      'http://127.0.0.1:8080/a',
    );
    for (final engine in BrowserSearchEngine.values) {
      final uri = Uri.parse(
        resolveBrowserInput(' 漫画 & a+b #1 ', engine: engine)!,
      );
      expect(uri.host, engine.host);
      expect(uri.queryParameters, {engine.parameter: '漫画 & a+b #1'});
    }
    expect(Uri.parse(resolveBrowserInput('猫')!).host, 'www.google.com');
    expect(
      Uri.parse(resolveBrowserInput('site:example.org cats')!)
          .queryParameters['q'],
      'site:example.org cats',
    );
    for (final input in [
      '',
      ' ',
      'javascript:alert(1)',
      'data:text/html,test',
      'file:///private',
      'ftp://example.org',
      'https://user:secret@example.org',
      'user:secret@example.org',
      'https://exa mple.org',
      'https://example.org/\u0000',
    ]) {
      expect(resolveBrowserInput(input), isNull, reason: input);
    }
  });

  test('chapter links preserve a reader host or resolve relative to the source directory', () {
    const base = 'https://catalog.example/books';
    const mirror = 'https://reader.example/read/12?edition=a#page3';
    expect(resolveBrowserLink(mirror, base), mirror);
    expect(resolveBrowserLink(mirror, null), mirror);
    expect(resolveBrowserLink('read/12?q=a#p3', base), '$base/read/12?q=a#p3');
    expect(
      resolveBrowserLink('/read/12', base),
      'https://catalog.example/read/12',
    );
    expect(resolveBrowserLink('12', null), isNull);
    expect(resolveBrowserLink('javascript:alert(1)', base), isNull);
    expect(
      resolveBrowserLink('https://user:pass@reader.example/ch', base),
      isNull,
    );
    expect(resolveBrowserLink('/read/\u0000', base), isNull);
  });

  test('history survives tabs, deduplicates per day, and restores preferences and bookmarks', () async {
    final store = BrowserLibraryStore();
    final day = DateTime(2026, 11, 14, 10);
    await store.visit('https://example.org/a', 'A', time: day);
    await store.visit('https://example.org/b', 'B', time: day);
    await store.visit(
      'https://example.org/a',
      'A revised',
      time: day.add(const Duration(hours: 1)),
    );
    await store.visit(
      'https://example.org/a',
      'Tomorrow',
      time: day.add(const Duration(days: 1)),
    );
    const anchor = {'x': 0, 'y': 310};
    await store.setBookmarked('https://example.org/b', 'B', true);
    await store.saveReading('https://example.org/b', 'B', anchor: anchor);
    await store.setEngine(BrowserSearchEngine.bing);
    expect(store.autoTextLanguage, isNull);
    await store.setAutoTextLanguage('zh-Hant');
    final restored = BrowserLibraryStore();
    await restored.load();
    expect(restored.history.map((e) => e.title), [
      'Tomorrow',
      'A revised',
      'B',
    ]);
    expect(restored.engine, BrowserSearchEngine.bing);
    expect(restored.autoTextLanguage, 'zh-Hant');
    final matches = restored.matches('example.org', [
      {'id': 'live', 'url': 'https://example.org/a', 'title': 'Live'},
    ]).toList();
    expect(matches.map((m) => m.tabId), ['live', null]);
    expect(matches.last.bookmark?.url, 'https://example.org/b');
    expect(matches.last.bookmark?.anchor, isNull);
    expect(restored.reading.single.anchor, anchor);
    await restored.removeHistory(restored.history[1]);
    expect(restored.history.map((e) => e.title), ['Tomorrow', 'B']);
    await restored.clearHistory();
    expect(restored.bookmarks.single.title, 'B');
    expect(restored.engine, BrowserSearchEngine.bing);
    store.dispose();
    restored.dispose();
  });

  test(
    'serialized mutations cannot resurrect cleared history or lose bookmarks',
    () async {
      final store = BrowserLibraryStore();
      await Future.wait([
        store.visit('https://example.org/a', 'A'),
        store.clearHistory(),
        store.setBookmarked('https://example.org/b', 'B', true),
        store.setEngine(BrowserSearchEngine.bing),
        store.setEngine(BrowserSearchEngine.google),
        store.setAutoTextLanguage('ja'),
        store.setAutoTextLanguage(null),
      ]);
      final restored = BrowserLibraryStore();
      await restored.load();
      expect(restored.history, isEmpty);
      expect(restored.bookmarks.single.url, 'https://example.org/b');
      expect(restored.engine, BrowserSearchEngine.google);
      expect(restored.autoTextLanguage, isNull);
      store.dispose();
      restored.dispose();
    },
  );

  test('invalid entries are filtered and history remains bounded', () async {
    FlutterSecureStorage.setMockInitialValues({
      BrowserLibraryStore.storageKey: jsonEncode({
        'engine': 'unknown',
        'autoTextLanguage': 'unknown',
        'history': [
          {'url': 'file:///private', 'time': '2026-11-14'},
          {'url': 'https://example.org', 'time': 'invalid'},
          for (var i = 0; i < BrowserLibraryStore.maxHistory + 1; i++)
            {
              'url': 'https://example.org/$i',
              'time': '2026-11-14T00:00:00',
              'title': '$i',
            },
        ],
        'bookmarks': [],
      }),
    });
    final store = BrowserLibraryStore();
    await store.load();
    expect(store.history.length, BrowserLibraryStore.maxHistory);
    expect(store.engine, BrowserSearchEngine.google);
    expect(store.autoTextLanguage, isNull);
    await store.visit('javascript:alert(1)', 'bad');
    expect(store.history.first.title, '0');
    await store.visit('https://example.org/new', 'new');
    expect(store.history.length, BrowserLibraryStore.maxHistory);
    expect(store.history.last.title, '${BrowserLibraryStore.maxHistory - 2}');
    store.dispose();
  });

  test(
    'failed writes preserve published data and allow an explicit retry',
    () async {
      final store = BrowserLibraryStore();
      await store.visit('https://example.org/a', 'A');
      final storage = _FailingStorage();
      FlutterSecureStoragePlatform.instance = storage;
      addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
      await expectLater(
        store.clearHistory(),
        throwsA(isA<PlatformException>()),
      );
      expect(store.history.single.title, 'A');
      await expectLater(store.setAutoTextLanguage('ja'), throwsA(isA<PlatformException>()));
      expect(store.autoTextLanguage, isNull);
      storage.fail = false;
      await store.clearHistory();
      expect(store.history, isEmpty);
      expect(
        jsonDecode(
          (await nodeLanePrivateVault.read(
            key: BrowserLibraryStore.storageKey,
          ))!,
        )['history'],
        isEmpty,
      );
      store.dispose();
    },
  );

  test('unreadable saved data is never overwritten by a mutation', () async {
    FlutterSecureStorage.setMockInitialValues({
      BrowserLibraryStore.storageKey: '{broken',
    });
    final store = BrowserLibraryStore();
    await expectLater(
      store.visit('https://example.org', 'A'),
      throwsFormatException,
    );
    expect(
      await nodeLanePrivateVault.read(key: BrowserLibraryStore.storageKey),
      '{broken',
    );
    FlutterSecureStorage.setMockInitialValues({});
    await store.visit('https://example.org', 'A');
    expect(store.history.single.title, 'A');
    store.dispose();
  });
}
