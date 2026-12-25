import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/dates.dart';
import '../../auth/application/auth_controller.dart';
import '../data/account_repository.dart';
import '../domain/account.dart';
import 'export_button.dart';

class DeleteAccountPage extends ConsumerStatefulWidget {
  const DeleteAccountPage({required this.role, super.key});
  final String role;
  @override
  ConsumerState<DeleteAccountPage> createState() => _DeleteAccountPageState();
}

class _DeleteAccountPageState extends ConsumerState<DeleteAccountPage> {
  final password = TextEditingController();
  String? notice;
  bool hidden = true;
  bool get baker => widget.role == 'baker';

  @override
  void dispose() {
    password.dispose();
    super.dispose();
  }

  Future<void> delete() async {
    if (password.text.isEmpty) {
      setState(() => notice = 'Enter your password.');
      return;
    }
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete your account?'),
        content: const Text('This cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep my account'),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() => notice = null);
    // Once the account is gone the app returns to the sign-in page.
    final problem = await ref
        .read(authControllerProvider.notifier)
        .deleteAccount(password.text);
    if (!mounted || problem == null) return;
    setState(() => notice = problem);
    ref.invalidate(deletionOverviewProvider);
  }

  List<Widget> _form(DeletionOverview overview) {
    final busy = ref.watch(authControllerProvider.select((s) => s.busy));
    if (!overview.available) {
      return const [
        Text('Accounts cannot be deleted right now. Try again later.'),
      ];
    }
    if (overview.blocking.isNotEmpty) {
      return [
        Text(
          'Finish or cancel these orders first',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        for (final order in overview.blocking)
          Card(
            child: ListTile(
              title: Text(order.productName),
              subtitle: Text(
                '${order.reference} · ${longDate(order.serviceDate)}',
              ),
              onTap: () =>
                  context.push('/live/${widget.role}/requests/${order.id}'),
            ),
          ),
        TextButton(
          onPressed: () => ref.invalidate(deletionOverviewProvider),
          child: const Text('Check again'),
        ),
      ];
    }
    return [
      if (overview.pending > 0) ...[
        Text(
          overview.pending == 1
              ? 'You have 1 open request. It will be closed.'
              : 'You have ${overview.pending} open requests. They will be closed.',
        ),
        const SizedBox(height: 16),
      ],
      TextField(
        controller: password,
        enabled: !busy,
        obscureText: hidden,
        autofillHints: const [AutofillHints.password],
        decoration: InputDecoration(
          labelText: 'Your password',
          suffixIcon: IconButton(
            tooltip: hidden ? 'Show password' : 'Hide password',
            icon: Icon(hidden ? Icons.visibility : Icons.visibility_off),
            onPressed: () => setState(() => hidden = !hidden),
          ),
        ),
      ),
      const SizedBox(height: 16),
      FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: Theme.of(context).colorScheme.error,
          foregroundColor: Theme.of(context).colorScheme.onError,
        ),
        onPressed: busy ? null : delete,
        child: Text(busy ? 'Deleting...' : 'Delete my account'),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final title = Theme.of(context).textTheme.titleLarge;
    return Scaffold(
      appBar: AppBar(title: const Text('Delete account')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              Text('What is deleted', style: title),
              Text(
                baker
                    ? 'Your login, profile, bakery page, products, calendar, contacts, private notes, messages and photos, and the orders you added yourself.'
                    : 'Your login, profile, saved bakeries, drafts, messages and photos, and your name, phone number, address and cake instructions on orders.',
              ),
              const SizedBox(height: 16),
              Text('What stays', style: title),
              Text(
                baker
                    ? 'Customers keep their own orders, with the cake, the date and the price, from "Deleted bakery".'
                    : 'Bakeries keep their orders, with the cake, the date and the price, from "Deleted customer". The stars you gave stay without your words. A bakery may have written your name or number in its own contacts or notes; ask the bakery to remove those.',
              ),
              const SizedBox(height: 24),
              const ExportButton(),
              const SizedBox(height: 24),
              if (notice != null) ...[
                Semantics(
                  liveRegion: true,
                  child: Text(
                    notice!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
              ],
              ...ref
                  .watch(deletionOverviewProvider)
                  .when(
                    skipLoadingOnRefresh: true,
                    loading: () => const [LinearProgressIndicator()],
                    error: (error, _) => [
                      Text(authErrorKey(error)),
                      TextButton(
                        onPressed: () =>
                            ref.invalidate(deletionOverviewProvider),
                        child: const Text('Retry'),
                      ),
                    ],
                    data: _form,
                  ),
            ],
          ),
        ),
      ),
    );
  }
}
