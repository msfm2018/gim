import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

Future<String> writeDownloadedFile(
  Stream<List<int>> data,
  String fileName,
) async {
  final directory = await getTemporaryDirectory();
  final safeName = fileName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  final file = File(
    '${directory.path}/groupim_${DateTime.now().microsecondsSinceEpoch}_$safeName',
  );
  final sink = file.openWrite();
  try {
    await sink.addStream(data);
    await sink.flush();
  } finally {
    await sink.close();
  }
  return file.path;
}

Stream<Uint8List> readDownloadedFile(String path) {
  return File(path).openRead().map(Uint8List.fromList);
}
