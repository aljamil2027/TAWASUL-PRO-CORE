import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/app_providers.dart';
import '../../../core/identity/identity_models.dart';
import '../../../core/identity/tag_slugger.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/theme/category_palette.dart';
import '../../../core/theme/trust_visual.dart';
import '../../../core/ui/contact_initial.dart';
import '../../../core/ui/ltr_text.dart';
import '../data/communication_launcher.dart';
import '../domain/communication_channels.dart';
import '../domain/contact.dart';

Color channelTint(CommunicationChannel channel) => switch (channel) {
  CommunicationChannel.call => AppTokens.call,
  CommunicationChannel.whatsapp => AppTokens.whatsapp,
  CommunicationChannel.sms => AppTokens.sms,
  CommunicationChannel.telegram => AppTokens.telegram,
  CommunicationChannel.signal => AppTokens.signal,
};

Color channelCircleColor(CommunicationChannel channel, Brightness brightness) {
  final surface = brightness == Brightness.dark ? AppTokens.darkSurface : Colors.white;
  return Color.alphaBlend(channelTint(channel).withValues(alpha: 0.22), surface);
}

Color channelActiveIconColor(CommunicationChannel channel, Brightness brightness) =>
    Color.lerp(channelTint(channel), brightness == Brightness.dark ? Colors.white : Colors.black, 0.2)!;

Color channelGlyphColor(Brightness brightness) =>
    brightness == Brightness.dark ? AppTokens.darkInk : AppTokens.ink;

Color channelDisabledSurfaceColor(Brightness brightness) {
  final surface = brightness == Brightness.dark ? AppTokens.darkSurface : Colors.white;
  return Color.alphaBlend(Colors.grey.withValues(alpha: 0.12), surface);
}

Color channelDisabledIconColor(Brightness brightness) {
  final surface = brightness == Brightness.dark ? AppTokens.darkSurface : Colors.white;
  return Color.alphaBlend(channelGlyphColor(brightness).withValues(alpha: 0.66), surface);
}

class ContactCard extends ConsumerWidget {
  final Contact contact;
  final VoidCallback onOpen;
  final VoidCallback onLongPress;
  final VoidCallback? onEdit;
  final VoidCallback? onArchive;
  final String? lastContactText;

  const ContactCard({
    required this.contact,
    required this.onOpen,
    required this.onLongPress,
    this.onEdit,
    this.onArchive,
    this.lastContactText,
    super.key,
  });

