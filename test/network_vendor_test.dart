import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:ftpconnect/ftpconnect.dart';
import 'package:smb_connect/src/utils/socket/socket_reader.dart';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smb_connect/src/crypto/hmact64.dart';
import 'package:smb_connect/src/connect/impl/smb2/smb2_signing_digest.dart';
import 'package:smb_connect/src/connect/impl/base_configuration.dart';
import 'package:smb_connect/src/smb/ntlm_password_authenticator.dart';
import 'package:smb_connect/src/connect/impl/smb2/session/smb2_session_setup_response.dart';
import 'package:smb_connect/src/connect/impl/smb2/create/smb2_create_request.dart';
import 'package:smb_connect/src/connect/impl/smb2/create/smb2_create_response.dart';
import 'package:smb_connect/src/connect/impl/smb2/create/smb2_close_request.dart';
import 'package:smb_connect/src/connect/impl/smb2/create/smb2_close_response.dart';
import 'package:smb_connect/src/connect/impl/smb2/info/smb2_set_info_request.dart';
import 'package:smb_connect/src/connect/impl/smb2/info/smb2_set_info_response.dart';
import 'package:smb_connect/src/connect/fscc/file_rename_information2.dart';
import 'package:smb_connect/src/connect/impl/smb2/smb2_connect.dart';
import 'package:smb_connect/src/connect/impl/smb2/smb2_tree.dart';
import 'package:smb_connect/src/connect/impl/smb2/smb2_session.dart';
import 'package:smb_connect/src/connect/common/common_server_message_block_request.dart';
import 'package:smb_connect/src/connect/common/common_server_message_block_response.dart';
import 'package:smb_connect/src/connect/smb_transport.dart';
import 'package:smb_connect/src/smb/request_param.dart';
import 'package:smb_connect/src/connect/smb_util.dart';

final config = BaseConfiguration(
  credentials: NtlmPasswordAuthenticator(),
  username: '',
  password: '',
  domain: '',
);

class FixtureTransport extends SmbTransport {
  FixtureTransport() : super(config, 'fixture');
  int createStatus = 0, setStatus = 0;
  final sent = <CommonServerMessageBlockRequest>[];
  @override
  Future<T> sendrecv<T extends CommonServerMessageBlockResponse>(
    CommonServerMessageBlockRequest request, {
    CommonServerMessageBlockResponse? response,
    Set<RequestParam>? params,
  }) async {
    sent.add(request);
    expect(request.getNext(), isNull);
    if (request is Smb2CreateRequest) {
      final value = Smb2CreateResponse(config, 'fixture')
        ..status = createStatus;
      value.fileId.fillRange(0, 16, 7);
      value.setReceived();
      return value as T;
    }
    if (request is Smb2CloseRequest) {
      return Smb2CloseResponse(config, Uint8List(16), '') as T;
    }
    if (request is Smb2SetInfoRequest) {
      return (Smb2SetInfoResponse(config)..status = setStatus) as T;
    }
    throw StateError('Unexpected request');
  }
}

class FixtureTree extends Smb2Tree {
  FixtureTree(FixtureTransport transport)
    : super(transport, Smb2Session(config, transport), 'share', null);
  @override
  void prepare(CommonServerMessageBlockRequest request) {}
}

class FixtureConnection extends Smb2Connect {
  FixtureConnection(FixtureTransport transport) : super(config, transport);
  @override
  Future<FixtureTree> shareTree(String share) async =>
      FixtureTree(transport as FixtureTransport);
  Future<Smb2CreateResponse> probe({Smb2SetInfoRequest? command}) =>
      openCloseRequest(
        path: '/share/file',
        uncPath: r'\file',
        share: 'share',
        createDisposition: 1,
        createOptions: 0,
        fileAttributes: 0,
        desiredAccess: 0,
        shareAccess: 0,
        cmd: command,
      );
}

