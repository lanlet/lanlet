part of 'main.dart';

extension _Experience on _HomeState {
  List<String> get favorites =>
      List<String>.from(desktop['favorites'] as List? ?? []);
  Map<String, dynamic> get entries => {
    for (final pack in packs)
      PersonalDesktop.key('local', pack.id): {
        'key': PersonalDesktop.key('local', pack.id),
        'nodeId': 'local',
        'packId': pack.id,
        'name': pack.name,
        'version': pack.version,
      },
    ...Map<String, dynamic>.from(desktop['entries'] as Map? ?? {}),
  };
  Map<String, dynamic> get packAliases =>
      Map<String, dynamic>.from(desktop['packAliases'] as Map? ?? {});
  Map<String, dynamic> get nodeAliases =>
      Map<String, dynamic>.from(desktop['nodeAliases'] as Map? ?? {});
  String packName(String node, String pack, String fallback) =>
      packAliases[PersonalDesktop.key(node, pack)] as String? ?? fallback;
  String nodeName(String node, String fallback) =>
      nodeAliases[node] as String? ??
      (node == 'local' ? tr('本机', 'This device') : fallback);
  Future<void> personalOperation(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      if (mounted) {
        errorTab = tab;
        updateUi(
          () => error = tr(
            '常用记录无法读取，原文件已保留。本机应用仍可打开。',
            'Favorites could not be read. Your original data is preserved; local apps still open.',
          ),
        );
      }
    }
  }

  Future<void> refreshPersonal() => personalOperation(() async {
    final next = await personal!.snapshot();
    if (mounted) updateUi(() => desktop = next);
  });
  Future<void> rememberLocalPacks() => personalOperation(
    () => personal!.rememberAll([
      for (final pack in packs)
        {
          'nodeId': 'local',
          'packId': pack.id,
          'name': pack.name,
          'version': pack.version,
        },
    ]),
  );
  Future<void> rememberNode(Map<String, dynamic> node) async {
    for (final value in node['packs'] as List) {
      final pack = Map<String, dynamic>.from(value as Map);
      await personal!.remember(
        nodeId: node['nodeId'] as String,
        packId: pack['id'] as String,
        name: pack['name'] as String,
        nodeName: node['name'] as String,
        address: node['address'] as String,
        version: pack['version'] as String,
      );
    }
    await refreshPersonal();
  }

  Map<String, dynamic>? entry(String key) => entries[key] is Map
      ? Map<String, dynamic>.from(entries[key] as Map)
      : null;
  String entryName(Map<String, dynamic> value) => packName(
    value['nodeId'] as String,
    value['packId'] as String,
    value['name'] as String,
  );
  String entrySource(Map<String, dynamic> value) => nodeName(
    value['nodeId'] as String,
    value['nodeName'] as String? ?? tr('附近设备', 'Nearby device'),
  );
  bool installed(String id) => packs.any((pack) => pack.id == id);
  PackProbeTarget? targetFor(Map<String, dynamic> value) {
    final node = networkNodes?.nodes[value['nodeId']];
    final matches = (node?['packs'] as List? ?? []).whereType<Map>().where(
      (p) => p['id'] == value['packId'],
    );
    if (node == null) return null;
    return PackProbeTarget(
      node,
      matches.isEmpty
          ? {'id': value['packId'], 'securePort': 0, 'access': 'unknown'}
          : Map<String, dynamic>.from(matches.first),
    );
  }

  Future<void> refreshPackPresence({bool force = false}) async {
    if (!mounted ||
        !appForeground ||
        networkNodes == null ||
        ![0, 1].contains(tab)) {
      return;
    }
    final targets = <PackProbeTarget>[];
    if (tab == 1) {
      for (final node in networkNodes!.nodes.values) {
        for (final pack in (node['packs'] as List).whereType<Map>()) {
          targets.add(PackProbeTarget(node, Map<String, dynamic>.from(pack)));
        }
      }
    } else {
      final keys = {
        ...favorites,
        ...(desktop['recents'] as List? ?? [])
            .whereType<Map>()
            .map((item) => item['key'] as String)
            .where((key) => matches(key, homeQuery))
            .take(showAllRecent ? 100 : 6),
      };
      for (final key in keys) {
        final value = entry(key);
        if (value == null || value['nodeId'] == 'local') continue;
        final target = targetFor(value);
        if (target != null) targets.add(target);
      }
    }
    await packPresence.refresh(
      targets,
      networkNodes!.probePack,
      force: force,
      onChanged: () {
        if (mounted && appForeground) updateUi(() {});
      },
    );
  }

  String entryState(Map<String, dynamic> value) {
    if (value['nodeId'] == 'local') {
      if (!installed(value['packId'] as String)) return 'removed';
      if (host == null) return 'unknown';
      try {
        host!.localUrl(value['packId'] as String);
      } catch (_) {
        return 'unknown';
      }
      return 'local';
    }
    final target = targetFor(value);
    if (target == null) return 'closed';
    return switch (packPresence.state(target)) {
      PackPresence.available => 'public',
      PackPresence.locked => 'password',
      PackPresence.closed => 'closed',
      PackPresence.unreachable => 'unreachable',
      PackPresence.unknown => 'unknown',
    };
  }

  String entryStatus(Map<String, dynamic> value) => switch (entryState(value)) {
    'local' => tr('离线可用', 'Available offline'),
    'removed' => tr('已移除', 'Removed'),
    'closed' => tr('暂未开放', 'Unavailable'),
    'unknown' => tr('待确认', 'Not checked'),
    'unreachable' => tr('暂时无法连接', 'Unreachable'),
    'password' => tr('密码访问', 'Password protected'),
    _ => tr('可连接', 'Available nearby'),
  };

  Future<void> launchEntry(String key) async {
    final value = entry(key);
    if (value == null) return;
    if (value['nodeId'] == 'local') {
      final found = packs.where((p) => p.id == value['packId']);
      if (found.isEmpty) {
        throw FormatException(
          tr(
            '应用已从本机移除，可重新导入',
            'This app was removed. Import it again to open.',
          ),
        );
      }
      await openLocal(found.first);
    } else {
      final node = networkNodes!.nodes[value['nodeId']];
      if (node == null) {
        throw FormatException(
          tr('请在发现中重新连接此设备', 'Reconnect to this device in Discover.'),
        );
      }
      try {
        await visitNode(
          Uri.parse(node['address'] as String),
          expectedId: value['nodeId'] as String,
          selectedPackId: value['packId'] as String,
        );
      } catch (_) {
        packPresence.invalidateNode(value['nodeId'] as String);
        rethrow;
      }
    }
  }

  Future<void> favoriteEntry(String key) async {
    await personal!.pin(key, !favorites.contains(key));
    await refreshPersonal();
  }

  Future<void> renameEntry(String key) async {
    final value = entry(key)!;
    final name = await editText(
      tr('应用别名', 'App nickname'),
      packAliases[key] as String? ?? '',
      hint: value['name'] as String,
    );
    if (name == null) return;
    await personal!.aliasPack(key, name.trim().isEmpty ? null : name.trim());
    await refreshPersonal();
  }

  Future<void> renameNode(String id, String original) async {
    final name = await editText(
      tr('设备别名', 'Device nickname'),
      nodeAliases[id] as String? ?? '',
      hint: original,
    );
    if (name == null) return;
    await personal!.aliasNode(id, name.trim().isEmpty ? null : name.trim());
    await refreshPersonal();
  }

  Future<void> shiftFavorite(String key, int offset) async {
    final order = favorites;
    final index = order.indexOf(key), next = order.indexOf(key) + offset;
    if (index < 0 || next < 0 || next >= order.length) return;
    order.removeAt(index);
    order.insert(next, key);
    await personal!.reorder(order);
    await refreshPersonal();
  }

  Future<void> sharePack(InstalledPack pack) =>
      platform.invokeMethod<void>('shareFile', {
        'path': pack.archive.path,
        'name': '${pack.id}-${pack.version}.lanlet',
        'mime': 'application/vnd.lanlet.pack+zip',
      });
  Future<void> removePack(InstalledPack pack) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          tr(
            '移除 ${packName('local', pack.id, pack.name)}？',
            'Remove ${packName('local', pack.id, pack.name)}?',
          ),
        ),
        content: Text(
          tr(
            '将删除此应用和共享文件，并停止共享。导出功能包不包含使用数据。',
            'This removes the app and shared files, and stops sharing. An exported app does not include usage data.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('取消', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('移除', 'Remove')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await store!.remove(pack.id);
    published.remove(pack.id);
    packs = await store!.list();
    if (shared) {
      await restartHost();
    } else {
      await host!.refresh();
    }
    await save();
    await refreshPersonal();
  }

  Future<bool> sendAccessLink(Uri url) async {
    try {
      await platform.invokeMethod<void>('shareLink', {
        'url': url.toString(),
        'title': tr('分享访问链接', 'Share access link'),
      });
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> shareAccessLink(InstalledPack pack) async {
    String? prerequisite;
    String? settingsAction;
    if (host == null) {
      prerequisite = tr(
        '请先在本机页重试启动服务。',
        'Retry the local service on This device first.',
      );
      settingsAction = 'device';
    } else if (!shared || !host!.shared) {
      prerequisite = tr(
        '请先在本机页开启「网络共享」。',
        'Turn on Network sharing on This device first.',
      );
      settingsAction = 'device';
    } else if (!published.contains(pack.id) ||
        !(host!.published?.contains(pack.id) ?? true)) {
      prerequisite = tr(
        '此功能目前不分享，请先设置访问权限。',
        'This app is not shared. Set its access policy first.',
      );
      settingsAction = 'access';
    } else if (host!.accessFor(pack.id) == PackAccess.closed) {
      prerequisite = tr(
        '此功能的访客访问已关闭，请先设置访问权限。',
        'Visitor access is closed. Set the app’s access policy first.',
      );
      settingsAction = 'access';
    }
    if (prerequisite == null) {
      await refreshAddresses();
      if (addresses.where(isLanShareAddress).isEmpty) {
        prerequisite = tr(
          '未找到局域网地址，请连接 Wi-Fi 或开启热点后重试。',
          'No local network address. Connect to Wi-Fi or enable a hotspot, then retry.',
        );
        settingsAction = 'retry';
      }
    }
    if (!mounted) return;
    if (prerequisite != null) {
      final action = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('分享访问链接', 'Share access link')),
          content: Text(prerequisite!),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('取消', 'Cancel')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, settingsAction),
              child: Text(
                settingsAction == 'device'
                    ? tr('前往本机', 'This device')
                    : settingsAction == 'retry'
                    ? tr('重新检查', 'Check again')
                    : tr('设置访问权限', 'Set access policy'),
              ),
            ),
          ],
        ),
      );
      if (!mounted || action == null) return;
      switch (action) {
        case 'device':
          changeTab(2);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && deviceScrollController.hasClients) {
              deviceScrollController.jumpTo(0);
            }
          });
        case 'access':
          await configureAccess(pack);
        case 'retry':
          await shareAccessLink(pack);
      }
      return;
    }
    final protected = host!.accessFor(pack.id) == PackAccess.password;
    final base = protected ? host!.secureUrl(pack.id) : host!.localUrl(pack.id);
    final links = addresses
        .where(isLanShareAddress)
        .toSet()
        .map((address) => base.replace(host: address))
        .toList();
    // A single address opens Android's chooser directly. The retained dialog is
    // a selectable/copyable fallback if sharing is unavailable or cancelled.
    if (links.length == 1) await sendAccessLink(links.single);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('分享访问链接', 'Share access link')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr(
                  '对方需连接同一 Wi-Fi 或热点。',
                  'Recipients need the same Wi-Fi or hotspot.',
                ),
              ),
              if (protected)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    tr(
                      '访问需要密码，链接不包含密码。',
                      'A password is required and is not included in the link.',
                    ),
                  ),
                ),
              for (final link in links) ...[
                const SizedBox(height: 16),
                SelectableText(link.toString()),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton.icon(
                      onPressed: () => copy(link.toString()),
                      icon: const Icon(Icons.copy, size: 18),
                      label: Text(tr('复制链接', 'Copy link')),
                    ),
                    TextButton.icon(
                      onPressed: () => sendAccessLink(link),
                      icon: const Icon(Icons.link, size: 20),
                      label: Text(tr('分享链接', 'Share link')),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('完成', 'Done')),
          ),
        ],
      ),
    );
  }

  PopupMenuItem<String> actionItem(
    String value,
    IconData icon,
    String label, {
    bool enabled = true,
    bool destructive = false,
  }) => PopupMenuItem<String>(
    value: value,
    enabled: enabled,
    height: 48,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Icon(
            icon,
            size: 20,
            color: !enabled
                ? Theme.of(context).disabledColor
                : destructive
                ? Theme.of(context).colorScheme.error
                : null,
          ),
          const SizedBox(width: 12),
          Flexible(child: Text(label)),
        ],
      ),
    ),
  );

  Future<String?> actionMenu(
    BuildContext anchor,
    List<PopupMenuEntry<String>> items, {
    Offset? point,
  }) => showMenu<String>(
    context: context,
    requestFocus: true,
    semanticLabel: tr('操作菜单', 'Actions'),
    constraints: const BoxConstraints(minWidth: 216, maxWidth: 320),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    positionBuilder: (context, constraints) {
      final overlay =
          Navigator.of(context).overlay!.context.findRenderObject()!
              as RenderBox;
      final box = anchor.findRenderObject()! as RenderBox;
      final origin = point == null
          ? box.localToGlobal(Offset.zero, ancestor: overlay)
          : overlay.globalToLocal(point);
      final rect = origin & (point == null ? box.size : const Size(1, 1));
      return RelativeRect.fromRect(rect, Offset.zero & overlay.size);
    },
    items: items,
  );

  Future<void> organizeFavorite(String key, BuildContext anchor) async {
    final action = await actionMenu(anchor, [
      actionItem(
        'first',
        Icons.vertical_align_top,
        tr('移到常用首位', 'Move to first'),
        enabled: favorites.first != key,
      ),
      actionItem(
        'earlier',
        Icons.arrow_upward,
        tr('向前移动', 'Move earlier'),
        enabled: favorites.first != key,
      ),
      actionItem(
        'later',
        Icons.arrow_downward,
        tr('向后移动', 'Move later'),
        enabled: favorites.last != key,
      ),
      actionItem(
        'favorite',
        Icons.star_outline,
        tr('移出常用', 'Remove from favorites'),
      ),
    ]);
    if (action == null || !mounted) return;
    await run(() async {
      switch (action) {
        case 'first':
          await personal!.promote(key);
          await refreshPersonal();
        case 'earlier':
          await shiftFavorite(key, -1);
        case 'later':
          await shiftFavorite(key, 1);
        case 'favorite':
          await favoriteEntry(key);
      }
    });
  }

  Future<void> showEntryActions(
    String key,
    BuildContext anchor, {
    Offset? point,
    bool recent = false,
  }) async {
    final value = entry(key);
    if (value == null) return;
    final localPacks = packs.where(
      (p) => value['nodeId'] == 'local' && p.id == value['packId'],
    );
    final pack = localPacks.isEmpty ? null : localPacks.first;
    final action = await actionMenu(anchor, [
      if (pack != null)
        actionItem(
          'share',
          Icons.file_upload_outlined,
          tr('分享功能包文件', 'Share app file'),
        ),
      actionItem(
        'favorite',
        favorites.contains(key) ? Icons.star : Icons.star_outline,
        favorites.contains(key)
            ? tr('移出常用', 'Remove from favorites')
            : tr('加入常用', 'Add to favorites'),
      ),
      actionItem(
        'rename',
        Icons.edit_outlined,
        tr('修改应用别名', 'Edit app nickname'),
      ),
      actionItem(
        'node',
        Icons.devices_outlined,
        tr('修改设备别名', 'Edit device nickname'),
      ),
      if (pack != null) ...[
        actionItem(
          'publish',
          published.contains(pack.id) ? Icons.wifi_off : Icons.wifi,
          published.contains(pack.id)
              ? tr('停止网络访问', 'Stop network access')
              : tr('允许网络访问', 'Allow network access'),
        ),
        actionItem(
          'access',
          Icons.lock_outline,
          tr('访问权限与密码', 'Access and password'),
          enabled: host != null,
        ),
        actionItem('export', Icons.save_alt, tr('保存功能包文件', 'Save app file')),
      ],
      if (recent)
        actionItem(
          'recent',
          Icons.history_toggle_off,
          tr('从最近使用中移除', 'Remove from recents'),
        ),
      if (pack != null)
        actionItem(
          'remove',
          Icons.delete_outline,
          tr('移除应用', 'Remove app'),
          destructive: true,
        ),
      actionItem('open', Icons.open_in_new, tr('打开', 'Open')),
    ], point: point);
    if (action == null || !mounted) return;
    await run(() async {
      switch (action) {
        case 'open':
          await launchEntry(key);
        case 'publish':
          if (published.contains(pack!.id)) {
            published.remove(pack.id);
          } else {
            published.add(pack.id);
          }
          if (shared) {
            await restartHost();
          } else {
            await save();
          }
        case 'access':
          await configureAccess(pack!);
        case 'share':
          await sharePack(pack!);
        case 'export':
          await export(pack!.archive, '${pack.id}-${pack.version}.lanlet');
        case 'remove':
          await removePack(pack!);
        case 'favorite':
          await favoriteEntry(key);
        case 'rename':
          await renameEntry(key);
        case 'node':
          await renameNode(
            value['nodeId'] as String,
            value['nodeId'] == 'local'
                ? host?.nodeName ?? tr('本机', 'This device')
                : value['nodeName'] as String? ?? '',
          );
        case 'recent':
          await personal!.removeRecent(key);
          await refreshPersonal();
      }
    });
  }
}

