import 'package:flutter/material.dart';
import '../app_services.dart';
import '../core/json.dart';
import '../domain/models.dart';
import 'common.dart';

Future<String?> pickBackupAccount(
  BuildContext context,
  AppServices services,
  Json item,
) async {
  final ref = item.obj('account');
  final candidates = [
    for (final platform in CloudPlatform.values)
      ...services.vault.profiles(platform),
  ].where((p) => p.platform.key == ref.str('platform')).toList();
  final id = await showDialog<String>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('关联到本机账号'),
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 24, vertical: 8),
          child: Text('请选择原来保存这些文件的同一个网盘账号。'),
        ),
        if (candidates.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Text('请先在网盘页面登录对应账号。'),
          ),
        for (final account in candidates)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, account.id),
            child: Row(
              children: [
                PlatformMark(platform: account.platform, size: 30),
                const SizedBox(width: 12),
                Expanded(child: Text(account.name)),
              ],
            ),
          ),
      ],
    ),
  );
  return id;
}
