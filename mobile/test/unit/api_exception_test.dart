import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gso_reserve/core/network/api_exception.dart';

DioException _error(int status, Object? data) {
  final options = RequestOptions(path: '/reservations/');
  return DioException(
    requestOptions: options,
    response: Response<Object?>(
      requestOptions: options,
      statusCode: status,
      data: data,
    ),
  );
}

void main() {
  test('maps DRF field errors to a readable message', () {
    final exception = ApiException.fromDio(
      _error(400, {
        'expected_participants': ['Expected participants must be at least 1.'],
      }),
    );
    expect(exception.status, 400);
    expect(exception.message, 'Expected participants must be at least 1.');
    expect(exception.fieldErrors['expected_participants'], isNotNull);
  });

  test('exposes payment warning code and payment body', () {
    final exception = ApiException.fromDio(
      _error(409, {
        'detail': 'Outstanding balance must be acknowledged.',
        'code': 'PAYMENT_WARNING',
        'payment': {'is_outstanding': true},
      }),
    );
    expect(exception.isConflict, isTrue);
    expect(exception.isPaymentWarning, isTrue);
    expect(exception.payment['is_outstanding'], isTrue);
  });

  test('exposes check-in override metadata', () {
    final exception = ApiException.fromDio(
      _error(403, {
        'detail': 'Check-in is not available yet.',
        'code': 'check_in_not_open',
        'requires_override': true,
        'check_in_open_time': '2026-12-01T05:00:00+0800',
      }),
    );
    expect(exception.requiresEarlyOverride, isTrue);
    expect(exception.checkInOpenTime, isNotNull);
  });

  test('maps transport failure to status 0 without leaking internals', () {
    final exception = ApiException.fromDio(
      DioException(
        requestOptions: RequestOptions(path: '/reservations/'),
        type: DioExceptionType.connectionError,
      ),
    );
    expect(exception.status, 0);
    expect(exception.isNetwork, isTrue);
    expect(exception.message, contains('Cannot reach'));
  });

  test('maps 429 to a throttling message', () {
    final exception = ApiException.fromDio(_error(429, {}));
    expect(exception.isThrottled, isTrue);
    expect(exception.message, contains('Too many requests'));
  });
}
