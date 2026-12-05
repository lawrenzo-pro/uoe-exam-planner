import 'dart:convert';
import 'dart:math';

import 'package:excel/excel.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:syncfusion_flutter_pdf/pdf.dart';

class CalendarFile {
  const CalendarFile({
    required this.fileName,
    required this.bytes,
    required this.eventCount,
  });

  final String fileName;
  final Uint8List bytes;
  final int eventCount;
}

class GeminiModel {
  const GeminiModel(this.label, this.id);

  final String label;
  final String id;
}

const geminiModels = [
  GeminiModel('Gemini 3.5 Flash-Lite', 'gemini-3.5-flash-lite'),
  GeminiModel('Gemini 3.6 Flash', 'gemini-3.6-flash'),
  GeminiModel('Gemini 3.8 Flash', 'gemini-3.8-flash'),
  GeminiModel('Gemini 4 Carbon', 'gemini-4-carbon'),
  GeminiModel('Gemini 4 Neon', 'gemini-4-neon'),
  GeminiModel('Gemini 4 Hydrogen', 'gemini-4-hydrogen'),
];

class ExamProcessingException implements Exception {
  const ExamProcessingException(this.message);

  final String message;

  @override
  String toString() => message;
}

class ExamProcessingService {
  ExamProcessingService({http.Client? client})
    : _client = client ?? http.Client(),
      _ownsClient = client == null;

  final http.Client _client;
  final bool _ownsClient;

  void dispose() {
    if (_ownsClient) _client.close();
  }

  Future<Map<String, dynamic>> parseTimetable({
    required String fileName,
    required Uint8List bytes,
    required List<String> units,
    required bool useGeminiFallback,
    required String apiKey,
    required String model,
  }) async {
    if (units.isEmpty) {
      throw const ExamProcessingException(
        'Enter at least one enrolled unit code or name.',
      );
    }
    if (bytes.length > 20 * 1024 * 1024) {
      throw const ExamProcessingException(
        'Timetable files must be 20 MB or smaller.',
      );
    }

    final extension = fileName.split('.').last.toLowerCase();
    if (!{'pdf', 'xlsx', 'xlsm'}.contains(extension)) {
      throw const ExamProcessingException(
        'Choose a PDF, XLSX, or XLSM timetable.',
      );
    }

    final extracted = await compute(_extractDocumentInIsolate, {
      'bytes': bytes,
      'extension': extension,
    });
    if (extracted['error'] is String) {
      throw ExamProcessingException(extracted['error'] as String);
    }
    final content = extracted['content'] as String;
    final rows = (extracted['rows'] as List<dynamic>)
        .map((row) => (row as List<dynamic>).cast<String>())
        .toList();
    final warnings = <String>[];
    if (extension == 'pdf' && content.trim().isEmpty) {
      warnings.add(
        'No selectable text was found in the PDF. Gemini can try to read the '
        'PDF directly if enabled; otherwise use a text-based PDF.',
      );
    }
    if (content.length > 1000000) {
      throw const ExamProcessingException(
        'Extracted timetable text exceeds the supported character limit.',
      );
    }

    final exams = _parseRows(rows, units, warnings)
      ..addAll(_parseWideSessionRows(rows, units, warnings))
      ..addAll(_parseTextLines(content, units, warnings));
    final uniqueExams = _deduplicateExams(exams);
    if (uniqueExams.isNotEmpty) {
      final foundUnits = uniqueExams
          .map((exam) => exam['unit'] as String)
          .toSet();
      warnings.addAll(
        units
            .where((unit) => !foundUnits.contains(unit))
            .map((unit) => "No exam row was recognized locally for '$unit'."),
      );
      return {
        'exams': uniqueExams,
        'units': foundUnits.toList()..sort(),
        'warnings': warnings,
        'used_gemini': false,
      };
    }

    warnings.addAll(
      units.map((unit) => "No exam row was recognized locally for '$unit'."),
    );
    if (!useGeminiFallback) {
      throw ExamProcessingException(
        'Could not reliably parse exam rows locally. Enable Gemini in the '
        'review step to interpret the timetable, or use a timetable with '
        'unit/date/start/end columns.\n${warnings.join('\n')}',
      );
    }
    if (apiKey.trim().isEmpty) {
      throw const ExamProcessingException(
        'Add a Gemini API key in Settings before enabling the Gemini fallback.',
      );
    }
    if (model.trim().isEmpty) {
      throw const ExamProcessingException(
        'Choose a Gemini model in Settings before enabling the fallback.',
      );
    }

    final geminiExams = await _parseWithGemini(
      content: content,
      units: units,
      apiKey: apiKey.trim(),
      model: model,
      pdfBytes: extension == 'pdf' && content.trim().isEmpty ? bytes : null,
    );
    return {
      'exams': geminiExams,
      'units': geminiExams.map((exam) => exam['unit']).toSet().toList()..sort(),
      'warnings': [
        'Gemini interpreted the timetable. Review every exam before exporting.',
        ...warnings,
      ],
      'used_gemini': true,
    };
  }

