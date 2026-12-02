import 'dart:convert';

import 'package:http/http.dart' as http;

import 'contracts.dart';

/// Google 文本接口按 q 的顺序返回译文；网页会话、来源 URL 和账号不参与请求。
Future<({List<String> texts, String source})> translateWebText(
  http.Client client,
  List<String> texts,
  String language,
) async {
  final endpoint = Uri.https('translate.googleapis.com', '/translate_a/t', {
    'client': 'gtx',
    'sl': 'auto',
    'tl': switch (language) {
      'zh-Hans' => 'zh-CN',
      'zh-Hant' => 'zh-TW',
      'pt-BR' => 'pt',
      _ => language,
    },
  });
  final results = List.generate(texts.length, (_) => StringBuffer());
  var source = '';
  final pieces = <({int index, String text})>[];
  var length = 0;

  Future<void> send() async {
    final request = http.Request('POST', endpoint)
      ..followRedirects = false
      ..headers['content-type'] =
          'application/x-www-form-urlencoded; charset=UTF-8'
      ..body = Uri(queryParameters: {'q': pieces.map((p) => p.text)}).query;
    final response = await client
        .send(request)
        .then(http.Response.fromStream)
        .timeout(const Duration(seconds: 20));
    if (response.statusCode == 429) {
      throw const TranslationFailure('RATE_LIMITED');
    }
    if (response.statusCode != 200) {
      throw const TranslationFailure('TEXT_UNAVAILABLE');
    }
    final rows = jsonDecode(utf8.decode(response.bodyBytes));
    if (rows is! List || rows.length != pieces.length) {
      throw const FormatException('Invalid translation count');
    }
    for (final (i, row) in rows.indexed) {
      if (row case [String text, String detected, ...]
          when text.trim().isNotEmpty) {
        final part = pieces[i];
        // 接口可能裁掉首尾空白；分段拼回时保留原有的词界与换行。
        results[part.index].write(
          part.text.replaceFirst(part.text.trim(), text.trim()),
        );
        if (source.isEmpty) source = detected;
      } else {
        throw const FormatException('Invalid text translation');
      }
    }
    pieces.clear();
    length = 0;
  }

  // 每次只发一个小批次；特别长的文本按句／词分段，不截断正文或 UTF-16 代理对。
  const budget = 3000;
  final boundary = RegExp(r'[\s。！？.!?]');
  for (final (index, text) in texts.indexed) {
    var start = 0;
    while (start < text.length) {
      var end = start + budget;
      if (end >= text.length) {
        end = text.length;
      } else {
        final split = text.lastIndexOf(boundary, end - 1);
        if (split >= start + budget ~/ 2) {
          end = split + 1;
        } else if ((text.codeUnitAt(end) & 0xfc00) == 0xdc00) {
          end--;
        }
      }
      final part = text.substring(start, end);
      final blank = part.trim().isEmpty;
      if (pieces.isNotEmpty && (blank || length + part.length > budget)) {
        await send();
      }
      if (blank) {
        results[index].write(part);
      } else {
        pieces.add((index: index, text: part));
        length += part.length;
      }
      start = end;
    }
  }
  if (pieces.isNotEmpty) await send();
  return (texts: results.map((s) => s.toString()).toList(), source: source);
}
