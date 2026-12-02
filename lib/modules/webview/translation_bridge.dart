import 'package:mangayomi/l10n/generated/app_localizations.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path_provider/path_provider.dart';
import 'package:xml/xml_events.dart';
import 'package:mangayomi/repositories/db_write_queue.dart';
import 'package:mangayomi/services/translation/contracts.dart';
import 'package:mangayomi/services/translation/identity.dart';
import 'package:mangayomi/services/translation/source_file.dart';
import 'package:mangayomi/modules/translation/translation_view_controller.dart';
import 'package:mangayomi/modules/translation/translation_image_status.dart';
import 'package:mangayomi/modules/translation/translation_image_actions.dart';

import 'reader_transport.dart';
import 'browser_url.dart';
import 'browser_text_translation.dart';

/// Only the original SVG root describes how the browser painted its viewBox.
Future<Map<String, String>?> _svgViewport(File file) async {
  final xml = await file
      .openRead(0, 1)
      .any(
        (bytes) =>
            bytes.isNotEmpty &&
            const [0x3c, 0xef, 9, 10, 13, 32].contains(bytes.first),
      );
  if (!xml) return null;
  try {
    await for (final batch
        in file.openRead().transform(utf8.decoder).toXmlEvents()) {
      for (final root in batch.whereType<XmlStartElementEvent>()) {
        if (root.name.split(':').last != 'svg') return null;
        return {
          for (final a in root.attributes)
            if (a.name == 'viewBox' || a.name == 'preserveAspectRatio')
              a.name: a.value,
        };
      }
    }
  } on FormatException {
    // Presentation metadata is optional; the source reader still owns the original bytes.
  }
  return null;
}

class WebTranslationBridge {
  WebTranslationBridge(
    this.transport,
    this.view,
    this.tabId, {
    required this._l10n,
    this._theme = const {},
    this.onImageMenu,
    this.onUpgrade,
    this.onReading,
  }) {
    transport.listen(_receive);
    view.addListener(_changed);
  }
  late final _archive = transport.archive;
  ChannelRuntime? _resourceRuntime;
  final ReaderTransport transport;
  final TranslationViewController view;
  late final text = BrowserTextTranslation(() => foregroundDocument);
  late bool _textForeground = view.foreground;
  final String tabId;
  final Future<void> Function(TranslationTarget)? onImageMenu;
  final Future<void> Function()? onUpgrade;
  final void Function(bool chapter, String? next)? onReading;
  Map<String, Object> _theme;
  AppLocalizations _l10n;

  void updatePresentation(Map<String, Object> theme, AppLocalizations l10n) {
    if (jsonEncode(theme) == jsonEncode(_theme) &&
        l10n.localeName == _l10n.localeName) {
      return;
    }
    _theme = theme;
    _l10n = l10n;
    _changed();
  }

  final _inputQueue = DbWriteQueue(), _outputQueue = DbWriteQueue();
  final _elements = <String, Map<String, dynamic>>{};
  String _token = '', _document = '', _state = '';
  int _sequence = 0, _epoch = 0, _displayScope = 0;
  bool _ready = false, _disposed = false;
  bool get active => view.foreground && view.runtime != null && !_disposed;

  void navigate() {
    _releaseText();
    _archive?.clear();
    _epoch++;
    _ready = false;
    _token = '';
    _sequence = 0;
    _state = '';
    _elements.clear();
    view.window(const []);
  }

  Future<void> install(Uri url) async {
    if (_disposed || !{'https', 'http'}.contains(url.scheme)) return;
    // WebView can report load completion more than once for one document.
    // A new script starts a new sequence and invalidates the prior display.
    navigate();
    final epoch = _epoch;
    final token = translationUuid();
    _token = token;
    _document = url.removeFragment().toString();
    await transport.install(
      _document,
      token,
      () => !_disposed && epoch == _epoch,
    );
    if (_disposed || epoch != _epoch) return;
    _ready = true;
    _state = '';
    _changed();
  }

