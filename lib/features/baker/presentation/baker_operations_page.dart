import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/dates.dart';
import '../../../core/money.dart';
import '../../orders/domain/order_rules.dart';
import '../../requests/domain/request.dart';
import '../../requests/presentation/order_list.dart';
import '../data/baker_operations_repository.dart';
import '../domain/baker_operations.dart';

class BakerTodayPage extends ConsumerWidget {
  const BakerTodayPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final day = ref.watch(bakerTodayProvider(null));
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Text('Today', style: Theme.of(context).textTheme.headlineLarge),
        const Text('Confirmed orders due today.'),
        day.when(
          skipLoadingOnReload: true,
          loading: () => const LinearProgressIndicator(),
          error: (error, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                error is BakerOperationsFailure
                    ? error.message
                    : 'Could not load today. Retry the request.',
              ),
              TextButton(
                onPressed: () => ref.invalidate(bakerTodayProvider(null)),
                child: const Text('Retry'),
              ),
            ],
          ),
          data: (value) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!value.acceptsOrders) ...[
                const Text(
                  'Customers cannot order yet. Complete and activate your bakery, then set your availability.',
                ),
                FilledButton(
                  onPressed: () => context.go('/live/baker/setup'),
                  child: const Text('Open baker setup'),
                ),
                OutlinedButton(
                  onPressed: () => context.go('/live/baker/calendar'),
                  child: const Text('Set availability'),
                ),
              ],
              if (value.timezone.isNotEmpty)
                Text('${longDate(value.date)} · ${value.timezone}'),
              if (value.pending == 0)
                const Text('No new requests.')
              else
                TextButton(
                  onPressed: () => context.go('/live/baker/orders?show=new'),
                  child: Text(
                    value.pending == 1
                        ? 'See 1 new request'
                        : 'See ${value.pending} new requests',
                  ),
                ),
              if (value.timezone.isNotEmpty && value.orders.isEmpty)
                const Text('No confirmed production for this date.'),
              for (final order in value.orders) DueOrderCard(order),
            ],
          ),
        ),
        const Divider(height: 40),
        const _QuickAddPanel(),
        const Divider(height: 40),
        OutlinedButton.icon(
          onPressed: () => context.push('/live/baker/contacts'),
          icon: const Icon(Icons.contacts_outlined),
          label: const Text('Your contacts'),
        ),
      ],
    );
  }
}

/// A confirmed order with what the baker needs on the day.
class DueOrderCard extends StatelessWidget {
  const DueOrderCard(this.order, {super.key});
  final BakerOrderSummary order;
  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      title: Text(
        order.dueTime == null
            ? order.name
            : '${clockTime(order.dueTime!)} · ${order.name}',
      ),
      subtitle: Text(
        '${orderStatusLabel(order.status)} · ${order.product}\nPrice: ${pkr(order.totalPaisa)}\n${balanceText(order.totalPaisa, order.receivedPaisa)}\n${order.reference}',
      ),
      onTap: () => context.push('/live/baker/requests/${order.id}'),
    ),
  );
}

/// Everything on one calendar date: orders to make, then requests to answer.
class DayOrders extends ConsumerWidget {
  const DayOrders({required this.businessId, required this.date, super.key});
  final String businessId, date;
  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ref
          .watch(bakerTodayProvider(date))
          .when(
            skipLoadingOnReload: true,
            loading: () => const LinearProgressIndicator(),
            error: (_, _) => TextButton(
              onPressed: () => ref.invalidate(bakerTodayProvider(date)),
              child: const Text('Could not load this date. Retry'),
            ),
            data: (day) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  day.orders.isEmpty
                      ? 'No confirmed orders on this date.'
                      : 'Orders due: ${day.orders.length}',
                ),
                for (final order in day.orders) DueOrderCard(order),
              ],
            ),
          ),
      const Text('New requests for this date'),
      PagedOrders(
        query: (
          businessId: businessId,
          filter: OrderFilter.pending,
          search: '',
          date: date,
          newestFirst: false,
        ),
        empty: 'None.',
      ),
    ],
  );
}

class _QuickAddPanel extends ConsumerStatefulWidget {
  const _QuickAddPanel();
  @override
  ConsumerState<_QuickAddPanel> createState() => _QuickAddPanelState();
}

