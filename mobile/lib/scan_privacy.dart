part of 'main.dart';

String get _scanPrivacyTitle => tr('扫码隐私', 'Scanner privacy');

String get _scanPrivacySummary => tr(
  'Google ML Kit 在本机识别二维码。相机画面和识别结果不会发送给 Google。联网时，ML Kit 会向 Google 发送扫码功能的使用情况和性能指标。',
  'Google ML Kit reads QR codes on this device. Camera images and scan results stay on the device during recognition. When online, ML Kit sends Google usage and performance metrics about the scanner.',
);

Future<void> _showScanPrivacy(BuildContext context) => Navigator.push<void>(
  context,
  MaterialPageRoute(builder: (_) => const _ScanPrivacyPage()),
);

class _ScanPrivacyPage extends StatelessWidget {
  const _ScanPrivacyPage();

  Widget sourceLink(BuildContext context, String title, String path) =>
      TextButton.icon(
        icon: const Icon(Icons.open_in_browser),
        label: Text(title),
        onPressed: () async {
          final uri = Uri.https('developers.google.com', path, {
            'hl': english ? 'en' : 'zh-cn',
          });
          try {
            await _openWebWindow(context, uri, title);
          } on PlatformException {
            if (!context.mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(tr('无法打开此网页。', 'Could not open this page.')),
              ),
            );
          }
        },
      );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(_scanPrivacyTitle)),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Text(_scanPrivacySummary),
          const SizedBox(height: 16),
          Text(
            tr(
              '指标包括设备型号和系统版本、应用包名和版本、每次安装的标识符，以及识别耗时、图像格式和分辨率、功能版本、事件类型及错误代码。',
              'Metrics include the device model and OS version, app package name and version, a per-installation identifier, scan time, image format and resolution, feature version, event types and error codes.',
            ),
          ),
          const SizedBox(height: 16),
          Text(
            tr(
              'Google 用这些指标分析使用情况、诊断故障、维护和改进扫码服务，并检测滥用。',
              'Google uses these metrics to understand usage, diagnose problems, maintain and improve scanning, and detect abuse.',
            ),
          ),
          const SizedBox(height: 16),
          sourceLink(
            context,
            tr('ML Kit 条款与隐私', 'ML Kit terms and privacy'),
            '/ml-kit/terms',
          ),
          sourceLink(
            context,
            tr('Android SDK 数据收集说明', 'Android SDK data collection'),
            '/ml-kit/android-data-disclosure',
          ),
        ],
      ),
    ),
  );
}
