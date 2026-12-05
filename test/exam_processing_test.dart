import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

import 'package:exam_planner/services/exam_processing.dart';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';

Uint8List _workbook({required bool recognizedHeaders}) {
  final workbook = Excel.createExcel();
  final sheet = workbook['Exam timetable'];
  if (recognizedHeaders) {
    sheet.appendRow([
      TextCellValue('Unit Code'),
      TextCellValue('Date'),
      TextCellValue('Start Time'),
      TextCellValue('End Time'),
      TextCellValue('Venue'),
    ]);
    sheet.appendRow([
      TextCellValue('BIO101'),
      TextCellValue('2027-05-20'),
      TextCellValue('09:00'),
      TextCellValue('11:00'),
      TextCellValue('Hall A'),
    ]);
  } else {
    sheet.appendRow([TextCellValue('Schedule')]);
    sheet.appendRow([TextCellValue('BIO101 details are listed below.')]);
  }
  return Uint8List.fromList(workbook.encode()!);
}

Uint8List _wideSessionWorkbook() {
  final workbook = Excel.createExcel();
  final sheet = workbook['Exam timetable'];
  List<CellValue?> row() => List<CellValue?>.filled(17, null);

  final sessionHeadings = row()
    ..[2] = TextCellValue('MORNING (8.00 A.M - 11.00 A.M)')
    ..[7] = TextCellValue('AFTERNOON (12.00 P.M - 3.00 P.M)')
    ..[12] = TextCellValue('EVENING (4.00 P.M - 7.00 P.M)');
  sheet.appendRow(sessionHeadings);

  final header = row()
    ..[1] = TextCellValue('DAY/TIME')
    ..[2] = TextCellValue('CODE')
    ..[3] = TextCellValue('TITLE')
    ..[5] = TextCellValue('VENUE')
    ..[7] = TextCellValue('CODE')
    ..[8] = TextCellValue('TITLE')
    ..[10] = TextCellValue('VENUE')
    ..[12] = TextCellValue('CODE')
    ..[13] = TextCellValue('TITLE')
    ..[15] = TextCellValue('VENUE');
  sheet.appendRow(header);

  final monday = row()
    ..[1] = TextCellValue('MONDAY')
    ..[2] = TextCellValue('COMP 215')
    ..[5] = TextCellValue('L4, L5')
    ..[7] = TextCellValue('MATH 212')
    ..[10] = TextCellValue('NS1-NS8')
    ..[12] = TextCellValue('COMP 415')
    ..[15] = TextCellValue('L5');
  sheet.appendRow(monday);

  final date = row()..[1] = TextCellValue('4TH JAN, 2027');
  sheet.appendRow(date);

  final tuesday = row()..[1] = TextCellValue('TUESDAY');
  sheet.appendRow(tuesday);
  final interveningExam = row()..[2] = TextCellValue('OTHER 101');
  sheet.appendRow(interveningExam);
  final tuesdayDate = row()..[1] = TextCellValue('19TH JAN, 2027');
  sheet.appendRow(tuesdayDate);
  final comp411 = row()..[12] = TextCellValue('COMP 411');
  sheet.appendRow(comp411);
  return Uint8List.fromList(workbook.encode()!);
}

