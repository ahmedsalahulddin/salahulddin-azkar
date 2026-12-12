import 'package:flutter_test/flutter_test.dart';
import 'package:salahulddin_azkar/services/continuous_listening.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('continuous listening starts at the surah last read', () async {
    SharedPreferences.setMockInitialValues({
      '@noor_listen_surah': 2,
      '@noor_listen_ayah': 50,
    });
    await ContinuousListening.noteReading(2);
    var p = await SharedPreferences.getInstance();
    expect(p.getInt('@noor_listen_ayah'), 50, reason: 'same surah keeps place');
    await ContinuousListening.noteReading(18);
    p = await SharedPreferences.getInstance();
    expect(p.getInt('@noor_listen_surah'), 18);
    expect(p.getInt('@noor_listen_ayah'), 1);
  });
}
