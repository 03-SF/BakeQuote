import 'dart:async';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_models.dart';
import '../data/communication_repository.dart';

/// What a tapped push is about.
typedef PushTap = ({String orderId, bool chat});

/// The phone's push service. Tests replace it; [FirebasePush] is the real one.
abstract interface class PushMessaging {
  String get platform;

  /// Whether the person already allowed notifications. Never asks.
  Future<bool> allowed();

  /// Shows the system question.
  Future<bool> ask();

  /// The address of this phone. Listen first, then call [register].
  Stream<String> get addresses;
  Future<void> register();

  /// Pushes tapped while the app runs, and the one that started it.
  Stream<PushTap> get taps;

  /// Makes the address useless, so a signed-out phone gets nothing.
  Future<void> unregister();
}

const _options = FirebaseOptions(
  apiKey: String.fromEnvironment('FIREBASE_API_KEY'),
  appId: String.fromEnvironment('FIREBASE_APP_ID'),
  messagingSenderId: String.fromEnvironment('FIREBASE_SENDER_ID'),
  projectId: String.fromEnvironment('FIREBASE_PROJECT_ID'),
);

class FirebasePush implements PushMessaging {
  FirebasePush._(this._messaging);
  final FirebaseMessaging _messaging;

  /// Null until the owner's Firebase project is configured, and on the web.
  static Future<FirebasePush?> start() async {
    if (kIsWeb ||
        !{
          TargetPlatform.android,
          TargetPlatform.iOS,
        }.contains(defaultTargetPlatform) ||
        [
          _options.apiKey,
          _options.appId,
          _options.messagingSenderId,
          _options.projectId,
        ].any((value) => value.isEmpty)) {
      return null;
    }
    await Firebase.initializeApp(options: _options);
    return FirebasePush._(FirebaseMessaging.instance);
  }

  @override
  String get platform =>
      defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android';

  static bool _granted(NotificationSettings settings) => {
    AuthorizationStatus.authorized,
    AuthorizationStatus.provisional,
  }.contains(settings.authorizationStatus);

  @override
  Future<bool> allowed() async =>
      _granted(await _messaging.getNotificationSettings());
  @override
  Future<bool> ask() async => _granted(await _messaging.requestPermission());
  @override
  Stream<String> get addresses => _messaging.onRegistered;
  @override
  Future<void> register() => _messaging.register();
  @override
  Future<void> unregister() => _messaging.unregister();

  @override
  Stream<PushTap> get taps async* {
    final first = await _messaging.getInitialMessage();
    if (first != null) yield* _tap(first);
    yield* FirebaseMessaging.onMessageOpenedApp.asyncExpand(_tap);
  }

  Stream<PushTap> _tap(RemoteMessage message) async* {
    final orderId = message.data['order_id'];
    if (orderId is String && orderId.isNotEmpty) {
      yield (orderId: orderId, chat: message.data['kind'] == 'message');
    }
  }
}

final pushMessagingProvider = FutureProvider<PushMessaging?>(
  (ref) => FirebasePush.start(),
  retry: (_, _) => null,
);

/// `null` while push is not available on this device or build.
final pushAllowedProvider = FutureProvider<bool?>(
  (ref) async => (await ref.watch(pushMessagingProvider.future))?.allowed(),
  retry: (_, _) => null,
);

/// Links this phone to whoever is signed in, once notifications are allowed.
/// On sign-out the phone gives up its address, and the server drops it when
/// the next push to it fails.
final pushRegistrationProvider = FutureProvider.autoDispose<void>((ref) async {
  final signedIn = ref.watch(
    authControllerProvider.select(
      (s) => s.phase == AuthPhase.signedIn ? s.identity?.id : null,
    ),
  );
  if (signedIn == null) return;
  if (await ref.watch(pushAllowedProvider.future) != true) return;
  final push = (await ref.read(pushMessagingProvider.future))!;
  final repository = await ref.watch(communicationRepositoryProvider.future);
  if (!ref.mounted) return;
  final addresses = push.addresses.listen(
    (address) => unawaited(
      repository.registerDevice(address, push.platform).catchError((_) {}),
    ),
  );
  ref.onDispose(() {
    unawaited(addresses.cancel());
    unawaited(push.unregister().catchError((_) {}));
  });
  await push.register();
}, retry: (_, _) => null);

/// Offers push where it can work and is not on yet.
class PushPrompt extends ConsumerWidget {
  const PushPrompt({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      ref.watch(pushAllowedProvider).value != false
      ? const SizedBox.shrink()
      : Card(
          child: ListTile(
            title: const Text('Get told even when the app is closed'),
            trailing: FilledButton.tonal(
              onPressed: () async {
                final push = await ref.read(pushMessagingProvider.future);
                await push?.ask();
                ref.invalidate(pushAllowedProvider);
              },
              child: const Text('Turn on'),
            ),
          ),
        );
}
