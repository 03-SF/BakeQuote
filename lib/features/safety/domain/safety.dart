/// Reasons a person can give, in the order they are offered.
const reportReasons = {
  'spam': 'Spam or a scam',
  'harassment': 'Rude, threatening or abusive',
  'safety': 'A safety problem',
  'other': 'Something else',
};

class BlockedPerson {
  const BlockedPerson(this.id, this.name, this.since);
  final String id, name, since;
}

class ReportSummary {
  const ReportSummary({
    required this.id,
    required this.sequence,
    required this.reason,
    required this.body,
    required this.createdAt,
    required this.reference,
    required this.reporter,
  });
  final String id, reason, body, createdAt, reference;

  /// `customer` or `baker`.
  final String reporter;
  final int sequence;
}

typedef ReportParty = ({String name, bool suspended});
typedef ReportMessage = ({String from, String body, int photos, String at});
typedef ReportAction = ({String action, String note, String at});
typedef ReportedReview = ({int rating, String body, bool hidden});

class ReportDetails {
  const ReportDetails({
    required this.reason,
    required this.body,
    required this.resolved,
    required this.createdAt,
    required this.reporter,
    required this.reference,
    required this.productName,
    required this.orderStatus,
    required this.customer,
    required this.baker,
    required this.messages,
    required this.actions,
    this.review,
  });
  final String reason, body, createdAt, reporter;
  final String reference, productName, orderStatus;
  final bool resolved;
  final ReportParty customer, baker;
  final ReportedReview? review;
  final List<ReportMessage> messages;
  final List<ReportAction> actions;
}

const reportActionLabels = {
  'resolve': 'Close report',
  'reopen': 'Open report again',
  'hide_review': 'Hide review',
  'show_review': 'Show review again',
  'suspend_customer': 'Suspend customer',
  'unsuspend_customer': 'End customer suspension',
  'suspend_baker': 'Suspend baker',
  'unsuspend_baker': 'End baker suspension',
};

/// What an operator can do with this report now.
List<String> availableActions(ReportDetails report) => [
  if (report.review case final review?)
    review.hidden ? 'show_review' : 'hide_review',
  report.customer.suspended ? 'unsuspend_customer' : 'suspend_customer',
  report.baker.suspended ? 'unsuspend_baker' : 'suspend_baker',
  report.resolved ? 'reopen' : 'resolve',
];
