// ==============================================================================
// Lisko Mobile Safety Application - COR Schedule Parser
// File: lib/services/cor_parser_service.dart
//
// Role & Architectural Context:
// Provides offline extraction and normalization of class schedules from
// PUP Certificate of Registration (COR) PDFs.
//
// ISO/IEC 25010 Software Quality Standards Alignment:
// - Reliability (Data Sovereignty): Performs all parsing locally. Raw PDFs are
//   never uploaded to external servers, adhering to strict privacy requirements.
// - Functional Suitability (Accuracy): Uses regex-based heuristic matching to
//   identify 24-hour/12-hour time ranges and day patterns.
// ==============================================================================

import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart' as mlkit;
import 'package:path_provider/path_provider.dart';
import 'package:pdfx/pdfx.dart' as pdfx;
import 'package:syncfusion_flutter_pdf/pdf.dart';

/// Represents a parsed daily schedule window.
class DailySchedule {
  DailySchedule({
    required this.day,
    this.startTime,
    this.endTime,
    this.isOffDay = false,
  });

  final String day; // Mon, Tue, Wed, Thu, Fri, Sat
  String? startTime; // HH:mm
  String? endTime; // HH:mm
  bool isOffDay;

  Map<String, dynamic> toJson() => {
    'day': day,
    'startTime': startTime,
    'endTime': endTime,
    'isOffDay': isOffDay,
  };

  factory DailySchedule.fromJson(Map<String, dynamic> json) {
    return DailySchedule(
      day: json['day'] as String,
      startTime: json['startTime'] as String?,
      endTime: json['endTime'] as String?,
      isOffDay: json['isOffDay'] as bool? ?? false,
    );
  }

  DailySchedule copyWith({
    String? startTime,
    String? endTime,
    bool? isOffDay,
  }) {
    return DailySchedule(
      day: day,
      startTime: startTime ?? this.startTime,
      endTime: endTime ?? this.endTime,
      isOffDay: isOffDay ?? this.isOffDay,
    );
  }

  /// Returns true if the given [time] (or now) is within the safety window.
  /// Safety window includes a [bufferMinutes] before start and after end.
  bool isWithinWindow({DateTime? time, int bufferMinutes = 60}) {
    if (isOffDay || startTime == null || endTime == null) return false;

    final now = time ?? DateTime.now();
    final startParts = startTime!.split(':');
    final endParts = endTime!.split(':');

    final windowStart = DateTime(
      now.year,
      now.month,
      now.day,
      int.parse(startParts[0]),
      int.parse(startParts[1]),
    ).subtract(Duration(minutes: bufferMinutes));

    final windowEnd = DateTime(
      now.year,
      now.month,
      now.day,
      int.parse(endParts[0]),
      int.parse(endParts[1]),
    ).add(Duration(minutes: bufferMinutes));

    return now.isAfter(windowStart) && now.isBefore(windowEnd);
  }

  /// Determines the suggested commute based on the current time.
  Map<String, dynamic>? getSuggestedCommute({DateTime? time}) {
    if (isOffDay || startTime == null || endTime == null) return null;

    final now = time ?? DateTime.now();
    final startParts = startTime!.split(':');
    final endParts = endTime!.split(':');

    final classStart = DateTime(
      now.year,
      now.month,
      now.day,
      int.parse(startParts[0]),
      int.parse(startParts[1]),
    );
    final classEnd = DateTime(
      now.year,
      now.month,
      now.day,
      int.parse(endParts[0]),
      int.parse(endParts[1]),
    );

    // Suggest Home -> Campus if it's before the first class (up to 2 hours before)
    if (now.isBefore(classStart) &&
        now.isAfter(classStart.subtract(const Duration(hours: 2)))) {
      return {
        'destination': 'Campus',
        'durationMinutes': 45,
        'type': 'Morning Commute',
        'reason': 'Your first class starts at ${_formatTo12h(startTime!)}',
      };
    }

    // Suggest Campus -> Home if it's after the last class (up to 2 hours after)
    if (now.isAfter(classEnd) &&
        now.isBefore(classEnd.add(const Duration(hours: 2)))) {
      return {
        'destination': 'Home',
        'durationMinutes': 60,
        'type': 'Evening Commute',
        'reason': 'Your last class ended at ${_formatTo12h(endTime!)}',
      };
    }

    return null;
  }

