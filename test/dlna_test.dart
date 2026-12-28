import 'package:flutter_test/flutter_test.dart';
import 'package:yinghua/data/dlna/dlna_client.dart';

void main() {
  test('applyDlnaLanBase rewrites IPv6 stream host to LAN IPv4', () {
    final original = Uri.parse(
      'http://[2409:8a62:ae76:b120::1]:4533/rest/stream.view?id=1&format=raw',
    );
    final rewritten = applyDlnaLanBase(original, 'http://192.168.31.32:4533');
    expect(
      rewritten.toString(),
      'http://192.168.31.32:4533/rest/stream.view?id=1&format=raw',
    );
  });

  test('applyDlnaLanBase keeps original when base is empty or invalid', () {
    final original = Uri.parse('http://[2409:8a62::1]:4533/rest/stream.view');
    expect(applyDlnaLanBase(original, ''), original);
    expect(applyDlnaLanBase(original, 'not a url'), original);
    expect(applyDlnaLanBase(original, 'ftp://192.168.31.32'), original);
  });

  test('applyDlnaLanBase uses default port when base omits it', () {
    final original = Uri.parse('http://[2409:8a62::1]:4533/rest/stream.view');
    final rewritten = applyDlnaLanBase(original, 'http://192.168.31.32');
    expect(rewritten.toString(), 'http://192.168.31.32/rest/stream.view');
  });
}
