import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/dates.dart';
import '../../../core/money.dart';
import '../../availability/domain/availability.dart' show serviceDate;
import '../../baker/data/baker_operations_repository.dart';
import '../../orders/domain/order_rules.dart';
import '../application/request_controller.dart';
import '../domain/request.dart';

/// Reloads every list that shows an order after one of them changes.
void refreshOrderLists(WidgetRef ref) {
  ref.invalidate(orderPageProvider);
  ref.invalidate(bakerTodayProvider);
  ref.invalidate(bakerOrderDaysProvider);
}

/// All orders of a customer, or of the bakery [businessId], with search.
class OrderListPage extends ConsumerStatefulWidget {
  const OrderListPage({
    this.businessId,
    this.initialFilter = OrderFilter.active,
    super.key,
  });
  final String? businessId;
  final OrderFilter initialFilter;
  @override
  ConsumerState<OrderListPage> createState() => _OrderListPageState();
}

class _OrderListPageState extends ConsumerState<OrderListPage> {
  final search = TextEditingController();
  Timer? typing;
  late OrderFilter filter = widget.initialFilter;
  String text = '';
  String? date;
  bool newestFirst = false;

  @override
  void dispose() {
    typing?.cancel();
    search.dispose();
    super.dispose();
  }

  /// Waits for a pause in typing, so each letter is not a separate request.
  void typed(String value) {
    typing?.cancel();
    typing = Timer(const Duration(milliseconds: 400), () {
      if (mounted) setState(() => text = value.trim());
    });
  }

  Future<void> pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 3),
      initialDate: date == null ? now : DateTime.parse(date!),
    );
    if (picked != null && mounted) setState(() => date = serviceDate(picked));
  }

  @override
  Widget build(BuildContext context) {
    final baker = widget.businessId != null;
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Text('Orders', style: Theme.of(context).textTheme.headlineLarge),
        const SizedBox(height: 12),
        TextField(
          controller: search,
          maxLength: 100,
          onChanged: typed,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            labelText: 'Search orders',
            helperText: baker
                ? 'Customer name, phone, product or order number'
                : 'Bakery, product or order number',
            helperMaxLines: 3,
            counterText: '',
            prefixIcon: const Icon(Icons.search),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final option
                in baker ? OrderFilter.forBaker : OrderFilter.forCustomer)
              ChoiceChip(
                label: Text(option.label),
                selected: filter == option,
                onSelected: (_) => setState(() => filter = option),
              ),
          ],
        ),
        Wrap(
          spacing: 8,
          children: [
            TextButton.icon(
              onPressed: pickDate,
              icon: const Icon(Icons.event),
              label: Text(date == null ? 'Any date' : longDate(date!)),
            ),
            if (date != null)
              TextButton(
                onPressed: () => setState(() => date = null),
                child: const Text('Clear date'),
              ),
            TextButton.icon(
              onPressed: () => setState(() => newestFirst = !newestFirst),
              icon: const Icon(Icons.sort),
              label: Text(
                newestFirst ? 'Sorted by newest' : 'Sorted by date needed',
              ),
            ),
            TextButton.icon(
              onPressed: () => refreshOrderLists(ref),
              icon: const Icon(Icons.refresh),
              label: const Text('Refresh'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        PagedOrders(
          query: (
            businessId: widget.businessId,
            filter: filter,
            search: text,
            date: date,
            newestFirst: newestFirst,
          ),
          empty: text.isEmpty && date == null
              ? 'No orders here yet.'
              : 'No orders match. Try another name, date or group.',
        ),
      ],
    );
  }
}

/// Pages of one query, each added below the last.
class PagedOrders extends ConsumerStatefulWidget {
  const PagedOrders({required this.query, this.empty = '', super.key});
  final OrderQuery query;
  final String empty;
  @override
  ConsumerState<PagedOrders> createState() => _PagedOrdersState();
}

class _PagedOrdersState extends ConsumerState<PagedOrders> {
  List<String?> cursors = [null];

  @override
  void didUpdateWidget(PagedOrders oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.query != widget.query) cursors = [null];
  }

  @override
  Widget build(BuildContext context) {
    // An order that moved between two loads must not be listed twice.
    final shown = <String>{};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, cursor) in cursors.indexed)
          ...ref
              .watch(orderPageProvider((widget.query, cursor)))
              .when(
                skipLoadingOnReload: true,
                loading: () => const [LinearProgressIndicator()],
                error: (error, _) => [
                  Text(
                    error is RequestFailure
                        ? error.message
                        : 'Could not load orders.',
                  ),
                  TextButton(
                    onPressed: () => ref.invalidate(
                      orderPageProvider((widget.query, cursor)),
                    ),
                    child: const Text('Retry'),
                  ),
                ],
                data: (rows) => [
                  if (index == 0 && rows.isEmpty && widget.empty.isNotEmpty)
                    Text(widget.empty),
                  for (final row in rows)
                    if (shown.add(row.id))
                      OrderCard(row, baker: widget.query.businessId != null),
                  if (index == cursors.length - 1 &&
                      rows.length == orderPageSize)
                    TextButton(
                      onPressed: () =>
                          setState(() => cursors = [...cursors, rows.last.id]),
                      child: const Text('Show more orders'),
                    ),
                ],
              ),
      ],
    );
  }
}

class OrderCard extends StatelessWidget {
  const OrderCard(this.order, {required this.baker, super.key});
  final RequestRecord order;
  final bool baker;
  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      title: Text(baker ? order.input.name : order.businessName),
      subtitle: Text(
        '${orderStatusLabel(order.status)} · ${longDate(order.input.date)}\n'
        '${order.productName}\n'
        '${order.manual || order.status != 'pending'
            ? 'Price'
            : order.currentQuoteVersion > 1
            ? 'Quote'
            : 'Estimate'} ${pkr(order.total)}\n'
        '${order.reference}',
      ),
      onTap: () => context.push(
        '/live/${baker ? 'baker' : 'customer'}/requests/${order.id}',
      ),
    ),
  );
}
