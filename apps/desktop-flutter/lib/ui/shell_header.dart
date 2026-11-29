import 'package:flutter/material.dart';

import 'glass_chrome.dart';
import 'tokens.dart';

/// Shell presentation only; the owner supplies branding, state and actions.
class ShellHeader extends StatelessWidget {
  const ShellHeader({
    super.key,
    required this.brandMark,
    required this.title,
    required this.backdrop,
    required this.onOpenConfig,
    required this.onOpenSitePicker,
    required this.sitePickerButtonKey,
    required this.onOpenPush,
    required this.canSelectSite,
    required this.version,
    this.configName,
    this.siteName,
    this.webHomeLoadError,
    this.diagnosticsSummary,
  });

  final Widget brandMark;
  final String title;
  final GlassTopBarBackdrop backdrop;
  final VoidCallback onOpenConfig, onOpenSitePicker, onOpenPush;
  final GlobalKey sitePickerButtonKey;
  final bool canSelectSite;
  final String version;
  final String? configName, siteName, webHomeLoadError, diagnosticsSummary;

  @override
  Widget build(BuildContext context) => GlassTopBar(
    floating: true,
    backdrop: backdrop,
    child: LayoutBuilder(
      builder: (context, constraints) {
        final theme = Theme.of(context);
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final showTitle = constraints.maxWidth >= 760 * scale;
        final showDetails = constraints.maxWidth >= 1080 * scale;
        final configLabel = configName == null ? '导入配置' : '配置：$configName';
        final siteLabel = siteName == null ? '选择站点' : '站点：$siteName';
        final buttonStyle = TextButton.styleFrom(
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm),
          visualDensity: VisualDensity.standard,
          textStyle: theme.textTheme.labelLarge,
        );
        return TextButtonTheme(
          data: TextButtonThemeData(
            style:
                theme.textButtonTheme.style?.merge(buttonStyle) ?? buttonStyle,
          ),
          child: Row(
            children: [
              brandMark,
              SizedBox(width: showTitle ? AppSpace.md : AppSpace.xs),
              if (showTitle) ...[
                Text(title, style: theme.textTheme.titleMedium),
                const SizedBox(width: AppSpace.xl),
              ],
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 320),
                        child: Tooltip(
                          message: configName == null
                              ? '未导入配置'
                              : '当前配置：$configName',
                          child: TextButton.icon(
                            onPressed: onOpenConfig,
                            icon: const Icon(Icons.swap_horiz, size: 18),
                            label: Text(
                              configLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpace.xs),
                    Flexible(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 320),
                        child: Tooltip(
                          message: siteLabel,
                          child: TextButton.icon(
                            key: sitePickerButtonKey,
                            onPressed: canSelectSite ? onOpenSitePicker : null,
                            icon: const Icon(Icons.dns_outlined, size: 18),
                            label: Text(
                              siteLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpace.xs),
              TextButton.icon(
                key: const ValueKey('topbar-push'),
                onPressed: onOpenPush,
                icon: const Icon(Icons.send_outlined, size: 18),
                label: const Text('推送', maxLines: 1),
              ),
              if (webHomeLoadError != null)
                Tooltip(
                  key: const ValueKey('webhome-load-error'),
                  message: webHomeLoadError!,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpace.xs,
                    ),
                    child: showDetails
                        ? Text(
                            '载入HTML源失败',
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: theme.colorScheme.error,
                            ),
                          )
                        : Icon(
                            Icons.error_outline,
                            size: 18,
                            color: theme.colorScheme.error,
                            semanticLabel: '载入HTML源失败',
                          ),
                  ),
                ),
              if (diagnosticsSummary != null)
                Tooltip(
                  message: diagnosticsSummary!,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpace.xs,
                    ),
                    child: Icon(
                      Icons.info_outline,
                      size: 18,
                      semanticLabel: diagnosticsSummary,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              if (showDetails) ...[
                const SizedBox(width: AppSpace.md),
                Text(
                  'v$version',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        );
      },
    ),
  );
}
