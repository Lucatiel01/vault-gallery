import 'dart:math' as math;

/// Password policy: 12+ characters, passphrase-first, no composition rules.
class PasswordPolicy {
  static const int minLength = 12;
  static const int maxLength = 256;

  /// Returns an error message when the password is unacceptable, else null.
  static String? validate(String password) {
    if (password.length < minLength) {
      return 'Password must be at least $minLength characters. '
          'A few random words works well.';
    }
    if (password.length > maxLength) {
      return 'Password is too long (max $maxLength characters).';
    }
    if (password.trim().isEmpty) {
      return 'Password cannot be only whitespace.';
    }
    return null;
  }

  /// Rough 0..1 estimate for the strength meter. Deliberately conservative:
  /// rewards length and variety, penalizes repetition and simple sequences.
  static double strength(String password) {
    if (password.isEmpty) return 0;
    var classes = 0;
    if (RegExp(r'[a-z]').hasMatch(password)) classes++;
    if (RegExp(r'[A-Z]').hasMatch(password)) classes++;
    if (RegExp(r'[0-9]').hasMatch(password)) classes++;
    if (RegExp(r'[^a-zA-Z0-9]').hasMatch(password)) classes++;

    // Approximate entropy from length and character-class diversity.
    var poolBits = 0.0;
    if (classes == 1) {
      poolBits = 26;
    } else if (classes == 2) {
      poolBits = 38;
    } else if (classes == 3) {
      poolBits = 48;
    } else if (classes >= 4) {
      poolBits = 60;
    }
    if (classes == 0) return 0;

    var entropy = password.length * (math.log(poolBits) / math.ln2);

    // Penalize low-diversity / repetitive input.
    final unique = password.split('').toSet().length;
    final uniqueRatio = unique / password.length;
    if (uniqueRatio < 0.35) entropy *= 0.55;
    if (RegExp(r'(.)\1{2,}').hasMatch(password)) entropy *= 0.7;
    if (RegExp(
      r'(0123|1234|2345|3456|4567|5678|6789|abcd|qwer|asdf|zxcv)',
      caseSensitive: false,
    ).hasMatch(password)) {
      entropy *= 0.65;
    }

    // A multi-word passphrase bonus (spaces or long lowercase runs).
    final words =
        password.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    if (words >= 3) entropy += 12;

    return (entropy / 80).clamp(0.0, 1.0);
  }

  static String strengthLabel(double strength) {
    if (strength < 0.25) return 'Weak';
    if (strength < 0.5) return 'Fair';
    if (strength < 0.75) return 'Good';
    return 'Strong';
  }
}
