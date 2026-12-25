const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// `2027-01-04` becomes `Mon 4 Jan 2027`. Anything else is shown unchanged.
String longDate(String iso) {
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(iso)) return iso;
  final day = DateTime.parse('${iso}T00:00:00Z');
  return '${_days[day.weekday - 1]} ${day.day} ${_months[day.month - 1]} ${day.year}';
}

/// A server time as a day in the reader's own timezone, such as `25 Dec 2026`.
String dayLabel(String iso) {
  final at = DateTime.parse(iso).toLocal();
  return '${at.day} ${_months[at.month - 1]} ${at.year}';
}

/// A server time in the reader's own timezone, such as `Fri 25 Dec, 3:05 PM`.
/// Other years are named.
String momentLabel(String iso) {
  final at = DateTime.parse(iso).toLocal();
  final year = at.year == DateTime.now().year ? '' : ' ${at.year}';
  return '${_days[at.weekday - 1]} ${at.day} ${_months[at.month - 1]}$year, ${clockTime('${at.hour}:${at.minute.toString().padLeft(2, '0')}')}';
}

/// `15:00` becomes `3:00 PM`.
String clockTime(String time) {
  final parts = time.split(':');
  final hour = int.parse(parts[0]);
  return '${hour % 12 == 0 ? 12 : hour % 12}:${parts[1]} ${hour < 12 ? 'AM' : 'PM'}';
}
