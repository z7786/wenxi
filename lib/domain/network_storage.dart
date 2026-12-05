import 'dart:convert';
import 'package:crypto/crypto.dart';
import '../core/json.dart';
import 'models.dart';

class NetworkStorageLocation {
  NetworkStorageLocation(String value, this.platform) {
    final parsed = Uri.tryParse(value.trim());
    require(
      parsed != null &&
          parsed.host.isNotEmpty &&
          (platform == CloudPlatform.smb
              ? parsed.scheme == 'smb'
              : {'ftp', 'ftps', 'ftpes'}.contains(parsed.scheme)) &&
          parsed.userInfo.isEmpty &&
          !parsed.hasQuery &&
          !parsed.hasFragment,
      platform == CloudPlatform.smb
          ? '请输入 smb://服务器/共享名/目录'
          : '请输入 ftp://服务器/目录（也支持 ftps、ftpes）',
    );
    for (final part
        in value
            .trim()
            .replaceFirst(RegExp(r'^\w+://[^/]*'), '')
            .split('/')
            .where((s) => s.isNotEmpty)) {
      try {
        checkName(
          Uri.decodeComponent(
            part.replaceAllMapped(
              RegExp(r'[^\x00-\x7f]+'),
              (m) => Uri.encodeComponent(m[0]!),
            ),
          ),
        );
      } on ArgumentError {
        throw const AppException('服务器路径编码无效');
      }
    }
    final parts = parsed!.pathSegments.where((s) => s.isNotEmpty).toList();
    for (final part in parts) {
      checkName(part);
    }
    require(platform != CloudPlatform.smb || parts.isNotEmpty, 'SMB 地址需要包含共享名');
    require(!parsed.hasPort || parsed.port > 0 && parsed.port <= 65535, '端口无效');
    uri = parsed.replace(pathSegments: ['', ...parts, '']);
  }
  final CloudPlatform platform;
  late final Uri uri;
  String get base => uri.toString();
  int get port => uri.hasPort
      ? uri.port
      : platform == CloudPlatform.smb
      ? 445
      : uri.scheme == 'ftps'
      ? 990
      : 21;
  List<String> get root => uri.pathSegments.where((s) => s.isNotEmpty).toList();
  static void checkName(String name) => require(
    name.isNotEmpty &&
        name != '.' &&
        name != '..' &&
        !RegExp(r'[\\/\x00-\x1f\x7f]').hasMatch(name),
    '文件名或路径无效',
  );
  List<String> parts(String id) {
    require(id.startsWith('/'), '远程目录无效');
    final values = id
        .split('/')
        .skip(1)
        .where((s) => s.isNotEmpty)
        .map(Uri.decodeComponent)
        .toList();
    for (final value in values) {
      checkName(value);
    }
    return values;
  }

  String remote(String id) => '/${[...root, ...parts(id)].join('/')}';
  String child(String parent, String name) {
    checkName(name);
    return '/${[...parts(parent), name].map(Uri.encodeComponent).join('/')}';
  }

  String parent(String id) {
    final values = parts(id);
    return '/${values.take(values.length - 1).map(Uri.encodeComponent).join('/')}';
  }

  Credential credential({
    required String username,
    required String password,
    required String domain,
    required bool remember,
  }) {
    require(
      !RegExp(r'[\x00-\x1f\x7f]').hasMatch('$username$password$domain'),
      '登录信息不能包含控制字符',
    );
    return Credential('${platform.shortName} · ${uri.host}', {
      'authType': platform.name,
      'userId': sha256
          .convert(
            utf8.encode(jsonEncode([base, username.trim(), domain.trim()])),
          )
          .toString(),
      'primary': base,
      'username': username.trim(),
      'domain': domain.trim(),
      'sessionId': newId(),
      'rememberPassword': '$remember',
      if (remember) 'password': password,
    });
  }
}
