import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mangayomi/modules/webview/browser_text_translation.dart';
import 'package:mangayomi/services/translation/web_text.dart';

void main() {
  test(
    'one text batch carries no browsing data and splits long nodes losslessly',
    () async {
      final inputs = [
        'Hello & goodbye = 100% + 日本語',
        '${'a' * 2999}📚${'b' * 4000} ${' next.' * 1000}',
      ];
      var requests = 0;
      final client = MockClient((request) async {
        requests++;
        expect(request.method, 'POST');
        expect(request.url.host, 'translate.googleapis.com');
        expect(request.url.queryParameters, {
          'client': 'gtx',
          'sl': 'auto',
          'tl': 'zh-TW',
        });
        expect(request.followRedirects, isFalse);
        expect(
          request.headers.keys.map((k) => k.toLowerCase()),
          isNot(contains(anyOf('authorization', 'cookie', 'referer'))),
        );
        final parts = Uri(query: request.body).queryParametersAll['q']!;
        expect(parts.join().length, lessThanOrEqualTo(3000));
        return http.Response.bytes(
          utf8.encode(
            jsonEncode([
              for (final part in parts) [part.trim(), 'en'],
            ]),
          ),
          200,
        );
      });
      final result = await translateWebText(client, inputs, 'zh-Hant');
      expect(result.texts, inputs);
      expect(result.source, 'en');
      expect(requests, greaterThan(2));
      client.close();
    },
  );

  test(
    'rate limits need an explicit retry; new content uses the same document',
    () async {
      var status = 429, requests = 0, applied = 0;
      var pending = ['One'];
      final text = BrowserTextTranslation(
        () => (operation, args) async {
          if (operation == 'textNext') {
            return {'batch': 1, 'texts': pending, 'applied': applied};
          }
          if (operation == 'textApply') {
            expect(args['texts'], ['Uno']);
            applied++;
            pending = [];
          }
          return true;
        },
        createClient: () => MockClient((_) async {
          requests++;
          return http.Response('[["Uno","en"]]', status);
        }),
      );
      addTearDown(text.dispose);
      await text.display('es');
      expect(text.status, BrowserTextStatus.rateLimited);
      text.changed(text.session);
      text.visibility(false);
      text.visibility(true);
      expect(requests, 1);
      status = 200;
      await text.display('es');
      expect(text.status, BrowserTextStatus.translated);
      pending = ['Another'];
      text.changed(text.session - 1);
      expect(requests, 2);
      text.changed(text.session);
      await Future<void>.delayed(Duration.zero);
      expect(applied, 2);
    },
  );

  test('automatic translation follows the foreground document and respects Show original', () async {
    var foreground = true;
    final calls = <String>[];
    Future<Object?> page(String op, Map<String, dynamic> args) async {
      if (op == 'textOriginal') {
        calls.add('original');
        return true;
      }
      calls.add(args['language'] as String);
      return {
        'batch': calls.length,
        'texts': [],
        'applied': 3,
        'more': calls.length == 1,
      };
    }

    final text = BrowserTextTranslation(
      () => foreground ? page : null,
      createClient: () =>
          fail('Reading cached text should not open an HTTP client'),
    );
    addTearDown(text.dispose);
    text.declaredLanguage('en-US');
    expect(calls, isEmpty);
    text.configureAuto('en');
    expect(calls, isEmpty);
    text.reset();
    text.declaredLanguage('zh-Hant');
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['en', 'en']);
    expect(text.status, BrowserTextStatus.translated);
    await text.display(null);
    text.configureAuto('zh-Hans');
    text.visibility(true);
    expect(calls.last, 'original');
    foreground = false;
    text.reset();
    text.declaredLanguage(null);
    expect(calls.length, 3);
    foreground = true;
    text.visibility(true);
    await Future<void>.delayed(Duration.zero);
    expect(calls.last, 'zh-Hans');
    text.configureAuto(null);
    expect(calls.last, 'original');
  });

  for (final reason in [
    'original',
    'auto off',
    'navigation',
    'background',
    'language',
  ]) {
    test('late automatic translations are ignored after $reason', () async {
      final started = Completer<void>(), response = Completer<http.Response>();
      final painted = <String>[];
      final text = BrowserTextTranslation(
        () => (op, args) async {
          if (op == 'textNext') {
            return {
              'batch': 1,
              'texts': painted.isEmpty ? ['Hello'] : [],
              'applied': painted.length,
            };
          }
          if (op == 'textApply') {
            painted.addAll((args['texts'] as List).cast<String>());
          }
          return true;
        },
        createClient: () => MockClient((r) async {
          if (r.url.queryParameters['tl'] == 'fr') {
            return http.Response('[["Bonjour","en"]]', 200);
          }
          started.complete();
          return response.future;
        }),
      );
      addTearDown(text.dispose);
      text.declaredLanguage('en');
      text.configureAuto('ja');
      await started.future;
      switch (reason) {
        case 'original':
          await text.display(null);
        case 'auto off':
          text.configureAuto(null);
        case 'navigation':
          text.reset();
        case 'background':
          text.visibility(false);
        case 'language':
          await text.display('fr');
      }
      response.complete(http.Response('[["late","en"]]', 200));
      await Future<void>.delayed(Duration.zero);
      expect(painted, reason == 'language' ? ['Bonjour'] : isEmpty);
    });
  }
}
