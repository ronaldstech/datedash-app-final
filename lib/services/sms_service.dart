import 'dart:math';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../config/app_config.dart';

class SmsService {
  /// Sends an OTP using TelcoMW's JSON API.
  Future<bool> sendOtp({
    required String phoneNumber,
    required String code,
  }) async {
    try {
      if (AppConfig.telcomApiKey.isEmpty || AppConfig.telcomApiPassword.isEmpty) {
        debugPrint('SmsService: TelcoMW credentials are not configured.');
        return false;
      }

      final formattedNumber = _normalizePhoneNumber(phoneNumber);
      final message = 'Your Snellum verification code is: $code';

      debugPrint('SmsService: Sending OTP via TelcoMW');

      final response = await http
          .post(
            Uri.parse(AppConfig.telcomApiUrl),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'api_key': AppConfig.telcomApiKey,
              'password': AppConfig.telcomApiPassword,
              'from': AppConfig.telcomSenderId,
            },
            body: jsonEncode([
              {'message': message, 'phone': formattedNumber},
            ]),
          )
          .timeout(const Duration(seconds: 20));

      debugPrint('SmsService response [${response.statusCode}]: ${response.body}');
      if (response.statusCode < 200 || response.statusCode >= 300) return false;

      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic> ||
          decoded['type']?.toString().toLowerCase() != 'success') {
        return false;
      }

      final feedback = decoded['feedback'];
      if (feedback is List && feedback.isNotEmpty) {
        final first = feedback.first;
        if (first is Map) {
          final code = int.tryParse(first['code']?.toString() ?? '');
          final status = int.tryParse(first['status']?.toString() ?? '');
          return code == 200 && status != 0;
        }
      }
      return decoded['code']?.toString() == '200';
    } catch (e) {
      debugPrint('SmsService exception: $e');
      return false;
    }
  }

  /// Generates a secure random 6-digit verification code.
  String generateOtpCode() {
    final random = Random.secure();
    return (100000 + random.nextInt(900000)).toString();
  }

  /// TelcoMW expects Malawi numbers in international format (265XXXXXXXXX).
  String _normalizePhoneNumber(String phone) {
    String cleaned = phone.replaceAll(RegExp(r'[\s\-()]'), '');
    if (cleaned.startsWith('+')) cleaned = cleaned.substring(1);
    if (cleaned.startsWith('0')) {
      cleaned = '265${cleaned.substring(1)}';
    }
    return cleaned;
  }
}