  String _formatTo12h(String time24) {
    try {
      final parts = time24.split(':');
      int h = int.parse(parts[0]);
      final m = parts[1];
      final suffix = h >= 12 ? 'PM' : 'AM';
      if (h > 12) h -= 12;
      if (h == 0) h = 12;
      return '$h:$m $suffix';
    } catch (_) {
      return time24;
    }
  }
}

class CorParserService {
  static const List<String> weekDays = [
    'Mon',
    'Tue',
    'Wed',
    'Thu',
    'Fri',
    'Sat',
  ];

  static String getTodayDay() {
    final now = DateTime.now();
    switch (now.weekday) {
      case DateTime.monday:
        return 'Mon';
      case DateTime.tuesday:
        return 'Tue';
      case DateTime.wednesday:
        return 'Wed';
      case DateTime.thursday:
        return 'Thu';
      case DateTime.friday:
        return 'Fri';
      case DateTime.saturday:
        return 'Sat';
      default:
        return 'Sun';
    }
  }

  /// Default blank schedule: all days Mon–Sat OFF with unconfigured times.
  static List<DailySchedule> getDefaultSchedule() {
    return weekDays
        .map(
          (day) => DailySchedule(
            day: day,
            startTime: null,
            endTime: null,
            isOffDay: true,
          ),
        )
        .toList();
  }

  /// Parses a PUP COR PDF file and returns a list of daily schedules.
  Future<List<DailySchedule>> parseCorPdf(File file) async {
    try {
      final List<int> bytes = await file.readAsBytes();
      return await parseCorPdfFromBytes(Uint8List.fromList(bytes));
    } catch (e) {
      debugPrint('COR Parser Error: $e');
      return getDefaultSchedule();
    }
  }

  /// Parses a standalone COR image (JPG, JPEG, PNG) using MLKit OCR text recognition.
  Future<List<DailySchedule>> parseImageFromBytes(Uint8List bytes) async {
    if (bytes.isEmpty) {
      throw Exception('The selected image file is empty.');
    }
    final recognizer = mlkit.TextRecognizer(script: mlkit.TextRecognitionScript.latin);
    final tempDir = await getTemporaryDirectory();
    final imagePath = '${tempDir.path}/image_cor_${DateTime.now().millisecondsSinceEpoch}.jpg';
    final file = File(imagePath);
    await file.writeAsBytes(bytes);

    try {
      final inputImage = mlkit.InputImage.fromFilePath(imagePath);
      final mlkit.RecognizedText recognizedText = await recognizer.processImage(inputImage);

      final List<mlkit.TextLine> lines = [];
      for (final block in recognizedText.blocks) {
        lines.addAll(block.lines);
      }

      // Sort lines by Y-coordinate (top) to preserve row structure
      lines.sort((a, b) {
        final yDiff = (a.boundingBox.top - b.boundingBox.top).abs();
        if (yDiff < 10) {
          return a.boundingBox.left.compareTo(b.boundingBox.left);
        }
        return a.boundingBox.top.compareTo(b.boundingBox.top);
      });

      final buffer = StringBuffer();
      for (final line in lines) {
        buffer.writeln(line.text);
      }

      await recognizer.close();
      if (await file.exists()) await file.delete();

      final rawText = buffer.toString();
      debugPrint('COR Image OCR: Extracted text length: ${rawText.length}');
      return _processExtractedText(rawText);
    } catch (e) {
      debugPrint('COR Image OCR Error: $e');
      if (await file.exists()) await file.delete();
      await recognizer.close();
      rethrow;
    }
  }

