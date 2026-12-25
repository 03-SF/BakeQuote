import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Counts signs that something new is on the server. A list that watches one of
/// the counters loads again when it changes. [orderId] says which order the
/// last sign was about, or is null when anything may have changed.
typedef LiveChange = ({int messages, int orders, String? orderId});

class LiveChanges extends Notifier<LiveChange> {
  @override
  LiveChange build() => (messages: 0, orders: 0, orderId: null);

  void message(String? orderId) => state = (
    messages: state.messages + 1,
    orders: state.orders,
    orderId: orderId,
  );
  void order(String? orderId) => state = (
    messages: state.messages,
    orders: state.orders + 1,
    orderId: orderId,
  );
  void everything() => state = (
    messages: state.messages + 1,
    orders: state.orders + 1,
    orderId: null,
  );
}

final liveChangesProvider = NotifierProvider<LiveChanges, LiveChange>(
  LiveChanges.new,
);

/// Whether [now] says that this order's own page is out of date.
bool orderChanged(LiveChange? before, LiveChange now, String orderId) =>
    now.orders != before?.orders &&
    (now.orderId == null || now.orderId == orderId);
