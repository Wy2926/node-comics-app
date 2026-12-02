import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:mangayomi/services/translation/contracts.dart';
import 'package:mangayomi/services/translation/languages.dart';
import 'package:mangayomi/services/translation/web_text.dart';

import 'reader_transport.dart';

enum BrowserTextStatus {
  original,
  working,
  translated,
  empty,
  failed,
  rateLimited,
}

/// 一份桥只控制一个标签；同 URL 重载、切语言和显示原文都使旧批次失效。
class BrowserTextTranslation extends ChangeNotifier {
  BrowserTextTranslation(this._document, {this.createClient = http.Client.new});

  final BrowserDocumentCall? Function() _document;
  final http.Client Function() createClient;
  BrowserTextStatus status = BrowserTextStatus.original;
  String? choice, target, autoLanguage;
  // null 表示尚未收到前台文档的语言；空串表示该页没有有效的语言声明。
  String? _declared, _detected;
  String? get source => _declared?.isNotEmpty == true ? _declared : _detected;
  bool _manual = false;
  int _session = 0;
  int get session => _session;
  TranslationCancellation? _work;
  bool _dirty = false;
  bool get failed =>
      status == BrowserTextStatus.failed ||
      status == BrowserTextStatus.rateLimited;

  void _status(BrowserTextStatus value) {
    if (status == value) return;
    status = value;
    notifyListeners();
  }

  static String? _language(Object? tag) {
    if (tag is! String ||
        tag.length > 35 ||
        !RegExp(r'^[a-zA-Z]{2,3}(-[a-zA-Z0-9]{2,8})*$').hasMatch(tag)) {
      return null;
    }
    return switch (tag.toLowerCase().split('-')) {
      ['zh', 'hant' || 'tw' || 'hk' || 'mo', ...] => 'zh-Hant',
      ['zh', ...] => 'zh-Hans',
      ['pt', ...] => 'pt-BR',
      [final code, ...] => code,
      _ => null,
    };
  }

  void declaredLanguage(Object? tag) {
    final language = _language(tag) ?? '';
    if (_declared == language) return;
    _declared = language;
    notifyListeners();
    _applyAuto();
  }

  void configureAuto(String? language) {
    if (autoLanguage == language) return;
    // 改全局目标时，已手动显示原文的标签仍保持原文，除非重新打开开关。
    if (autoLanguage == null || language == null || target != null) {
      _manual = false;
    }
    autoLanguage = language;
    if (language != null) choice = language;
    notifyListeners();
    _applyAuto();
  }

  void _applyAuto() {
    // 手动显示原文只覆盖本次文档；后台标签可更新意图，恢复前台才会取正文。
    if (_manual || (autoLanguage != null && _declared == null)) return;
    final next = autoLanguage == _declared ? null : autoLanguage;
    if (next != target) unawaited(display(next, automatic: true));
  }

  void choose(String language) {
    if (!translationLanguageNames.containsKey(language) || choice == language) {
      return;
    }
    if (target != null) {
      unawaited(display(language));
    } else {
      choice = language;
      notifyListeners();
    }
  }

  /// null 表示显示原文；重试同一目标保留 JS 中已完成的批次。
  Future<void> display(String? language, {bool automatic = false}) async {
    final page = _document();
    if ((!automatic && page == null) ||
        (language != null && !translationLanguageNames.containsKey(language))) {
      return;
    }
    _manual = !automatic;
    if (target != language) {
      _cancel();
      _session++;
      target = language;
      if (language != null) choice = language;
    } else if (_work != null) {
      return;
    }
    status = BrowserTextStatus.working;
    notifyListeners();
    await _run(page);
  }

  void changed(int session) {
    if (session != _session || target == null || failed) return;
    _dirty = true;
    unawaited(_run(_document()));
  }

  void visibility(bool foreground) {
    if (!foreground) {
      _cancel();
    } else if (status != BrowserTextStatus.original && !failed) {
      unawaited(_run(_document()));
    }
  }

  Future<void> _run(BrowserDocumentCall? page) async {
    if (page == null || _work != null) return;
    final language = target,
        id = _session,
        work = _work = TranslationCancellation();
    http.Client? client;
    try {
      if (language == null) {
        if (await page('textOriginal', {'session': id}) != true) {
          throw const FormatException('Unconfirmed restore');
        }
        if (!work.isCancelled) _status(BrowserTextStatus.original);
        return;
      }
      while (!work.isCancelled) {
        _dirty = false;
        final batch = await page('textNext', {
          'session': id,
          'language': language,
        });
        work.check();
        if (batch is! Map ||
            batch['batch'] is! int ||
            batch['applied'] is! int) {
          throw const FormatException('Invalid page text batch');
        }
        final texts = batch['texts'];
        if (texts is! List ||
            texts.length > 16 ||
            !texts.every((t) => t is String && t.trim().isNotEmpty)) {
          throw const FormatException('Invalid page text');
        }
        if (texts.isEmpty) {
          // 空批次返回前网页可能刚插入了下一段，不能丢掉这次唤醒。
          if (batch['more'] == true || _dirty) continue;
          _status(
            batch['applied'] > 0
                ? BrowserTextStatus.translated
                : BrowserTextStatus.empty,
          );
          return;
        }
        _status(BrowserTextStatus.working);
        // 看原文、命中缓存或空页都不需要建立 HTTP 客户端。
        if (client == null) {
          client = createClient();
          work.onCancel(client.close);
        }
        final result = await translateWebText(
          client,
          texts.cast<String>(),
          language,
        );
        work.check();
        _detected ??= _language(result.source);
        final confirmed = await page('textApply', {
          'session': id,
          'batch': batch['batch'],
          'texts': result.texts,
        });
        if (confirmed != true) {
          throw const FormatException('Unconfirmed translation');
        }
      }
    } catch (error) {
      if (!work.isCancelled) {
        _status(
          error is TranslationFailure && error.code == 'RATE_LIMITED'
              ? BrowserTextStatus.rateLimited
              : BrowserTextStatus.failed,
        );
      }
    } finally {
      if (!work.isCancelled) _cancel();
    }
  }

  void _cancel() {
    _work?.cancel();
    _work = null;
  }

  void reset() {
    _cancel();
    _session++;
    target = _detected = _declared = null;
    _manual = false;
    _status(BrowserTextStatus.original);
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }
}