  Future<List<Map<String, dynamic>>> _parseWithGemini({
    required String content,
    required List<String> units,
    required String apiKey,
    required String model,
    Uint8List? pdfBytes,
  }) async {
    final chunks = _splitContent(content);
    final exams = <Map<String, dynamic>>[];
    for (var index = 0; index < chunks.length; index++) {
      final prompt =
          'Extract exam timetable rows from the supplied material. '
          'Return JSON only with exactly this shape: '
          '{"exams":[{"unit":"...","date":"YYYY-MM-DD",'
          '"start_time":"HH:MM","end_time":"HH:MM","venue":""}]}. '
          'Only include a row when its unit, date, and both start and end times '
          'are explicit. Do not infer missing values or invent rows. Ambiguous '
          'numeric dates must be omitted. Include only exact matches from this '
          'enrolled unit list: ${jsonEncode(units)}. This is chunk '
          '${index + 1} of ${chunks.length}; omit rows split across chunks.\n\n'
          'TIMETABLE TEXT:\n${chunks[index]}';
      final parts = <Map<String, dynamic>>[
        {'text': prompt},
        if (pdfBytes != null)
          {
            'inlineData': {
              'mimeType': 'application/pdf',
              'data': base64Encode(pdfBytes),
            },
          },
      ];
      final uri = Uri.https(
        'generativelanguage.googleapis.com',
        '/v1beta/models/$model:generateContent',
      );
      final response = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'x-goog-api-key': apiKey,
            },
            body: jsonEncode({
              'contents': [
                {'parts': parts},
              ],
              'generationConfig': {'responseMimeType': 'application/json'},
            }),
          )
          .timeout(const Duration(seconds: 120));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ExamProcessingException(_geminiError(response));
      }

      final responseBody = jsonDecode(response.body);
      if (responseBody is! Map<String, dynamic>) {
        throw const ExamProcessingException(
          'Gemini returned an invalid response.',
        );
      }
      final candidates = responseBody['candidates'];
      final partsResult =
          candidates is List && candidates.isNotEmpty && candidates.first is Map
          ? (candidates.first as Map)['content']
          : null;
      final responseParts = partsResult is Map ? partsResult['parts'] : null;
      final resultText =
          responseParts is List &&
              responseParts.isNotEmpty &&
              responseParts.first is Map
          ? (responseParts.first as Map)['text']
          : null;
      if (resultText is! String || resultText.trim().isEmpty) {
        throw const ExamProcessingException(
          'Gemini returned no exam data. Check your key, model, and API access.',
        );
      }

      final parsed = jsonDecode(resultText);
      final candidateRows = parsed is Map ? parsed['exams'] : null;
      if (candidateRows is! List) {
        throw const ExamProcessingException(
          'Gemini returned an invalid exam list.',
        );
      }
      for (final candidate in candidateRows) {
        if (candidate is! Map) continue;
        final exam = _validateGeminiExam(candidate, units);
        if (exam != null) exams.add(exam);
      }
    }
    final validated = _deduplicateExams(exams);
    if (validated.isEmpty) {
      throw const ExamProcessingException(
        'Gemini could not identify complete, valid exam rows for the enrolled units.',
      );
    }
    return validated;
  }

  String _geminiError(http.Response response) {
    try {
      final body = jsonDecode(response.body);
      if (body is Map && body['error'] is Map) {
        final message = (body['error'] as Map)['message'];
        if (message is String && message.isNotEmpty) {
          return 'Gemini request failed: $message';
        }
      }
    } on FormatException {
      // Use the status code below when the response is not JSON.
    }
    return 'Gemini request failed with HTTP ${response.statusCode}. '
        'Check the API key, model, and internet connection.';
  }

  CalendarFile createExamCalendar({
    required List<Map<String, dynamic>> exams,
    required List<String> units,
  }) {
    final accepted = _validateExams(exams, units);
    final events = accepted
        .map(
          (exam) => _CalendarEvent(
            start: exam.start,
            end: exam.end,
            summary: 'Exam: ${exam.unit}',
            description: 'Exam for ${exam.unit}',
            location: exam.venue,
          ),
        )
        .toList();
    return _calendarFile(events, 'Selected exams', 'exam_timetable.ics');
  }

  CalendarFile createStudyPlan({
    required List<Map<String, dynamic>> exams,
    required List<String> units,
    required int dailyStudyMinutes,
    required int sessionMinutes,
    required int breakMinutes,
    required String dailyStartTime,
  }) {
    final accepted = _validateExams(exams, units);
    if (dailyStudyMinutes < 30 || dailyStudyMinutes > 480) {
      throw const ExamProcessingException(
        'Daily study minutes must be between 30 and 480.',
      );
    }
    if (sessionMinutes < 15 || sessionMinutes > 180) {
      throw const ExamProcessingException(
        'Session minutes must be between 15 and 180.',
      );
    }
    if (breakMinutes < 0 || breakMinutes > 60) {
      throw const ExamProcessingException(
        'Break minutes must be between 0 and 60.',
      );
    }
    final studyStart = _parseTime(dailyStartTime);
    var minutesUsed = 0;
    var slotsPerDay = 0;
    while (minutesUsed + sessionMinutes <= dailyStudyMinutes) {
      slotsPerDay++;
      minutesUsed += sessionMinutes + breakMinutes;
    }
    if (slotsPerDay == 0) {
      throw const ExamProcessingException(
        'The daily study time is too short for one study session.',
      );
    }

    var today = DateTime.now();
    final now = today.hour * 60 + today.minute;
    if (now >= studyStart) {
      today = DateTime(today.year, today.month, today.day + 1);
    } else {
      today = DateTime(today.year, today.month, today.day);
    }
    final examDates = <String, List<DateTime>>{};
    for (final exam in accepted) {
      if (!exam.date.isBefore(today)) {
        examDates.putIfAbsent(exam.unit, () => []).add(exam.date);
      }
    }
    if (examDates.isEmpty) {
      throw const ExamProcessingException(
        'There are no future exams for the selected units.',
      );
    }
    final lastExam = examDates.values
        .expand((dates) => dates)
        .reduce((a, b) => a.isAfter(b) ? a : b);
    if (lastExam.difference(today).inDays > 366) {
      throw const ExamProcessingException(
        'The exam period is more than one year away; split the study plan.',
      );
    }

    final events = <_CalendarEvent>[];
    for (
      var currentDay = today;
      currentDay.isBefore(lastExam);
      currentDay = DateTime(
        currentDay.year,
        currentDay.month,
        currentDay.day + 1,
      )
    ) {
      final upcoming = <(DateTime, String)>[];
      for (final entry in examDates.entries) {
        final futureDates =
            entry.value.where((date) => date.isAfter(currentDay)).toList()
              ..sort();
        if (futureDates.isNotEmpty) {
          upcoming.add((futureDates.first, entry.key));
        }
      }
      upcoming.sort((a, b) {
        final dateOrder = a.$1.compareTo(b.$1);
        return dateOrder != 0 ? dateOrder : a.$2.compareTo(b.$2);
      });
      if (upcoming.isEmpty) break;

      final windowStart = _dateAtMinutes(currentDay, studyStart);
      final windowEnd = windowStart.add(Duration(minutes: dailyStudyMinutes));
      var cursor = windowStart;
      for (var slot = 0; slot < slotsPerDay; slot++) {
        final (examDate, unit) = upcoming[slot % upcoming.length];
        var start = cursor;
        var end = start.add(Duration(minutes: sessionMinutes));
        var conflicts = accepted
            .where(
              (exam) =>
                  exam.date == currentDay &&
                  start.isBefore(exam.end) &&
                  end.isAfter(exam.start),
            )
            .toList();
        while (conflicts.isNotEmpty) {
          final latestEnd = conflicts
              .map((exam) => exam.end)
              .reduce((a, b) => a.isAfter(b) ? a : b);
          start = latestEnd.add(Duration(minutes: breakMinutes));
          end = start.add(Duration(minutes: sessionMinutes));
          conflicts = accepted
              .where(
                (exam) =>
                    exam.date == currentDay &&
                    start.isBefore(exam.end) &&
                    end.isAfter(exam.start),
              )
              .toList();
        }
        if (end.isAfter(windowEnd)) break;
        events.add(
          _CalendarEvent(
            start: start,
            end: end,
            summary: 'Study: $unit',
            description:
                'Prepare for the $unit exam on ${_formatDate(examDate)}.',
          ),
        );
        if (events.length > 1500) {
          throw const ExamProcessingException(
            'The study plan exceeds 1500 sessions.',
          );
        }
        cursor = end.add(Duration(minutes: breakMinutes));
      }
    }
    if (events.isEmpty) {
      throw const ExamProcessingException(
        'No study sessions fit before the selected exams.',
      );
    }
    return _calendarFile(events, 'Study plan', 'study_plan.ics');
  }

  CalendarFile _calendarFile(
    List<_CalendarEvent> events,
    String calendarName,
    String fileName,
  ) {
    if (events.isEmpty) {
      throw const ExamProcessingException(
        'There are no calendar events to write.',
      );
    }
    final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(
      RegExp(r'[-:]|\.\d{3}'),
      '',
    );
    final lines = <String>[
      'BEGIN:VCALENDAR',
      'VERSION:2.0',
      'PRODID:-//Safari Workshop//Exam Planner//EN',
      'CALSCALE:GREGORIAN',
      'METHOD:PUBLISH',
      'X-WR-CALNAME:${_escapeIcal(calendarName)}',
    ];
    for (var index = 0; index < events.length; index++) {
      final event = events[index];
      lines.addAll([
        'BEGIN:VEVENT',
        'UID:${DateTime.now().microsecondsSinceEpoch}-$index@exam-planner',
        'DTSTAMP:$stamp',
        'DTSTART:${_icalDateTime(event.start)}',
        'DTEND:${_icalDateTime(event.end)}',
        'SUMMARY:${_escapeIcal(event.summary)}',
        'DESCRIPTION:${_escapeIcal(event.description)}',
        if (event.location.isNotEmpty)
          'LOCATION:${_escapeIcal(event.location)}',
        'END:VEVENT',
      ]);
    }
    lines.add('END:VCALENDAR');
    final text = '${lines.map(_foldIcalLine).join('\r\n')}\r\n';
    return CalendarFile(
      fileName: fileName,
      bytes: Uint8List.fromList(utf8.encode(text)),
      eventCount: events.length,
    );
  }
}

