import 'package:flutter/material.dart';

DateTime get localToday => DateUtils.dateOnly(DateTime.now());

String formatTime(DateTime time) =>
    '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';

String formatDate(DateTime time) => '${time.month}月${time.day}日';

String formatHour(int hour) => '${hour.toString().padLeft(2, '0')}:00';

String formatHourRange(int hour) =>
    '${formatHour(hour)}–${formatHour(hour + hourBandSize)}';

const hourBandSize = 2;

int hourBandStart(int hour) => hour - hour % hourBandSize;
