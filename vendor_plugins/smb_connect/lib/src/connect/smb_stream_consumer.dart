import 'dart:async';

import 'package:smb_connect/src/connect/smb_file.dart';
import 'package:smb_connect/src/connect/smb_tree.dart';

abstract class SmbStreamConsumer implements StreamConsumer<List<int>> {
  final SmbFile file;
  final SmbTree tree;
  int position;
  static const int blockSize = 64936;

  SmbStreamConsumer(this.file, this.tree, this.position);

  @override
  Future addStream(Stream<List<int>> stream) async {
    await for (final event in stream) {
      await writeToFile(event);
    }
  }

  @override
  Future close();
  // async {
  //   await smbCloseFile(file, tree, fileId, fid);
  // }

  Future writeToFile(List<int> b);
}