  /// Parses a PUP COR PDF from bytes and returns a list of daily schedules.
  Future<List<DailySchedule>> parseCorPdfFromBytes(Uint8List bytes) async {
    if (bytes.isEmpty) {
      debugPrint('COR Parser Error: Received empty byte array');
      throw Exception('The selected file is empty.');
    }

    try {
      final PdfDocument document = PdfDocument(inputBytes: bytes);
      final PdfTextExtractor extractor = PdfTextExtractor(document);

      // Prefer extractTextLines() as it better preserves table/row structure 
      // compared to raw extractText() which follows the PDF content stream order.
      final List<TextLine> textLines = extractor.extractTextLines();
      String extracted = textLines.map((l) => l.text).join('\n');

      if (extracted.trim().isEmpty) {
        debugPrint('COR Parser: extractTextLines() was empty, falling back to extractText()');
        extracted = extractor.extractText();
      }

      // Normalize \r\n, \r, and \f to \n
      final String rawText = extracted
          .replaceAll('\r\n', '\n')
          .replaceAll('\r', '\n')
          .replaceAll('\f', '\n');
      document.dispose();

      debugPrint('COR Parser: Extracted text length: ${rawText.length}');
      final String debugPrefix = rawText.length > 600 ? rawText.substring(0, 600) : rawText;
      debugPrint('COR Parser: Raw text (first 600 chars):\n$debugPrefix');

      final bool hasTimes = RegExp(r'\d{1,2}:\d{2}').hasMatch(rawText);
      final bool hasDays = RegExp(r'\b(MON|TUE|WED|THU|FRI|SAT|SUN|TH|M|T|W|F|S)\b', caseSensitive: false).hasMatch(rawText);
      debugPrint('COR Parser: rawText contains potential times: $hasTimes, potential days: $hasDays');

      final timeRegex = RegExp(
        r'(\d{1,2}:\d{2}(?::\d{2})?)\s*(AM|PM)?\s*(?:[-–—~]|to)\s*(\d{1,2}:\d{2}(?::\d{2})?)\s*(AM|PM)?',
        caseSensitive: false,
      );
      final dayTokenRegex = RegExp(
        r'(?:^|\W)(MON|TUE|WED|THU|FRI|SAT|SUN|TH|M|T|W|F|S)(?=\W|$)',
        caseSensitive: false,
      );

      final lines = rawText.split('\n');
      final previewLines = <String>[];

      // Primary filter for diagnostic preview: find schedule-related lines
      for (final line in lines) {
        final trimmed = line.trim();
        if (trimmed.isEmpty) continue;
        
        final isPii = _isLikelyPii(trimmed);
        if (isPii) {
          debugPrint('COR Parser Preview: Skipping line due to PII: ${trimmed.substring(0, trimmed.length > 15 ? 15 : trimmed.length)}...');
          continue;
        }

        final upper = trimmed.toUpperCase();
        final hasTime = timeRegex.hasMatch(trimmed);
        final hasDay = dayTokenRegex.hasMatch(upper) ||
            RegExp(r'\b(MWF|TTH|MTWF|MTWThF|SAT)\b').hasMatch(upper);
        final looksLikeClass = upper.contains('LEC') ||
            upper.contains('LAB') ||
            RegExp(r'\b[A-Z]{3,4}\s*\d{2,3}\b').hasMatch(upper);

        if (hasTime || hasDay || looksLikeClass) {
          previewLines.add(trimmed);
          if (previewLines.length >= 15) break;
        } else {
          // Log skip details to see what heuristics are failing
          if (trimmed.length > 3) {
            debugPrint('COR Parser Preview: Skipping line (hasTime: $hasTime, hasDay: $hasDay, looksClass: $looksLikeClass): $trimmed');
          }
        }
      }

      // Fallback 1: If no specific schedule lines found, take any non-PII lines
      if (previewLines.isEmpty) {
        for (final line in lines) {
          final trimmed = line.trim();
          if (trimmed.isEmpty || _isLikelyPii(trimmed)) continue;
          previewLines.add(trimmed);
          if (previewLines.length >= 10) break;
        }
      }

      // Fallback 2: Ensure preview is never blank if rawText is non-empty
      if (previewLines.isEmpty && rawText.trim().isNotEmpty) {
        for (final line in lines) {
          final trimmed = line.trim();
          if (trimmed.isNotEmpty) {
            previewLines.add(trimmed.length > 60 ? '${trimmed.substring(0, 57)}...' : trimmed);
            if (previewLines.length >= 5) break;
          }
        }
      }

      final logPreview = previewLines.join(' | ');
      final truncatedPreview =
          logPreview.length > 1000 ? logPreview.substring(0, 1000) : logPreview;
      debugPrint('COR Parser: Schedule Context Preview:\n$truncatedPreview');

      final schedule = _processExtractedText(rawText);
      var activeDays = schedule.where((d) => !d.isOffDay).length;

      if (activeDays == 0 && rawText.length < 5000) {
        debugPrint('COR Parser: No active days via text extraction. Attempting OCR fallback...');
        final ocrText = await _performOcrFallback(bytes);
        if (ocrText.isNotEmpty) {
          final ocrSchedule = _processExtractedText(ocrText);
          final ocrActive = ocrSchedule.where((d) => !d.isOffDay).length;
          if (ocrActive > 0) {
            debugPrint('COR Parser: OCR Fallback successful. Found $ocrActive days.');
            return ocrSchedule;
          }
        }
      }

      debugPrint('COR Parser: Parsed $activeDays active days');

      if (activeDays == 0) {
        debugPrint('COR Parser Warning: No active days found. Heuristics might need adjustment.');
      }

      return schedule;
    } catch (e) {
      debugPrint('COR Parser Error: $e');
      rethrow;
    }
  }

