import 'dart:async';
import 'dart:convert';
import 'package:ftpconnect/ftpconnect.dart';
import 'package:smb_connect/smb_connect.dart';
import '../../core/json.dart';
import '../../domain/models.dart';
import '../../domain/network_storage.dart';
import '../../domain/uploads.dart';
import '../http.dart';

abstract class NetworkStorageClient {
  Future<void> connect();
  Future<List<CloudFile>> list(String parent);
  Future<void> mkdir(String id);
  Future<void> rename(String source, String target);
  Future<void> delete(String id, {required bool directory});
  Future<void> read(
    String id,
    int start,
    int end,
    Future<void> Function(Stream<List<int>>) consume,
  );
  Future<void> write(String id, UploadFile source, void Function(int) progress);
  Future<void> close();
  void abort();
}

class FtpStorageClient implements NetworkStorageClient {
  FtpStorageClient(this.location, Credential credential, String password)
    : ftp = FTPConnect(
        location.uri.host,
        port: location.port,
        user: credential.field('username').ifEmpty('anonymous'),
        pass: password,
        timeout: 20,
        securityType: switch (location.uri.scheme) {
          'ftps' => SecurityType.ftps,
          'ftpes' => SecurityType.ftpes,
          _ => SecurityType.ftp,
        },
      ) {
    ftp.supportIPV6 = location.uri.host.contains(':');
  }
  final NetworkStorageLocation location;
  final FTPConnect ftp;
  @override
  Future<void> connect() async {
    await ftp.connect();
    await ftp.setTransferType(TransferType.binary);
    await ftp.sendCustomCommand('OPTS UTF8 ON');
  }

  @override
  void abort() => ftp.abort();
  @override
  Future<void> close() async => abort();
  Future<void> _command(String command, Set<int> codes) async {
    final reply = await ftp.sendCustomCommand(command);
    require(
      codes.contains(reply.code),
      'FTP 操作失败（${reply.code}），请检查账号权限和文件是否存在',
    );
  }

  @override
  Future<List<CloudFile>> list(String parent) async {
    await _command('CWD ${location.remote(parent)}', {250});
    Future<List<CloudFile>> listing(ListCommand command) => ftp.transferData(
      command == ListCommand.mlsd ? 'MLSD' : 'LIST',
      (socket) async {
        final bytes = <int>[];
        await for (final chunk in socket.timeout(const Duration(seconds: 30))) {
          RequestScope.checkpoint();
          require(
            bytes.length + chunk.length <= 4 * 1024 * 1024,
            'FTP 目录过大，请分批整理',
          );
          bytes.addAll(chunk);
        }
        final files = <CloudFile>[];
        for (final line in const LineSplitter().convert(utf8.decode(bytes))) {
          if (line.trim().isEmpty) continue;
          final entry = FTPEntry.parse(line, command);
          if (!{FTPEntryType.file, FTPEntryType.dir}.contains(entry.type) ||
              {'.', '..'}.contains(entry.name)) {
            continue;
          }
          final id = location.child(parent, entry.name);
          files.add(
            CloudFile(
              id: id,
              name: entry.name,
              parentId: parent,
              isDirectory: entry.type == FTPEntryType.dir,
              size: entry.size ?? 0,
              modifiedAt: entry.modifyTime?.toIso8601String() ?? '',
            ),
          );
          require(files.length <= 10000, 'FTP 目录文件过多，请分批整理');
        }
        return files;
      },
    );
    try {
      return await listing(ListCommand.mlsd);
    } on FTPConnectException {
      RequestScope.checkpoint();
      return listing(ListCommand.list);
    }
  }

  @override
  Future<void> mkdir(String id) =>
      _command('MKD ${location.remote(id)}', {257, 250});
  @override
  Future<void> rename(String source, String target) async {
    await _command('RNFR ${location.remote(source)}', {350});
    await _command('RNTO ${location.remote(target)}', {250});
  }