class _QuickAddPanelState extends ConsumerState<_QuickAddPanel> {
  final name = TextEditingController();
  final phone = TextEditingController();
  final amount = TextEditingController();
  final product = TextEditingController();
  final notes = TextEditingController();
  late final fields = [name, phone, product, amount, notes];
  DateTime? date;
  bool busy = false, acknowledge = false;
  String? message;

  // Kept while the same order is retried, so a lost reply cannot add it twice.
  String? operationId;
  String attempted = '';

  Future<void> chooseContact() async {
    final contact = await context.push<BakerContact>(
      '/live/baker/contacts?pick=1',
    );
    if (contact == null || !mounted) return;
    name.text = contact.name;
    phone.text = contact.phone;
  }

  @override
  void dispose() {
    for (final field in fields) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> add() async {
    final total = tryParsePkr(amount.text);
    if (name.text.trim().isEmpty ||
        total == null ||
        total <= 0 ||
        date == null) {
      setState(
        () =>
            message = 'Enter a name, a price such as 5800, and a service date.',
      );
      return;
    }
    setState(() {
      busy = true;
      message = null;
    });
    try {
      final repository = await ref.read(
        bakerOperationsRepositoryProvider.future,
      );
      final order = [
        for (final field in fields) field.text,
        date,
        acknowledge,
      ].join('\n');
      if (operationId == null || order != attempted) {
        operationId = repository.newOperationId();
        attempted = order;
      }
      await repository.addManualOrder(
        operationId: operationId!,
        name: name.text.trim(),
        phone: phone.text.trim(),
        date: date!,
        totalPaisa: total,
        product: product.text.trim(),
        notes: notes.text.trim(),
        acknowledgeLeadTime: acknowledge,
      );
      if (mounted) {
        // A second tap must not add the same order again.
        operationId = null;
        for (final field in fields) {
          field.clear();
        }
        setState(() {
          date = null;
          acknowledge = false;
          message = 'Order added.';
        });
        refreshOrderLists(ref);
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => message = error is BakerOperationsFailure
              ? error.message
              : 'Could not add the order. Retry; it will not be added twice.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        'Add an order yourself',
        style: Theme.of(context).textTheme.headlineSmall,
      ),
      const Text(
        'For orders taken by phone or in person. It is confirmed straight away and uses a slot on its date.',
      ),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        onPressed: busy ? null : chooseContact,
        icon: const Icon(Icons.contacts_outlined),
        label: const Text('Choose a saved contact'),
      ),
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: TextField(
          controller: name,
          maxLength: 100,
          decoration: const InputDecoration(
            labelText: 'Customer name',
            counterText: '',
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: TextField(
          controller: phone,
          keyboardType: TextInputType.phone,
          maxLength: 40,
          decoration: const InputDecoration(
            labelText: 'Phone',
            counterText: '',
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: TextField(
          controller: product,
          maxLength: 120,
          decoration: const InputDecoration(
            labelText: 'What are they ordering?',
            counterText: '',
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: TextField(
          controller: amount,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
            labelText: 'Final price (PKR)',
            helperText: 'For example 5800',
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(top: 12),
        child: TextField(
          controller: notes,
          maxLines: 3,
          minLines: 1,
          maxLength: 1000,
          decoration: const InputDecoration(
            labelText: 'Order notes',
            counterText: '',
          ),
        ),
      ),
      const SizedBox(height: 12),
      OutlinedButton(
        onPressed: busy
            ? null
            : () async {
                final picked = await showDatePicker(
                  context: context,
                  firstDate: DateTime.now(),
                  lastDate: DateTime.now().add(const Duration(days: 730)),
                  initialDate: date ?? DateTime.now(),
                );
                if (picked != null) setState(() => date = picked);
              },
        child: Text(
          date == null
              ? 'Choose service date'
              : 'Service date: ${longDate(date!.toIso8601String().substring(0, 10))}',
        ),
      ),
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        value: acknowledge,
        onChanged: busy
            ? null
            : (value) => setState(() => acknowledge = value == true),
        title: const Text('Allow a date sooner than my usual lead time'),
      ),
      if (message != null) Text(message!),
      FilledButton(
        onPressed: busy ? null : add,
        child: const Text('Add order'),
      ),
    ],
  );
}
