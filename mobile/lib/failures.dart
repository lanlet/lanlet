import 'dart:async';
import 'dart:io';

import 'hosting.dart';

/// User-facing errors are selected from fixed copy. Never echo URLs, filesystem
/// paths, native commands or parser input (which may include credentials).
String failureMessage(Object error, {required bool english}) {
  String text(String zh, String en) => english ? en : zh;
  final value = error.toString();
  if (isAddressInUse(error)) {
    return text(
      '本机服务暂时无法启动，请稍后重试。已有应用和数据仍保留。',
      'The local service could not start. Retry shortly; your apps and data are still saved.',
    );
  }
  if (error is HandshakeException ||
      RegExp(
        r'certificate|identity|证书|身份',
        caseSensitive: false,
      ).hasMatch(value)) {
    return text(
      '无法确认设备身份。请在发现中重新连接，并与设备主人核对。',
      'The device identity could not be verified. Reconnect in Discover and check with its owner.',
    );
  }
  if (error is SocketException ||
      error is TimeoutException ||
      error is HttpException ||
      RegExp(
        r'timed out|connection refused|无法连接',
        caseSensitive: false,
      ).hasMatch(value)) {
    return text(
      '暂时无法连接。请确认设备在线、使用同一网络并已开启共享，然后重试。',
      'Unable to connect. Check that the device is online, on the same network and sharing, then retry.',
    );
  }
  if (RegExp(r'password|密码', caseSensitive: false).hasMatch(value)) {
    return text(
      '密码不正确或访问权限已改变。请重新打开应用，确认密码后重试。',
      'The password is incorrect or access has changed. Reopen the app and check its password.',
    );
  }
  if (RegExp(
    r'unavailable|closed|暂未开放|已移除|访问权限',
    caseSensitive: false,
  ).hasMatch(value)) {
    return text(
      '此应用暂时不可用。请刷新或与设备主人确认访问权限。',
      'This app is unavailable. Refresh or check access with the device owner.',
    );
  }
  if (error is FileSystemException) {
    return text(
      '无法读取或保存本机文件。请检查文件权限和可用空间后重试。',
      'The local file could not be read or saved. Check file access and free space, then retry.',
    );
  }
  if (RegExp(r'address|HTTP|地址', caseSensitive: false).hasMatch(value)) {
    return text(
      '地址无效。请检查完整的 HTTP 或 HTTPS 地址，不要填写账号密码。',
      'Check the full HTTP or HTTPS address. Do not include account credentials.',
    );
  }
  if (RegExp(r'label|name|名称|别名', caseSensitive: false).hasMatch(value)) {
    return text(
      '名称无效。请使用不超过 160 个字符的文字。',
      'Use a name of up to 160 printable characters.',
    );
  }
  if (error is FormatException) {
    return text(
      '无法读取此内容。请检查文件或输入后重试。',
      'This content could not be read. Check the file or input and retry.',
    );
  }
  return text('操作未完成，请重试。', 'The action could not be completed. Please retry.');
}
