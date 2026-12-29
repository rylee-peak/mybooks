import 'dart:async';
import 'dart:html' as html;
import 'dart:typed_data';

Future<({Uint8List bytes, String filename})?> pickCoverFilePlatform() async {
  final completer = Completer<({Uint8List bytes, String filename})?>();
  final input = html.FileUploadInputElement()..accept = 'image/*';
  input.onChange.listen((_) {
    final file = input.files?.isNotEmpty == true ? input.files!.first : null;
    if (file == null) {
      if (!completer.isCompleted) completer.complete(null);
      return;
    }
    final reader = html.FileReader();
    reader.onLoadEnd.listen((_) {
      final result = reader.result;
      if (result is ByteBuffer) {
        completer.complete((bytes: Uint8List.view(result), filename: file.name));
      } else if (result is Uint8List) {
        completer.complete((bytes: result, filename: file.name));
      } else {
        completer.complete(null);
      }
    });
    reader.readAsArrayBuffer(file);
  });
  input.click();
  return completer.future;
}
