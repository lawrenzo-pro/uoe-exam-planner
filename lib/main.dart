import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'services/exam_processing.dart';
import 'services/settings_store.dart';

void main() {
  runApp(const ExamPlannerApp());
}

class ExamPlannerApp extends StatelessWidget {
  const ExamPlannerApp({super.key});

  @override
  Widget build(BuildContext context) {
    const forest = Color(0xFF176B58);
    return MaterialApp(
      title: 'Exam Planner',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: forest,
          surface: const Color(0xFFF7F8F5),
        ),
        scaffoldBackgroundColor: const Color(0xFFF7F8F5),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFFF7F8F5),
          surfaceTintColor: Colors.transparent,
          elevation: 0,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 15,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: Color(0xFFE0E6E1)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: Color(0xFFE0E6E1)),
          ),
        ),
      ),
      home: const PlannerHomePage(),
    );
  }
}

enum CalendarMode { exams, study, both }

class PlannerHomePage extends StatefulWidget {
  const PlannerHomePage({super.key});

  @override
  State<PlannerHomePage> createState() => _PlannerHomePageState();
}

class _PlannerHomePageState extends State<PlannerHomePage> {
  final _unitsController = TextEditingController();
  final _apiKeyController = TextEditingController();
  final _processing = ExamProcessingService();
  final _settingsStore = const SettingsStore();

  PlatformFile? _timetable;
  Uint8List? _timetableBytes;
  List<Map<String, dynamic>>? _exams;
  List<String> _warnings = [];
  List<String> _parsedUnits = [];
  CalendarMode _mode = CalendarMode.exams;
  bool _busy = false;
  bool _geminiFallbackEnabled = false;
  bool _settingsLoaded = false;
  bool _apiKeySaved = false;
  bool _apiKeyVisible = false;
  int _selectedTab = 0;
  String _selectedModel = geminiModels.first.id;
  String? _error;
  String? _notice;
  int _dailyStudyMinutes = 120;
  int _sessionMinutes = 50;
  int _breakMinutes = 10;
  TimeOfDay _studyStart = const TimeOfDay(hour: 18, minute: 0);

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  @override
  void dispose() {
    _unitsController.dispose();
    _apiKeyController.dispose();
    _processing.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    try {
      final apiKey = await _settingsStore.readApiKey();
      final model = await _settingsStore.readModel();
      if (!mounted) return;
      setState(() {
        _apiKeyController.text = apiKey ?? '';
        _apiKeySaved = apiKey?.isNotEmpty ?? false;
        if (geminiModels.any((option) => option.id == model)) {
          _selectedModel = model!;
        }
        _settingsLoaded = true;
      });
    } on Exception catch (error) {
      if (!mounted) return;
      setState(() {
        _settingsLoaded = true;
        _error = 'Could not load settings: $error';
      });
    }
  }

  Future<void> _saveApiKey() async {
    try {
      await _settingsStore.writeApiKey(_apiKeyController.text);
      if (!mounted) return;
      setState(() {
        _apiKeySaved = _apiKeyController.text.trim().isNotEmpty;
        _notice = _apiKeySaved
            ? 'Gemini API key saved securely on this device.'
            : 'Gemini API key removed from this device.';
        _error = null;
      });
    } on Exception catch (error) {
      if (mounted) setState(() => _error = 'Could not save API key: $error');
    }
  }

  Future<void> _removeApiKey() async {
    _apiKeyController.clear();
    await _saveApiKey();
  }

  Future<void> _saveModel(String? model) async {
    if (model == null) return;
    setState(() => _selectedModel = model);
    try {
      await _settingsStore.writeModel(model);
      if (!mounted) return;
      setState(() {
        _notice = 'Gemini model preference saved.';
        _error = null;
      });
    } on Exception catch (error) {
      if (mounted) {
        setState(() => _error = 'Could not save model preference: $error');
      }
    }
  }

  List<String> get _units => _unitsController.text
      .replaceAll(RegExp(r'\s+\band\b\s+', caseSensitive: false), '\n')
      .split(RegExp(r'[,;\n]'))
      .map((unit) => unit.trim())
      .where((unit) => unit.isNotEmpty)
      .toSet()
      .toList();