void main() {
  test(
    'FTP handles split multiline greetings and coalesced replies without losing the next response',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final sockets = <Socket>[];
      server.listen((socket) {
        sockets.add(socket);
        socket.write('220-Welcome\r\n');
        socket.write('220 Ready\r\n');
        socket
            .cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen((line) {
              if (line.startsWith('USER ')) {
                socket.write('331 Password required\r\n');
              } else if (line.startsWith('PASS ')) {
                socket.write('230 Logged in\r\n');
              } else if (line == 'FIRST') {
                socket.write('200 First\r\n201 Second\r\n');
              }
            });
      });
      final ftp = FTPConnect(
        '127.0.0.1',
        port: server.port,
        user: 'fixture',
        pass: 'fixture',
        timeout: 2,
      );
      addTearDown(() async {
        ftp.abort();
        for (final socket in sockets) {
          socket.destroy();
        }
        await server.close();
      });
      await ftp.connect();
      expect((await ftp.sendCustomCommand('FIRST')).code, 200);
      expect((await ftp.sendCustomCommand('SECOND')).code, 201);
      expect(
        () => ftp.sendCustomCommand('USER injected\r\nDELE file'),
        throwsA(isA<FTPConnectException>()),
      );
    },
  );
  test(
    'SMB socket disconnect fails an in-flight read without an unhandled error',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = server.first;
      final client = await Socket.connect('127.0.0.1', server.port);
      final peer = await accepted;
      final closed = Completer<void>();
      final reader = SocketReader2(
        client,
        () {},
        onClosed: () {
          if (!closed.isCompleted) closed.complete();
        },
      );
      addTearDown(() async {
        client.destroy();
        peer.destroy();
        await reader.close();
        await server.close();
      });
      final reading = reader.read(Uint8List(4), 0, 4);
      final failed = expectLater(reading, throwsStateError);
      peer.destroy();
      await closed.future.timeout(const Duration(seconds: 2));
      await failed;
    },
  );

  test(
    'Missing SMB CREATE does not send CLOSE with an invalid handle',
    () async {
      final transport = FixtureTransport()..createStatus = 0xc0000034;
      final response = await FixtureConnection(transport).probe();
      expect(response.status, 0xc0000034);
      expect(transport.sent, hasLength(1));
    },
  );
  test(
    'Failed SMB rename still closes its opened handle and reports failure',
    () async {
      final transport = FixtureTransport()..setStatus = 0xc0000022;
      final info = FileRenameInformation2('renamed', false);
      await expectLater(
        FixtureConnection(
          transport,
        ).probe(command: Smb2SetInfoRequest(config, info, info)),
        throwsA(anything),
      );
      expect(transport.sent.map((r) => r.runtimeType).toList(), [
        Smb2CreateRequest,
        Smb2SetInfoRequest,
        Smb2CloseRequest,
      ]);
    },
  );
  test(
    'SMB session signature verifies wire padding and rejects changed bytes',
    () {
      final bytes = Uint8List(88);
      bytes.setRange(0, 4, [0xfe, 0x53, 0x4d, 0x42]);
      SMBUtil.writeInt2(64, bytes, 4);
      SMBUtil.writeInt2(1, bytes, 12);
      SMBUtil.writeInt4(9, bytes, 16); // server-to-client + signed
      SMBUtil.writeInt2(9, bytes, 64);
      SMBUtil.writeInt2(76, bytes, 68); // four-byte gap before security blob
      SMBUtil.writeInt2(3, bytes, 70);
      bytes.setRange(76, 79, [1, 2, 3]);
      final signer = Smb2SigningDigest(
        Uint8List.fromList(List.generate(16, (i) => i)),
        0x0202,
        null,
      );
      signer.sign(bytes, 0, bytes.length, null, null);
      Smb2SessionSetupResponse response() => Smb2SessionSetupResponse(config)
        ..readSize = bytes.length
        ..setDigest(signer);
      final decoded = response();
      expect(decoded.decode(bytes, 0), 88);
      expect(decoded.blob, [1, 2, 3]);
      bytes[87] ^= 1;
      expect(() => response().decode(bytes, 0), throwsA(anything));
    },
  );

  test(
    'SMB NTLM keyed digest matches HMAC-MD5 reference across chunked updates',
    () {
      final key = utf8.encode('test signing key');
      final message = utf8.encode('data split across writes');
      final mac = HMACT64(key);
      mac.update(Uint8List.fromList(message), 0, 4);
      mac.update(Uint8List.fromList(message), 4, message.length - 4);
      final output = Uint8List(16);
      mac.doFinal(output, 0);
      expect(output, Hmac(md5, key).convert(message).bytes);
    },
  );
  test(
    'SMB2 signing includes the complete message and matches HMAC-SHA256',
    () {
      final key = Uint8List.fromList(List.generate(16, (i) => i));
      final data = Uint8List.fromList(List.generate(88, (i) => i % 17));
      final signer = Smb2SigningDigest(key, 0x0202, null);
      signer.sign(data, 0, data.length, null, null);
      final signature = data.sublist(48, 64);
      data.fillRange(48, 64, 0);
      expect(signature, Hmac(sha256, key).convert(data).bytes.sublist(0, 16));
    },
  );
}
