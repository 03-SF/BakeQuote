import 'dart:convert';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/config/backend_config.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_models.dart';
import '../domain/account.dart';

class AccountRepository {
  AccountRepository(this.client, this.userId);
  final SupabaseClient client;
  final String userId;

  Future<dynamic> _rpc(String name) async {
    void session() {
      if (client.auth.currentUser?.id != userId) {
        throw const UserFacingFailure('Session changed. Sign in again.');
      }
    }

    session();
    final result = await client.rpc(name);
    session();
    return result;
  }

  Future<DeletionOverview> deletionOverview() async {
    final row = await _rpc('deletion_overview');
    return DeletionOverview(
      available: row['available'],
      pending: row['pending'],
      blocking: [
        for (final o in row['blocking'])
          (
            id: o['id'] as String,
            reference: o['reference'] as String,
            productName: o['product_name'] as String? ?? 'Order',
            serviceDate: o['service_date'] as String,
          ),
      ],
    );
  }

  /// Everything BakeQuote keeps about this person, as a readable JSON file.
  Future<Uint8List> export() async => utf8.encode(
    const JsonEncoder.withIndent(
      '  ',
    ).convert(await _rpc('account_export_snapshot')),
  );
}

final accountRepositoryProvider = Provider.autoDispose<AccountRepository>((
  ref,
) {
  final session = ref.watch(
    authControllerProvider.select(
      (s) => (signedIn: s.phase == AuthPhase.signedIn, user: s.identity?.id),
    ),
  );
  if (ref.watch(backendConfigProvider).isPreview || !session.signedIn) {
    throw const UserFacingFailure('Sign in again.');
  }
  return AccountRepository(ref.watch(supabaseClientProvider), session.user!);
}, retry: (_, _) => null);

final deletionOverviewProvider = FutureProvider.autoDispose<DeletionOverview>(
  (ref) => ref.watch(accountRepositoryProvider).deletionOverview(),
  retry: (_, _) => null,
);

/// Hands a file to the phone's share sheet, where it can be saved, or to the
/// browser's downloads. Returns false if the person closed the sheet.
typedef SaveFile =
    Future<bool> Function(String name, Uint8List bytes, Rect? origin);

final saveFileProvider = Provider<SaveFile>(
  (ref) => (name, bytes, origin) async {
    final file = XFile.fromData(
      bytes,
      mimeType: 'application/json',
      name: name,
    );
    // Not every browser can share, but every browser can download.
    if (kIsWeb) {
      await file.saveTo(name);
      return true;
    }
    final result = await SharePlus.instance.share(
      ShareParams(
        files: [file],
        fileNameOverrides: [name],
        sharePositionOrigin: origin,
      ),
    );
    return result.status != ShareResultStatus.dismissed;
  },
);
