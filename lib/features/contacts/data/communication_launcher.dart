import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../domain/communication_channels.dart';
import '../domain/contact.dart';
import 'contacts_repository.dart';

abstract class CommunicationBridge {
  Future<bool> isAvailable(CommunicationChannel channel);
  Future<bool> open(CommunicationChannel channel, String uri);
}

class AndroidCommunicationBridge implements CommunicationBridge {
  const AndroidCommunicationBridge();
  static const _channel = MethodChannel('com.tawasulpro/communication');

  @override
  Future<bool> isAvailable(CommunicationChannel channel) async {
    try {
      return await _channel.invokeMethod<bool>('isAvailable', {'channel': channel.name}) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> open(CommunicationChannel channel, String uri) async {
    try {
      return await _channel.invokeMethod<bool>('open', {'channel': channel.name, 'uri': uri}) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}

final communicationBridgeProvider = Provider<CommunicationBridge>((ref) => const AndroidCommunicationBridge());
final channelAvailableProvider = FutureProvider.autoDispose.family<bool, CommunicationChannel>((ref, channel) {
  return ref.watch(communicationBridgeProvider).isAvailable(channel);
});

enum ChannelLaunchResult { opened, invalid, unavailable, failed }

class CommunicationLauncher {
  final CommunicationBridge bridge;
  final ContactsRepository repository;
  final Future<bool> Function(Uri uri) signalBrowserFallback;

  CommunicationLauncher({
    required this.bridge,
    required this.repository,
    Future<bool> Function(Uri uri)? signalBrowserFallback,
  }) : signalBrowserFallback = signalBrowserFallback ?? _openSignalInBrowser;

  static Future<bool> _openSignalInBrowser(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  Future<ChannelLaunchResult> launch(CommunicationChannel channel, Contact contact, {String defaultCountryCode = '+967'}) async {
    final uri = CommunicationUris.build(channel, contact, defaultCountryCode: defaultCountryCode);
    if (uri == null) return ChannelLaunchResult.invalid;

    bool opened;
    if (channel == CommunicationChannel.signal) {
      opened = false;
      try {
        if (await bridge.isAvailable(channel)) {
          opened = await bridge.open(channel, uri.toString());
        }
      } catch (_) {
        opened = false;
      }
      if (!opened) {
        try {
          opened = await signalBrowserFallback(uri);
        } catch (_) {
          opened = false;
        }
      }
    } else {
      if (!await bridge.isAvailable(channel)) return ChannelLaunchResult.unavailable;
      opened = await bridge.open(channel, uri.toString());
    }
    if (!opened) return ChannelLaunchResult.failed;
    await repository.recordCommunication(entityId: contact.id, channel: channel.name, title: channel.openedTitle);
    return ChannelLaunchResult.opened;
  }
}
