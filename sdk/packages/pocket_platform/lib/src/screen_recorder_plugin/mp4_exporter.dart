part of '../screen_recorder_plugin.dart';

const Duration _ffmpegProbeTimeout = Duration(seconds: 5);
const Duration _ffmpegTranscodeTimeout = Duration(seconds: 60);

Future<PocketScreenRecorderProcessResult> _defaultProcessRunner(
  String executable,
  List<String> arguments,
) async {
  final result = await Process.run(executable, arguments);
  return PocketScreenRecorderProcessResult(
    exitCode: result.exitCode,
    stdout: '${result.stdout}',
    stderr: '${result.stderr}',
  );
}

Future<({bool supported, String reason})> _probeFfmpegSupport({
  required bool isMobile,
  required PocketScreenRecorderProcessRunner processRunner,
}) async {
  if (isMobile) {
    return (
      supported: false,
      reason:
          'MP4 export requires desktop ffmpeg; use APNG export on mobile hosts.',
    );
  }
  try {
    final probe = await processRunner(
      'ffmpeg',
      const <String>['-version'],
    ).timeout(_ffmpegProbeTimeout);
    if (probe.exitCode == 0) {
      return (supported: true, reason: 'Desktop ffmpeg available for H.264 MP4.');
    }
    return (
      supported: false,
      reason: 'ffmpeg exited with code ${probe.exitCode}; use APNG export.',
    );
  } on Object catch (error) {
    return (
      supported: false,
      reason:
          'ffmpeg was not found on PATH ($error); install ffmpeg or export APNG instead.',
    );
  }
}

Future<int> _transcodeApngToMp4({
  required PocketScreenRecorderProcessRunner processRunner,
  required String inputApngPath,
  required String outputMp4Path,
}) async {
  final outFile = File(outputMp4Path);
  try {
    final PocketScreenRecorderProcessResult result;
    try {
      result = await processRunner('ffmpeg', <String>[
        '-y',
        '-i',
        inputApngPath,
        '-c:v',
        'libx264',
        '-pix_fmt',
        'yuv420p',
        '-movflags',
        '+faststart',
        '-vf',
        'pad=ceil(iw/2)*2:ceil(ih/2)*2',
        outputMp4Path,
      ]).timeout(_ffmpegTranscodeTimeout);
    } on TimeoutException {
      throw const PocketCapabilityException(
        'encode_failed',
        'ffmpeg MP4 transcoding timed out.',
      );
    } on Object catch (error) {
      throw PocketCapabilityException(
        'encode_failed',
        'ffmpeg MP4 transcoding failed: $error',
      );
    }
    if (result.exitCode != 0) {
      final detail = result.stderr.trim().isEmpty
          ? 'exitCode ${result.exitCode}'
          : result.stderr.trim();
      throw PocketCapabilityException(
        'encode_failed',
        'ffmpeg MP4 transcoding failed: $detail',
      );
    }
    if (!await outFile.exists()) {
      throw const PocketCapabilityException(
        'encode_failed',
        'ffmpeg completed without writing the MP4 output file.',
      );
    }
    final bytes = await outFile.length();
    if (bytes <= 0) {
      throw const PocketCapabilityException(
        'encode_failed',
        'ffmpeg produced an empty MP4 output file.',
      );
    }
    return bytes;
  } catch (_) {
    if (await outFile.exists()) {
      await outFile.delete();
    }
    rethrow;
  }
}