  Future<void> _launch(BuildContext context, WidgetRef ref, CommunicationChannel channel) async {
    try {
      final country = await ref.read(defaultCountryCodeProvider.future);
      final bridge = ref.read(communicationBridgeProvider);
      if (channel != CommunicationChannel.signal && !await bridge.isAvailable(channel)) {
        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('التطبيق غير مثبت أو غير متاح.')));
        return;
      }
      final repository = await ref.read(contactsRepositoryProvider.future);
      final result = await CommunicationLauncher(bridge: bridge, repository: repository)
          .launch(channel, contact, defaultCountryCode: country);
      if (!context.mounted) return;
      if (result == ChannelLaunchResult.opened) {
        ref.invalidate(timelineEventsProvider);
        ref.invalidate(timelineForEntityProvider(contact.id));
      } else {
        final message = switch (result) {
          ChannelLaunchResult.invalid => channel == CommunicationChannel.signal
              ? CommunicationUris.missingSignalReason : CommunicationUris.missingPhoneReason,
          ChannelLaunchResult.unavailable => 'التطبيق غير مثبت أو غير متاح.',
          _ => 'تعذر فتح التطبيق.',
        };
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      }
    } catch (_) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تعذر فتح التطبيق.')));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tags = ref.watch(tagsProvider).asData?.value ?? const <TagRecord>[];
    final country = ref.watch(defaultCountryCodeProvider).asData?.value;
    final category = contact.tagNames.isEmpty ? '' : contact.tagNames.first;
    final matches = tags.where((tag) => tag.name == category);
    final tag = matches.isEmpty ? null : matches.first;
    final categoryColor = category.isEmpty
        ? Theme.of(context).colorScheme.primary
        : CategoryPalette.resolve(tag?.slug ?? TagSlugger.create(category, <String>{}), storedHex: tag?.colorHex).color;
    final isPhoneName = RegExp(r'^[\s+()\-0-9٠-٩۰-۹]+$').hasMatch(contact.displayName) &&
        RegExp(r'[0-9٠-٩۰-۹]').hasMatch(contact.displayName);
    final nameStyle = Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold);
    final primaryPhone = CommunicationUris.activePrimary(contact, defaultCountryCode: country ?? '+967');
    final displayPhone = primaryPhone?.number ?? contact.primaryPhone;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Stack(children: <Widget>[
        InkWell(
          onTap: onOpen,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                CircleAvatar(
                  backgroundColor: categoryColor.withValues(alpha: 0.18),
                  foregroundColor: Theme.of(context).colorScheme.onSurface,
                  child: ContactInitial(contact.displayName),
                ),
                const SizedBox(width: 10),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                  if (isPhoneName)
                    LtrText(contact.displayName, style: nameStyle, maxLines: 2, overflow: TextOverflow.ellipsis)
                  else
                    Text(contact.displayName, style: nameStyle, maxLines: 2, overflow: TextOverflow.ellipsis),
                  if (lastContactText != null && lastContactText!.isNotEmpty)
                    Text(lastContactText!, style: Theme.of(context).textTheme.bodySmall),
                ])),
                if (onEdit != null || onArchive != null)
                  PopupMenuButton<String>(
                    tooltip: 'خيارات',
                    onSelected: (value) { if (value == 'edit') { onEdit?.call(); } else if (value == 'archive') { onArchive?.call(); } },
                    itemBuilder: (_) => <PopupMenuEntry<String>>[
                      if (onEdit != null) const PopupMenuItem(value: 'edit', child: Text('تعديل')),
                      if (onArchive != null) PopupMenuItem(value: 'archive', child: Text(contact.isArchived ? 'استعادة' : 'نقل إلى الأرشيف')),
                    ],
                  ),
              ]),
              if (contact.trustLevel != TrustLevel.unknown || contact.tagNames.isNotEmpty)
                Wrap(spacing: 4, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: <Widget>[
                  if (contact.trustLevel != TrustLevel.unknown) TrustChip(level: contact.trustLevel),
                  for (final name in contact.tagNames.take(2)) Chip(label: Text(name), visualDensity: VisualDensity.compact),
                  if (contact.tagNames.length > 2) Chip(label: Text('+${contact.tagNames.length - 2}'), visualDensity: VisualDensity.compact),
                ]),
              if (displayPhone != null) Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Align(alignment: AlignmentDirectional.centerStart, child: LtrText(displayPhone, maxLines: 1, overflow: TextOverflow.ellipsis)),
              ),
              Wrap(alignment: WrapAlignment.spaceBetween, children: <Widget>[
                for (final channel in CommunicationChannel.values)
                  _QuickChannel(
                    channel: channel,
                    valid: (country != null || channel == CommunicationChannel.signal) &&
                        CommunicationUris.build(channel, contact, defaultCountryCode: country ?? '+967') != null,
                    onTap: () => _launch(context, ref, channel),
                  ),
              ]),
              Text(CommunicationUris.signalPrivacyHint,
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall),
            ]),
          ),
        ),
        if (contact.trustLevel != TrustLevel.unknown)
          PositionedDirectional(start: 0, top: 0, bottom: 0, child: TrustEdge(level: contact.trustLevel)),
      ]),
    );
  }
}

class _QuickChannel extends ConsumerWidget {
  final CommunicationChannel channel;
  final bool valid;
  final VoidCallback onTap;
  const _QuickChannel({required this.channel, required this.valid, required this.onTap});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final installed = ref.watch(channelAvailableProvider(channel)).asData?.value ?? false;
    final brightness = Theme.of(context).brightness;
    final enabled = valid && (installed || channel == CommunicationChannel.signal);
    final color = enabled ? channelActiveIconColor(channel, brightness) : channelDisabledIconColor(brightness);
    final icon = switch (channel) {
      CommunicationChannel.call => Icons.call_outlined,
      CommunicationChannel.whatsapp => Icons.chat_outlined,
      CommunicationChannel.sms => Icons.sms_outlined,
      CommunicationChannel.telegram => Icons.send_outlined,
      CommunicationChannel.signal => Icons.forum_outlined,
    };
    final hint = channel == CommunicationChannel.signal
        ? '${valid ? '' : '${CommunicationUris.missingSignalReason} '}${CommunicationUris.signalPrivacyHint}'
        : valid ? (installed ? '' : 'التطبيق غير مثبت أو غير متاح.') : CommunicationUris.missingPhoneReason;
    final circle = enabled
        ? channelCircleColor(channel, brightness)
        : channelDisabledSurfaceColor(brightness);
    return Semantics(
      label: channel.label, hint: hint, button: true, enabled: enabled,
      child: ExcludeSemantics(child: Tooltip(
        message: hint.isEmpty ? channel.label : hint,
        child: InkWell(
          onTap: enabled ? onTap : null,
          customBorder: const CircleBorder(),
          child: SizedBox.square(
            dimension: 48,
            child: Center(child: Container(
              width: 40, height: 40,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: circle,
                border: enabled ? null : Border.all(color: color),
              ),
              child: Icon(icon, color: color, size: 22),
            )),
          ),
        ),
      )),
    );
  }
}