bool isLanShareAddress(String address) {
  final ip = InternetAddress.tryParse(address);
  if (ip == null || ip.type != InternetAddressType.IPv4) return false;
  final bytes = ip.rawAddress;
  return bytes[0] == 10 ||
      (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
      (bytes[0] == 192 && bytes[1] == 168) ||
      (bytes[0] == 169 && bytes[1] == 254);
}

ThemeData lanletTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final ink = Color(dark ? 0xffefefef : 0xff202020);
  final paper = Color(dark ? 0xff151515 : 0xfff2f2f2);
  final surface = Color(dark ? 0xff1c1c1c : 0xffffffff);
  final bar = Color(dark ? 0xff202020 : 0xfffafafa);
  final muted = Color(dark ? 0xff959595 : 0xff666666);
  final line = Color(dark ? 0xff2b2b2b : 0xffe7e7e7);
  final scheme =
      ColorScheme.fromSeed(
        seedColor: const Color(0xff5843c5),
        brightness: brightness,
      ).copyWith(
        primary: Color(dark ? 0xffb4a6ff : 0xff5843c5),
        surface: surface,
        onSurface: ink,
        onSurfaceVariant: muted,
        outlineVariant: line,
        error: Color(dark ? 0xffeb6666 : 0xffc33c43),
        primaryContainer: Color(dark ? 0xff332b4a : 0xffeee9ff),
      );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: paper,
    appBarTheme: AppBarTheme(
      backgroundColor: bar,
      foregroundColor: ink,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: true,
      toolbarHeight: 54,
      systemOverlayStyle: SystemUiOverlayStyle(
        statusBarColor: bar,
        systemNavigationBarColor: bar,
        statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
        systemNavigationBarIconBrightness: dark
            ? Brightness.light
            : Brightness.dark,
      ),
      titleTextStyle: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w600,
        color: ink,
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.all(Colors.white),
      trackColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? const Color(0xff725bdb)
            : const Color(0xff595959),
      ),
      trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
    ),
    dividerTheme: DividerThemeData(color: line, thickness: .5, space: 0),
    textTheme: Typography.material2021().black.apply(
      bodyColor: ink,
      displayColor: ink,
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        minimumSize: const Size(48, 48),
        padding: EdgeInsets.zero,
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
    ),
  );
}

