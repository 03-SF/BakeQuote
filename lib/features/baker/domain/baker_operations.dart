import '../../../core/money.dart';

/// What is left to collect, in words the baker can act on.
String balanceText(int total, int received) => switch (total - received) {
  0 => 'Paid in full',
  final int left when left > 0 => 'Balance to collect: ${pkr(left)}',
  final int over => 'Received ${pkr(-over)} more than the price',
};

class BakerDay {
  const BakerDay({
    required this.date,
    required this.timezone,
    required this.pending,
    required this.orders,
    this.active = true,
  });
  final String date, timezone;
  final bool active;
  final int pending;
  final List<BakerOrderSummary> orders;

  /// Customers can order once the bakery is active and its availability is set.
  bool get acceptsOrders => active && timezone.isNotEmpty;
}

class BakerOrderSummary {
  const BakerOrderSummary({
    required this.id,
    required this.reference,
    required this.status,
    required this.date,
    required this.name,
    required this.totalPaisa,
    this.product = '',
    this.receivedPaisa = 0,
    this.dueTime,
  });
  final String id, reference, status, date, name, product;
  final int totalPaisa, receivedPaisa;

  /// Local bakery time such as `15:00`; manual orders may not have one.
  final String? dueTime;
}

/// Orders on one calendar date.
typedef OrderDay = ({int booked, int pending});

class BakerContact {
  const BakerContact(this.id, this.name, this.phone, this.notes);
  final String id, name, phone, notes;
}
