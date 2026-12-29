import 'dart:typed_data';
import 'package:image_picker/image_picker.dart';

Future<({Uint8List bytes, String filename})?> pickCoverFilePlatform() async {
  final picker = ImagePicker();
  final picked = await picker.pickImage(source: ImageSource.gallery, imageQuality: 90);
  if (picked == null) return null;
  final bytes = await picked.readAsBytes();
  return (bytes: bytes, filename: picked.name);
}
