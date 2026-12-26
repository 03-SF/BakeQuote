import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../core/config/backend_config.dart';

/// Opens the owner's terms and privacy policy, once this build knows them.
class LegalLinks extends ConsumerWidget {
  const LegalLinks({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final config = ref.watch(backendConfigProvider);
    if (!config.hasLegalTexts) return const SizedBox.shrink();
    Widget link(String label, String url) => TextButton(
      onPressed: () async {
        final messenger = ScaffoldMessenger.of(context);
        final opened = await launchUrl(
          Uri.parse(url),
          mode: LaunchMode.externalApplication,
        ).catchError((_) => false);
        if (opened) return;
        messenger.showSnackBar(SnackBar(content: Text('Could not open $url')));
      },
      child: Text(label),
    );
    return Wrap(
      children: [
        link('Terms of use', config.termsUrl),
        link('Privacy policy', config.privacyUrl),
      ],
    );
  }
}
