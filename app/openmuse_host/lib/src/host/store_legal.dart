import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

void registerStoreLicenses() {
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks([
      'OpenMuse',
      'OpenMuse Notes / SiYuan',
    ], await rootBundle.loadString('assets/licenses/AGPL-3.0.txt'));
    for (final entry in {
      'Node.js': ['Node.txt'],
      'SiYuan third-party components': ['SiYuan-third-party.md'],
      'OpenMuse Slides third-party components': ['Slides-third-party.txt'],
      'OpenMuse Slides upstream': [
        'Slides-UPSTREAM-LICENSE.txt',
        'Slides-UPSTREAM-NOTICE.txt',
      ],
    }.entries) {
      final notices = <String>[];
      for (final name in entry.value) {
        notices.add(await rootBundle.loadString('assets/licenses/$name'));
      }
      yield LicenseEntryWithLineBreaks([entry.key], notices.join('\n\n'));
    }
  });
}