Map<String, dynamic> _extractDocument(Uint8List bytes, String extension) {
  if (extension == 'pdf') {
    final document = PdfDocument(inputBytes: bytes);
    try {
      if (document.pages.count > 40) {
        throw const ExamProcessingException(
          'The PDF has more than 40 pages. Split it into smaller files and try again.',
        );
      }
      final content = PdfTextExtractor(document).extractText(layoutText: true);
      return {'content': content, 'rows': <List<String>>[]};
    } finally {
      document.dispose();
    }
  }

  try {
    final workbook = Excel.decodeBytes(bytes);
    final rows = <List<String>>[];
    for (final entry in workbook.tables.entries) {
      var rowCount = 0;
      rows.add(['[Sheet: ${entry.key}]']);
      for (final row in entry.value.rows) {
        if (++rowCount > 1000) {
          throw const ExamProcessingException(
            'The workbook has more than 1000 rows. Split it into smaller files and try again.',
          );
        }
        rows.add(
          row.map((cell) => _cellText(cell?.value)).toList(growable: false),
        );
      }
    }
    final content = rows.map((row) => row.join(' | ')).join('\n');
    return {'content': content, 'rows': rows};
  } on ExamProcessingException {
    rethrow;
  } on Exception catch (error) {
    throw ExamProcessingException('Could not read the Excel workbook: $error');
  }
}

