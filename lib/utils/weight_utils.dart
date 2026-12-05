class WeightUtils {
  static const double kgToLb = 2.20462;

  static String _formatCleanNumber(double value) {
    final rounded = (value * 100).round() / 100;
    if (rounded == rounded.roundToDouble()) {
      return rounded.round().toString();
    }
    return rounded
        .toString()
        .replaceFirst(RegExp(r'\.0+$'), '')
        .replaceFirst(RegExp(r'(\.\d*?)0+$'), r'$1');
  }

  static String formatWeightForDisplay(String rawKgValue, String weightUnit) {
    final str = rawKgValue.trim();
    if (str.isEmpty || str == '-') return str;

    final numValue = double.tryParse(str.replaceAll(',', '.'));
    if (numValue == null || !numValue.isFinite) return str;
    if (numValue == 0) return '0';

    if (weightUnit == 'imperial' || weightUnit == 'lb') {
      final inLb = numValue * kgToLb;
      final step = inLb < 20 ? 1.0 : 2.5;
      final snapped = (inLb / step).round() * step;
      return _formatCleanNumber(snapped);
    }

    final isCleanKg = (numValue - (numValue * 4).round() / 4).abs() < 0.001;
    if (isCleanKg) {
      return _formatCleanNumber(numValue);
    }
    final snapped = (numValue / 0.5).round() * 0.5;
    return _formatCleanNumber(snapped);
  }

  static String parseWeightInputToKg(String inputValue, String weightUnit) {
    final str = inputValue.trim();
    if (str.isEmpty || str == '-') return str;

    final normalized = str.replaceAll(',', '.');
    final numValue = double.tryParse(normalized);
    if (numValue == null || !numValue.isFinite) return str;

    if (weightUnit != 'imperial' && weightUnit != 'lb') {
      return normalized;
    }

    final inKg = numValue / kgToLb;
    final rounded = (inKg * 10000).round() / 10000;
    return rounded
        .toString()
        .replaceFirst(RegExp(r'\.0+$'), '')
        .replaceFirst(RegExp(r'(\.\d*?)0+$'), r'$1');
  }
}