  Future<bool> _receive(String origin, String url, Object? value) async {
    if (!view.foreground || !_ready || _disposed || value is! Map) {
      return false;
    }
    final document = Uri.tryParse(_document);
    if (document == null ||
        origin != document.origin ||
        Uri.tryParse(url)?.removeFragment().toString() != _document) {
      return false;
    }
    if (value['token'] != _token ||
        value['seq'] is! int ||
        value['seq'] <= _sequence) {
      return false;
    }
    _sequence = value['seq'] as int;
    if (value['textChanged'] case final int session) {
      text.changed(session);
      return true;
    }
    if (value['reading'] case {
      'chapter': bool chapter,
      'nextChapter': final next,
    }) {
      text.declaredLanguage(value['reading']['language']);
      final target =
          chapter &&
              isBrowserUrl(next) &&
              Uri.parse(next as String).origin == document.origin &&
              Uri.parse(next).removeFragment() != document
          ? next
          : null;
      onReading?.call(chapter, target);
      return true;
    }
    if (!active) return false;
    if (value['action'] != null) {
      final id = value['id'];
      final entry = _elements[id];
      if (entry == null || value['revision'] != entry['revision']) {
        return false;
      }
      final page = entry['page'] as TranslationPage;
      final target = view.targetFor(page);
      if (target == null) return false;
      if (value['action'] == 'menu') {
        if (onImageMenu == null ||
            translationImageMenuActions(view, target).isEmpty) {
          return false;
        }
        await onImageMenu!(target);
        return true;
      }
      final action = TranslationAction.values
          .where((a) => a.name == value['action'])
          .firstOrNull;
      if (action == null ||
          TranslationImageStatus.forTarget(view, target, _l10n).action !=
              action) {
        return false;
      }
      if (action == TranslationAction.upgrade) {
        if (onUpgrade == null) return false;
        await onUpgrade!();
      } else {
        await view.perform(target, action);
      }
      return true;
    }
    final items = value['items'];
    if (items is! List || items.length > 4) return false;
    final targets = <TranslationTarget>[];
    final entries = <String, Map<String, dynamic>>{};
    for (final item in items) {
      if (item is! Map ||
          item['id'] is! String ||
          item['revision'] is! String ||
          !{'http', 'pixels'}.contains(item['kind']) ||
          item['url'] is! String) {
        return false;
      }
      final id = item['id'] as String;
      if (!RegExp(r'^\d+$').hasMatch(id) || entries.containsKey(id)) {
        return false;
      }
      final entry = Map<String, dynamic>.from(item);
      final page = TranslationPage(
        translationKey(['web', _token, id]),
        translationKey(item['revision']),
      );
      entry['page'] = page;
      entries[id] = entry;
      final epoch = _epoch;
      targets.add(
        TranslationDisplayTarget(
          page,
          _WebImageSource(this, id, entry, epoch),
          (image, cancel) => _prepareDisplay(id, entry, epoch, image, cancel),
        ),
      );
    }
    _elements
      ..clear()
      ..addAll(entries);
    _syncResources();
    view.window(targets);
    return true;
  }

  Future<dynamic> _call(
    String operation,
    Map<String, dynamic> args,
    int epoch,
  ) async {
    if (!_ready || _disposed || epoch != _epoch) {
      throw const TranslationCancelled();
    }
    final payload = await transport.call(_document, _token, operation, args);
    if (!_ready || _disposed || epoch != _epoch) {
      throw const TranslationCancelled();
    }
    if (payload is! Map) {
      throw const TranslationFailure('BRIDGE_INVALID');
    }
    if (payload['error'] == 'SOURCE_CHANGED') {
      throw const TranslationCancelled();
    }
    if (payload['error'] != null) {
      throw TranslationFailure(switch (payload['error']) {
        'SOURCE_MISSING' ||
        'RESOURCE_LIMIT' ||
        'INVALID_RESULT' => payload['error'] as String,
        _ => 'BRIDGE_INVALID',
      });
    }
    return payload['value'];
  }