Map<String, dynamic> _extractDocumentInIsolate(Map<String, dynamic> input) {
  try {
    return _extractDocument(
      input['bytes'] as Uint8List,
      input['extension'] as String,
    );
  } on ExamProcessingException catch (error) {
    return {'error': error.message};
  } on Exception catch (error) {
    return {'error': 'Could not read the timetable: $error'};
  }
}

String _cellText(CellValue? value) {
  return switch (value) {
    null => '',
    DateCellValue date =>
      '${date.year.toString().padLeft(4, '0')}-'
          '${date.month.toString().padLeft(2, '0')}-'
          '${date.day.toString().padLeft(2, '0')}',
    DateTimeCellValue dateTime => _formatDateTime(dateTime.asDateTimeLocal()),
    _ => value.toString().trim(),
  };
}

String _formatDateTime(DateTime value) =>
    '${_formatDate(value)} ${_formatClock(value.hour, value.minute)}';

List<Map<String, dynamic>> _parseRows(
  List<List<String>> rows,
  List<String> units,
  List<String> warnings,
) {
  final exams = <Map<String, dynamic>>[];
  for (var headerIndex = 0; headerIndex < min(rows.length, 20); headerIndex++) {
    final kinds = rows[headerIndex].map(_headerKind).toList();
    final unitColumns = [
      for (var i = 0; i < kinds.length; i++)
        if (kinds[i] == 'unit') i,
    ];
    final dateColumn = kinds.indexOf('date');
    final startColumn = kinds.indexOf('start');
    final endColumn = kinds.indexOf('end');
    final rangeColumn = kinds.indexOf('range');
    final venueColumn = kinds.indexOf('venue');
    if (unitColumns.isEmpty ||
        dateColumn < 0 ||
        ((startColumn < 0 || endColumn < 0) && rangeColumn < 0)) {
      continue;
    }

    for (var rowIndex = headerIndex + 1; rowIndex < rows.length; rowIndex++) {
      final row = rows[rowIndex];
      final unit = _matchUnit([
        for (final column in unitColumns)
          if (column < row.length) row[column],
      ], units);
      if (unit == null) continue;
      try {
        final date = _parseLocalDate(_at(row, dateColumn));
        final times = startColumn >= 0 && endColumn >= 0
            ? (
                _parseTime(_at(row, startColumn)),
                _parseTime(_at(row, endColumn)),
              )
            : _parseTimeRange(_at(row, rangeColumn));
        if (times.$2 <= times.$1) {
          throw const FormatException('end time must be after start time');
        }
        exams.add({
          'unit': unit,
          'date': _formatDate(date),
          'start_time': _formatClock(times.$1 ~/ 60, times.$1 % 60),
          'end_time': _formatClock(times.$2 ~/ 60, times.$2 % 60),
          'venue': venueColumn >= 0 && venueColumn < row.length
              ? row[venueColumn].trim()
              : '',
        });
      } on FormatException catch (error) {
        warnings.add('$unit, row ${rowIndex + 1}: ${error.message}.');
      }
    }
  }
  return exams;
}