  bool _isLikelyPii(String line) {
    final upper = line.toUpperCase();
    // IDs (Student No)
    final isId = RegExp(r'\b\d{4}-\d{5}-[A-Z]{2}-\d+\b').hasMatch(upper) ||
        RegExp(r'\b\d{2,4}-\d{5}\b').hasMatch(upper);
    // Phone numbers
    final isPhone = RegExp(r'(?:\+63|0)9\d{9}').hasMatch(line);
    // Email
    final isEmail = line.contains('@');
    // Common PII labels or specific address tokens
    final isPersonalLabel = upper.contains('ADDRESS:') ||
        upper.contains('CONTACT NO') ||
        upper.contains('STUDENT NO') ||
        upper.contains('BIRTH DATE') ||
        upper.contains('CITIZENSHIP') ||
        upper.contains('GENDER') ||
        upper.contains('NAME:') ||
        upper.contains('RELIGION') ||
        upper.contains('BIRTHPLACE') ||
        upper.contains('CIVIL STATUS');
    // Heuristic for address lines
    final isAddressPart = upper.contains('BRGY') ||
        upper.contains('STREET') ||
        upper.contains('VILLAGE') ||
        upper.contains('CITY') ||
        upper.contains('PROVINCE') ||
        upper.contains('BULACAN') ||
        upper.contains('MANILA') ||
        upper.contains('GARDEN VILLAGE');

    return isId || isPhone || isEmail || isPersonalLabel || isAddressPart;
  }

  Future<String> _performOcrFallback(Uint8List bytes) async {
    final recognizer = mlkit.TextRecognizer(script: mlkit.TextRecognitionScript.latin);
    final tempDir = await getTemporaryDirectory();
    final tempPath = '${tempDir.path}/ocr_cor_${DateTime.now().millisecondsSinceEpoch}.pdf';
    final file = File(tempPath);
    await file.writeAsBytes(bytes);

    try {
      final doc = await pdfx.PdfDocument.openFile(tempPath);
      final buffer = StringBuffer();

      // Usually the schedule is on the first page or two
      final pageCount = doc.pagesCount > 2 ? 2 : doc.pagesCount;
      for (int i = 1; i <= pageCount; i++) {
        pdfx.PdfPage? page;
        try {
          page = await doc.getPage(i);
          final pageImage = await page.render(
            width: page.width * 2, // Higher scale for better OCR
            height: page.height * 2,
            format: pdfx.PdfPageImageFormat.jpeg,
            quality: 90,
          );
          
          if (pageImage != null) {
            final imagePath = '${tempDir.path}/page_$i.jpg';
            await File(imagePath).writeAsBytes(pageImage.bytes);
            
            final inputImage = mlkit.InputImage.fromFilePath(imagePath);
            final mlkit.RecognizedText recognizedText = await recognizer.processImage(inputImage);
            
            // Layout-aware reconstruction: Sort lines by Y-coordinate (top) to preserve rows
            final List<mlkit.TextLine> lines = [];
            for (final block in recognizedText.blocks) {
              lines.addAll(block.lines);
            }
            
            // Sort primarily by Y (top), secondarily by X (left)
            lines.sort((a, b) {
              final yDiff = (a.boundingBox.top - b.boundingBox.top).abs();
              if (yDiff < 10) { // Same "row" if within 10 pixels
                return a.boundingBox.left.compareTo(b.boundingBox.left);
              }
              return a.boundingBox.top.compareTo(b.boundingBox.top);
            });

            for (final line in lines) {
              buffer.writeln(line.text);
            }
            
            // Cleanup image
            await File(imagePath).delete();
          }
        } finally {
          await page?.close();
        }
      }
      
      await doc.close();
      if (await file.exists()) await file.delete();
      await recognizer.close();
      
      return buffer.toString();
    } catch (e) {
      debugPrint('COR Parser OCR Error: $e');
      if (await file.exists()) await file.delete();
      await recognizer.close();
      return '';
    }
  }