extension _ExperiencePages on _HomeState {
  Color get muted => Theme.of(context).colorScheme.onSurfaceVariant;
  Color get onlineColor => Theme.of(context).brightness == Brightness.dark
      ? const Color(0xff39c783)
      : const Color(0xff16834d);
  void changeTab(int value) {
    updateUi(() {
      tab = value;
      error = null;
      errorTab = null;
      editingFavorites = false;
    });
    unawaited(syncNearbyDiscoveryWithFeedback());
    unawaited(refreshPackPresence());
  }

  Widget section(String title, {Widget? action}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w400,
                color: muted,
              ),
            ),
          ),
          ?action,
        ],
      ),
    ),
  );
  Widget group(
    List<Widget> children, {
    double indent = 72,
    bool dividers = true,
  }) => Material(
    color: Theme.of(context).colorScheme.surface,
    child: Column(
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0 && dividers)
            Divider(height: .5, thickness: .5, indent: indent),
          children[i],
        ],
      ],
    ),
  );
  Widget empty(String message) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
    child: Center(
      child: Text(message, style: TextStyle(fontSize: 13, color: muted)),
    ),
  );
  Widget pages(List<Widget> children) => ListView(
    key: PageStorageKey<int>(tab),
    controller: tab == 2 ? deviceScrollController : null,
    padding: const EdgeInsets.only(bottom: 16),
    children: [
      if (error != null && errorTab == tab)
        Material(
          color: Theme.of(context).colorScheme.surface,
          child: ListTile(
            title: Text(error!, style: const TextStyle(fontSize: 13)),
            trailing: IconButton(
              tooltip: tr('关闭', 'Dismiss'),
              icon: const Icon(Icons.close, size: 20),
              onPressed: () => updateUi(() => error = null),
            ),
          ),
        ),
      ...children,
    ],
  );
  Widget buildExperience(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        [
          tr('邻站', 'Lanlet'),
          tr('发现', 'Discover'),
          tr('本机', 'This device'),
          tr('设置', 'Settings'),
        ][tab],
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(.5),
        child: Divider(height: .5),
      ),
      actions: [
        if (tab == 0) ...[
          IconButton(
            tooltip: tr('搜索', 'Search'),
            icon: const Icon(Icons.search, size: 23),
            onPressed: () => updateUi(() {
              searchingHome = !searchingHome;
              if (!searchingHome) homeQuery = '';
            }),
          ),
          IconButton(
            tooltip: tr('添加常用', 'Add favorite'),
            icon: const Icon(Icons.add_circle_outline, size: 23),
            onPressed: busy ? null : chooseFavorite,
          ),
        ],
        if (tab == 1) ...[
          IconButton(
            tooltip: tr('刷新', 'Refresh'),
            icon: const Icon(Icons.refresh, size: 23),
            onPressed: busy
                ? null
                : () => run(() async {
                    await discoverySession.restartIfWanted();
                    await refreshPackPresence(force: true);
                  }),
          ),
          Builder(
            builder: (anchor) => IconButton(
              tooltip: tr('添加节点', 'Add node'),
              icon: const Icon(Icons.add_circle_outline, size: 23),
              onPressed: busy ? null : () => addNode(anchor),
            ),
          ),
        ],
      ],
    ),
    body: SafeArea(
      top: false,
      child: Column(
        children: [
          if (busy) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: switch (tab) {
              0 => homePage(),
              1 => discoverPage(),
              2 => devicePage(),
              _ => settingsPage(),
            },
          ),
        ],
      ),
    ),
    bottomNavigationBar: Material(
      color: Theme.of(context).appBarTheme.backgroundColor,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Divider(height: .5),
            SizedBox(
              key: const ValueKey('main-navigation'),
              height: 59,
              child: Row(
                children: [
                  for (var i = 0; i < 4; i++)
                    Expanded(
                      child: Semantics(
                        selected: tab == i,
                        button: true,
                        child: InkWell(
                          onTap: () => changeTab(i),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                [
                                  Icons.home_outlined,
                                  Icons.explore_outlined,
                                  Icons.devices_outlined,
                                  Icons.settings_outlined,
                                ][i],
                                size: 23,
                                color: tab == i
                                    ? Theme.of(context).colorScheme.primary
                                    : muted,
                              ),
                              const SizedBox(height: 3),
                              Text(
                                [
                                  tr('首页', 'Home'),
                                  tr('发现', 'Discover'),
                                  tr('本机', 'This device'),
                                  tr('设置', 'Settings'),
                                ][i],
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: tab == i
                                      ? Theme.of(context).colorScheme.primary
                                      : muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
  Future<PackIcon?>? packArtwork(String nodeId, String packId) {
    if (nodeId != 'local') return null;
    final installed = packs.where((pack) => pack.id == packId);
    return installed.isEmpty ? null : iconResolver.resolve(installed.first);
  }

  bool matches(String key, String query) {
    final value = entry(key);
    return value != null &&
        (query.trim().isEmpty ||
            '${entryName(value)} ${entrySource(value)}'.toLowerCase().contains(
              query.trim().toLowerCase(),
            ));
  }

  Widget searchField({required bool home}) => Material(
    color: Theme.of(context).colorScheme.surface,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: TextFormField(
        key: ValueKey(home ? 'home-search' : 'discover-search'),
        initialValue: home ? homeQuery : discoverQuery,
        autofocus: home,
        style: const TextStyle(fontSize: 14),
        decoration: InputDecoration(
          hintText: tr('搜索节点或功能', 'Search nodes or apps'),
          isDense: true,
          prefixIcon: Icon(Icons.search, size: 18, color: muted),
          prefixIconConstraints: const BoxConstraints(
            minWidth: 40,
            minHeight: 38,
          ),
          filled: true,
          fillColor: Theme.of(context).scaffoldBackgroundColor,
          contentPadding: const EdgeInsets.symmetric(
            vertical: 9,
            horizontal: 12,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(6),
            borderSide: BorderSide.none,
          ),
        ),
        onChanged: (value) {
          updateUi(() {
            if (home) {
              homeQuery = value;
            } else {
              discoverQuery = value;
            }
          });
          if (home) unawaited(refreshPackPresence());
        },
      ),
    ),
  );
  Widget statusMark(Map<String, dynamic> value, {bool corner = false}) {
    final state = entryState(value);
    final ready = ['local', 'public'].contains(state);
    final bad = ['closed', 'removed', 'unreachable'].contains(state);
    final color = ready
        ? onlineColor
        : bad
        ? Theme.of(context).colorScheme.error
        : muted;
    final shape = state == 'password'
        ? Icons.lock_outline
        : state == 'unknown'
        ? Icons.help_outline
        : state == 'removed' || state == 'closed'
        ? Icons.do_not_disturb_on_outlined
        : null;
    return Tooltip(
      message: entryStatus(value),
      excludeFromSemantics: true,
      child: Semantics(
        label: entryStatus(value),
        child: ExcludeSemantics(
          child: Container(
            width: corner ? 14 : 16,
            height: corner ? 14 : 24,
            decoration: corner
                ? BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    shape: BoxShape.circle,
                  )
                : null,
            alignment: Alignment.center,
            child: shape == null
                ? Container(
                    width: corner ? 10 : 8,
                    height: corner ? 10 : 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: color,
                    ),
                  )
                : Icon(shape, size: corner ? 12 : 14, color: color),
          ),
        ),
      ),
    );
  }

  String accessLabel(Map<String, dynamic> value) {
    final id = value['packId'] as String;
    if (!published.contains(id)) return tr('不分享', 'Not shared');
    final access = host?.accessFor(id);
    final setting = access == PackAccess.password
        ? tr('密码访问', 'Password access')
        : access == PackAccess.closed
        ? tr('访客访问已关闭', 'Visitor access closed')
        : access == null
        ? tr('待确认', 'Not checked')
        : tr('公开访问', 'Public access');
    return !shared ? tr('$setting · 已暂停', '$setting · Paused') : setting;
  }

  Color accessColor(Map<String, dynamic> value) {
    final id = value['packId'] as String;
    if (!shared || !published.contains(id)) return muted;
    return switch (host?.accessFor(id)) {
      PackAccess.public => onlineColor,
      PackAccess.password => Theme.of(context).colorScheme.primary,
      PackAccess.closed => Theme.of(context).colorScheme.error,
      _ => muted,
    };
  }

  Widget appRow(
    String key, {
    bool local = false,
    bool node = false,
    bool favoriteAction = true,
    bool recent = false,
  }) {
    final value = entry(key)!;
    return Builder(
      builder: (rowContext) {
        Offset? pressPosition;
        return InkWell(
          key: ValueKey('app-row-$key'),
          onTapDown: (details) => pressPosition = details.globalPosition,
          onTap: busy ? null : () => run(() => launchEntry(key)),
          onLongPress: busy
              ? null
              : () => showEntryActions(
                  key,
                  rowContext,
                  point: pressPosition,
                  recent: recent,
                ),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: node ? 59 : 65),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 5, 8, 5),
              child: Row(
                children: [
                  PackGlyph(
                    id: value['packId'] as String,
                    size: node ? 37 : 44,
                    artwork: packArtwork(
                      value['nodeId'] as String,
                      value['packId'] as String,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Semantics(
                      label: local || node ? entrySource(value) : null,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            entryName(value),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: node ? 14 : 15,
                              fontWeight: FontWeight.w400,
                              height: 1.4,
                            ),
                          ),
                          if (!node) ...[
                            const SizedBox(height: 3),
                            Text(
                              local
                                  ? accessLabel(value)
                                  : '@${entrySource(value)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                height: 1.5,
                                color: local ? accessColor(value) : muted,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (!local) ...[
                    const SizedBox(width: 4),
                    statusMark(value),
                    if (favoriteAction)
                      IconButton(
                        tooltip: favorites.contains(key)
                            ? tr('移出常用', 'Remove favorite')
                            : tr('加入常用', 'Add favorite'),
                        onPressed: busy
                            ? null
                            : () => run(() => favoriteEntry(key)),
                        icon: Icon(
                          favorites.contains(key)
                              ? Icons.star_rounded
                              : Icons.star_border_rounded,
                          size: 23,
                          color: favorites.contains(key)
                              ? Theme.of(context).colorScheme.primary
                              : muted,
                        ),
                      ),
                  ],
                  if (local)
                    Tooltip(
                      message: tr('分享访问链接', 'Share access link'),
                      child: TextButton.icon(
                        style: TextButton.styleFrom(
                          foregroundColor: muted,
                          minimumSize: const Size(48, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        onPressed: busy
                            ? null
                            : () => run(
                                () => shareAccessLink(
                                  packs.firstWhere(
                                    (pack) => pack.id == value['packId'],
                                  ),
                                ),
                              ),
                        icon: const Icon(Icons.share_outlined, size: 18),
                        label: Text(
                          tr('分享链接', 'Share link'),
                          maxLines: 1,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                  Builder(
                    builder: (buttonContext) => IconButton(
                      tooltip: tr('应用选项', 'App options'),
                      onPressed: busy
                          ? null
                          : () => showEntryActions(
                              key,
                              buttonContext,
                              recent: recent,
                            ),
                      icon: Icon(Icons.more_horiz, size: 21, color: muted),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> chooseFavorite() async {
    final candidates = entries.keys
        .where((key) => !favorites.contains(key))
        .toList();
    final selected = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('添加到我的常用', 'Add to favorites')),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final key in candidates)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.star_outline),
                    title: Text(entryName(entry(key)!)),
                    subtitle: Text('@${entrySource(entry(key)!)}'),
                    onTap: () => Navigator.pop(ctx, key),
                  ),
                if (candidates.isEmpty) Text(tr('暂无可添加的功能', 'No apps to add')),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('取消', 'Cancel')),
          ),
          TextButton.icon(
            onPressed: () => Navigator.pop(ctx, 'import'),
            icon: const Icon(Icons.add),
            label: Text(tr('导入功能包', 'Import app')),
          ),
        ],
      ),
    );
    if (selected == null) return;
    await run(
      () => selected == 'import' ? importPack() : favoriteEntry(selected),
    );
  }

  Widget favoriteTile(String key) {
    final value = entry(key)!;
    return Builder(
      builder: (tileContext) {
        Offset? pressPosition;
        return InkWell(
          key: ValueKey('favorite-$key'),
          onTapDown: (details) => pressPosition = details.globalPosition,
          onTap: busy
              ? null
              : editingFavorites
              ? () => organizeFavorite(key, tileContext)
              : () => run(() => launchEntry(key)),
          onLongPress: busy
              ? null
              : () => showEntryActions(key, tileContext, point: pressPosition),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Column(
              children: [
                SizedBox(
                  width: 55,
                  height: 55,
                  child: Stack(
                    children: [
                      Positioned(
                        left: 3,
                        top: 3,
                        child: ClipOval(
                          child: PackGlyph(
                            id: value['packId'] as String,
                            size: 49,
                            artwork: packArtwork(
                              value['nodeId'] as String,
                              value['packId'] as String,
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        right: 0,
                        top: 0,
                        child: statusMark(value, corner: true),
                      ),
                      if (editingFavorites)
                        Positioned(
                          right: 0,
                          bottom: 0,
                          child: Icon(
                            Icons.edit,
                            size: 15,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  entryName(value),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14, height: 1.4),
                ),
                const SizedBox(height: 4),
                Text(
                  '@${entrySource(value)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, height: 1.45, color: muted),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget favoriteTiles(List<String> keys) => LayoutBuilder(
    builder: (context, size) {
      final add = favorites.length < 4 || editingFavorites;
      return Padding(
        padding: const EdgeInsets.fromLTRB(10, 4, 10, 19),
        child: Wrap(
          spacing: 4,
          runSpacing: 20,
          children: [
            for (final key in keys)
              SizedBox(
                width: (size.maxWidth - 32) / 4,
                child: favoriteTile(key),
              ),
            if (add)
              SizedBox(
                width: (size.maxWidth - 32) / 4,
                child: InkWell(
                  onTap: busy ? null : chooseFavorite,
                  child: Column(
                    children: [
                      SizedBox(
                        width: 55,
                        height: 55,
                        child: Center(
                          child: CustomPaint(
                            painter: _DashedCircle(muted),
                            child: SizedBox(
                              width: 49,
                              height: 49,
                              child: Icon(Icons.add, color: muted, size: 24),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        tr('添加', 'Add'),
                        style: TextStyle(fontSize: 14, color: muted),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );
  Widget homePage() {
    final recent = (desktop['recents'] as List? ?? [])
        .whereType<Map>()
        .map((e) => e['key'] as String)
        .where((key) => matches(key, homeQuery))
        .toList();
    final saved = favorites.where((key) => matches(key, homeQuery)).toList();
    return pages([
      if (searchingHome) searchField(home: true),
      group([
        section(
          tr('我的常用', 'My favorites'),
          action: TextButton(
            onPressed: () =>
                updateUi(() => editingFavorites = !editingFavorites),
            child: Text(
              editingFavorites ? tr('完成', 'Done') : tr('编辑', 'Edit'),
              style: TextStyle(color: muted, fontSize: 13),
            ),
          ),
        ),
        favoriteTiles(saved),
      ], dividers: false),
      const SizedBox(height: 8),
      group([
        section(
          tr('最近访问', 'Recent'),
          action: TextButton(
            onPressed: () {
              updateUi(() => showAllRecent = !showAllRecent);
              unawaited(refreshPackPresence());
            },
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  showAllRecent ? tr('收起', 'Less') : tr('更多', 'More'),
                  style: TextStyle(color: muted, fontSize: 13),
                ),
                Icon(Icons.chevron_right, color: muted, size: 17),
              ],
            ),
          ),
        ),
        if (recent.isEmpty)
          empty(tr('暂无访问记录', 'No recent visits'))
        else
          group([
            for (final key in recent.take(showAllRecent ? recent.length : 6))
              appRow(key, recent: true),
          ]),
      ], dividers: false),
    ]);
  }

  Future<void> addNode(BuildContext anchor) async {
    final action = await actionMenu(anchor, [
      actionItem('scan', Icons.qr_code_scanner, tr('扫描二维码', 'Scan a QR code')),
      actionItem('address', Icons.link, tr('输入地址', 'Enter an address')),
    ]);
    if (action != null && mounted) {
      await run(action == 'scan' ? scan : manualVisit);
    }
  }

  Widget nodeBlock(Map<String, dynamic> node, {required bool first}) {
    final id = node['nodeId'] as String;
    final keys = (node['packs'] as List)
        .whereType<Map>()
        .map((p) => PersonalDesktop.key(id, p['id'] as String))
        .where((key) => entry(key) != null)
        .toList();
    final filtered = keys.where((key) => matches(key, discoverQuery)).toList();
    final name = nodeName(id, node['name'] as String);
    if (discoverQuery.trim().isNotEmpty &&
        filtered.isEmpty &&
        !name.toLowerCase().contains(discoverQuery.toLowerCase())) {
      return const SizedBox();
    }
    final open =
        discoverQuery.trim().isNotEmpty ||
        expandedNodes.contains(id) ||
        (first && !collapsedNodes.contains(id));
    final states = keys.map((key) => entryState(entry(key)!)).toList();
    final ready = states.any((s) => ['public', 'password'].contains(s));
    final unavailable =
        states.isNotEmpty &&
        states.every((s) => ['unreachable', 'closed', 'removed'].contains(s));
    final stateLabel = ready
        ? tr('可访问', 'Available')
        : unavailable
        ? tr('暂不可访问', 'Unavailable')
        : tr('待确认', 'Not checked');
    return Column(
      children: [
        InkWell(
          onLongPress: busy
              ? null
              : () => run(() => renameNode(id, node['name'] as String)),
          onTap: () => updateUi(() {
            if (open) {
              expandedNodes.remove(id);
              collapsedNodes.add(id);
            } else {
              expandedNodes.add(id);
              collapsedNodes.remove(id);
            }
          }),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 58),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(
                      Icons.devices_outlined,
                      size: 22,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          style: const TextStyle(fontSize: 15),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 3),
                        Text(
                          unavailable
                              ? stateLabel
                              : tr('${keys.length} 个功能', '${keys.length} apps'),
                          style: TextStyle(fontSize: 12, color: muted),
                        ),
                      ],
                    ),
                  ),
                  Tooltip(
                    message: stateLabel,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: ready
                            ? onlineColor
                            : unavailable
                            ? Theme.of(context).colorScheme.error
                            : muted,
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Icon(
                    open ? Icons.expand_more : Icons.chevron_right,
                    size: 22,
                    color: muted,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.only(left: 17, bottom: 6),
            child: group([
              for (final key in filtered) appRow(key, node: true),
              if (filtered.isEmpty) empty(tr('暂无共享应用', 'No shared apps')),
            ], indent: 64),
          ),
      ],
    );
  }

  Widget nodeGroupLabel(String title, {bool first = false}) => Padding(
    padding: EdgeInsets.fromLTRB(16, first ? 10 : 12, 16, 8),
    child: Text(
      title,
      style: TextStyle(fontSize: 13, height: 20 / 13, color: muted),
    ),
  );
  Widget discoverPage() {
    final allNodes = networkNodes?.nodes.values.toList() ?? [];
    final query = discoverQuery.trim().toLowerCase();
    final nodes = allNodes
        .where(
          (node) =>
              query.isEmpty ||
              nodeName(
                node['nodeId'] as String,
                node['name'] as String,
              ).toLowerCase().contains(query) ||
              (node['packs'] as List).whereType<Map>().any(
                (pack) => matches(
                  PersonalDesktop.key(
                    node['nodeId'] as String,
                    pack['id'] as String,
                  ),
                  query,
                ),
              ),
        )
        .toList();
    final nearbyIds = nearby.values
        .map((hint) => hint['nodeId'])
        .whereType<String>()
        .toSet();
    final live = nodes
        .where((node) => nearbyIds.contains(node['nodeId']))
        .toList();
    final saved = nodes
        .where((node) => !nearbyIds.contains(node['nodeId']))
        .toList();
    return pages([
      searchField(home: false),
      if (live.isNotEmpty) ...[
        nodeGroupLabel(tr('附近的节点', 'Nearby nodes'), first: true),
        group([
          for (final node in live) nodeBlock(node, first: node == nodes.first),
        ], indent: 0),
      ],
      if (saved.isNotEmpty) ...[
        nodeGroupLabel(tr('已保存的节点', 'Saved nodes'), first: live.isEmpty),
        group([
          for (final node in saved) nodeBlock(node, first: node == nodes.first),
        ], indent: 0),
      ],
      if (nodes.isEmpty)
        empty(
          allNodes.isNotEmpty
              ? tr('未找到节点或功能', 'No matching nodes or apps')
              : tr(
                  '同一网络下开启另一台设备的网络共享',
                  'Turn on network sharing on another device on this network',
                ),
        ),
      const SizedBox(height: 8),
      group([
        settingRow(
          Icons.add,
          tr('添加节点', 'Add node'),
          onAnchorTap: busy ? null : addNode,
        ),
      ]),
    ]);
  }

  Widget devicePage() => pages([
    group([
      settingRow(
        Icons.wifi,
        tr('网络共享', 'Network sharing'),
        value: shared ? tr('已开启', 'On') : tr('已关闭', 'Off'),
        onTap: busy
            ? null
            : () => run(() async {
                shared = !shared;
                await restartHost();
              }),
        trailing: Transform.scale(
          scale: .85,
          child: Switch(
            value: shared,
            onChanged: busy
                ? null
                : (value) => run(() async {
                    shared = value;
                    await restartHost();
                  }),
          ),
        ),
      ),
    ], dividers: false),
    if (!busy && host == null)
      group([
        ListTile(
          title: Text(
            tr('本机服务尚未启动', 'Local service has not started'),
            style: const TextStyle(fontSize: 13),
          ),
          trailing: TextButton(
            onPressed: () => run(initialize),
            child: Text(tr('重试', 'Retry')),
          ),
        ),
      ]),
    const SizedBox(height: 8),
    group([
      section(
        tr('已安装', 'Installed'),
        action: TextButton.icon(
          onPressed: busy ? null : () => run(importPack),
          icon: Icon(Icons.add, size: 17, color: muted),
          label: Text(
            tr('导入', 'Import'),
            style: TextStyle(color: muted, fontSize: 13),
          ),
        ),
      ),
      if (packs.isEmpty)
        empty(tr('导入功能包，添加第一个应用', 'Import a pack to add your first app'))
      else
        group([
          for (final pack in packs)
            appRow(PersonalDesktop.key('local', pack.id), local: true),
        ]),
    ], dividers: false),
  ]);
  Widget settingRow(
    IconData icon,
    String label, {
    String? value,
    VoidCallback? onTap,
    ValueChanged<BuildContext>? onAnchorTap,
    Widget? trailing,
  }) => Builder(
    builder: (anchor) => InkWell(
      onTap: onAnchorTap == null ? onTap : () => onAnchorTap(anchor),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
          child: Row(
            children: [
              SizedBox(width: 25, child: Icon(icon, size: 21, color: muted)),
              const SizedBox(width: 13),
              Expanded(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 15),
                ),
              ),
              if (value != null) ...[
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: muted),
                  ),
                ),
              ],
              const SizedBox(width: 10),
              trailing ?? Icon(Icons.chevron_right, size: 19, color: muted),
            ],
          ),
        ),
      ),
    ),
  );
  Future<void> chooseAppearance(bool language, BuildContext anchor) async {
    final options = language
        ? {'system': tr('跟随系统', 'System'), 'zh': '简体中文', 'en': 'English'}
        : {
            'system': tr('跟随系统', 'System'),
            'light': tr('浅色', 'Light'),
            'dark': tr('深色', 'Dark'),
          };
    final current = language ? appearance.value.$1 : appearance.value.$2;
    final value = await actionMenu(anchor, [
      for (final option in options.entries)
        actionItem(
          option.key,
          current == option.key ? Icons.check : Icons.circle_outlined,
          option.value,
        ),
    ]);
    if (value != null) {
      await run(() async {
        appearance.value = language
            ? (value, appearance.value.$2)
            : (appearance.value.$1, value);
        await save();
      });
    }
  }

  Future<void> showNodeSettings(BuildContext anchor) async {
    final action = await actionMenu(anchor, [
      actionItem('invite', Icons.qr_code, tr('本机连接地址', 'Connection address')),
      actionItem(
        'apk',
        shareApk ? Icons.check_box_outlined : Icons.check_box_outline_blank,
        tr('提供 Lanlet 安装包', 'Offer the Lanlet APK'),
        enabled: !busy,
      ),
      actionItem('community', Icons.public, tr('社区地址', 'Community address')),
    ]);
    if (action == null || !mounted) return;
    await run(() async {
      switch (action) {
        case 'invite':
          await invite();
        case 'apk':
          shareApk = !shareApk;
          if (shared) {
            await restartHost();
          } else {
            await save();
          }
        case 'community':
          await editCommunity();
      }
    });
  }

  Future<void> editCommunity() async {
    final value = await editText(
      tr('社区 HTTPS 地址', 'Community HTTPS address'),
      communityUrl ?? '',
      hint: tr('留空关闭入口', 'Leave empty to hide'),
    );
    if (value == null) return;
    final uri = Uri.tryParse(value.trim());
    if (value.trim().isNotEmpty &&
        (uri == null ||
            uri.scheme != 'https' ||
            uri.host.isEmpty ||
            uri.userInfo.isNotEmpty)) {
      throw FormatException(
        tr('请输入有效的 HTTPS 地址', 'Enter a valid HTTPS address'),
      );
    }
    communityUrl = value.trim().isEmpty ? null : uri.toString();
    await save();
  }

  Future<void> forgetPasswords() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('忘记所有访问密码？', 'Forget all saved passwords?')),
        content: Text(tr('同时结束当前远程会话', 'Also ends active remote sessions')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('忘记', 'Forget')),
          ),
        ],
      ),
    );
    if (yes != true) return;
    await platform.invokeMethod<void>('forgetCredentials');
    await networkNodes!.close();
  }

  Widget settingsPage() => pages([
    const SizedBox(height: 8),
    group([
      settingRow(
        Icons.devices_outlined,
        tr('本机名称', 'Device name'),
        value: host?.nodeName ?? tr('正在准备', 'Getting ready'),
        onTap: busy || host == null
            ? null
            : () => run(() async {
                final name = await editText(
                  tr('本机名称', 'Device name'),
                  host!.nodeName,
                );
                if (name == null) return;
                await host!.setNodeName(name);
                if (shared) {
                  await nsd.invokeMethod<void>('advertise', {
                    'port': host!.port,
                    'nodeId': host!.nodeId,
                    'nodeName': host!.nodeName,
                    'securePort': host!.securePort,
                  });
                }
              }),
      ),
      settingRow(
        Icons.verified_user_outlined,
        tr('设备身份', 'Device identity'),
        onTap: () => showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(tr('设备身份', 'Device identity')),
            content: SelectableText(
              host?.nodeId ?? tr('本机服务尚未启动', 'Local service has not started'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(tr('关闭', 'Close')),
              ),
            ],
          ),
        ),
      ),
      settingRow(
        Icons.wifi,
        tr('节点设置', 'Node settings'),
        onAnchorTap: showNodeSettings,
      ),
    ], indent: 54),
    const SizedBox(height: 8),
    group([
      settingRow(
        Icons.palette_outlined,
        tr('外观', 'Appearance'),
        value: {
          'system': tr('跟随系统', 'System'),
          'light': tr('浅色', 'Light'),
          'dark': tr('深色', 'Dark'),
        }[appearance.value.$2],
        onAnchorTap: busy ? null : (anchor) => chooseAppearance(false, anchor),
      ),
      settingRow(
        Icons.language,
        tr('语言', 'Language'),
        value: {
          'system': tr('跟随系统', 'System'),
          'zh': '简体中文',
          'en': 'English',
        }[appearance.value.$1],
        onAnchorTap: busy ? null : (anchor) => chooseAppearance(true, anchor),
      ),
    ], indent: 54),
    const SizedBox(height: 8),
    group([
      settingRow(
        Icons.key_off_outlined,
        tr('已保存的密码', 'Saved passwords'),
        onTap: busy ? null : () => run(forgetPasswords),
      ),
      settingRow(
        Icons.privacy_tip_outlined,
        _scanPrivacyTitle,
        onTap: () => _showScanPrivacy(context),
      ),
    ], indent: 54),
    const SizedBox(height: 8),
    group([
      if (communityUrl != null)
        settingRow(
          Icons.people_outline,
          tr('社区', 'Community'),
          onTap: () => run(
            () => platform.invokeMethod<void>('openCommunity', {
              'url': communityUrl,
            }),
          ),
        ),
      settingRow(
        Icons.info_outline,
        tr('关于邻站', 'About Lanlet'),
        onTap: () => showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(tr('邻站', 'Lanlet')),
            content: const Text('Lanlet 0.4.2'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(tr('关闭', 'Close')),
              ),
            ],
          ),
        ),
      ),
    ], indent: 54),
  ]);
}

class _DashedCircle extends CustomPainter {
  const _DashedCircle(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..addOval(Rect.fromLTWH(.5, .5, size.width - 1, size.height - 1));
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final metric in path.computeMetrics()) {
      for (double start = 0; start < metric.length; start += 5) {
        canvas.drawPath(metric.extractPath(start, start + 3), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedCircle oldDelegate) => color != oldDelegate.color;
}

class PackGlyph extends StatelessWidget {
  const PackGlyph({super.key, required this.id, this.size = 42, this.artwork});
  final String id;
  final double size;
  final Future<PackIcon?>? artwork;
  @override
  Widget build(BuildContext context) {
    if (artwork == null) return fallback(context);
    return FutureBuilder<PackIcon?>(
      future: artwork,
      builder: (context, snapshot) {
        final icon = snapshot.connectionState == ConnectionState.done
            ? snapshot.data
            : null;
        if (icon == null) return fallback(context);
        return ExcludeSemantics(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(size * .28),
            child: Image.memory(
              icon.bytes,
              width: size,
              height: size,
              fit: BoxFit.contain,
              errorBuilder: (context, error, stack) => fallback(context),
            ),
          ),
        );
      },
    );
  }

  Widget fallback(BuildContext context) {
    final name = id.contains('file') || id.contains('album')
        ? 'file-album'
        : id.contains('chat') || id == 'live-im'
        ? 'live-im'
        : id.contains('gomoku')
        ? 'gomoku'
        : id.contains('snake')
        ? 'snake-solo'
        : id.contains('pig-wash')
        ? 'pig-wash'
        : null;
    return ExcludeSemantics(
      child: name != null
          ? Image.asset(
              'assets/pack-icons/$name.png',
              width: size,
              height: size,
            )
          : Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(size * .28),
              ),
              child: Icon(
                Icons.widgets_rounded,
                size: size * .5,
                color: Theme.of(context).colorScheme.onPrimaryContainer,
              ),
            ),
    );
  }
}