List<Map<String, dynamic>> _parseWideSessionRows(
  List<List<String>> rows,
  List<String> units,
  List<String> warnings,
) {
  for (var headerIndex = 1; headerIndex < rows.length; headerIndex++) {
    final header = rows[headerIndex];
    if (!header.any((cell) => _normalize(cell) == 'daytime')) continue;
    final codeColumns = [
      for (var column = 0; column < header.length; column++)
        if (_normalize(header[column]) == 'code') column,
    ];
    if (codeColumns.length < 2) continue;

    final sessions = _parseSessionHeadings(rows[headerIndex - 1]);
    if (sessions.length != codeColumns.length) {
      warnings.add(
        'Could not identify all session times in the multi-session timetable.',
      );
      return [];
    }

    final exams = <Map<String, dynamic>>[];
    DateTime? currentDate;
    for (var rowIndex = headerIndex + 1; rowIndex < rows.length; rowIndex++) {
      final row = rows[rowIndex];
      if (_isWeekdayRow(row)) {
        currentDate = _dateNearDayRow(rows, rowIndex);
      }
      if (currentDate == null) continue;

      for (
        var sessionIndex = 0;
        sessionIndex < codeColumns.length;
        sessionIndex++
      ) {
        final codeColumn = codeColumns[sessionIndex];
        final unit = _matchUnit([_at(row, codeColumn)], units);
        if (unit == null) continue;
        final (start, end) = sessions[sessionIndex];
        if (end <= start) continue;
        exams.add({
          'unit': unit,
          'date': _formatDate(currentDate),
          'start_time': _formatClock(start ~/ 60, start % 60),
          'end_time': _formatClock(end ~/ 60, end % 60),
          'venue': _at(row, codeColumn + 3),
        });
      }
    }
    return exams;
  }
  return [];
}

List<(int, int)> _parseSessionHeadings(List<String> row) {
  final sessions = <(int, int)>[];
  final headingPattern = RegExp(r'\b(MORNING|AFTERNOON|EVENING)\b');
  final timePattern = RegExp(
    r'\d{1,2}\s*[.:]\s*\d{2}\s*[AP]\.?\s*M\.?',
    caseSensitive: false,
  );
  for (final cell in row) {
    if (!headingPattern.hasMatch(cell)) continue;
    final matches = timePattern.allMatches(cell).toList();
    if (matches.length < 2) continue;
    final normalizedTimes = matches
        .take(2)
        .map(
          (match) => match
              .group(0)!
              .replaceAllMapped(
                RegExp(r'(\d{1,2})\s*[.:]\s*(\d{2})'),
                (parts) => '${parts[1]}:${parts[2]}',
              ),
        );
    final values = normalizedTimes.map(_parseTime).toList();
    sessions.add((values[0], values[1]));
  }
  return sessions;
}