  List<DailySchedule> _processExtractedText(String text) {
    // 1. Guard check: If no time tokens exist, the PDF is likely a scanned image.
    // We stop early to prevent "guessing" days from stray characters.
    final bool hasTimes = RegExp(r'\d{1,2}:\d{2}').hasMatch(text);
    if (!hasTimes) {
      debugPrint('COR Parser: No time tokens detected in extracted text. Likely a scanned image or non-selectable PDF.');
      return weekDays.map((day) => DailySchedule(day: day, isOffDay: true)).toList();
    }

    final Map<String, List<DateTime>> startTimes = {
      for (var d in weekDays) d: [],
    };
    final Map<String, List<DateTime>> endTimes = {
      for (var d in weekDays) d: [],
    };

    final timeRegex = RegExp(
      r'(\d{1,2}:\d{2}(?::\d{2})?)\s*(AM|PM)?\s*(?:[-–—~]|to)\s*(\d{1,2}:\d{2}(?::\d{2})?)\s*(AM|PM)?',
      caseSensitive: false,
    );
    final dayTokenRegex = RegExp(
      r'(?:^|\W)(MON|TUE|WED|THU|FRI|SAT|SUN|TH|M|T|W|F|S|U)(?=\W|$)',
      caseSensitive: false,
    );

    final lines = text.split('\n');
    List<String> lastFoundDays = [];

    for (final rawLine in lines) {
      final trimmed = rawLine.trim();
      if (trimmed.isEmpty) continue;

      final List<String> daysOnLine = [];

      // 1. Standalone day tokens (e.g., "S 07:30:00", "T 18:00")
      for (final m in dayTokenRegex.allMatches(trimmed)) {
        daysOnLine.add(_normalizeDay(m.group(1)!));
      }

      // 2. Compact sequences like "MWF" or "TTH"
      final words = trimmed.split(RegExp(r'[\s|,\-]+'));
      for (final word in words) {
        final clean = word.replaceAll(RegExp(r'[^A-Za-z]'), '').toUpperCase();
        if (clean.isNotEmpty &&
            clean.length <= 6 &&
            !const {'LEC', 'LAB', 'ROOM', 'BSIT', 'SM', 'FREE', 'NOT', 'PUP', 'COR'}.contains(clean) &&
            RegExp(r'^(SAT|TH|M|T|W|F|S)+$').hasMatch(clean) &&
            clean.length > 1) {
          daysOnLine.addAll(_parseDaySequence(clean));
        }
      }

      final uniqueDaysOnLine = daysOnLine.toSet().toList();
      final timeMatches = timeRegex.allMatches(trimmed).toList();

      // If a line has days but no time, update lastFoundDays for subsequent lines
      if (uniqueDaysOnLine.isNotEmpty && timeMatches.isEmpty) {
        lastFoundDays = uniqueDaysOnLine;
      }

      if (timeMatches.isEmpty) {
        // Even if no time, if we found days, they might apply to next line
        if (uniqueDaysOnLine.isNotEmpty) {
          lastFoundDays = uniqueDaysOnLine;
          debugPrint('COR Parser Trace: Line has days but no time. Setting context for subsequent lines: $lastFoundDays | Line: $trimmed');
        }
        continue;
      }

      for (int i = 0; i < timeMatches.length; i++) {
        final match = timeMatches[i];
        final startStr = match.group(1)!;
        final startAmPm = match.group(2);
        final endStr = match.group(3)!;
        final endAmPm = match.group(4);

        final startDt = _parseTime(startStr, startAmPm ?? endAmPm);
        final endDt = _parseTime(endStr, endAmPm);

        if (startDt == null || endDt == null) {
          debugPrint('COR Parser Trace: Failed to parse time components: "$startStr" ($startAmPm) - "$endStr" ($endAmPm)');
          continue;
        }

        // Context-aware day resolution: look at prefix of this specific time match
        final prefixStart = i == 0 ? 0 : timeMatches[i - 1].end;
        final prefixSlice = trimmed.substring(prefixStart, match.start);
        final localDays = dayTokenRegex
            .allMatches(prefixSlice)
            .map((m) => _normalizeDay(m.group(1)!))
            .toSet()
            .toList();

        final targetDays = localDays.isNotEmpty
            ? localDays
            : (uniqueDaysOnLine.isNotEmpty ? uniqueDaysOnLine : lastFoundDays);

        if (targetDays.isEmpty) {
          debugPrint('COR Parser Trace: Found time range but no associated days in current or previous lines. Time: $startStr-$endStr | Line: $trimmed');
        } else if (targetDays == lastFoundDays && localDays.isEmpty && uniqueDaysOnLine.isEmpty) {
          debugPrint('COR Parser Trace: Associating time $startStr-$endStr with days from previous line: $lastFoundDays');
        }

        for (final day in targetDays) {
          startTimes[day]?.add(startDt);
          endTimes[day]?.add(endDt);
          debugPrint('COR Parser Match: $day | $startStr${startAmPm ?? ""} - $endStr${endAmPm ?? ""}');
        }
      }

      // Update global context if this line provided definitive days
      if (uniqueDaysOnLine.isNotEmpty) {
        lastFoundDays = uniqueDaysOnLine;
      }
    }

    return weekDays.map((day) {
      final starts = startTimes[day]!;
      final ends = endTimes[day]!;

      if (starts.isEmpty || ends.isEmpty) {
        return DailySchedule(day: day, isOffDay: true);
      }

      // Aggregate earliest start and latest end per day
      starts.sort();
      ends.sort();

      return DailySchedule(
        day: day,
        startTime: _formatTime(starts.first),
        endTime: _formatTime(ends.last),
      );
    }).toList();
  }