  @override
  Future<void> delete(String id, {required bool directory}) =>
      _command('${directory ? 'RMD' : 'DELE'} ${location.remote(id)}', {250});
  @override
  Future<void> read(
    String id,
    int start,
    int end,
    Future<void> Function(Stream<List<int>>) consume,
  ) => ftp.transferData(
    'RETR ${location.remote(id)}',
    (socket) async {
      Stream<List<int>> bounded() async* {
        var left = end - start;
        await for (final chunk in socket.timeout(const Duration(seconds: 30))) {
          RequestScope.checkpoint();
          if (left == 0) break;
          final length = chunk.length.clamp(0, left);
          yield chunk.sublist(0, length);
          left -= length;
          if (left == 0) break;
        }
        require(left == 0, 'FTP 文件读取不完整');
      }

      await consume(bounded());
    },
    offset: start,
    boundedRead: true,
  );
  @override
  Future<void> write(
    String id,
    UploadFile source,
    void Function(int) progress,
  ) => ftp.transferData('STOR ${location.remote(id)}', (socket) async {
    var sent = 0;
    await for (final chunk in source.openRead()) {
      RequestScope.checkpoint();
      socket.add(chunk);
      await socket.flush().timeout(const Duration(seconds: 30));
      sent += chunk.length;
      progress(sent);
    }
    require(sent == source.size, '上传源文件大小已变化');
    // Complete the data-channel shutdown before the transport destroys it.
    // Await the receive side too, so pending encrypted records are not
    // discarded by an immediate destroy before the server commits STOR.
    final drained = socket.drain<void>();
    await socket.close();
    await drained.timeout(const Duration(seconds: 30));
  });
}

class SmbStorageClient implements NetworkStorageClient {
  SmbStorageClient(this.location, this.credential, this.password);
  final NetworkStorageLocation location;
  final Credential credential;
  final String password;
  SmbConnect? _connection;
  bool _closed = false;
  SmbConnect get connection =>
      _connection ?? (throw const AppException('SMB 连接已关闭'));
  @override
  Future<void> connect() async {
    final connected = await SmbConnect.connectAuth(
      host: location.uri.host,
      port: location.port,
      username: credential.field('username'),
      password: password,
      domain: credential.field('domain'),
    );
    _connection = connected;
    if (_closed) {
      await close();
      throw const AppException('SMB 请求已取消');
    }
  }

  @override
  void abort() {
    _closed = true;
    final connection = _connection;
    if (connection != null) {
      unawaited(
        connection.transport.close().then<void>((_) {}, onError: (Object _) {}),
      );
    }
  }

  @override
  Future<void> close() async {
    abort();
    _connection = null;
  }

  @override
  Future<List<CloudFile>> list(String parent) async {
    final folder = await connection.file(location.remote(parent));
    require(folder.isExists && folder.isDirectory(), 'SMB 共享或目录不存在');
    final entries = await connection.listFiles(folder);
    require(entries.length <= 10000, 'SMB 目录文件过多，请分批整理');
    return [
      for (final file in entries)
        CloudFile(
          id: location.child(parent, file.name),
          name: file.name,
          parentId: parent,
          isDirectory: file.isDirectory(),
          size: file.size,
          modifiedAt: file.lastModified > 0
              ? DateTime.fromMillisecondsSinceEpoch(
                  file.lastModified,
                ).toIso8601String()
              : '',
        ),
    ];
  }

  @override
  Future<void> mkdir(String id) async {
    await connection.createFolder(location.remote(id));
  }

  @override
  Future<void> rename(String source, String target) async {
    await connection.rename(
      await connection.file(location.remote(source)),
      location.remote(target),
      replace: false,
    );
  }

  @override
  Future<void> delete(String id, {required bool directory}) async {
    await connection.delete(await connection.file(location.remote(id)));
  }

  @override
  Future<void> read(
    String id,
    int start,
    int end,
    Future<void> Function(Stream<List<int>>) consume,
  ) async {
    final file = await connection.file(location.remote(id));
    require(file.isExists && !file.isDirectory(), 'SMB 文件已移走');
    await consume(
      (await connection.openRead(
        file,
        start,
        end,
      )).timeout(const Duration(seconds: 30)),
    );
  }

  @override
  Future<void> write(
    String id,
    UploadFile source,
    void Function(int) progress,
  ) async {
    final file = await connection.createFile(location.remote(id));
    final sink = await connection.openWrite(file);
    try {
      var sent = 0;
      await for (final chunk in source.openRead()) {
        RequestScope.checkpoint();
        sink.add(chunk);
        await sink.flush().timeout(const Duration(seconds: 30));
        sent += chunk.length;
        progress(sent);
      }
      require(sent == source.size, '上传源文件大小已变化');
    } finally {
      await sink.close();
    }
  }
}
