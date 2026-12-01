import 'dart:io';

/// Some Android/OEM kernels reserve individual unprivileged ports. Retain the
/// preferred TLS port when available, but let the OS choose one when that port
/// is forbidden. Callers must still bind TLS and advertise the actual port.
/// HTTP app origins remain unchanged; conflicts and other failures propagate.
Future<T> bindPreferredTlsPort<T>(
  int preferredPort,
  Future<T> Function(int port) bind,
) async {
  try {
    return await bind(preferredPort);
  } on SocketException catch (error) {
    // EPERM, EACCES and WSAEACCES. A failed ephemeral bind is not retried.
    if (!const {1, 13, 10013}.contains(error.osError?.errorCode) ||
        preferredPort == 0) {
      rethrow;
    }
    return bind(0);
  }
}
