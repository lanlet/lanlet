import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:lanlet/failures.dart';

void main() {
  test(
    'connection and password messages retain guidance without diagnostics or secrets',
    () {
      for (final english in [false, true]) {
        for (final error in [
          const SocketException('connect secret-token 192.0.2.35:19490'),
          TimeoutException('http://user:secret-token@192.0.2.35:19490/'),
          const FormatException('wrong password secret-token'),
          const FormatException(
            'Invalid node address',
            'http://user:secret-token@192.0.2.35:19490/',
          ),
        ]) {
          final result = failureMessage(error, english: english);
          expect(result, isNot(contains('Exception')));
          expect(result, isNot(contains('192.168')));
          expect(result, isNot(contains('19490')));
          expect(result, isNot(contains('secret-token')));
          expect(result, isNot(contains('user:')));
          expect(result, isNotEmpty);
        }
        expect(
          failureMessage(const SocketException('refused'), english: english),
          contains(english ? 'sharing' : '共享'),
        );
        expect(
          failureMessage(
            const FormatException('wrong password'),
            english: english,
          ),
          contains(english ? 'password' : '密码'),
        );
      }
    },
  );
}
