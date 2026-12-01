/// Retry schedule for queued operations.
///
/// 30 s, 60 s, 2 min, 4 min, … capped at one hour. The attempt count is stored
/// with the operation, so a restart continues the same schedule instead of
/// hammering the backend.
Duration retryDelayForAttempt(int attempts) {
  const base = Duration(seconds: 30);
  const max = Duration(hours: 1);
  final exponent = ((attempts < 1 ? 1 : attempts) - 1).clamp(0, 10).toInt();
  final seconds = base.inSeconds * (1 << exponent);
  return seconds >= max.inSeconds ? max : Duration(seconds: seconds);
}
