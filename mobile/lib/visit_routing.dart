/// Only a root catalog address is eligible for native node browsing. Deep
/// links, query strings and fragments retain their complete browser address.
Future<void> routeWebVisit<T>({
  required Uri address,
  required Future<T> Function(Uri) inspectNode,
  required Future<void> Function(T) openNode,
  required Future<void> Function(Uri) openWeb,
}) async {
  if ((address.path.isNotEmpty && address.path != '/') ||
      address.hasQuery ||
      address.hasFragment) {
    await openWeb(address);
    return;
  }
  final T node;
  try {
    node = await inspectNode(address);
  } catch (_) {
    // Legacy Hosts and ordinary websites need no native node identity and
    // never receive credentials from the native vault.
    await openWeb(address);
    return;
  }
  // Errors after verified node selection must not fall back to plain HTTP.
  await openNode(node);
}