bool _isWeekdayRow(List<String> row) {
  const weekdays = {
    'monday',
    'tuesday',
    'wednesday',
    'thursday',
    'friday',
    'saturday',
    'sunday',
  };
  return row.any((cell) => weekdays.contains(cell.trim().toLowerCase()));
}

DateTime? _dateNearDayRow(List<List<String>> rows, int rowIndex) {
  for (var index = rowIndex; index < rows.length; index++) {
    if (index > rowIndex && _isWeekdayRow(rows[index])) break;
    for (final cell in rows[index]) {
      final match = RegExp(
        r'\b(?:\d{4}-\d{1,2}-\d{1,2}|\d{1,2}(?:st|nd|rd|th)?\s+'
        r'[A-Za-z]{3,9},?\s+\d{4}|\d{1,2}[/-]\d{1,2}[/-]\d{4})\b',
        caseSensitive: false,
      ).firstMatch(cell);
      if (match == null) continue;
      try {
        return _parseLocalDate(match.group(0)!);
      } on FormatException {
        continue;
      }
    }
  }
  return null;
}

List<Map<String, dynamic>> _parseTextLines(
  String content,
  List<String> units,
  List<String> warnings,
) {
  final exams = <Map<String, dynamic>>[];
  final datePattern = RegExp(
    r'\b(?:\d{4}-\d{1,2}-\d{1,2}|'
    r'\d{1,2}[/-]\d{1,2}[/-]\d{4}|'
    r'\d{1,2}(?:st|nd|rd|th)?\s+[A-Za-z]{3,9},?\s+\d{4})\b',
  );
  final timePattern = RegExp(
    r'(?<!\d)(?:\d{1,2}:\d{2}(?:\s*[AP]\.?M\.?)?|'
    r'\d{1,2}\s*[AP]\.?M\.?)(?![A-Za-z])',
    caseSensitive: false,
  );
  for (final line in content.split('\n')) {
    final unit = _matchUnit([line], units);
    if (unit == null) continue;
    final dateMatch = datePattern.firstMatch(line);
    if (dateMatch == null) continue;
    final withoutDate = line.replaceRange(dateMatch.start, dateMatch.end, '');
    final times = timePattern.allMatches(withoutDate).toList();
    if (times.length < 2) continue;
    try {
      final date = _parseLocalDate(dateMatch.group(0)!);
      final start = _parseTime(times[0].group(0)!);
      final end = _parseTime(times[1].group(0)!);
      if (end <= start) continue;
      exams.add({
        'unit': unit,
        'date': _formatDate(date),
        'start_time': _formatClock(start ~/ 60, start % 60),
        'end_time': _formatClock(end ~/ 60, end % 60),
        'venue': '',
      });
    } on FormatException catch (error) {
      warnings.add('$unit: ${error.message}.');
    }
  }
  return exams;
}

String? _headerKind(String value) {
  final header = _normalize(value);
  if (header.isEmpty) return null;
  if (header.contains('date') || header == 'day') return 'date';
  if (header.contains('start') && header.contains('time')) return 'start';
  if (header.contains('end') && header.contains('time')) return 'end';
  if ({'time', 'examtime', 'session', 'timerange', 'period'}.contains(header)) {
    return 'range';
  }
  if ([
    'unit',
    'course',
    'subject',
    'module',
    'paper',
    'code',
  ].any(header.contains)) {
    return 'unit';
  }
  if (['venue', 'location', 'room', 'hall'].any(header.contains)) {
    return 'venue';
  }
  return null;
}

String? _matchUnit(List<String> cells, List<String> units) {
  for (final unit in units) {
    final normalizedUnit = _normalize(unit);
    if (cells.any((cell) => _normalize(cell) == normalizedUnit)) return unit;
    final token = RegExp(
      r'(?<![A-Za-z0-9])' +
          unit
              .trim()
              .split(RegExp(r'[\W_]+'))
              .map(RegExp.escape)
              .join(r'[\W_]*') +
          r'(?![A-Za-z0-9])',
      caseSensitive: false,
    );
    if (cells.any((cell) => token.hasMatch(cell))) return unit;
  }
  return null;
}

