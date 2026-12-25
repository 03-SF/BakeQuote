/// Money is whole paisa everywhere in code; people only type and see rupees.
void money(dynamic value) {
  if (value is! int || value < 0 || value > 100000000000) {
    throw const FormatException(
      'Enter a nonnegative price up to PKR 1,000,000,000',
    );
  }
}

/// Reads rupees as typed: `5800`, `5800.50`, `5,800` or `1,00,000`.
int parsePkr(String input) {
  var text = input.trim();
  if (RegExp(r'^\d{1,3}(?:,\d{2,3})*,\d{3}(?:\.\d{1,2})?$').hasMatch(text)) {
    text = text.replaceAll(',', '');
  }
  final match = RegExp(r'^(\d{1,10})(?:\.(\d{1,2}))?$').firstMatch(text);
  if (match == null) {
    throw const FormatException('Enter PKR with up to two decimal places');
  }
  final value =
      int.parse(match[1]!) * 100 + int.parse((match[2] ?? '').padRight(2, '0'));
  money(value);
  return value;
}

/// [parsePkr] for form fields: null when the text is not a usable amount.
int? tryParsePkr(String input) {
  try {
    return parsePkr(input);
  } on FormatException {
    return null;
  }
}

String pkrInput(int value) =>
    '${value ~/ 100}.${(value % 100).toString().padLeft(2, '0')}';
String pkr(int value) => 'PKR ${pkrInput(value)}';
