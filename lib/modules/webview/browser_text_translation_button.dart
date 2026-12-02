import 'package:flutter/material.dart';
import 'package:mangayomi/modules/translation/translation_language_picker.dart';
import 'package:mangayomi/modules/widgets/nodelane_bubble.dart';
import 'package:mangayomi/modules/widgets/nodelane_controls.dart';
import 'package:mangayomi/modules/widgets/nodelane_notice.dart';
import 'package:mangayomi/providers/l10n_providers.dart';
import 'package:mangayomi/services/translation/languages.dart';
import 'package:mangayomi/theme/nodelane_icons.dart';
import 'package:mangayomi/theme/nodelane_tokens.dart';

import 'browser_text_translation.dart';

class BrowserTextTranslationButton extends StatelessWidget {
  const BrowserTextTranslationButton({
    super.key,
    required this.translation,
    required this.defaultLanguage,
    required this.setAutoLanguage,
  });

  final BrowserTextTranslation translation;
  final String defaultLanguage;
  final Future<void> Function(String?) setAutoLanguage;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: translation,
    builder: (context, _) {
      final l = context.l10n, icons = NodeLaneIcons.of(context);
      final language = translation.choice ?? defaultLanguage;
      final name = translationLanguageNames[language]!;
      final status = translation.status;
      final working = status == BrowserTextStatus.working;
      final failed = translation.failed;
      final automatic = translation.autoLanguage != null;
      final summary = switch (status) {
        BrowserTextStatus.original => l.browser_translate_to(name),
        BrowserTextStatus.working => l.translation_running,
        BrowserTextStatus.translated => l.browser_translated_to(name),
        BrowserTextStatus.empty => l.browser_text_empty,
        BrowserTextStatus.failed => l.translation_failed,
        BrowserTextStatus.rateLimited => l.browser_text_rate_limited,
      };
      return NodeLaneLiveBubbleButton(
        title: l.browser_translation,
        builder: (_, open, _) => NodeLaneIconButton(
          tooltip: status == BrowserTextStatus.original
              ? l.browser_translation
              : summary,
          style: NodeLaneIconButtonStyle.plain,
          active: status == BrowserTextStatus.translated,
          iconWidget: working
              ? const SizedBox.square(
                  dimension: NodeLaneTokens.smallIconSize,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(
                  failed ? icons.error : icons.translate,
                  color: failed ? Theme.of(context).colorScheme.error : null,
                ),
          onPressed: open,
        ),
        editor: Builder(
          builder: (panel) {
            void act(VoidCallback action) {
              if (!context.mounted || ModalRoute.isCurrentOf(panel) != true) {
                return;
              }
              Navigator.pop(panel);
              action();
            }

            Future<void> saveAuto(String? language) async {
              try {
                await setAutoLanguage(language);
              } catch (_) {
                if (context.mounted) {
                  showNodeLaneNotice(
                    l.browser_save_failed,
                    kind: NodeLaneNoticeKind.error,
                  );
                }
              }
            }

            final source = translation.source;
            return SingleChildScrollView(
              padding: NodeLaneTokens.bubbleContentPadding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  NodeLaneRow(
                    title: failed ? l.retry : summary,
                    subtitle: failed
                        ? summary
                        : source == null
                        ? null
                        : '${translationLanguageNames[source] ?? source} → $name',
                    icon: failed ? icons.refresh : icons.translate,
                    accented: true,
                    trailing: const SizedBox.shrink(),
                    onTap: failed || status == BrowserTextStatus.original
                        ? () => act(
                            () => translation.display(
                              failed ? translation.target : language,
                            ),
                          )
                        : null,
                  ),
                  if (translation.target != null)
                    NodeLaneRow(
                      title: l.browser_show_original,
                      icon: icons.reset,
                      trailing: const SizedBox.shrink(),
                      onTap: () => act(() => translation.display(null)),
                    ),
                  const NodeLaneGroupDivider(),
                  NodeLaneRow(
                    title: l.translation_target_language,
                    icon: icons.web,
                    value: name,
                    onOpen: (anchor) async {
                      final session = translation.session;
                      final next = await showTranslationLanguagePicker(
                        anchor,
                        language,
                      );
                      // 选语言时标签可能已经换页，不能将草稿应用到下一份文档。
                      if (context.mounted &&
                          session == translation.session &&
                          next != null) {
                        if (translation.autoLanguage != null) {
                          await saveAuto(next);
                        } else {
                          translation.choose(next);
                        }
                      }
                    },
                  ),
                  NodeLaneSwitchRow(
                    title: l.browser_auto_translate,
                    subtitle: l.browser_text_privacy,
                    value: automatic,
                    onChanged: (enabled) => saveAuto(enabled ? language : null),
                  ),
                ],
              ),
            );
          },
        ),
      );
    },
  );
}
