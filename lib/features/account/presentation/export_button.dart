import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../auth/application/auth_controller.dart';
import '../data/account_repository.dart';

class ExportButton extends ConsumerStatefulWidget {
  const ExportButton({super.key});
  @override
  ConsumerState<ExportButton> createState() => _ExportButtonState();
}

class _ExportButtonState extends ConsumerState<ExportButton> {
  bool busy = false;
  String? notice;

  Future<void> export() async {
    // An iPad opens the share sheet next to the button.
    final box = context.findRenderObject() as RenderBox?;
    final origin = box == null
        ? null
        : box.localToGlobal(Offset.zero) & box.size;
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      final bytes = await ref.read(accountRepositoryProvider).export();
      if (!mounted) return;
      final day = DateTime.now().toIso8601String().substring(0, 10);
      final saved = await ref.read(saveFileProvider)(
        'bakequote-data-$day.json',
        bytes,
        origin,
      );
      if (mounted) {
        setState(
          () => notice = saved ? 'Your file is ready.' : 'Nothing was saved.',
        );
      }
    } catch (error) {
      if (mounted) setState(() => notice = authErrorKey(error));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      OutlinedButton(
        onPressed: busy ? null : export,
        child: Text(busy ? 'Preparing your file...' : 'Download my data'),
      ),
      const SizedBox(height: 4),
      const Text(
        'A file with your profile, orders, prices and messages. Photos are not included. Anyone who opens it can read it.',
      ),
      if (notice != null) Semantics(liveRegion: true, child: Text(notice!)),
    ],
  );
}