  Future<void> _pickTimetable() async {
    setState(() {
      _error = null;
      _notice = null;
    });
    try {
      final selected = await FilePicker.pickFile(
        dialogTitle: 'Choose your exam timetable',
        type: FileType.custom,
        allowedExtensions: const ['pdf', 'xlsx', 'xlsm'],
      );
      if (selected == null || !mounted) return;
      final bytes = await selected.readAsBytes();
      if (bytes.length > 20 * 1024 * 1024) {
        setState(() => _error = 'Choose a timetable no larger than 20 MB.');
        return;
      }
      setState(() {
        _timetable = selected;
        _timetableBytes = bytes;
        _exams = null;
        _warnings = [];
        _parsedUnits = [];
        _notice = 'Timetable selected. Add your units, then review the rows.';
      });
    } on Exception catch (error) {
      if (mounted) setState(() => _error = 'Could not open that file: $error');
    }
  }

  Future<void> _reviewTimetable() async {
    final timetable = _timetable;
    final bytes = _timetableBytes;
    final units = _units;
    if (timetable == null || bytes == null) {
      setState(() => _error = 'Choose a PDF, XLSX, or XLSM timetable first.');
      return;
    }
    if (units.isEmpty) {
      setState(() => _error = 'Enter at least one enrolled unit code or name.');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
      _exams = null;
    });
    try {
      final result = await _processing.parseTimetable(
        fileName: timetable.name,
        bytes: bytes,
        units: units,
        useGeminiFallback: _geminiFallbackEnabled,
        apiKey: _apiKeyController.text,
        model: _selectedModel,
      );
      final exams = (result['exams'] as List<dynamic>)
          .whereType<Map>()
          .map((exam) => Map<String, dynamic>.from(exam))
          .toList();
      final warnings = (result['warnings'] as List<dynamic>? ?? [])
          .map((warning) => warning.toString())
          .toList();
      if (!mounted) return;
      setState(() {
        _exams = exams;
        _warnings = warnings;
        _parsedUnits = units;
        _notice = result['used_gemini'] == true
            ? 'Local parsing could not read this layout. Gemini interpreted the '
                  'extracted text; review every row carefully.'
            : 'Found ${exams.length} exam${exams.length == 1 ? '' : 's'}. '
                  'Review the details before exporting.';
      });
    } on Exception catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirmWarnings() async {
    if (_warnings.isEmpty) return true;
    final proceed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Review timetable warnings'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'The calendar will include only the rows recognized locally.',
                ),
                const SizedBox(height: 12),
                ..._warnings.map(
                  (warning) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text('• $warning'),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Go back'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Continue with recognized rows'),
          ),
        ],
      ),
    );
    return proceed ?? false;
  }

  Future<void> _createCalendars() async {
    final exams = _exams;
    if (exams == null || exams.isEmpty) {
      setState(() => _error = 'Review a timetable before creating a calendar.');
      return;
    }
    if (_units.join('|') != _parsedUnits.join('|')) {
      setState(
        () => _error = 'Your unit list changed. Review the timetable again.',
      );
      return;
    }
    if (!await _confirmWarnings() || !mounted) return;

    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    final generated = <CalendarFile>[];
    String? generationError;
    try {
      if (_mode != CalendarMode.study) {
        generated.add(
          _processing.createExamCalendar(exams: exams, units: _parsedUnits),
        );
      }
      if (_mode != CalendarMode.exams) {
        generated.add(
          _processing.createStudyPlan(
            exams: exams,
            units: _parsedUnits,
            dailyStudyMinutes: _dailyStudyMinutes,
            sessionMinutes: _sessionMinutes,
            breakMinutes: _breakMinutes,
            dailyStartTime:
                '${_studyStart.hour.toString().padLeft(2, '0')}:'
                '${_studyStart.minute.toString().padLeft(2, '0')}',
          ),
        );
      }
    } on Exception catch (error) {
      generationError = error.toString();
    }

    final savedFiles = <String>[];
    for (final calendar in generated) {
      try {
        final saved = await FilePicker.saveFile(
          dialogTitle: 'Save ${calendar.fileName}',
          fileName: calendar.fileName,
          mimeType: 'text/calendar',
          bytes: calendar.bytes,
        );
        if (saved != null) {
          savedFiles.add(
            '${calendar.fileName} (${calendar.eventCount} events)',
          );
        }
      } on Exception catch (error) {
        generationError ??= 'Could not save ${calendar.fileName}: $error';
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (savedFiles.isNotEmpty) {
        _notice = 'Saved ${savedFiles.join(' and ')}.';
      } else if (generationError == null) {
        _notice = 'No calendar file was saved.';
      }
      _error = generationError;
    });
  }

  Future<void> _chooseStudyStart() async {
    final chosen = await showTimePicker(
      context: context,
      initialTime: _studyStart,
      helpText: 'Choose your daily study start time',
    );
    if (chosen != null && mounted) {
      setState(() => _studyStart = chosen);
    }
  }

  Widget _buildSettingsPage(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 48),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Settings',
                  style: textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: const Color(0xFF183B31),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Gemini is optional. Your API key and model preference are '
                  'stored on this device.',
                  style: textTheme.bodyLarge?.copyWith(
                    color: const Color(0xFF64756D),
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 24),
                _SectionCard(
                  title: 'Gemini API',
                  subtitle: 'Used only when the timetable fallback is enabled.',
                  leading: const Icon(Icons.key_outlined),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        controller: _apiKeyController,
                        obscureText: !_apiKeyVisible,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: InputDecoration(
                          labelText: 'Gemini API key',
                          hintText: 'Paste your Google AI Studio API key',
                          prefixIcon: const Icon(Icons.vpn_key_outlined),
                          suffixIcon: IconButton(
                            tooltip: _apiKeyVisible ? 'Hide key' : 'Show key',
                            onPressed: () => setState(
                              () => _apiKeyVisible = !_apiKeyVisible,
                            ),
                            icon: Icon(
                              _apiKeyVisible
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        !_settingsLoaded
                            ? 'Loading secure settings…'
                            : _apiKeySaved
                            ? 'API key is saved in this device’s secure storage.'
                            : 'No API key saved.',
                        style: textTheme.bodySmall?.copyWith(
                          color: const Color(0xFF64756D),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            onPressed: _settingsLoaded ? _saveApiKey : null,
                            icon: const Icon(Icons.save_outlined),
                            label: const Text('Save key'),
                          ),
                          OutlinedButton.icon(
                            onPressed: _settingsLoaded && _apiKeySaved
                                ? _removeApiKey
                                : null,
                            icon: const Icon(Icons.delete_outline),
                            label: const Text('Remove key'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      DropdownButtonFormField<String>(
                        initialValue: _selectedModel,
                        decoration: const InputDecoration(
                          labelText: 'Gemini model',
                          prefixIcon: Icon(Icons.auto_awesome_outlined),
                        ),
                        items: [
                          for (final option in geminiModels)
                            DropdownMenuItem(
                              value: option.id,
                              child: Text(option.label),
                            ),
                        ],
                        onChanged: _settingsLoaded ? _saveModel : null,
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'When enabled, the selected timetable content and your '
                        'unit list are sent directly to Google Gemini. Google '
                        'may charge for API usage. Restrict your API key in '
                        'Google AI Studio; device storage protects it at rest '
                        'but cannot make a client-side key impossible to extract.',
                        style: TextStyle(
                          color: Color(0xFF64756D),
                          height: 1.45,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_error != null || _notice != null) ...[
                  const SizedBox(height: 16),
                  _StatusMessage(error: _error, notice: _notice),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final compactAppBar = MediaQuery.sizeOf(context).width < 560;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: compactAppBar ? 12 : 24,
        title: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: const Color(0xFFDCEFE7),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(Icons.event_note, color: Color(0xFF176B58)),
            ),
            const SizedBox(width: 11),
            const Flexible(
              child: Text(
                'Exam Planner',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        actions: [
          if (compactAppBar)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Tooltip(
                message: _geminiFallbackEnabled
                    ? 'Gemini fallback enabled'
                    : 'Local & private',
                child: Icon(
                  Icons.lock_outline,
                  color: _geminiFallbackEnabled
                      ? const Color(0xFF93630B)
                      : const Color(0xFF176B58),
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(right: 24),
              child: _PrivacyBadge(geminiEnabled: _geminiFallbackEnabled),
            ),
        ],
      ),
      body: _selectedTab == 0
          ? SafeArea(
              child: LayoutBuilder(
                builder: (context, _) {
                  return SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 48),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 920),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Make room for what matters.',
                              style: textTheme.headlineMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.7,
                                color: const Color(0xFF183B31),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Start with local timetable parsing, then create an '
                              'exam calendar or a focused study plan. No app server '
                              'is needed.',
                              style: textTheme.bodyLarge?.copyWith(
                                color: const Color(0xFF64756D),
                                height: 1.5,
                              ),
                            ),
                            const SizedBox(height: 24),
                            _SectionCard(
                              title: 'On-device processing',
                              subtitle: 'Timetable parsing and calendar generation run on this device.',
                              leading: const Icon(Icons.phone_android_outlined),
                              child: const Text(
                                'PDF and Excel files are processed locally. Gemini '
                                'is an optional fallback and is called directly from '
                                'this app using the key saved in Settings.',
                                style: TextStyle(
                                  color: Color(0xFF64756D),
                                  height: 1.45,
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),
                            _SectionCard(
                              title: '1. Add your timetable and units',
                              subtitle: 'Supported formats: PDF, Excel XLSX, and Excel XLSM.',
                              leading: const Icon(Icons.upload_file_outlined),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _FileDropCard(
                                    fileName: _timetable?.name,
                                    fileSize: _timetableBytes?.length,
                                    onTap: _busy ? null : _pickTimetable,
                                  ),
                                  const SizedBox(height: 16),
                                  TextField(
                                    controller: _unitsController,
                                    minLines: 2,
                                    maxLines: 4,
                                    textCapitalization:
                                        TextCapitalization.characters,
                                    decoration: const InputDecoration(
                                      labelText: 'Your enrolled units',
                                      hintText:
                                          'BIO101, MATH202, History of Art',
                                      helperText: 'Separate codes or names with commas, semicolons, or new lines.',
                                      alignLabelWithHint: true,
                                    ),
                                    onChanged: (_) {
                                      setState(() {
                                        _exams = null;
                                        _warnings = [];
                                        _notice = null;
                                      });
                                    },
                                  ),
                                  const SizedBox(height: 8),
                                  Material(
                                    color: Colors.transparent,
                                    child: SwitchListTile.adaptive(
                                      contentPadding: EdgeInsets.zero,
                                      value: _geminiFallbackEnabled,
                                      onChanged: _busy
                                          ? null
                                          : (enabled) => setState(() {
                                              _geminiFallbackEnabled = enabled;
                                            }),
                                      title: const Text(
                                        'Use Gemini if local parsing can’t read the timetable',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          color: Color(0xFF263B32),
                                        ),
                                      ),
                                      subtitle: const Text(
                                        'Off by default. When enabled, extracted timetable '
                                        'content and your unit list are sent directly to '
                                        'Google Gemini only if local parsing finds no exams.',
                                        style: TextStyle(height: 1.4),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 16),
                                  Wrap(
                                    spacing: 10,
                                    runSpacing: 8,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      FilledButton.icon(
                                        onPressed: _busy
                                            ? null
                                            : _reviewTimetable,
                                        icon: _busy
                                            ? const SizedBox(
                                                width: 18,
                                                height: 18,
                                                child:
                                                    CircularProgressIndicator(
                                                      strokeWidth: 2,
                                                    ),
                                              )
                                            : const Icon(
                                                Icons.fact_check_outlined,
                                              ),
                                        label: Text(
                                          _busy
                                              ? 'Working locally…'
                                              : 'Review timetable',
                                        ),
                                      ),
                                      Text(
                                        _geminiFallbackEnabled
                                            ? 'Gemini is used only if local parsing fails.'
                                            : 'Gemini is never used unless you enable the fallback.',
                                        style: textTheme.bodySmall?.copyWith(
                                          color: const Color(0xFF64756D),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            if (_exams != null) ...[
                              const SizedBox(height: 16),
                              _ReviewCard(exams: _exams!, warnings: _warnings),
                            ],
                            const SizedBox(height: 16),
                            _SectionCard(
                              title: '2. Choose your calendar',
                              subtitle: 'Export floating local-time ICS files for your calendar app.',
                              leading: const Icon(
                                Icons.calendar_month_outlined,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      _ModeChip(
                                        label: 'Exam calendar',
                                        icon: Icons.event_available_outlined,
                                        selected: _mode == CalendarMode.exams,
                                        onSelected: () => setState(
                                          () => _mode = CalendarMode.exams,
                                        ),
                                      ),
                                      _ModeChip(
                                        label: 'Study plan',
                                        icon: Icons.auto_stories_outlined,
                                        selected: _mode == CalendarMode.study,
                                        onSelected: () => setState(
                                          () => _mode = CalendarMode.study,
                                        ),
                                      ),
                                      _ModeChip(
                                        label: 'Both',
                                        icon: Icons.library_add_check_outlined,
                                        selected: _mode == CalendarMode.both,
                                        onSelected: () => setState(
                                          () => _mode = CalendarMode.both,
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (_mode != CalendarMode.exams) ...[
                                    const SizedBox(height: 20),
                                    _StudyOptions(
                                      dailyMinutes: _dailyStudyMinutes,
                                      sessionMinutes: _sessionMinutes,
                                      breakMinutes: _breakMinutes,
                                      start: _studyStart,
                                      onDailyChanged: (value) => setState(
                                        () => _dailyStudyMinutes = value,
                                      ),
                                      onSessionChanged: (value) => setState(
                                        () => _sessionMinutes = value,
                                      ),
                                      onBreakChanged: (value) =>
                                          setState(() => _breakMinutes = value),
                                      onStartPressed: _chooseStudyStart,
                                    ),
                                  ],
                                  const SizedBox(height: 20),
                                  SizedBox(
                                    width: double.infinity,
                                    child: FilledButton.icon(
                                      onPressed: _busy || _exams == null
                                          ? null
                                          : _createCalendars,
                                      icon: const Icon(Icons.download_outlined),
                                      label: Text(
                                        _busy
                                            ? 'Creating calendar…'
                                            : 'Create ${_mode.label}',
                                      ),
                                      style: FilledButton.styleFrom(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 16,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (_error != null || _notice != null) ...[
                              const SizedBox(height: 16),
                              _StatusMessage(error: _error, notice: _notice),
                            ],
                            const SizedBox(height: 18),
                            Center(
                              child: Text(
                                'Local-first by design · Review every draft before importing',
                                textAlign: TextAlign.center,
                                style: textTheme.bodySmall?.copyWith(
                                  color: const Color(0xFF839089),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            )
          : _buildSettingsPage(context),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedTab,
        onDestinationSelected: (index) => setState(() => _selectedTab = index),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.event_note_outlined),
            selectedIcon: Icon(Icons.event_note),
            label: 'Planner',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}

extension on CalendarMode {
  String get label => switch (this) {
    CalendarMode.exams => 'exam calendar',
    CalendarMode.study => 'study plan',
    CalendarMode.both => 'calendars',
  };
}

class _PrivacyBadge extends StatelessWidget {
  const _PrivacyBadge({required this.geminiEnabled});

  final bool geminiEnabled;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: geminiEnabled
            ? const Color(0xFFFFF2DA)
            : const Color(0xFFE7F3ED),
        borderRadius: BorderRadius.circular(30),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.lock_outline,
            size: 16,
            color: geminiEnabled ? Color(0xFF93630B) : Color(0xFF176B58),
          ),
          SizedBox(width: 6),
          Text(
            geminiEnabled ? 'Gemini opt-in' : 'Local & private',
            style: TextStyle(
              color: geminiEnabled ? Color(0xFF93630B) : Color(0xFF176B58),
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.subtitle,
    required this.leading,
    required this.child,
  });

  final String title;
  final String subtitle;
  final Widget leading;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: const Color(0xFFE8ECE8)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x07172A1F),
            blurRadius: 18,
            offset: Offset(0, 7),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xFFF0F5F1),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: IconTheme(
                  data: const IconThemeData(color: Color(0xFF176B58), size: 21),
                  child: leading,
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: const Color(0xFF20352D),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: textTheme.bodySmall?.copyWith(
                        color: const Color(0xFF77877F),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          child,
        ],
      ),
    );
  }
}

class _FileDropCard extends StatelessWidget {
  const _FileDropCard({
    required this.fileName,
    required this.fileSize,
    required this.onTap,
  });

  final String? fileName;
  final int? fileSize;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final hasFile = fileName != null;
    return Material(
      color: const Color(0xFFF8FAF8),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(17),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: hasFile
                  ? const Color(0xFF9BC6B0)
                  : const Color(0xFFD8E1DB),
            ),
          ),
          child: Row(
            children: [
              Icon(
                hasFile
                    ? Icons.description_outlined
                    : Icons.cloud_upload_outlined,
                size: 25,
                color: const Color(0xFF176B58),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      fileName ?? 'Choose an exam timetable',
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF263B32),
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      fileSize == null
                          ? 'PDF or Excel · Up to 20 MB'
                          : '${(fileSize! / (1024 * 1024)).toStringAsFixed(2)} MB',
                      style: const TextStyle(
                        color: Color(0xFF77877F),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.folder_open_outlined, color: Color(0xFF6D7E74)),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReviewCard extends StatelessWidget {
  const _ReviewCard({required this.exams, required this.warnings});

  final List<Map<String, dynamic>> exams;
  final List<String> warnings;

  @override
  Widget build(BuildContext context) {
    return _SectionCard(
      title: 'Review recognized exams',
      subtitle: 'Confirm the units, dates, and times before exporting.',
      leading: const Icon(Icons.fact_check_outlined),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (warnings.isNotEmpty) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF6E8),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFF1D8A7)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        color: Color(0xFF93630B),
                        size: 19,
                      ),
                      SizedBox(width: 8),
                      Text(
                        'Check these notes',
                        style: TextStyle(
                          color: Color(0xFF76500B),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ...warnings.map(
                    (warning) => Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        '• $warning',
                        style: const TextStyle(
                          color: Color(0xFF76500B),
                          height: 1.4,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (exams.isEmpty)
            const Text('No exam rows were recognized.')
          else
            ...exams.asMap().entries.map(
              (entry) => Padding(
                padding: EdgeInsets.only(
                  bottom: entry.key == exams.length - 1 ? 0 : 10,
                ),
                child: _ExamRow(exam: entry.value),
              ),
            ),
        ],
      ),
    );
  }
}

class _ExamRow extends StatelessWidget {
  const _ExamRow({required this.exam});

  final Map<String, dynamic> exam;

  @override
  Widget build(BuildContext context) {
    final venue = exam['venue']?.toString() ?? '';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAF8),
        borderRadius: BorderRadius.circular(13),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: const Color(0xFFE7F3ED),
              borderRadius: BorderRadius.circular(11),
            ),
            child: const Icon(
              Icons.event_available_outlined,
              color: Color(0xFF176B58),
              size: 20,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  exam['unit']?.toString() ?? 'Unknown unit',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF20352D),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${exam['date']}  ·  ${exam['start_time']}–${exam['end_time']}'
                  '${venue.isEmpty ? '' : '  ·  $venue'}',
                  style: const TextStyle(
                    color: Color(0xFF66776E),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ModeChip extends StatelessWidget {
  const _ModeChip({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onSelected,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      selected: selected,
      onSelected: (_) => onSelected(),
      avatar: Icon(icon, size: 18),
      label: Text(label),
      showCheckmark: false,
      selectedColor: const Color(0xFFDCEFE7),
      side: BorderSide(
        color: selected ? const Color(0xFF8FBEA7) : const Color(0xFFE0E6E1),
      ),
      labelStyle: TextStyle(
        color: selected ? const Color(0xFF145B49) : const Color(0xFF4F6057),
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
      ),
    );
  }
}

class _StudyOptions extends StatelessWidget {
  const _StudyOptions({
    required this.dailyMinutes,
    required this.sessionMinutes,
    required this.breakMinutes,
    required this.start,
    required this.onDailyChanged,
    required this.onSessionChanged,
    required this.onBreakChanged,
    required this.onStartPressed,
  });

  final int dailyMinutes;
  final int sessionMinutes;
  final int breakMinutes;
  final TimeOfDay start;
  final ValueChanged<int> onDailyChanged;
  final ValueChanged<int> onSessionChanged;
  final ValueChanged<int> onBreakChanged;
  final VoidCallback onStartPressed;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Study schedule',
          style: TextStyle(
            color: Color(0xFF20352D),
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            final columns = constraints.maxWidth > 620 ? 4 : 2;
            final spacing = 10.0;
            final width =
                (constraints.maxWidth - spacing * (columns - 1)) / columns;
            return Wrap(
              spacing: spacing,
              runSpacing: 10,
              children: [
                SizedBox(
                  width: width,
                  child: _NumberChoice(
                    label: 'Daily study',
                    value: dailyMinutes,
                    choices: const [60, 90, 120, 150, 180, 240],
                    suffix: 'min',
                    onChanged: onDailyChanged,
                  ),
                ),
                SizedBox(
                  width: width,
                  child: _NumberChoice(
                    label: 'Session length',
                    value: sessionMinutes,
                    choices: const [25, 40, 50, 60, 75, 90],
                    suffix: 'min',
                    onChanged: onSessionChanged,
                  ),
                ),
                SizedBox(
                  width: width,
                  child: _NumberChoice(
                    label: 'Break',
                    value: breakMinutes,
                    choices: const [0, 5, 10, 15, 20],
                    suffix: 'min',
                    onChanged: onBreakChanged,
                  ),
                ),
                SizedBox(
                  width: width,
                  child: OutlinedButton(
                    onPressed: onStartPressed,
                    style: OutlinedButton.styleFrom(
                      alignment: Alignment.centerLeft,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 13,
                      ),
                      side: const BorderSide(color: Color(0xFFE0E6E1)),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Start time',
                          style: TextStyle(
                            fontSize: 11,
                            color: Color(0xFF77877F),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          start.format(context),
                          style: const TextStyle(
                            color: Color(0xFF263B32),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _NumberChoice extends StatelessWidget {
  const _NumberChoice({
    required this.label,
    required this.value,
    required this.choices,
    required this.suffix,
    required this.onChanged,
  });

  final String label;
  final int value;
  final List<int> choices;
  final String suffix;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return DropdownButtonFormField<int>(
      initialValue: value,
      decoration: InputDecoration(
        labelText: label,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      ),
      items: choices
          .map(
            (choice) =>
                DropdownMenuItem(value: choice, child: Text('$choice $suffix')),
          )
          .toList(),
      onChanged: (choice) {
        if (choice != null) onChanged(choice);
      },
    );
  }
}

class _StatusMessage extends StatelessWidget {
  const _StatusMessage({required this.error, required this.notice});

  final String? error;
  final String? notice;

  @override
  Widget build(BuildContext context) {
    final hasError = error != null;
    final color = hasError ? const Color(0xFF9F3F32) : const Color(0xFF176B58);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: hasError ? const Color(0xFFFFEFEC) : const Color(0xFFE8F4ED),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            hasError ? Icons.error_outline : Icons.check_circle_outline,
            color: color,
            size: 19,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              error ?? notice ?? '',
              style: TextStyle(color: color, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }
}
