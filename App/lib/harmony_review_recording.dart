import 'main.dart' show runChirpCanvas;

// Build only the recording HAP with --target lib/harmony_review_recording.dart.
Future<void> main() => runChirpCanvas(recordHarmonyPairing: true);