  List<String> _parseDaySequence(String token) {
    final results = <String>[];
    final upper = token.toUpperCase();
    int i = 0;
    while (i < upper.length) {
      if (i + 3 <= upper.length && upper.substring(i, i + 3) == 'SAT') {
        results.add('Sat');
        i += 3;
      } else if (i + 3 <= upper.length && upper.substring(i, i + 3) == 'SUN') {
        results.add('Sun');
        i += 3;
      } else if (i + 2 <= upper.length && upper.substring(i, i + 2) == 'TH') {
        results.add('Thu');
        i += 2;
      } else {
        final char = upper[i];
        if ('MTWFS'.contains(char)) {
          results.add(_normalizeDay(char));
        } else if (char == 'U') {
          results.add('Sun');
        }
        i++;
      }
    }
    return results;
  }

  String _normalizeDay(String raw) {
    final upper = raw.toUpperCase();
    if (upper.startsWith('MON') || upper == 'M') return 'Mon';
    if (upper.startsWith('TUE') || upper == 'T') return 'Tue';
    if (upper.startsWith('WED') || upper == 'W') return 'Wed';
    if (upper.startsWith('THU') || upper == 'TH') return 'Thu';
    if (upper.startsWith('FRI') || upper == 'F') return 'Fri';
    if (upper.startsWith('SAT') || upper == 'S' || upper == 'SAT') return 'Sat';
    if (upper.startsWith('SUN') || upper == 'U') return 'Sun';
    return 'Mon';
  }

  DateTime? _parseTime(String timeStr, [String? amPm]) {
    try {
      final parts = timeStr.split(':');
      if (parts.length < 2) return null;
      int h = int.parse(parts[0]);
      final m = int.parse(parts[1]);

      if (amPm != null) {
        final upper = amPm.toUpperCase();
        if (upper == 'PM' && h < 12) {
          h += 12;
        } else if (upper == 'AM' && h == 12) {
          h = 0;
        }
      }

      if (h < 0 || h > 23 || m < 0 || m > 59) return null;
      return DateTime(2024, 1, 1, h, m);
    } catch (_) {
      return null;
    }
  }

  String _formatTime(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }
}