String _normalize(String value) =>
    value.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

String _at(List<String> row, int index) =>
    index < row.length ? row[index].trim() : '';

DateTime _parseLocalDate(String value) {
  final text = value.trim();
  final iso = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})(?:[ T].*)?$')
      .firstMatch(text);
  if (iso != null) {
    return _validDate(
      int.parse(iso.group(1)!),
      int.parse(iso.group(2)!),
      int.parse(iso.group(3)!),
    );
  }
  final numeric = RegExp(r'^(\d{1,2})[/-](\d{1,2})[/-](\d{4})$')
      .firstMatch(text);
  if (numeric != null) {
    final first = int.parse(numeric.group(1)!);
    final second = int.parse(numeric.group(2)!);
    if (first <= 12 && second <= 12 && first != second) {
      throw const FormatException(
        'ambiguous exam date; use YYYY-MM-DD or a month-name date',
      );
    }
    return first > 12
        ? _validDate(int.parse(numeric.group(3)!), second, first)
        : _validDate(int.parse(numeric.group(3)!), first, second);
  }
  final monthName = RegExp(
    r'^(\d{1,2})(?:st|nd|rd|th)?\s+([A-Za-z]{3,9}),?\s+(\d{4})$',
    caseSensitive: false,
  ).firstMatch(text);
  if (monthName != null) {
    final months = {
      'jan': 1,
      'january': 1,
      'feb': 2,
      'february': 2,
      'mar': 3,
      'march': 3,
      'apr': 4,
      'april': 4,
      'may': 5,
      'jun': 6,
      'june': 6,
      'jul': 7,
      'july': 7,
      'aug': 8,
      'august': 8,
      'sep': 9,
      'september': 9,
      'oct': 10,
      'october': 10,
      'nov': 11,
      'november': 11,
      'dec': 12,
      'december': 12,
    };
    final month = months[monthName.group(2)!.toLowerCase()];
    if (month != null) {
      return _validDate(
        int.parse(monthName.group(3)!),
        month,
        int.parse(monthName.group(1)!),
      );
    }
  }
  throw FormatException('unrecognized exam date: $value');
}

DateTime _validDate(int year, int month, int day) {
  final date = DateTime(year, month, day);
  if (date.year != year || date.month != month || date.day != day) {
    throw const FormatException('invalid exam date');
  }
  return date;
}

int _parseTime(String value) {
  final text = value.trim().toUpperCase().replaceAll('.', '');
  final match = RegExp(r'^(\d{1,2})(?::(\d{2}))?\s*(AM|PM)?$').firstMatch(text);
  if (match == null) throw FormatException('invalid time: $value');
  var hour = int.parse(match.group(1)!);
  final minute = int.parse(match.group(2) ?? '0');
  final meridiem = match.group(3);
  if (minute > 59 ||
      (meridiem == null && hour > 23) ||
      hour > 12 && meridiem != null) {
    throw FormatException('invalid time: $value');
  }
  if (meridiem != null) {
    if (hour < 1 || hour > 12) throw FormatException('invalid time: $value');
    hour = (hour % 12) + (meridiem == 'PM' ? 12 : 0);
  }
  return hour * 60 + minute;
}

(int, int) _parseTimeRange(String value) {
  final parts = value.trim().split(
    RegExp(r'\s*(?:-|–|—|\bto\b)\s*', caseSensitive: false),
  );
  if (parts.length != 2) {
    throw FormatException('expected a start-end time range: $value');
  }
  return (_parseTime(parts[0]), _parseTime(parts[1]));
}

Map<String, dynamic>? _validateGeminiExam(Map row, List<String> units) {
  final unit = row['unit'];
  final canonical = unit is String ? _matchUnit([unit], units) : null;
  if (canonical == null) return null;
  try {
    final date = _parseLocalDate('${row['date'] ?? ''}');
    final start = _parseTime('${row['start_time'] ?? ''}');
    final end = _parseTime('${row['end_time'] ?? ''}');
    if (end <= start) return null;
    return {
      'unit': canonical,
      'date': _formatDate(date),
      'start_time': _formatClock(start ~/ 60, start % 60),
      'end_time': _formatClock(end ~/ 60, end % 60),
      'venue': row['venue']?.toString().trim() ?? '',
    };
  } on FormatException {
    return null;
  }
}

