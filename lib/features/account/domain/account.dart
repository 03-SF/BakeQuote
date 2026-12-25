/// An agreed order that must be finished or cancelled before deleting.
typedef BlockingOrder = ({
  String id,
  String reference,
  String productName,
  String serviceDate,
});

class DeletionOverview {
  const DeletionOverview({
    required this.available,
    required this.pending,
    required this.blocking,
  });

  /// False while the server cannot remove files, so nothing is half deleted.
  final bool available;

  /// Open requests that deleting the account closes.
  final int pending;
  final List<BlockingOrder> blocking;
}