void main() {
  group('ExamProcessingService', () {
    test(
      'parses an XLSX locally and creates a floating-time calendar',
      () async {
        final service = ExamProcessingService();
        addTearDown(service.dispose);

        final result = await service.parseTimetable(
          fileName: 'timetable.xlsx',
          bytes: _workbook(recognizedHeaders: true),
          units: const ['BIO101'],
          useGeminiFallback: false,
          apiKey: '',
          model: geminiModels.first.id,
        );

        expect(result['used_gemini'], isFalse);
        expect(result['exams'], [
          {
            'unit': 'BIO101',
            'date': '2027-05-20',
            'start_time': '09:00',
            'end_time': '11:00',
            'venue': 'Hall A',
          },
        ]);

        final calendar = service.createExamCalendar(
          exams: List<Map<String, dynamic>>.from(result['exams'] as List),
          units: const ['BIO101'],
        );
        final ics = utf8.decode(calendar.bytes);
        expect(calendar.eventCount, 1);
        expect(ics, contains('DTSTART:20270520T090000'));
        expect(ics, contains('SUMMARY:Exam: BIO101'));
        expect(ics, contains('LOCATION:Hall A'));
        expect(ics, endsWith('END:VCALENDAR\r\n'));
      },
    );

    test(
      'parses date-grouped morning, afternoon, and evening columns',
      () async {
        final service = ExamProcessingService();
        addTearDown(service.dispose);

        final result = await service.parseTimetable(
          fileName: 'master timetable.xlsx',
          bytes: _wideSessionWorkbook(),
          units: const ['COMP215', 'MATH 212', 'COMP 415', 'COMP 411'],
          useGeminiFallback: false,
          apiKey: '',
          model: geminiModels.first.id,
        );
        final exams = List<Map<String, dynamic>>.from(result['exams'] as List);

        expect(exams, hasLength(4));
        expect(
          exams.take(3).map((exam) => exam['date']),
          everyElement('2027-01-04'),
        );
        expect(exams.last['unit'], 'COMP 411');
        expect(exams.last['date'], '2027-01-19');
        expect(exams.map((exam) => exam['start_time']), [
          '08:00',
          '12:00',
          '16:00',
          '16:00',
        ]);
        expect(exams.map((exam) => exam['end_time']), [
          '11:00',
          '15:00',
          '19:00',
          '19:00',
        ]);
      },
    );

    test('extracts selectable PDF text locally', () async {
      final document = PdfDocument();
      final page = document.pages.add();
      final font = PdfStandardFont(PdfFontFamily.helvetica, 12);
      page.graphics.drawString(
        'Unit Code     Date     Start Time     End Time',
        font,
        bounds: const Rect.fromLTWH(0, 0, 520, 20),
      );
      page.graphics.drawString(
        'BIO101     2027-05-20     09:00     11:00',
        font,
        bounds: const Rect.fromLTWH(0, 24, 520, 20),
      );
      final bytes = Uint8List.fromList(await document.save());
      document.dispose();

      final service = ExamProcessingService();
      addTearDown(service.dispose);
      final result = await service.parseTimetable(
        fileName: 'timetable.pdf',
        bytes: bytes,
        units: const ['BIO101'],
        useGeminiFallback: false,
        apiKey: '',
        model: geminiModels.first.id,
      );

      expect(result['used_gemini'], isFalse);
      expect((result['exams'] as List).single['date'], '2027-05-20');
    });

    test(
      'sends fallback requests directly to Gemini with the key in a header',
      () async {
        var requestSeen = false;
        final client = MockClient((request) async {
          requestSeen = true;
          expect(request.url.host, 'generativelanguage.googleapis.com');
          expect(request.url.queryParameters, isEmpty);
          expect(request.headers['x-goog-api-key'], 'test-key');
          expect(request.url.path, contains(geminiModels.last.id));
          return http.Response(
            jsonEncode({
              'candidates': [
                {
                  'content': {
                    'parts': [
                      {
                        'text': jsonEncode({
                          'exams': [
                            {
                              'unit': 'BIO101',
                              'date': '2027-05-20',
                              'start_time': '09:00',
                              'end_time': '11:00',
                              'venue': '',
                            },
                          ],
                        }),
                      },
                    ],
                  },
                },
              ],
            }),
            200,
          );
        });
        final service = ExamProcessingService(client: client);
        addTearDown(client.close);

        final result = await service.parseTimetable(
          fileName: 'timetable.xlsx',
          bytes: _workbook(recognizedHeaders: false),
          units: const ['BIO101'],
          useGeminiFallback: true,
          apiKey: 'test-key',
          model: geminiModels.last.id,
        );

        expect(requestSeen, isTrue);
        expect(result['used_gemini'], isTrue);
        expect((result['exams'] as List).single['unit'], 'BIO101');
      },
    );

    test('rejects ambiguous numeric dates rather than guessing', () async {
      final workbook = Excel.createExcel();
      final sheet = workbook['Exam timetable'];
      sheet.appendRow([
        TextCellValue('Unit'),
        TextCellValue('Date'),
        TextCellValue('Start Time'),
        TextCellValue('End Time'),
      ]);
      sheet.appendRow([
        TextCellValue('BIO101'),
        TextCellValue('04/05/2027'),
        TextCellValue('09:00'),
        TextCellValue('11:00'),
      ]);
      final service = ExamProcessingService();
      addTearDown(service.dispose);

      await expectLater(
        service.parseTimetable(
          fileName: 'timetable.xlsx',
          bytes: Uint8List.fromList(workbook.encode()!),
          units: const ['BIO101'],
          useGeminiFallback: false,
          apiKey: '',
          model: geminiModels.first.id,
        ),
        throwsA(
          isA<ExamProcessingException>().having(
            (error) => error.message,
            'message',
            contains('ambiguous exam date'),
          ),
        ),
      );
    });
  });
}