List<Map<String, dynamic>> _deduplicateExams(List<Map<String, dynamic>> exams) {
  final unique = <String, Map<String, dynamic>>{};
  for (final exam in exams) {
    final key = [
      exam['unit'],
      exam['date'],
      exam['start_time'],
      exam['end_time'],
    ].join('|');
    final existing = unique[key];
    if (existing == null) {
      unique[key] = exam;
    } else if ((existing['venue'] as String).isEmpty &&
        (exam['venue'] as String).isNotEmpty) {
      existing['venue'] = exam['venue'];
    }
  }
  return unique.values.toList();
}

List<_ValidatedExam> _validateExams(
  List<Map<String, dynamic>> exams,
  List<String> units,
) {
  if (exams.isEmpty) {
    throw const ExamProcessingException('No exam rows were provided.');
  }
  if (units.isEmpty) {
    throw const ExamProcessingException(
      'Provide the student’s enrolled units as a non-empty list.',
    );
  }
  final accepted = <_ValidatedExam>[];
  for (var index = 0; index < exams.length; index++) {
    final exam = exams[index];
    final unit = exam['unit'];
    if (unit is! String) {
      throw ExamProcessingException(
        'Exam row ${index + 1} is missing its unit.',
      );
    }
    final canonical = _matchUnit([unit], units);
    if (canonical == null) continue;
    try {
      final date = _parseLocalDate('${exam['date'] ?? ''}');
      final startMinutes = _parseTime('${exam['start_time'] ?? ''}');
      final endMinutes = _parseTime('${exam['end_time'] ?? ''}');
      if (endMinutes <= startMinutes) {
        throw const FormatException('end time must be after start time');
      }
      accepted.add(
        _ValidatedExam(
          unit: canonical,
          date: date,
          start: _dateAtMinutes(date, startMinutes),
          end: _dateAtMinutes(date, endMinutes),
          venue: exam['venue']?.toString().trim() ?? '',
        ),
      );
    } on FormatException catch (error) {
      throw ExamProcessingException(
        'Exam row ${index + 1} ($unit): ${error.message}.',
      );
    }
  }
  if (accepted.isEmpty) {
    throw const ExamProcessingException(
      'No timetable entries matched the enrolled units.',
    );
  }
  return accepted;
}

DateTime _dateAtMinutes(DateTime date, int minutes) =>
    DateTime(date.year, date.month, date.day, minutes ~/ 60, minutes % 60);

String _formatDate(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-'
    '${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')}';

String _formatClock(int hour, int minute) =>
    '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

String _escapeIcal(String value) => value
    .replaceAll('\\', '\\\\')
    .replaceAll('\r\n', '\n')
    .replaceAll('\r', '\n')
    .replaceAll('\n', r'\n')
    .replaceAll(';', r'\;')
    .replaceAll(',', r'\,');

String _foldIcalLine(String value) {
  final output = StringBuffer();
  var byteCount = 0;
  for (final rune in value.runes) {
    final character = String.fromCharCode(rune);
    final width = utf8.encode(character).length;
    if (byteCount + width > 75) {
      output.write('\r\n ');
      byteCount = 1;
    }
    output.write(character);
    byteCount += width;
  }
  return output.toString();
}

String _icalDateTime(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}'
    '${value.month.toString().padLeft(2, '0')}'
    '${value.day.toString().padLeft(2, '0')}T'
    '${value.hour.toString().padLeft(2, '0')}'
    '${value.minute.toString().padLeft(2, '0')}00';

List<String> _splitContent(String content) {
  if (content.trim().isEmpty) return [''];
  const chunkSize = 35000;
  final chunks = <String>[];
  var start = 0;
  while (start < content.length) {
    var end = min(start + chunkSize, content.length);
    if (end < content.length) {
      final boundary = max(
        content.lastIndexOf('\n', end),
        content.lastIndexOf(' ', end),
      );
      if (boundary > start) end = boundary;
    }
    final chunk = content.substring(start, end).trim();
    if (chunk.isNotEmpty) chunks.add(chunk);
    start = end;
    while (start < content.length && content[start].trim().isEmpty) {
      start++;
    }
  }
  return chunks.isEmpty ? [''] : chunks;
}

class _ValidatedExam {
  const _ValidatedExam({
    required this.unit,
    required this.date,
    required this.start,
    required this.end,
    required this.venue,
  });

  final String unit;
  final DateTime date;
  final DateTime start;
  final DateTime end;
  final String venue;
}

class _CalendarEvent {
  const _CalendarEvent({
    required this.start,
    required this.end,
    required this.summary,
    required this.description,
    this.location = '',
  });

  final DateTime start;
  final DateTime end;
  final String summary;
  final String description;
  final String location;
}
