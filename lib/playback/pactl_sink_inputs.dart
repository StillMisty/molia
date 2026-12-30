/// Linux `pactl list sink-inputs` 的纯解析器与量化工具（ADR-0051）。
///
/// 为什么单独成模块：真实环境可能没有 `pactl` / 没有声音服务器 / 运行在
/// Flatpak 沙箱内；解析本身不触碰进程与平台，CI 直接用样例文本覆盖多通道、
/// CRLF、损坏行与超大 id。PulseAudio 与 PipeWire-pulse 在这里共用同一口径。
library;

/// PulseAudio `pa_volume_t` 的 100% 基准：系统混音器原始整数 / 65536 = 线性音量。
const int pactlVolumeNorm = 65536;

/// 量化后允许的比较容差：原始值分辨率为 1/65536，再留出半格浮点余量。
///
/// 应用音量 0.4 写回原始整数 26214（26214/65536 ≈ 0.39999），读回必须视为
/// 同一个值，否则每次自写都会触发一次「外部变化」回声。
const double pactlVolumeTolerance = 2 / pactlVolumeNorm;

double pactlVolumeFromRaw(int raw) => (raw / pactlVolumeNorm).clamp(0.0, 1.0);

/// `pactl set-sink-input-mute INPUT 1|0|toggle` 的参数：只接受 `1` / `0`，
/// 不是 `yes` / `no`（`list` 输出里的 `Mute: yes/no` 与写入参数不同）。
String pactlMuteArgument(bool muted) => muted ? '1' : '0';

int pactlVolumeToRaw(double volume) {
  if (!volume.isFinite) return 0;
  return (volume.clamp(0.0, 1.0) * pactlVolumeNorm).round();
}

/// 一个 `sink-input`（应用音频流）的解析结果。
class PactlSinkInput {
  const PactlSinkInput({
    required this.id,
    required this.volume,
    required this.muted,
    this.processId,
  });

  final int id;

  /// 多声道取平均后除以 65536，收拢到 0..1。
  final double volume;
  final bool muted;
  final int? processId;

  @override
  String toString() =>
      'PactlSinkInput(#$id, pid=$processId, $volume, muted=$muted)';
}

final RegExp _blockHeader = RegExp(r'^\s*Sink Input #(\d+)\s*$');
final RegExp _channelVolume = RegExp(r':\s*(\d+)\s*/');
final RegExp _processId = RegExp(r'"?application\.process\.id"?\s*=\s*"?(\d+)');

/// 解析 `LC_ALL=C pactl list sink-inputs` 输出。
///
/// 只识别结构稳定的字段：`Sink Input #<id>`、`Mute:`、`Volume:` 的各声道
/// 分子与 `application.process.id`。未知行、空行、损坏字段一律跳过，不抛异常。
List<PactlSinkInput> parsePactlSinkInputs(String output) {
  final result = <PactlSinkInput>[];
  int? id;
  bool muted = false;
  double? volume;
  int? processId;

  void finish() {
    if (id == null) return;
    result.add(
      PactlSinkInput(
        id: id,
        volume: volume ?? 1.0,
        muted: muted,
        processId: processId,
      ),
    );
  }

  for (final line in output.split(RegExp(r'\r?\n'))) {
    final header = _blockHeader.firstMatch(line);
    if (header != null) {
      finish();
      id = int.tryParse(header.group(1)!);
      if (id == null) {
        // 超出 int 范围的 id 按损坏块忽略。
        muted = false;
        volume = null;
        processId = null;
        continue;
      }
      muted = false;
      volume = null;
      processId = null;
      continue;
    }
    if (id == null) continue;
    final field = line.trim();
    if (field.startsWith('Mute:')) {
      final value = field.substring('Mute:'.length).trim().toLowerCase();
      if (value == 'yes') muted = true;
      if (value == 'no') muted = false;
      continue;
    }
    if (field.startsWith('Volume:')) {
      final values = <int>[];
      for (final match in _channelVolume.allMatches(field)) {
        final raw = int.tryParse(match.group(1)!);
        if (raw != null) values.add(raw);
      }
      if (values.isNotEmpty) {
        final average = values.reduce((a, b) => a + b) / values.length;
        volume = (average / pactlVolumeNorm).clamp(0.0, 1.0);
      }
      continue;
    }
    final pidMatch = _processId.firstMatch(field);
    if (pidMatch != null) {
      processId = int.tryParse(pidMatch.group(1)!);
    }
  }
  finish();
  return result;
}