  Future<Map<String, dynamic>?> captureAnchor() async {
    try {
      final value = await _call(
        'anchor',
        {},
        _epoch,
      ).timeout(const Duration(seconds: 2));
      return value is Map ? Map<String, dynamic>.from(value) : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> restoreAnchor(Map<String, dynamic>? anchor) async {
    if (anchor != null) await _call('restore', anchor, _epoch);
  }

  Future<bool> imageMenuClaimed() async {
    if (!active || !_ready) return false;
    try {
      return await _call(
            'imageMenuClaimed',
            {},
            _epoch,
          ).timeout(const Duration(milliseconds: 400)) ==
          true;
    } catch (_) {
      return false;
    }
  }

  // 给浏览器工具的句柄只属于当前前台文档，重载同一 URL 也会失效。
  BrowserDocumentCall? get foregroundDocument {
    if (!_ready || !view.foreground || _disposed) return null;
    final epoch = _epoch;
    return (operation, args) async {
      if (!view.foreground) throw const TranslationCancelled();
      return _call(operation, args, epoch);
    };
  }

  void _changed() {
    _syncResources();
    if (!_ready || _disposed) return;
    if (_textForeground != view.foreground) {
      _textForeground = view.foreground;
      text.visibility(_textForeground);
    }
    final status = {
      'active': active,
      'scope': _displayScope,
      'reading': onReading != null && view.foreground,
      'translated': view.showTranslation,
      'theme': _theme,
      'items': [
        if (active)
          for (final entry in _elements.entries)
            if (view.targetFor(entry.value['page'] as TranslationPage)
                case final target?)
              {
                'id': entry.key,
                'revision': entry.value['revision'],
                'retainResult':
                    view.isReading(target) ||
                    view.images.containsKey(target.page.identity),
                'menu':
                    onImageMenu != null &&
                    translationImageMenuActions(view, target).isNotEmpty,
                ...TranslationImageStatus.forTarget(
                  view,
                  target,
                  _l10n,
                ).toJson(_l10n),
              },
      ],
    };
    final state = jsonEncode(status);
    if (_state != state) {
      _state = state;
      final epoch = _epoch;
      // Display switches must not wait behind a full image's chunk transfer.
      _call('state', status, epoch).catchError((_) {
        if (epoch == _epoch && _state == state) _state = '';
        return null;
      });
    }
  }

  Future<void> _prepareDisplay(
    String id,
    Map<String, dynamic> entry,
    int epoch,
    DisplayImageLease image,
    TranslationCancellation cancel,
  ) {
    final revision = entry['revision'] as String, scope = _displayScope;
    void check() {
      cancel.check();
      if (!active ||
          epoch != _epoch ||
          scope != _displayScope ||
          _elements[id]?['revision'] != revision) {
        throw const TranslationCancelled();
      }
    }

    return _outputQueue.run(() async {
      check();
      final locator = {'id': id, 'revision': revision};
      try {
        final file = await image.file.open();
        try {
          final size = await file.length();
          check();
          await _call('resultBegin', {
            ...locator,
            'scope': scope,
            'size': size,
          }, epoch);
          var offset = 0;
          while (offset < size) {
            final bytes = await file.read(128 * 1024);
            check();
            if (bytes.isEmpty) throw const TranslationFailure('INVALID_RESULT');
            await _call('resultChunk', {
              'id': id,
              'offset': offset,
              'data': base64Encode(bytes),
            }, epoch);
            offset += bytes.length;
          }
        } finally {
          await file.close();
        }
        check();
        if (await _call('resultEnd', locator, epoch) != true) {
          throw const TranslationFailure('BRIDGE_INVALID');
        }
        check();
      } catch (error) {
        if (_ready && epoch == _epoch && scope == _displayScope) {
          // Finish cleanup inside the queue, before the next image can begin.
          await _call('resultAbort', locator, epoch).catchError((_) => null);
        }
        check();
        if (error is TranslationCancelled || error is TranslationFailure) {
          rethrow;
        }
        throw TranslationFailure(
          error is FileSystemException
              ? 'RESULT_READ_FAILED'
              : 'BRIDGE_INVALID',
        );
      }
    });
  }

  void _syncResources() {
    if (!identical(_resourceRuntime, view.runtime)) {
      _displayScope++;
      _archive?.clear();
      _resourceRuntime = view.runtime;
    } else if (!active) {
      _archive?.clear();
    }
    if (active) {
      _archive?.retain({
        for (final entry in _elements.values)
          if (entry['kind'] == 'http')
            (entry['page'] as TranslationPage).identity: Uri.parse(
              entry['url'] as String,
            ).removeFragment().toString(),
      });
    }
  }

  Future<OriginalImageLease> acquire(
    String id,
    Map<String, dynamic> entry,
    int epoch,
    TranslationCancellation cancel,
  ) async {
    cancel.check();
    if (!active ||
        epoch != _epoch ||
        _elements[id]?['revision'] != entry['revision']) {
      throw const TranslationCancelled();
    }
    if (entry['kind'] == 'http' && _archive != null) {
      // Runtime scheduling can start before the view's changed notification.
      _syncResources();
      final pageUrl = Uri.parse(_document),
          url = Uri.parse(entry['url'] as String);
      final original =
          await _archive.acquire(
            (entry['page'] as TranslationPage).identity,
            cancel,
          ) ??
          await HttpSourceImageReader(
            url,
            headers: (target) async {
              final cookies = await CookieManager.instance().getCookies(
                url: WebUri(target.toString()),
              );
              final sameOrigin = target.origin == pageUrl.origin;
              return {
                'Referer': sameOrigin ? _document : '${pageUrl.origin}/',
                'Cookie': cookies
                    .map((cookie) => '${cookie.name}=${cookie.value}')
                    .join('; '),
                'User-Agent':
                    await InAppWebViewController.getDefaultUserAgent(),
              };
            },
          ).acquire(entry['page'] as TranslationPage, cancel);
      try {
        final svg = await _svgViewport(original.file);
        cancel.check();
        if (!active ||
            epoch != _epoch ||
            _elements[id]?['revision'] != entry['revision']) {
          throw const TranslationCancelled();
        }
        await _call('validate', {
          'id': id,
          'revision': entry['revision'],
          'svg': ?svg,
        }, epoch);
        if (svg != null) {
          try {
            final pixels = await _readInPage(id, entry, epoch, cancel);
            original.release();
            return pixels;
          } on TranslationFailure catch (error) {
            // A tainted canvas cannot export pixels; keep the archived original available.
            if (error.code != 'SOURCE_MISSING') rethrow;
          }
        }
        return original;
      } catch (_) {
        original.release();
        rethrow;
      }
    }
    return _readInPage(id, entry, epoch, cancel);
  }

  Future<OriginalImageLease> _readInPage(
    String id,
    Map<String, dynamic> entry,
    int epoch,
    TranslationCancellation cancel,
  ) => _inputQueue.run(() async {
    cancel.check();
    final file = File(
      '${(await getTemporaryDirectory()).path}/nodelane-bridge-${translationUuid()}',
    );
    cancel.check();
    final stop = _archive == null
        ? cancel.onCancel(() {
            if (_ready && epoch == _epoch) {
              _call('inputEnd', {}, epoch).catchError((_) => null);
            }
          })
        : null;
    try {
      final meta = await _call('inputBegin', {
        'id': id,
        'revision': entry['revision'],
      }, epoch);
      if (meta is! Map || meta['size'] is! int || meta['size'] <= 0) {
        throw const TranslationFailure('BRIDGE_INVALID');
      }
      final sink = file.openWrite();
      var offset = 0;
      try {
        while (offset < meta['size']) {
          cancel.check();
          final chunk = await _call('inputChunk', {
            'id': id,
            'offset': offset,
          }, epoch);
          if (chunk is! String || chunk.length > 174764) {
            throw const TranslationFailure('BRIDGE_INVALID');
          }
          final Uint8List bytes = base64Decode(chunk);
          if (bytes.isEmpty ||
              bytes.length > 128 * 1024 ||
              offset + bytes.length > meta['size']) {
            throw const TranslationFailure('BRIDGE_INVALID');
          }
          offset += bytes.length;
          sink.add(bytes);
          await sink.flush();
        }
      } finally {
        await sink.close();
      }
      cancel.check();
      return OriginalImageLease(
        file,
        release: () {
          file.delete().catchError((_) => file);
        },
      );
    } catch (_) {
      await file.delete().catchError((_) => file);
      rethrow;
    } finally {
      stop?.call();
      if (_ready && epoch == _epoch) {
        await _call('inputEnd', {}, epoch).catchError((_) => null);
      }
    }
  });

  void _releaseText() {
    if (_ready && text.status != BrowserTextStatus.original) {
      // 原生标签可能继续保活；先放回原文并释放观察器。迟到命令由旧文档 token 隔离。
      transport.call(_document, _token, 'textOriginal', {
        'session': text.session + 1,
      }).ignore();
    }
    text.reset();
  }

  void dispose() {
    _releaseText();
    text.dispose();
    _archive?.clear();
    _disposed = true;
    _ready = false;
    _epoch++;
    view.removeListener(_changed);
    transport.listen(null);
  }
}

class _WebImageSource implements SourceImageReader {
  _WebImageSource(this.bridge, this.id, this.entry, this.epoch);
  final WebTranslationBridge bridge;
  final String id;
  final Map<String, dynamic> entry;
  final int epoch;
  @override
  Future<OriginalImageLease> acquire(
    TranslationPage page,
    TranslationCancellation cancellation,
  ) => bridge.acquire(id, entry, epoch, cancellation);
}
