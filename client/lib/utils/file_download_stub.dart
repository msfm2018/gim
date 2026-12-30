import 'dart:typed_data';

Future<String> writeDownloadedFile(
  Stream<List<int>> data,
  String fileName,
) {
  throw UnsupportedError('Temporary files are not available on this platform');
}

Stream<Uint8List> readDownloadedFile(String path) {
  throw UnsupportedError('Local files are not available on this platform');
}
