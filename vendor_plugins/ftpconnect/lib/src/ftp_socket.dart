import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '/src/ftp_reply.dart';
import '../ftpconnect.dart';
import 'utils.dart';

class FTPSocket {
  final String host;
  final int port;
  final Logger logger;
  final int timeout;
  final SecurityType securityType;
  late RawSocket _socket;
  bool _closed = false;
  String _responseBuffer = '';
  final _dataSockets = <Socket>{};
  void abort() {
    _closed = true;
    for (final socket in _dataSockets.toList()) {
      socket.destroy();
    }
    try {
      _socket.shutdown(SocketDirection.both);
      _socket.close();
    } catch (_) {}
  }

  TransferMode transferMode = TransferMode.passive;
  TransferType _transferType = TransferType.auto;
  ListCommand listCommand = ListCommand.mlsd;
  bool supportIPV6 = false;

  FTPSocket(this.host, this.port, this.securityType, this.logger, this.timeout);

  /// Set current transfer type of socket
  ///
  /// Supported types are: [TransferType.auto], [TransferType.ascii], [TransferType.binary],
  TransferType get transferType => _transferType;

  /// Read the FTP Server response from the Stream
  ///
  /// Blocks until data is received!
  Future<FTPReply> readResponse() async {
    final deadline = DateTime.now().add(Duration(seconds: timeout));
    String? code;
    final lines = <String>[];
    while (!_closed && DateTime.now().isBefore(deadline)) {
      while (_socket.available() > 0) {
        // Keep incomplete control lines between reads; replies can arrive together.
        _responseBuffer += utf8.decode(_socket.read()!, allowMalformed: true);
        if (_responseBuffer.length > 65536)
          throw FTPConnectException('Reply too large');
      }
      while (_responseBuffer.contains('\n')) {
        final end = _responseBuffer.indexOf('\n');
        final line = _responseBuffer.substring(0, end).replaceAll('\r', '');
        _responseBuffer = _responseBuffer.substring(end + 1);
        lines.add(line);
        if (lines.length > 200) throw FTPConnectException('Reply too large');
        code ??= RegExp(r'^([0-9]{3})[ -]').firstMatch(line)?.group(1);
        if (code != null && line.startsWith('$code ')) {
          return FTPReply(int.parse(code), lines.join('\n'));
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    throw FTPConnectException(
        _closed ? 'Connection closed' : 'Response timeout');
  }

  /// Send a command [cmd] to the FTP Server
  /// if [waitResponse] the function waits for the reply, other wise return ''
  Future<FTPReply> sendCommand(String cmd) {
    if (_closed ||
        cmd.contains('\r') ||
        cmd.contains('\n') ||
        cmd.contains('\u0000'))
      throw FTPConnectException('Invalid command or closed connection');
    _socket.write(Utf8Codec().encode('$cmd\r\n'));

    return readResponse();
  }

  /// Send a command [cmd] to the FTP Server
  /// if [waitResponse] the function waits for the reply, other wise return ''
  void sendCommandWithoutWaitingResponse(String cmd) async {
    if (_closed ||
        cmd.contains('\r') ||
        cmd.contains('\n') ||
        cmd.contains('\u0000'))
      throw FTPConnectException('Invalid command or closed connection');
    _socket.write(Utf8Codec().encode('$cmd\r\n'));
  }

  /// Connect to the FTP Server and Login with [user] and [pass]
  Future<bool> connect(String user, String pass, {String? account}) async {
    _closed = false;
    _transferType = TransferType.auto;

    final timeout = Duration(seconds: this.timeout);

    try {
      // FTPS starts secure
      if (securityType == SecurityType.ftps) {
        _socket = await RawSecureSocket.connect(
          host,
          port,
          timeout: timeout,
          onBadCertificate: (certificate) => false,
        );
      } else {
        _socket = await RawSocket.connect(
          host,
          port,
          timeout: timeout,
        );
      }
    } catch (e) {
      throw FTPConnectException(
          'Could not connect to $host ($port)', e.toString());
    }

    logger.log('Connection established, waiting for welcome message...');
    if (_closed) {
      abort();
      throw FTPConnectException('Connection cancelled');
    }
    await readResponse();

    // FTPES needs to be upgraded prior to getting a welcome
    if (securityType == SecurityType.ftpes) {
      FTPReply lResp = await sendCommand('AUTH TLS');
      if (!lResp.isSuccessCode()) {
        lResp = await sendCommand('AUTH SSL');
        if (!lResp.isSuccessCode()) {
          throw FTPConnectException(
              'FTPES cannot be applied: the server refused both AUTH TLS and AUTH SSL commands',
              lResp.message);
        }
      }

      _socket = await RawSecureSocket.secure(_socket,
          host: host,
          onBadCertificate: (certificate) => false).timeout(timeout);
      if (_closed) {
        abort();
        throw FTPConnectException('Connection cancelled');
      }
    }

    if ([SecurityType.ftpes, SecurityType.ftps].contains(securityType)) {
      if ((await sendCommand('PBSZ 0')).code != 200 ||
          (await sendCommand('PROT P')).code != 200) {
        throw FTPConnectException('Server refused encrypted data channel');
      }
    }

    // Send Username
    FTPReply lResp = await sendCommand('USER $user');

    //password required
    if (lResp.code == 331) {
      lResp = await sendCommand('PASS $pass');
      if (lResp.code == 332) {
        if (account == null) throw FTPConnectException('Account required');
        lResp = await sendCommand('ACCT $account');
        if (!lResp.isSuccessCode()) {
          throw FTPConnectException('Wrong Account', lResp.message);
        }
      } else if (!lResp.isSuccessCode()) {
        throw FTPConnectException('Wrong Username/password', lResp.message);
      }
      //account required
    } else if (lResp.code == 332) {
      if (account == null) throw FTPConnectException('Account required');
      lResp = await sendCommand('ACCT $account');
      if (!lResp.isSuccessCode()) {
        throw FTPConnectException('Wrong Account', lResp.message);
      }
    } else if (!lResp.isSuccessCode()) {
      throw FTPConnectException('Wrong username $user', lResp.message);
    }

    logger.log('Connected!');
    return true;
  }

  Future<FTPReply> openDataTransferChannel() async {
    FTPReply res = FTPReply(200, "");
    if (transferMode == TransferMode.active) {
      //todo later
    } else {
      res = await sendCommand(supportIPV6 ? 'EPSV' : 'PASV');
      if (!res.isSuccessCode()) {
        throw FTPConnectException('Could not start Passive Mode', res.message);
      }
    }

    return res;
  }

  Future<T> transferData<T>(String command, Future<T> Function(Socket) consume,
      {int offset = 0, bool boundedRead = false}) async {
    await setTransferType(TransferType.binary);
    final passive = await openDataTransferChannel();
    final port = Utils.parsePort(passive.message, supportIPV6);
    final duration = Duration(seconds: timeout);
    var socket = await Socket.connect(host, port, timeout: duration);
    _dataSockets.add(socket);
    try {
      if (_closed) throw FTPConnectException('Connection closed');
      if (offset > 0) {
        final restart = await sendCommand('REST $offset');
        if (restart.code != 350)
          throw FTPConnectException('Server cannot resume');
      }
      final reply = await sendCommand(command);
      if (reply.code != 125 && reply.code != 150)
        throw FTPConnectException('Transfer refused', reply.message);
      if (securityType != SecurityType.ftp) {
        final raw = socket;
        socket = await SecureSocket.secure(raw, host: host).timeout(duration);
        _dataSockets.remove(raw);
        _dataSockets.add(socket);
        if (_closed) throw FTPConnectException('Connection closed');
      }
      final result = await consume(socket);
      socket.destroy();
      if (boundedRead) {
        abort();
        return result;
      }
      final done = await readResponse();
      if (done.code != 226 && done.code != 250)
        throw FTPConnectException('Transfer failed', done.message);
      return result;
    } finally {
      _dataSockets.remove(socket);
      socket.destroy();
    }
  }

  /// Set the Transfer mode on [socket] to [mode]
  Future<void> setTransferType(TransferType pTransferType) async {
    //if we already in the same transfer type we do nothing
    if (_transferType == pTransferType) return;
    switch (pTransferType) {
      case TransferType.auto:
        // Set to ASCII mode
        await sendCommand('TYPE A');
        break;
      case TransferType.ascii:
        // Set to ASCII mode
        await sendCommand('TYPE A');
        break;
      case TransferType.binary:
        // Set to BINARY mode
        await sendCommand('TYPE I');
        break;
    }
    _transferType = pTransferType;
  }

  // Disconnect from the FTP Server
  Future<bool> disconnect() async {
    logger.log('Disconnecting...');

    try {
      await sendCommand('QUIT');
    } catch (ignored) {
      // Ignore
    } finally {
      await _socket.close();
      _socket.shutdown(SocketDirection.both);
    }

    logger.log('Disconnected!');
    return true;
  }
}
