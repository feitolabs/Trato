// PLAY-PERMISSOES: garante que o AndroidManifest não peça READ_MEDIA_IMAGES nem
// READ_EXTERNAL_STORAGE (Google Play restringe; o app usa Photo Picker / SAF via
// image_picker e file_selector) e que NFC não torne o hardware obrigatório.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('AndroidManifest remove READ_MEDIA_IMAGES e READ_EXTERNAL_STORAGE no merge', () {
    final xml = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();

    // Namespace tools precisa estar declarado para tools:node="remove".
    expect(xml, contains('xmlns:tools="http://schemas.android.com/tools"'));

    for (final perm in ['READ_MEDIA_IMAGES', 'READ_EXTERNAL_STORAGE']) {
      final linhas = RegExp(
        '<uses-permission[^>]*android\\.permission\\.$perm[^>]*/>',
      ).allMatches(xml).map((m) => m.group(0)!).toList();
      expect(linhas, isNotEmpty, reason: 'Deve existir remoção explícita de $perm.');
      for (final linha in linhas) {
        expect(
          linha,
          contains('tools:node="remove"'),
          reason: '$perm não pode ser pedida ativamente no manifesto.',
        );
      }
    }

    // Sem localização em segundo plano e sem exigir hardware NFC.
    expect(xml, isNot(contains('ACCESS_BACKGROUND_LOCATION')));
    expect(
      xml,
      contains('<uses-feature android:name="android.hardware.nfc" android:required="false"/>'),
    );
  });
}
