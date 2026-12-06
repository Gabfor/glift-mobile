import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'utils/dialog_utils.dart';
import 'utils/weight_utils.dart';
import 'package:glift_mobile/models/training.dart';
import 'package:glift_mobile/models/training_row.dart';
import 'package:glift_mobile/models/achieved_goal.dart';
import 'package:glift_mobile/repositories/program_repository.dart';
import 'widgets/glift_loader.dart';
import 'widgets/glift_page_layout.dart';
import 'widgets/numeric_keypad.dart';
import '../theme/glift_theme.dart';
import '../timer_page.dart';
import 'widgets/note_modal.dart';
import 'widgets/exit_training_modal.dart';
import 'widgets/superset_group_card.dart';
import 'widgets/animated_checkmark.dart';
import '../services/notification_service.dart';
import '../services/settings_service.dart';
import '../services/vibration_service.dart';
import '../session_completed_page.dart';
import '../auth/auth_repository.dart';
import '../auth/biometric_auth_service.dart';
import '../main_page.dart';
import 'services/offline_sync_service.dart';
import 'package:glift_mobile/theme/glift_colors.dart';

class ActiveTrainingPage extends StatefulWidget {
  const ActiveTrainingPage({
    super.key,
    required this.training,
    required this.supabase,
    required this.authRepository,
    required this.biometricAuthService,
  });

  final Training training;
  final SupabaseClient supabase;
  final AuthRepository authRepository;
  final BiometricAuthService biometricAuthService;

  @override
  State<ActiveTrainingPage> createState() => _ActiveTrainingPageState();
}

class _ActiveTrainingPageState extends State<ActiveTrainingPage>
    with SingleTickerProviderStateMixin {
  late final ProgramRepository _programRepository;
  List<TrainingRow>? _rows;
  bool _isLoading = true;
  String? _error;
  Map<String, dynamic>? _exerciseSettings;
  final Set<String> _achievedGoals = {};
  InlineTimerData? _inlineTimerData;
  double? _inlineTimerTop;
  int? _activeTimerRowIndex;
  final Map<String, List<bool>> _setCompletionStates = {};
  bool _isFinishing = false;

  late final AnimationController _inlineTimerAnimationController;
  Animation<double>? _inlineTimerAnimation;
  VoidCallback? _inlineTimerAnimationListener;

  // Keypad state
  ValueChanged<String>? _currentInputHandler;
  VoidCallback? _currentBackspaceHandler;
  VoidCallback? _currentDecimalHandler;

  VoidCallback? _currentCloseHandler;
  
  // Single active focus manager
  final ValueNotifier<String?> _activeFocusId = ValueNotifier(null);
  final Map<String, GlobalKey> _exerciseItemKeys = {};

  void _scrollToRow(String rowId) {
    if (!mounted) return;
    final key = _exerciseItemKeys[rowId];
    final ctx = key?.currentContext;
    if (ctx != null && ctx.mounted) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
        alignment: 0.05,
      );
    } else {
      final controller = PrimaryScrollController.maybeOf(context);
      if (controller != null && controller.hasClients) {
        controller.animateTo(
          0.0,
          duration: const Duration(milliseconds: 320),
          curve: Curves.easeOutCubic,
        );
      }
    }
  }

  DateTime? _startTime;
  late Training _currentTraining;

  bool get _showEffort => _currentTraining.isColumnVisible(
        'effort',
        fallback: SettingsService.instance.getShowEffort(),
      );

  bool get _showRepos => _currentTraining.isColumnVisible(
        'repos',
        fallback: SettingsService.instance.getShowRepos(),
      );

  bool get _showMaterial =>
      SettingsService.instance.getShowNotes() &&
      _currentTraining.isColumnVisible(
        'materiel',
        fallback: SettingsService.instance.getMaterialEnabled(),
      );

  @override
  void initState() {
    super.initState();
    _programRepository = ProgramRepository(widget.supabase);
    _inlineTimerAnimationController = AnimationController(
      duration: Duration.zero,
      vsync: this,
    );
    // Initialize with a default value, it will be reset if needed but good to have
    _startTime = DateTime.now();
    _currentTraining = widget.training;
    _fetchDetails();
  }
  
  @override
  void dispose() {
    _activeFocusId.dispose();
    _inlineTimerAnimationController.dispose();
    super.dispose();
  }

  Future<void> _fetchDetails() async {
    try {
      final userId = widget.supabase.auth.currentUser?.id;
      final results = await Future.wait([
        _programRepository.getTrainingDetails(widget.training.id),
        if (userId != null)
          _programRepository.getDashboardPreferences(userId)
        else
          Future.value(null),
      ]);

      final rows = results[0] as List<TrainingRow>;
      final columnsSettings = await _programRepository.getTrainingColumnsSettings(
        widget.training.id,
        fallback: _currentTraining.columnsSettings,
      );
      _currentTraining = _currentTraining.copyWith(columnsSettings: columnsSettings);
      final settings = results[1] as Map<String, dynamic>?;

      if (mounted) {
        setState(() {
          _rows = rows.where((row) => !row.isHidden && !row.locked).toList();
          _exerciseSettings = settings;
          // Set start time when data is loaded, time spent loading
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _isLoading = false;
        });
      }
    }
  }

  void _handleFocus({
    required ValueChanged<String> onInput,
    required VoidCallback onBackspace,
    required VoidCallback onDecimal,
    required VoidCallback onClose,
    required BuildContext focusContext,
  }) {
    setState(() {
      _currentInputHandler = onInput;
      _currentBackspaceHandler = onBackspace;
      _currentDecimalHandler = onDecimal;
      _currentCloseHandler = onClose;
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollIntoView(focusContext);
    });
  }

  double _defaultInlineTop(MediaQueryData mediaQuery) {
    return mediaQuery.padding.top + 8;
  }

  void _activateInlineTimer(InlineTimerData data) {
    final mediaQuery = MediaQuery.of(context);
    setState(() {
      _inlineTimerData = data;
      _inlineTimerTop ??= _defaultInlineTop(mediaQuery);
    });
  }

  void _closeInlineTimer() {
    setState(() {
      _inlineTimerData = null;
      _activeTimerRowIndex = null;
    });
  }

  void _updateInlineTimerTop(double deltaY) {
    if (_inlineTimerData == null) return;

    _inlineTimerAnimationController.stop();

    final mediaQuery = MediaQuery.of(context);
    final minTop = mediaQuery.padding.top;
    final maxTop = mediaQuery.size.height - _InlineRestTimer.height - mediaQuery.padding.bottom;
    final currentTop = _inlineTimerTop ?? _defaultInlineTop(mediaQuery);

    setState(() {
      _inlineTimerTop = (currentTop + deltaY).clamp(minTop, maxTop);
    });
  }

  void _animateInlineTimerTo(double targetTop) {
    final mediaQuery = MediaQuery.of(context);
    final minTop = mediaQuery.padding.top;
    final maxTop = mediaQuery.size.height - _InlineRestTimer.height - mediaQuery.padding.bottom;
    final currentTop = _inlineTimerTop ?? _defaultInlineTop(mediaQuery);

    _inlineTimerAnimationController.stop();
    _inlineTimerAnimation?.removeListener(_inlineTimerAnimationListener ?? () {});

    final animation = Tween<double>(
      begin: currentTop,
      end: targetTop.clamp(minTop, maxTop),
    ).animate(
      CurvedAnimation(
        parent: _inlineTimerAnimationController,
        curve: Curves.easeOut,
      ),
    );

    _inlineTimerAnimationListener = () {
      if (!mounted) return;
      setState(() {
        _inlineTimerTop = animation.value;
      });
    };

    animation.addListener(_inlineTimerAnimationListener!);
    _inlineTimerAnimation = animation;
    _inlineTimerAnimationController.forward(from: 0);
  }

  void _snapInlineTimer(DragEndDetails details) {
    if (_inlineTimerData == null) return;

    final mediaQuery = MediaQuery.of(context);
    final minTop = mediaQuery.padding.top;
    final maxTop = mediaQuery.size.height - _InlineRestTimer.height - mediaQuery.padding.bottom;
    final currentTop = _inlineTimerTop ?? _defaultInlineTop(mediaQuery);
    final velocityY = details.primaryVelocity ?? 0;

    const velocityThreshold = 150.0;
    if (velocityY.abs() <= velocityThreshold) {
      setState(() {
        _inlineTimerTop = currentTop.clamp(minTop, maxTop);
      });
      return;
    }

    final targetTop = velocityY > 0 ? maxTop : minTop;
    _animateInlineTimerTo(targetTop);
  }

  Future<void> _returnInlineToFullPage(InlineTimerData data) async {
    final isFreeTimer = _activeTimerRowIndex == null;
    final rowIndex = _activeTimerRowIndex;

    _closeInlineTimer();
    if (isFreeTimer || rowIndex == null) {
      await _openFreeTimer(inlineData: data, forceFullScreen: true);
    } else {
      await _openTimerForRow(rowIndex, data.durationInSeconds, inlineData: data, forceFullScreen: true);
    }
  }

  void _closeKeypad() {
    if (_currentCloseHandler != null) {
      _currentCloseHandler!();
    }
    setState(() {
      _currentInputHandler = null;
      _currentBackspaceHandler = null;
      _currentDecimalHandler = null;
      _currentCloseHandler = null;
    });
    // Clear the active focus ID so all cells reset their state
    _activeFocusId.value = null;
  }

  void _scrollIntoView(BuildContext focusContext) {
    // Use Scrollable.of(focusContext) to get the nearest scrollable (the List)
    // This avoids issues with PrimaryScrollController lookup failures
    final scrollable = Scrollable.of(focusContext);

    final renderObject = focusContext.findRenderObject();
    if (renderObject is! RenderBox) return;

    final objectOffset = renderObject.localToGlobal(Offset.zero);
    final screenHeight = MediaQuery.of(focusContext).size.height;
    
    // Define safe zone (same as training details)
    const safeTop = 90.0;
    final safeBottom = screenHeight * 0.40;

    if (objectOffset.dy >= safeTop && objectOffset.dy <= safeBottom) {
       return;
    }

    // Target position: Center of the safe zone
    final targetTop = (safeTop + safeBottom) / 2;
    final scrollDelta = objectOffset.dy - targetTop;

    if (scrollDelta.abs() > 10) {
      final position = scrollable.position;
      final targetOffset = (position.pixels + scrollDelta)
          .clamp(position.minScrollExtent, position.maxScrollExtent);
          
      position.animateTo(
        targetOffset,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    }
  }

  // Interaction handlers
  void _moveRowDown(int index) {
    if (_rows == null || index >= _rows!.length - 1) return;
    final nextBlockEndIndex = _getGroupEndIndex(_rows!, index + 1);
    setState(() {
      final item = _rows!.removeAt(index);
      _rows!.insert(nextBlockEndIndex, item);
    });
  }

  Future<void> _handleRowUpdate(
    int index,
    List<String> repetitions,
    List<String> weights,
    List<String> efforts,
  ) async {
    if (_rows == null) return;
    
    setState(() {
      final oldRow = _rows![index];
      _rows![index] = oldRow.copyWith(
        repetitions: repetitions,
        weights: weights,
        efforts: efforts,
      );
    });

    try {
      await _programRepository.updateTrainingRow(
        _rows![index].id,
        repetitions: repetitions,
        weights: weights,
        efforts: efforts,
      );
    } catch (e) {
      setState(() {
        _error = e.toString();
      });
    }
  }

  Future<void> _handleRestUpdate(int index, int newDuration) async {
    if (_rows == null) return;

    setState(() {
      final oldRow = _rows![index];
      _rows![index] = oldRow.copyWith(
        rest: newDuration.toString(),
      );
    });

    try {
      await _programRepository.updateRestDuration(_rows![index].id, newDuration);
    } catch (e) {
      debugPrint('Error updating rest: $e');
    }
  }

  Future<void> _handleMaterialUpdate(int index, String material) async {
    if (_rows == null) return;
    
    setState(() {
      final oldRow = _rows![index];
      _rows![index] = oldRow.copyWith(
        material: material,
      );
    });

    try {
      await _programRepository.updateTrainingRow(
        _rows![index].id,
        material: material,
      );
    } catch (e) {
      debugPrint('Error updating material: $e');
    }
  }

  Future<void> _openTimerForRow(
    int index,
    int duration, {
    InlineTimerData? inlineData,
    bool autoTrigger = false,
    bool forceFullScreen = false,
  }) async {
    if (_inlineTimerData != null) {
      if (autoTrigger) {
         setState(() {
          _inlineTimerData = InlineTimerData(
            remainingSeconds: duration,
            isRunning: true,
            durationInSeconds: duration,
            enableSound: _inlineTimerData!.enableSound,
            enableVibration: _inlineTimerData!.enableVibration,
          );
          _activeTimerRowIndex = index;
        });
        return;
      }
      if (inlineData == null) {
        return;
      }
    }

    final displayType = SettingsService.instance.getDisplayType();
    
    // If preference is 'Miniature', open inline directly, UNLESS forced to full screen
    if (displayType == 'Miniature' && !forceFullScreen) {
      _activateInlineTimer(InlineTimerData(
        remainingSeconds: duration,
        isRunning: true,
        durationInSeconds: inlineData?.durationInSeconds ?? duration,
        enableSound: SettingsService.instance.getSoundEnabled(),
        enableVibration: SettingsService.instance.getVibrationEnabled(),
      ));
      _activeTimerRowIndex = index;
      return;
    }

    _activeTimerRowIndex = index;

    // Determine entry transition duration
    // If maximizing (forceFullScreen coming from miniature), entry should be instant.
    // If initial open (Plein écran setting), entry should animate.
    final entryDuration = (forceFullScreen)
        ? Duration.zero
        : const Duration(milliseconds: 300);

    final route = PageRouteBuilder<InlineTimerData>(
      transitionDuration: entryDuration,
      reverseTransitionDuration: const Duration(milliseconds: 300), // Keep exit animation for Close
      pageBuilder: (context, animation, secondaryAnimation) => TimerPage(
        durationInSeconds: inlineData?.durationInSeconds ?? duration,
        storedDurationInSeconds: int.tryParse(_rows![index].rest) ?? 0,
        initialRemainingSeconds: inlineData?.remainingSeconds,
        enableSound: inlineData?.enableSound ?? SettingsService.instance.getSoundEnabled(),
        enableVibration: inlineData?.enableVibration ??
            SettingsService.instance.getVibrationEnabled(),
        autoStart: inlineData?.isRunning ?? true,
        isActiveTraining: true,
        onSave: (value) => _handleRestUpdate(index, value),
        onMinimize: _activateInlineTimer, // Handle instant minimize
      ),
      transitionsBuilder: (context, animation, secondaryAnimation, child) {
        // If instant, return child directly (or handle in duration)
        if (entryDuration == Duration.zero) return child;

        const begin = Offset(1.0, 0.0); // From Right
        const end = Offset.zero;
        const curve = Curves.easeInOut;

        var tween = Tween(begin: begin, end: end).chain(CurveTween(curve: curve));

        return SlideTransition(
          position: animation.drive(tween),
          child: child,
        );
      },
    );

    final result = await Navigator.of(context).push<InlineTimerData>(route);

    if (!mounted) return;
    if (result != null) {
      _activateInlineTimer(result);
    }
  }

  Future<void> _openFreeTimer({
    InlineTimerData? inlineData,
    bool forceFullScreen = false,
  }) async {
    if (_inlineTimerData != null && inlineData == null) {
      await _returnInlineToFullPage(_inlineTimerData!);
      return;
    }

    final defaultDuration = SettingsService.instance.getFreeTimerDuration();
    final duration = inlineData?.durationInSeconds ?? defaultDuration;
    final displayType = SettingsService.instance.getDisplayType();

    // If preference is 'Miniature', open inline directly, UNLESS forced to full screen
    if (displayType == 'Miniature' && !forceFullScreen) {
      _activeTimerRowIndex = null;
      _activateInlineTimer(InlineTimerData(
        remainingSeconds: inlineData?.remainingSeconds ?? duration,
        isRunning: inlineData?.isRunning ?? true,
        durationInSeconds: duration,
        enableSound: inlineData?.enableSound ?? SettingsService.instance.getSoundEnabled(),
        enableVibration: inlineData?.enableVibration ?? SettingsService.instance.getVibrationEnabled(),
      ));
      return;
    }

    _activeTimerRowIndex = null;

    final entryDuration = (forceFullScreen)
        ? Duration.zero
        : const Duration(milliseconds: 300);

    final route = PageRouteBuilder<InlineTimerData>(
      transitionDuration: entryDuration,
      reverseTransitionDuration: const Duration(milliseconds: 300), // Keep exit animation for Close
      pageBuilder: (context, animation, secondaryAnimation) => TimerPage(
        durationInSeconds: duration,
        storedDurationInSeconds: defaultDuration,
        initialRemainingSeconds: inlineData?.remainingSeconds,
        enableSound: inlineData?.enableSound ?? SettingsService.instance.getSoundEnabled(),
        enableVibration: inlineData?.enableVibration ?? SettingsService.instance.getVibrationEnabled(),
        autoStart: inlineData?.isRunning ?? true,
        isActiveTraining: true,
        saveButtonLabel: 'Mémoriser ce temps',
        onSave: (newDuration) async {
          await SettingsService.instance.saveFreeTimerDuration(newDuration);
        },
        onMinimize: _activateInlineTimer, // Handle instant minimize
      ),
      transitionsBuilder: (context, animation, secondaryAnimation, child) {
        if (entryDuration == Duration.zero) return child;

        const begin = Offset(1.0, 0.0); // From Right
        const end = Offset.zero;
        const curve = Curves.easeInOut;

        var tween = Tween(begin: begin, end: end).chain(CurveTween(curve: curve));

        return SlideTransition(
          position: animation.drive(tween),
          child: child,
        );
      },
    );

    final result = await Navigator.of(context).push<InlineTimerData>(route);

    if (!mounted) return;
    if (result != null) {
      _activateInlineTimer(result);
    }
  }

  Future<void> _handleNoteUpdate(int index, String note) async {
    if (_rows == null) return;

    setState(() {
      final oldRow = _rows![index];
      _rows![index] = oldRow.copyWith(
        note: note,
      );
    });

    try {
      await _programRepository.updateTrainingRow(_rows![index].id, note: note);
    } catch (e) {
      setState(() {
        _error = e.toString();
      });
    }
  }

  Future<void> _triggerVibration() async {
    const vibrationService = DeviceVibrationService();
    final hasVibrator = await vibrationService.hasVibrator();
    if (hasVibrator) {
      await vibrationService.vibrate();
    } else {
      await vibrationService.fallback();
    }
  }
  Future<void> _finishTraining() async {
    if (_rows == null) return;

    HapticFeedback.lightImpact();
    setState(() => _isFinishing = true);

    try {
      // Filter only completed rows
      final completedRowsData = _rows!.where((row) => _completedRows.contains(row.id)).toList();

      if (completedRowsData.isNotEmpty) {
        final userId = widget.supabase.auth.currentUser?.id;
        if (userId != null) {
          // Fetch previous stats for comparison BEFORE saving the new one
          // Wrap in try-catch so network errors here don't prevent finishing the workout
          Map<String, dynamic> previousStats;
          try {
            previousStats = await _programRepository
                .getPreviousSessionStats(
                  userId: userId,
                  trainingId: widget.training.id,
                )
                .timeout(const Duration(seconds: 3));
          } catch (e) {
            debugPrint('Failed to fetch previous stats: $e');
            previousStats = {
              'averageDuration': null,
              'lastVolume': null,
              'lastReps': null,
            };
          }

          final duration = DateTime.now().difference(_startTime ?? DateTime.now()).inMinutes;
          final displayDuration = duration > 0 ? duration : 1;

          // Calculate session count for this specific training
          final sessionCount = (widget.training.sessionCount ?? 0) + 1;
          
          // Calculate Statistics
          int totalReps = 0;
          double totalVolume = 0.0;

          for (final row in completedRowsData) {
              final repsList = row.repetitions;
              final weightsList = row.weights;
              
              for (int i = 0; i < repsList.length; i++) {
                  final reps = int.tryParse(repsList[i]) ?? 0;
                  final weight = double.tryParse(weightsList.length > i ? weightsList[i] : '0') ?? 0.0;
                  
                  totalReps += reps;
                  totalVolume += (reps * weight);
              }
          }
          
          final avgDuration = previousStats['averageDuration'] as int?;
          final prevVolume = previousStats['lastVolume'] as double?;
          final prevReps = previousStats['lastReps'] as int?;

          if (!mounted) return;

          final achievedGoalsList = <AchievedGoal>[];
          final List<String> achievedGoalExerciseIds = [];
          for (final r in completedRowsData) {
            if (_achievedGoals.contains(r.id)) {
               achievedGoalExerciseIds.add(r.id);
               final exercises = _exerciseSettings?['exercises'];
               if (exercises != null && exercises is Map) {
                 final setting = exercises[r.id];
                 if (setting != null && setting['goal'] != null) {
                    final goal = setting['goal'];
                    final target = (goal['target'] is num) ? (goal['target'] as num).toDouble() : double.tryParse(goal['target'].toString()) ?? 0;
                    achievedGoalsList.add(AchievedGoal(
                       exerciseName: r.exercise,
                       target: target,
                       type: goal['type'] as String,
                    ));
                 }
               }
            }
          }

          final now = DateTime.now().toUtc();
          bool savedSuccessfully = false;

          try {
            // Attempt to save to Supabase with a timeout
            await _programRepository.saveTrainingSession(
              userId: userId,
              trainingId: widget.training.id,
              completedRows: completedRowsData,
              duration: displayDuration,
              performedAt: now,
            ).timeout(const Duration(seconds: 4));

            // If we successfully saved the session, update templates and goals too
            await Future.wait(completedRowsData.map((row) => _programRepository.updateTrainingRow(
              row.id,
              repetitions: row.repetitions,
              weights: row.weights,
              efforts: row.efforts,
            ))).timeout(const Duration(seconds: 3));

            if (achievedGoalsList.isNotEmpty && _exerciseSettings != null) {
              bool settingsUpdated = false;
              final exercises = _exerciseSettings!['exercises'];
              if (exercises != null && exercises is Map) {
                for (final r in completedRowsData) {
                  if (_achievedGoals.contains(r.id)) {
                    final setting = exercises[r.id];
                    if (setting != null && setting['goal'] != null) {
                      setting['goal']['achieved'] = true;
                      settingsUpdated = true;
                    }
                  }
                }
              }
              if (settingsUpdated) {
                await _programRepository.updateDashboardPreferences(userId, _exerciseSettings!)
                    .timeout(const Duration(seconds: 3));
              }
            }
            savedSuccessfully = true;
          } catch (e) {
            debugPrint('Failed online save, queueing offline: $e');
            // If anything fails (network error, timeout), cache offline
            await OfflineSyncService.instance.queueSession(
              userId: userId,
              trainingId: widget.training.id,
              completedRows: completedRowsData,
              duration: displayDuration,
              performedAt: now,
              achievedGoalExerciseIds: achievedGoalExerciseIds,
            );
          }

          if (!mounted) return;

          setState(() => _isFinishing = false);

          if (!savedSuccessfully) {
            // Show toast/snackbar to notify user that it was saved offline
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Séance enregistrée localement. Elle sera synchronisée dès le retour d\'une connexion internet.',
                  style: TextStyle(fontFamily: 'Quicksand'),
                ),
                backgroundColor: Colors.orange,
                duration: Duration(seconds: 4),
              ),
            );
          }

          // Navigate to completion screen
          if (SettingsService.instance.getShowSummary()) {
            await Navigator.of(context).push(
              PageRouteBuilder(
                opaque: false, // Transparent background
                pageBuilder: (context, animation, secondaryAnimation) => SessionCompletedPage(
                  sessionCount: sessionCount,
                  durationMinutes: displayDuration,
                  totalVolume: totalVolume,
                  totalReps: totalReps,
                  averageDuration: avgDuration,
                  previousTotalVolume: prevVolume,
                  previousTotalReps: prevReps,
                  programId: widget.training.programId,
                  trainingId: widget.training.id,
                  supabase: widget.supabase,
                  authRepository: widget.authRepository,
                  biometricAuthService: widget.biometricAuthService,
                  achievedGoals: achievedGoalsList,
                ),
                transitionDuration: const Duration(milliseconds: 200),
                reverseTransitionDuration: const Duration(milliseconds: 200),
                transitionsBuilder: (context, animation, secondaryAnimation, child) {
                  return FadeTransition(opacity: animation, child: child);
                },
              ),
            );
          } else {
            _triggerVibration();
            if (mounted) {
              Navigator.of(context).pushAndRemoveUntil(
                PageRouteBuilder(
                  pageBuilder: (context, animation, secondaryAnimation) => MainPage(
                    supabase: widget.supabase,
                    authRepository: widget.authRepository,
                    biometricAuthService: widget.biometricAuthService,
                    initialProgramId: widget.training.programId,
                    initialTrainingId: widget.training.id,
                  ),
                  transitionDuration: Duration.zero,
                  reverseTransitionDuration: Duration.zero,
                ),
                (route) => false,
              );
            }
          }
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _isFinishing = false;
        });
      }
    }
  }

  final Set<String> _completedRows = {};
  final Set<String> _ignoredRows = {};

  bool _isRowCompleted(String rowId) => _completedRows.contains(rowId);

  bool _isRowIgnored(String rowId) => _ignoredRows.contains(rowId);

  bool _isRowProcessed(String rowId) => _isRowCompleted(rowId) || _isRowIgnored(rowId);

  void _evaluateGoalForCompletedRow(String rowId) {
    if (_exerciseSettings == null || _rows == null) return;

    final exercises = _exerciseSettings!['exercises'];
    if (exercises == null || exercises is! Map) return;

    final exerciseSetting = exercises[rowId];
    if (exerciseSetting == null || exerciseSetting['goal'] == null) return;

    final goal = exerciseSetting['goal'];
    if (goal['achieved'] == true) return; // Skip if already achieved in a previous session

    final String type = goal['type'];
    final double target = (goal['target'] is num) 
        ? (goal['target'] as num).toDouble() 
        : double.tryParse(goal['target'].toString()) ?? 0;

    if (target <= 0) return;

    final row = _rows!.firstWhere((r) => r.id == rowId, orElse: () => _rows!.first);
    if (row.id != rowId) return;

    List<double> weights = [];
    List<int> reps = [];

    for (int i = 0; i < row.weights.length; i++) {
      final w = double.tryParse(row.weights[i].replaceAll(',', '.'));
      if (w != null && w > 0) weights.add(w); // Ignore empty/0-weight for averages
    }
    for (int i = 0; i < row.repetitions.length; i++) {
      final r = int.tryParse(row.repetitions[i].replaceAll(',', '.'));
      if (r != null) reps.add(r);
    }

    double? value;
    switch (type) {
      case 'poids-maximum':
        if (weights.isNotEmpty) value = weights.reduce((a, b) => a > b ? a : b);
        break;
      case 'poids-moyen':
        if (weights.isNotEmpty) value = weights.reduce((a, b) => a + b) / weights.length;
        break;
      case 'poids-total':
        if (weights.isNotEmpty) value = weights.reduce((a, b) => a + b);
        break;
      case 'repetition-maximum':
        if (reps.isNotEmpty) value = reps.reduce((a, b) => a > b ? a : b).toDouble();
        break;
      case 'repetition-moyenne':
        if (reps.isNotEmpty) value = reps.reduce((a, b) => a + b) / reps.length;
        break;
      case 'repetitions-totales':
        if (reps.isNotEmpty) value = reps.reduce((a, b) => a + b).toDouble();
        break;
    }

    if (value != null && value >= target) {
      if (!_achievedGoals.contains(rowId)) {
        setState(() {
          _achievedGoals.add(rowId);
        });
      }
    } else {
      setState(() {
        _achievedGoals.remove(rowId);
      });
    }
  }

  Future<void> _completeRow(int index) async {
    if (_rows == null) return;

    final row = _rows![index];

    setState(() {
      if (_isRowCompleted(row.id)) {
        _completedRows.remove(row.id);
        _achievedGoals.remove(row.id);
        final item = _rows!.removeAt(index);
        final firstProcessedIndex =
            _rows!.indexWhere((element) => _isRowProcessed(element.id));

        if (firstProcessedIndex == -1) {
          _rows!.insert(0, item);
        } else {
          _rows!.insert(firstProcessedIndex, item);
        }
      } else {
        _completedRows.add(row.id);
        _ignoredRows.remove(row.id);
        final item = _rows!.removeAt(index);
        _rows!.add(item);
        
        // Evaluate the goal after marking as completed
        _evaluateGoalForCompletedRow(row.id);

        final nextActive = _rows!.cast<TrainingRow?>().firstWhere(
              (element) => element != null && !_isRowProcessed(element.id),
              orElse: () => null,
            );
        if (nextActive != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToRow(nextActive.id));
        }
      }
    });
  }

  void _ignoreRow(int index) {
    if (_rows == null) return;

    final row = _rows![index];

    setState(() {
      if (_isRowIgnored(row.id)) {
        _ignoredRows.remove(row.id);
        final item = _rows!.removeAt(index);
        final firstProcessedIndex =
            _rows!.indexWhere((element) => _isRowProcessed(element.id));

        if (firstProcessedIndex == -1) {
          _rows!.insert(0, item);
        } else {
          _rows!.insert(firstProcessedIndex, item);
        }
      } else {
        _ignoredRows.add(row.id);
        _completedRows.remove(row.id);
        final item = _rows!.removeAt(index);
        _rows!.add(item);
      }
    });
  }

  void _completeBlock(int startIndex, int count) {
    if (_rows == null) return;

    setState(() {
      final isCompleting = !_isRowCompleted(_rows![startIndex].id);
      final block = _rows!.sublist(startIndex, startIndex + count);

      for (final row in block) {
        if (isCompleting) {
          _completedRows.add(row.id);
          _ignoredRows.remove(row.id);
        } else {
          _completedRows.remove(row.id);
        }
      }

      _rows!.removeRange(startIndex, startIndex + count);

      if (isCompleting) {
        _rows!.addAll(block);
        final nextActive = _rows!.cast<TrainingRow?>().firstWhere(
              (element) => element != null && !_isRowProcessed(element.id),
              orElse: () => null,
            );
        if (nextActive != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToRow(nextActive.id));
        }
      } else {
        final firstProcessedIndex =
            _rows!.indexWhere((element) => _isRowProcessed(element.id));

        if (firstProcessedIndex == -1) {
          _rows!.insertAll(0, block);
        } else {
          _rows!.insertAll(firstProcessedIndex, block);
        }
      }
    });
  }

  void _ignoreBlock(int startIndex, int count) {
    if (_rows == null) return;

    setState(() {
      final isIgnoring = !_isRowIgnored(_rows![startIndex].id);
      final block = _rows!.sublist(startIndex, startIndex + count);

      for (final row in block) {
        if (isIgnoring) {
          _ignoredRows.add(row.id);
          _completedRows.remove(row.id);
        } else {
          _ignoredRows.remove(row.id);
        }
      }

      _rows!.removeRange(startIndex, startIndex + count);

      if (isIgnoring) {
        _rows!.addAll(block);
      } else {
        final firstProcessedIndex =
            _rows!.indexWhere((element) => _isRowProcessed(element.id));

        if (firstProcessedIndex == -1) {
          _rows!.insertAll(0, block);
        } else {
          _rows!.insertAll(firstProcessedIndex, block);
        }
      }
    });
  }
  
  int _getGroupEndIndex(List<TrainingRow> rows, int startIndex) {
    final startRow = rows[startIndex];
    if (startRow.supersetId == null || !SettingsService.instance.getShowSuperset()) return startIndex;
    
    int currentIndex = startIndex;
    while (currentIndex + 1 < rows.length && 
           rows[currentIndex + 1].supersetId == startRow.supersetId) {
      currentIndex++;
    }
    if (currentIndex == startIndex) return startIndex;
    final block = rows.sublist(startIndex, currentIndex + 1);
    final hasLocked = block.any((r) => r.locked);
    final hasUnlocked = block.any((r) => !r.locked);
    if (hasLocked && hasUnlocked) return startIndex;
    return currentIndex;
  }

  void _moveBlockDown(int startIndex) {
    if (_rows == null) return;
    final endIndex = _getGroupEndIndex(_rows!, startIndex);
    
    if (endIndex >= _rows!.length - 1) return;
    
    // Find next block
    final nextBlockStartIndex = endIndex + 1;
    final nextBlockEndIndex = _getGroupEndIndex(_rows!, nextBlockStartIndex);
    
    setState(() {
      final block1 = _rows!.sublist(startIndex, endIndex + 1);
      final block2 = _rows!.sublist(nextBlockStartIndex, nextBlockEndIndex + 1);
      
      _rows!.replaceRange(startIndex, nextBlockEndIndex + 1, [...block2, ...block1]);
    });
  }

  @override
  Widget build(BuildContext context) {
    final allProcessed = _rows != null &&
        _rows!.every((row) => _isRowProcessed(row.id) || row.locked);
    final mediaQuery = MediaQuery.of(context);
    final inlineTimerWidth = mediaQuery.size.width - 40;

    return GliftPageLayout(
      resizeToAvoidBottomInset: false,
      scrollable: false, // Ensure ListView handles scrolling directly
      header: Row(
        children: [
          GestureDetector(
            onTap: () async {
              final shouldExit = await showFadeDialog<bool>(
                context: context,
                builder: (context) => const ExitTrainingModal(),
              );
              
              if (shouldExit == true && context.mounted) {
                Navigator.of(context).pop();
              }
            },
            child: Container(
              width: 42,
              height: 42,
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.chevron_left, color: GliftColors.brandPrimary),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Entraînement',
                  style: GoogleFonts.quicksand(
                    fontSize: 14,
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                    height: 1.86,
                  ),
                ),
                Text(
                  widget.training.name,
                  style: GoogleFonts.quicksand(
                    fontSize: 16,
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    height: 1.62,
                  ),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          GestureDetector(
            onTap: () {
              HapticFeedback.lightImpact();
              if (_inlineTimerData != null) {
                _returnInlineToFullPage(_inlineTimerData!);
              } else {
                _openFreeTimer();
              }
            },
            child: Container(
              width: 42,
              height: 42,
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
              ),
              child: Center(
                child: SvgPicture.asset(
                  _inlineTimerData != null
                      ? 'assets/icons/timer_on.svg'
                      : 'assets/icons/timer_libre.svg',
                  colorMapper: GliftColors.svgColorMapperFor(_inlineTimerData != null
                      ? 'assets/icons/timer_on.svg'
                      : 'assets/icons/timer_libre.svg'),
                  width: 24,
                  height: 24,
                ),
              ),
            ),
          ),
        ],
      ),

      padding: EdgeInsets.zero,
      overlay: (_inlineTimerData != null || _isFinishing)
          ? Stack(
              children: [
                if (_inlineTimerData != null)
                  Positioned(
                    left: (mediaQuery.size.width - inlineTimerWidth) / 2,
                    top: _inlineTimerTop ?? _defaultInlineTop(mediaQuery),
                    child: _InlineRestTimer(
                      width: inlineTimerWidth,
                      data: _inlineTimerData!,
                      onClose: _closeInlineTimer,
                      onDrag: _updateInlineTimerTop,
                      onDragEnd: _snapInlineTimer,
                      onReturnToFull: _returnInlineToFullPage,
                    ),
                  ),
                if (_isFinishing)
                  Positioned.fill(
                    child: Container(
                      color: GliftColors.navyDeep.withValues(alpha: 0.6),
                      child: const Center(
                        child: GliftLoader(),
                      ),
                    ),
                  ),
              ],
            )
          : null,
      child: Stack(
        children: [
          GestureDetector(
            onTap: _closeKeypad,
            behavior: HitTestBehavior.translucent,
            child: _buildBody(allProcessed),
          ),
          if (allProcessed) ...[
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: IgnorePointer(
                child: Container(
                  height: 150,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      colors: [
                        GliftColors.navyDeep.withValues(alpha: 0.549),
                        GliftColors.navyDeep.withValues(alpha: 0),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (!_isFinishing)
              Positioned(
                left: 0,
                right: 0,
                bottom: 30,
                child: Center(
                  child: _FinishButton(onTap: _finishTraining),
                ),
              ),
          ],
          if (_currentInputHandler != null)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: NumericKeypad(
                onNumber: _currentInputHandler!,
                onBackspace: _currentBackspaceHandler!,
                onDecimal: _currentDecimalHandler!,
                onClose: _closeKeypad,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBody(bool allProcessed) {
    if (_isLoading) {
      return const GliftLoader();
    }

    if (_error != null) {
      return Center(child: Text('Erreur: $_error', style: const TextStyle(color: Colors.red)));
    }

    if (_rows == null || _rows!.isEmpty) {
      return Center(
        child: Text(
          'Aucun exercice dans cet entraînement',
          style: GoogleFonts.quicksand(
            fontSize: 16,
            color: GliftTheme.title,
          ),
        ),
      );
    }

    final activeRows = _rows!.where((row) => !_isRowProcessed(row.id)).toList();
    final completedRows = _rows!.where((row) => _isRowProcessed(row.id)).toList();
    final hasCompletedRows = completedRows.isNotEmpty;
    final hasActiveRows = activeRows.isNotEmpty;

    final lastActiveRowIds = <String>{};
    if (activeRows.isNotEmpty) {
      final lastActiveRow = activeRows.last;
      if (lastActiveRow.supersetId != null && SettingsService.instance.getShowSuperset()) {
        final lastSupersetId = lastActiveRow.supersetId;
        final matchingRows = activeRows.where((row) => row.supersetId == lastSupersetId).toList();
        final hasLocked = matchingRows.any((r) => r.locked);
        final hasUnlocked = matchingRows.any((r) => !r.locked);
        if (matchingRows.length >= 2 && !(hasLocked && hasUnlocked)) {
          lastActiveRowIds.addAll(
            matchingRows.map((row) => row.id),
          );
        } else {
          lastActiveRowIds.add(lastActiveRow.id);
        }
      } else {
        lastActiveRowIds.add(lastActiveRow.id);
      }
    }

    List<Widget> buildRowItems(List<TrainingRow> rowSubset, {required bool isActiveSubset}) {
      final items = <Widget>[];
      int i = 0;
      while (i < rowSubset.length) {
        final row = rowSubset[i];
        final rowIndex = _rows!.indexOf(row);

        if (row.supersetId != null && SettingsService.instance.getShowSuperset()) {
          final group = <TrainingRow>[row];
          int j = i + 1;
          while (j < rowSubset.length && rowSubset[j].supersetId == row.supersetId) {
            group.add(rowSubset[j]);
            j++;
          }

          final hasLocked = group.any((r) => r.locked);
          final hasUnlocked = group.any((r) => !r.locked);

          if (group.length >= 2 && !(hasLocked && hasUnlocked)) {
            final isCompleted = _isRowCompleted(row.id);
            final isIgnored = _isRowIgnored(row.id);
            // Check if it is effectively the last block
            final isLast = rowIndex + group.length >= _rows!.length ||
                (isActiveSubset && group.any((r) => lastActiveRowIds.contains(r.id)));
            final isLocked = hasLocked;

            items.add(KeyedSubtree(
              key: _exerciseItemKeys.putIfAbsent(group.first.id, () => GlobalKey()),
              child: SupersetGroupCard(
              isCompleted: isCompleted,
              isIgnored: isIgnored,
              isLast: isLast,
              isLocked: isLocked,
              onComplete: () => _completeBlock(rowIndex, group.length),
              onIgnore: () => _ignoreBlock(rowIndex, group.length),
              onMoveDown: () => _moveBlockDown(rowIndex),
              children: group.map((r) {
                final rIndex = _rows!.indexOf(r);
                return _ActiveExerciseCard(
                  key: ValueKey(r.id),
                  index: rIndex,
                  row: r,
                  onFocus: _handleFocus,
                  initialCompletedSets:
                      _setCompletionStates[r.id] ?? List<bool>.filled(r.series, false),
                  onSetCompletionChanged: (completedSets) {
                    setState(() {
                      _setCompletionStates[r.id] = List<bool>.from(completedSets);
                    });
                  },
                  isLast: rIndex == _rows!.length - 1 ||
                      (isActiveSubset && lastActiveRowIds.contains(r.id)),
                  isCompleted: _isRowCompleted(r.id),
                  isIgnored: _isRowIgnored(r.id),
                  onMoveDown: () {},
                  onComplete: () {},
                  onIgnore: () {},
                  onUpdate: (reps, weights, efforts) =>
                      _handleRowUpdate(rIndex, reps, weights, efforts),
                  onRestUpdate: (newDuration) => _handleRestUpdate(rIndex, newDuration),
                  onNoteUpdate: (note) => _handleNoteUpdate(rIndex, note),
                  onMaterialUpdate: (material) => _handleMaterialUpdate(rIndex, material),
                  onOpenTimer: (idx, duration) => _openTimerForRow(idx, duration),
                  onAutoTriggerTimer: (idx, duration) => 
                      _openTimerForRow(idx, duration, autoTrigger: true),
                  onCloseTimer: _closeInlineTimer,
                  showDecoration: false,
                  showActions: false,
                  showTimer: group.indexOf(r) == 0 && _showRepos,
                  showEffort: _showEffort,
                  showMaterial: _showMaterial,
                  showSuivi: group.indexOf(r) == group.length - 1,
                  activeFocusId: _activeFocusId,
                );
              }).toList(),
            )));
            i = j;
            continue;
          }
        }

        {
          items.add(KeyedSubtree(
            key: _exerciseItemKeys.putIfAbsent(row.id, () => GlobalKey()),
            child: _ActiveExerciseCard(
            key: ValueKey(row.id),
            index: rowIndex,
            row: row,
            onFocus: _handleFocus,
            initialCompletedSets:
                _setCompletionStates[row.id] ?? List<bool>.filled(row.series, false),
            onSetCompletionChanged: (completedSets) {
              setState(() {
                _setCompletionStates[row.id] = List<bool>.from(completedSets);
              });
            },
            isLast: rowIndex == _rows!.length - 1 ||
                (isActiveSubset && lastActiveRowIds.contains(row.id)),
            isCompleted: _isRowCompleted(row.id),
            isIgnored: _isRowIgnored(row.id),
            onMoveDown: () => _moveRowDown(rowIndex),
            onComplete: () => _completeRow(rowIndex),
            onIgnore: () => _ignoreRow(rowIndex),
            onUpdate: (reps, weights, efforts) =>
                _handleRowUpdate(rowIndex, reps, weights, efforts),
            onRestUpdate: (newDuration) => _handleRestUpdate(rowIndex, newDuration),
            onNoteUpdate: (note) => _handleNoteUpdate(rowIndex, note),
            onMaterialUpdate: (material) => _handleMaterialUpdate(rowIndex, material),
            onOpenTimer: (rowIndex, duration) => _openTimerForRow(rowIndex, duration),
            onAutoTriggerTimer: (rowIndex, duration) => 
                _openTimerForRow(rowIndex, duration, autoTrigger: true),
            onCloseTimer: _closeInlineTimer,
            showDecoration: true,
            showActions: true,
            showTimer: _showRepos,
            showEffort: _showEffort,
            showMaterial: _showMaterial,
            activeFocusId: _activeFocusId,
          )));
          i++;
        }
      }
      return items;
    }

    final items = <Widget>[];

    items.addAll(buildRowItems(activeRows, isActiveSubset: true));

    if (hasCompletedRows && hasActiveRows) {
      items.add(const _CompletedExercisesSeparator());
    }

    items.addAll(buildRowItems(completedRows, isActiveSubset: false));

    final mediaQuery = MediaQuery.of(context);
    final bottomPadding = _currentInputHandler != null
        ? mediaQuery.size.height * 0.8 // Massive padding to ensure we can scroll anything to top
        : (allProcessed ? 160.0 : 20.0);

    return ListView.builder(
      // controller: _scrollController, // Removed explicit controller to allow NestedScrollView to handle it
      padding: EdgeInsets.fromLTRB(20, 20, 20, bottomPadding),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final child = items[index];
        return _TrainingListItem(
          isLastItem: index == items.length - 1,
          child: child,
        );
      },
    );
  }


}

class _TrainingListItem extends StatelessWidget {
  const _TrainingListItem({required this.child, required this.isLastItem});

  final Widget child;
  final bool isLastItem;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: isLastItem ? 0 : 20),
      child: child,
    );
  }
}

class _CompletedExercisesSeparator extends StatelessWidget {
  const _CompletedExercisesSeparator();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Container(
            height: 1,
            color: GliftColors.borderSoft,
          ),
        ),
        const SizedBox(width: 10),
        Text(
          'Exercices terminés',
          style: GoogleFonts.quicksand(
            fontSize: 14,
            color: GliftColors.greyMedium,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Container(
            height: 1,
            color: GliftColors.borderSoft,
          ),
        ),
      ],
    );
  }
}

class _ActiveExerciseCard extends StatefulWidget {
  const _ActiveExerciseCard({
    super.key,
    required this.index,
    required this.row,
    required this.onFocus,
    required this.initialCompletedSets,
    required this.onSetCompletionChanged,
    required this.isLast,
    required this.isCompleted,
    required this.isIgnored,
    required this.onMoveDown,
    required this.onComplete,
    required this.onIgnore,
    required this.onUpdate,
    required this.onRestUpdate,
    required this.onNoteUpdate,
    required this.onMaterialUpdate,
    required this.onOpenTimer,
    required this.onAutoTriggerTimer,
    required this.onCloseTimer,
    required this.activeFocusId,
    this.showDecoration = true,
    this.showActions = true,
    this.showTimer = true,
    this.showEffort = true,
    this.showMaterial = true,
    this.showSuivi = true,
  });

  final int index;
  final TrainingRow row;
  final ValueNotifier<String?> activeFocusId;
  final Function({
    required ValueChanged<String> onInput,
    required VoidCallback onBackspace,
    required VoidCallback onDecimal,
    required VoidCallback onClose,
    required BuildContext focusContext,
  }) onFocus;
  final List<bool> initialCompletedSets;
  final ValueChanged<List<bool>> onSetCompletionChanged;
  final bool isLast;
  final bool isCompleted;
  final bool isIgnored;
  final VoidCallback onMoveDown;
  final VoidCallback onComplete;
  final VoidCallback onIgnore;
  final Future<void> Function(List<String>, List<String>, List<String>) onUpdate;
  final Future<void> Function(int) onRestUpdate;
  final Future<void> Function(String) onNoteUpdate;
  final Future<void> Function(String) onMaterialUpdate;
  final Future<void> Function(int index, int duration) onOpenTimer;
  final Future<void> Function(int index, int duration) onAutoTriggerTimer;
  final VoidCallback onCloseTimer;
  final bool showDecoration;
  final bool showActions;
  final bool showTimer;
  final bool showEffort;
  final bool showMaterial;
  final bool showSuivi;

  @override
  State<_ActiveExerciseCard> createState() => _ActiveExerciseCardState();
}

class _InlineRestTimer extends StatefulWidget {
  const _InlineRestTimer({
    required this.data,
    required this.width,
    required this.onClose,
    required this.onDrag,
    required this.onDragEnd,
    required this.onReturnToFull,
  });

  static const double height = 156;

  final double width;
  final InlineTimerData data;
  final VoidCallback onClose;
  final ValueChanged<double> onDrag;
  final GestureDragEndCallback onDragEnd;
  final ValueChanged<InlineTimerData> onReturnToFull;

  @override
  State<_InlineRestTimer> createState() => _InlineRestTimerState();
}

class _InlineRestTimerState extends State<_InlineRestTimer> with WidgetsBindingObserver {
  late int _remainingSeconds;
  late bool _isRunning;
  Timer? _timer;
  DateTime? _endTime;
  bool _isCompleting = false;

  late final TimerAlertService _alertService;
  late final VibrationService _vibrationService;

  @override
  void initState() {
    super.initState();
    _remainingSeconds = widget.data.remainingSeconds;
    _isRunning = widget.data.isRunning;
    _alertService = NotificationService.instance;
    _vibrationService = const DeviceVibrationService();

    WidgetsBinding.instance.addObserver(this);

    if (_isRunning) {
      _startTimer();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _alertService.cancelTimerNotification();
      if (_isRunning && _endTime != null) {
        final now = DateTime.now();
        final diff = _endTime!.difference(now).inSeconds;
        setState(() {
          _remainingSeconds = diff > 0 ? diff : 0;
        });
        if (_remainingSeconds <= 0 && _timer != null) {
           _timer?.cancel();
           _timer = null;
           _onTimerCompleted();
        }
      }
    } else if ((state == AppLifecycleState.paused || state == AppLifecycleState.inactive) && _isRunning && _endTime != null) {
      if (widget.data.enableSound || widget.data.enableVibration) {
        _alertService.scheduleTimerNotification(scheduledTime: _endTime!);
      }
    }
  }

  @override
  void didUpdateWidget(_InlineRestTimer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.data != oldWidget.data) {
      _timer?.cancel();
      _timer = null;
      _endTime = null;
      _alertService.cancelTimerNotification();
      setState(() {
        _isCompleting = false;
        _remainingSeconds = widget.data.remainingSeconds;
        _isRunning = widget.data.isRunning;
      });
      if (_isRunning) {
        _startTimer();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  void _startTimer() {
    if (_timer != null) return;
    if (_remainingSeconds <= 0) {
      setState(() {
        _isRunning = false;
      });
      return;
    }

    setState(() {
      _isRunning = true;
      _isCompleting = false;
      _endTime = DateTime.now().add(Duration(seconds: _remainingSeconds));
    });

    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_endTime != null) {
        final now = DateTime.now();
        final diff = _endTime!.difference(now).inSeconds;
        
        if (diff > 0) {
          setState(() {
            _remainingSeconds = diff;
          });
        } else {
          setState(() {
            _remainingSeconds = 0;
          });
          timer.cancel();
          _timer = null;
          _onTimerCompleted();
        }
      }
    });
  }

  void _pauseTimer() {
    _timer?.cancel();
    _timer = null;
    _endTime = null;
    _alertService.cancelTimerNotification();
    setState(() {
      _isRunning = false;
      _isCompleting = false;
    });
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
    _endTime = null;
    _alertService.cancelTimerNotification();
    setState(() {
      _isRunning = false;
      _isCompleting = false;
      _remainingSeconds = widget.data.durationInSeconds;
    });
  }

  Future<void> _onTimerCompleted() async {
    _timer?.cancel();
    _timer = null;
    _endTime = null;
    _alertService.cancelTimerNotification();
    setState(() {
      _isRunning = false;
      _remainingSeconds = 0;
    });

    if (widget.data.enableVibration) {
      final hasVibrator = await _vibrationService.hasVibrator();
      if (hasVibrator) {
        await _vibrationService.vibrate();
      } else {
        await _vibrationService.fallback();
      }
    }

    if (widget.data.enableSound) {
      await _alertService.playSound();
    }

    if (mounted) {
      setState(() {
        _isCompleting = true;
      });
    }
  }

  Future<void> _handleCheckmarkAnimationComplete() async {
    await Future.delayed(const Duration(milliseconds: 1400));
    if (!mounted) return;
    if (_isCompleting && !_isRunning && _remainingSeconds == 0) {
      if (SettingsService.instance.getAutoCloseEnabled()) {
        widget.onClose();
      } else {
        setState(() {
          _isCompleting = false;
          _remainingSeconds = widget.data.durationInSeconds;
        });
      }
    }
  }

  InlineTimerData _currentData() {
    return InlineTimerData(
      remainingSeconds: _remainingSeconds,
      isRunning: _isRunning,
      durationInSeconds: widget.data.durationInSeconds,
      enableSound: widget.data.enableSound,
      enableVibration: widget.data.enableVibration,
    );
  }

  TextStyle get _timerTextStyle => GoogleFonts.quicksand(
        color: GliftColors.brandStrong,
        fontSize: 60,
        fontWeight: FontWeight.w600,
        height: 1.0,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  Widget _buildTimeSegment(String value) {
    final displayValue = value.padLeft(2, '0');

    return SizedBox(
      width: 80,
      child: Text(
        displayValue,
        textAlign: TextAlign.center,
        textWidthBasis: TextWidthBasis.parent,
        style: _timerTextStyle,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final minutes = (_remainingSeconds ~/ 60).toString().padLeft(2, '0');
    final seconds = (_remainingSeconds % 60).toString().padLeft(2, '0');

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragUpdate: (details) => widget.onDrag(details.delta.dy),
      onVerticalDragEnd: widget.onDragEnd,
      child: Container(
        width: widget.width,
        height: _InlineRestTimer.height,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: const Color(0x33FFFFFF)),
          boxShadow: const [
            BoxShadow(
              color: Color(0x1A011E30),
              blurRadius: 18,
              offset: Offset(0, 12),
            ),
          ],
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            AnimatedOpacity(
              duration: const Duration(milliseconds: 300),
              opacity: _isCompleting ? 0.3 : 1.0,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => widget.onReturnToFull(_currentData()),
                        child: SizedBox(
                          width: 34,
                          height: 34,
                          child: Center(
                            child: SvgPicture.asset(
                              'assets/icons/screen_big.svg',
                              colorMapper: GliftColors.iconColorMapper,
                              width: 30,
                              height: 30,
                            ),
                          ),
                        ),
                      ),
                      const Spacer(),
                      GestureDetector(
                        onTap: () {
                          _stopTimer();
                          widget.onClose();
                        },
                        behavior: HitTestBehavior.opaque,
                        child: SizedBox(
                          width: 36,
                          height: 36,
                          child: Center(
                            child: SvgPicture.asset(
                              'assets/icons/close.svg',
                              colorMapper: GliftColors.iconColorMapper,
                              width: 30,
                              height: 30,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Center(
                    child: SizedBox(
                      height: 72,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          _buildTimeSegment(minutes),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            child: Text(
                              ':',
                              style: _timerTextStyle,
                              textAlign: TextAlign.center,
                            ),
                          ),
                          _buildTimeSegment(seconds),
                          const SizedBox(width: 16),
                          GestureDetector(
                            onTap: _isRunning ? _pauseTimer : null,
                            behavior: HitTestBehavior.opaque,
                            child: SizedBox(
                              width: 44,
                              height: 44,
                              child: Center(
                                child: SvgPicture.asset(
                                  'assets/icons/pause.svg',
                                  colorMapper: GliftColors.iconColorMapper,
                                  width: 38,
                                  height: 38,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          GestureDetector(
                            onTap: _isRunning ? _stopTimer : _startTimer,
                            behavior: HitTestBehavior.opaque,
                            child: SizedBox(
                              width: 44,
                              height: 44,
                              child: Center(
                                child: SvgPicture.asset(
                                  _isRunning ? 'assets/icons/stop.svg' : 'assets/icons/play.svg',
                                  colorMapper: GliftColors.svgColorMapperFor(_isRunning ? 'assets/icons/stop.svg' : 'assets/icons/play.svg'),
                                  width: 38,
                                  height: 38,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (_isCompleting)
              AnimatedCheckmark(
                size: 70,
                onAnimationComplete: _handleCheckmarkAnimationComplete,
              ),
          ],
        ),
      ),
    );
  }
}

class _ActiveExerciseCardState extends State<_ActiveExerciseCard> with AutomaticKeepAliveClientMixin {
  List<_EffortState> _effortStates = []; // Initialized locally
  late List<String> _repetitions;
  late List<String> _weights;
  late List<bool> _completedSets;
  
  int? _activeRepsIndex;
  int? _activeWeightIndex;
  String _editingWeightText = '';
  bool _isFirstInput = true;
  bool _isCompleting = false;
  bool _isIgnoring = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _effortStates = List<_EffortState>.generate(
      widget.row.series,
      (index) => index < widget.row.efforts.length
          ? _effortValueToState(widget.row.efforts[index])
          : _EffortState.neutral,
    );
    _repetitions = List<String>.from(widget.row.repetitions);
    _weights = List<String>.from(widget.row.weights);
    _completedSets = _normalizedCompletion(widget.initialCompletedSets);
    
    // Listen for focus changes to clear local state if another cell is focused
    widget.activeFocusId.addListener(_handleFocusChange);
  }
  
  @override
  void dispose() {
    widget.activeFocusId.removeListener(_handleFocusChange);
    super.dispose();
  }
  
  void _handleFocusChange() {
    // If the global focus ID is null or belongs to another cell, clear our local focus
    if (widget.activeFocusId.value == null || !widget.activeFocusId.value!.startsWith('${widget.row.id}_')) {
       if (_activeRepsIndex != null || _activeWeightIndex != null) {
          setState(() {
            _activeRepsIndex = null;
            _activeWeightIndex = null;
          });
       }
    } else {
       // It belongs to THIS row. But is it one of OUR cells?
       // Format: rowid_type_index
       final parts = widget.activeFocusId.value!.split('_');
       if (parts.length >= 3) {
         final type = parts[1];
         final index = int.tryParse(parts[2]);
         
         if (index != null) {
           // If the active focus is NOT the one we currently have locally, update local
           if (type == 'reps') {
             if (_activeRepsIndex != index) {
                setState(() {
                  _activeRepsIndex = index; // Should be set by activateCell, but just in case
                  _activeWeightIndex = null;
                });
             }
           } else {
             if (_activeWeightIndex != index) {
                setState(() {
                   _activeWeightIndex = index;
                   _activeRepsIndex = null;
                });
             }
           }
         }
       }
    }
  }

  List<bool> _normalizedCompletion(List<bool> values) {
    if (values.length >= widget.row.series) {
      return values.take(widget.row.series).toList();
    }

    return List<bool>.from(values)
      ..addAll(List<bool>.filled(widget.row.series - values.length, false));
  }

  @override
  void didUpdateWidget(covariant _ActiveExerciseCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialCompletedSets != widget.initialCompletedSets ||
        oldWidget.row.series != widget.row.series) {
      _completedSets = _normalizedCompletion(widget.initialCompletedSets);
    }
    
    if (oldWidget.row != widget.row) {
      setState(() {
        _repetitions = List<String>.from(widget.row.repetitions);
        _weights = List<String>.from(widget.row.weights);
        _effortStates = List<_EffortState>.generate(
          widget.row.series,
          (index) => index < widget.row.efforts.length
              ? _effortValueToState(widget.row.efforts[index])
              : _EffortState.neutral,
        );
      });
    }
  }

  _EffortState _effortValueToState(String? value) {
    switch (value) {
      case 'trop facile':
      case 'positive':
        return _EffortState.positive;
      case 'trop dur':
      case 'negative':
        return _EffortState.negative;
      default:
        return _EffortState.neutral;
    }
  }

  String _effortStateToValue(_EffortState state) {
    return switch (state) {
      _EffortState.neutral => 'parfait',
      _EffortState.positive => 'trop facile',
      _EffortState.negative => 'trop dur',
    };
  }

  List<String> _effortsAsStrings() =>
      _effortStates.map((state) => _effortStateToValue(state)).toList();

  void _activateCell(BuildContext focusContext, int index, String type) {
    // Generate unique ID for this cell
    final uniqueId = '${widget.row.id}_${type}_$index';
    
    // Notify everyone (including ourselves via listener, but we set local first for responsiveness)
    widget.activeFocusId.value = uniqueId;
    
    setState(() {
      if (type == 'reps') {
        _activeRepsIndex = index;
        _activeWeightIndex = null;
      } else {
        _activeRepsIndex = null;
        _activeWeightIndex = index;
        final rawW = index < _weights.length ? _weights[index] : '-';
        _editingWeightText = WeightUtils.formatWeightForDisplay(
          rawW,
          SettingsService.instance.weightUnitNotifier.value,
        );
      }
      _isFirstInput = true;
    });

    widget.onFocus(
      onInput: (value) => _handleInput(index, type, value),
      onBackspace: () => _handleBackspace(index, type),
      onDecimal: () => _handleInput(index, type, '.'),
      onClose: () => _handleClose(index, type),
      focusContext: focusContext,
    );
  }

  void _handleInput(int index, String type, String value) {
    setState(() {
      if (type == 'reps') {
        if (index >= _repetitions.length) {
          _repetitions.addAll(List.filled(index - _repetitions.length + 1, '-'));
        }
        String current = _repetitions[index];
        if (_isFirstInput) {
          current = '';
          _isFirstInput = false;
        } else if (current == '-') {
          current = '';
        }
        if (value == '.' && current.contains('.')) return;
        _repetitions[index] = current + value;
      } else {
        if (index >= _weights.length) {
          _weights.addAll(List.filled(index - _weights.length + 1, '-'));
        }
        String current = _editingWeightText;
        if (_isFirstInput) {
          current = '';
          _isFirstInput = false;
        } else if (current == '-') {
          current = '';
        }
        if (value == '.' && current.contains('.')) return;
        _editingWeightText = current + value;
        _weights[index] = WeightUtils.parseWeightInputToKg(
          _editingWeightText,
          SettingsService.instance.weightUnitNotifier.value,
        );
      }
      
      if (index < _effortStates.length) {
        _effortStates[index] = _EffortState.neutral;
      }
    });

    widget.onUpdate(_repetitions, _weights, _effortsAsStrings());
  }

  void _handleBackspace(int index, String type) {
    setState(() {
      if (type == 'reps') {
        if (index < _repetitions.length) {
          String current = _repetitions[index];
          if (current != '-' && current.isNotEmpty) {
            _repetitions[index] = current.substring(0, current.length - 1);
            if (_repetitions[index].isEmpty) _repetitions[index] = '-';
          }
        }
      } else {
        if (index < _weights.length) {
          String current = _editingWeightText;
          if (current != '-' && current.isNotEmpty) {
            _editingWeightText = current.substring(0, current.length - 1);
            if (_editingWeightText.isEmpty) _editingWeightText = '-';
            _weights[index] = WeightUtils.parseWeightInputToKg(
              _editingWeightText,
              SettingsService.instance.weightUnitNotifier.value,
            );
          }
        }
      }
      
      if (index < _effortStates.length) {
        _effortStates[index] = _EffortState.neutral;
      }
    });

    widget.onUpdate(_repetitions, _weights, _effortsAsStrings());
  }

  Future<void> _handleClose(int index, String type) async {
    // Determine the unique ID for the *next* logical cell or just clear?
    // User requested: "Quand je ferme le clavier, ça doit également déslectionner la cellule"
    // So we just clear everything.
    
    if (mounted) {
      setState(() {
        _activeRepsIndex = null;
        _activeWeightIndex = null;
      });
      // Also clear global focus (handled by onFocus callback in parent? 
      // The parent callback sets _currentInputHandler to null, which is good.
      // But we should also clear the notifier if we initiated the close.
      // Actually parent's _closeKeypad does reset the notifier.
      // We don't have direct access to parent's _closeKeypad here, 
      // but 'widget.onFocus' callback's 'onClose' usually triggers parent logic.
    }

    // Notify parent to persist updates
    await widget.onUpdate(_repetitions, _weights, _effortsAsStrings());
  }

  void _toggleSetCompletion(int index) {
    HapticFeedback.lightImpact();
    setState(() {
      _completedSets[index] = !_completedSets[index];
    });

    widget.onSetCompletionChanged(List<bool>.from(_completedSets));

    // Auto-trigger timer if completing a set (not unchecking) and not the last set
    final isNowCompleted = _completedSets[index];
    final isLastSet = index == widget.row.series - 1;
    
    if (isNowCompleted && !isLastSet) {
      final duration = int.tryParse(widget.row.rest) ?? 0;
      final autoTrigger = SettingsService.instance.getAutoTriggerEnabled();
      if (duration > 0 && autoTrigger) {
        widget.onAutoTriggerTimer(widget.index, duration);
      }
    } else if (isNowCompleted && isLastSet) {
      widget.onCloseTimer();
    }
  }

  Future<void> _launchVideoUrl() async {
    if (widget.row.videoUrl == null || widget.row.videoUrl!.isEmpty) return;

    final uri = Uri.parse(widget.row.videoUrl!);

    final launchedInApp =
        await launchUrl(uri, mode: LaunchMode.inAppBrowserView);

    if (!launchedInApp) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  void _showNoteModal() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: GliftTheme.barrierColor,
      builder: (context) => NoteModal(
        initialNote: widget.row.note,
        initialMaterial: widget.row.material,
        onSave: widget.onNoteUpdate,
        onSaveMaterial: widget.onMaterialUpdate,
        showMaterial: widget.showMaterial,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final hasRest = widget.row.rest.isNotEmpty && widget.row.rest != '0';
    final hasNote = widget.row.note != null &&
        widget.row.note!.isNotEmpty &&
        SettingsService.instance.getShowNotes();
    final hasLink = widget.row.videoUrl != null &&
        widget.row.videoUrl!.isNotEmpty &&
        SettingsService.instance.getShowLinks();
    final effectiveIsCompleted = widget.isCompleted || _isCompleting;
    final effectiveIsIgnored = widget.isIgnored || _isIgnoring;
    final isLocked = widget.row.locked;

    final headerContent = Row(
      children: [
        Expanded(
          child: hasLink
              ? GestureDetector(
                  onTap: isLocked ? null : _launchVideoUrl,
                  child: Text(
                    widget.row.exercise.trim().isEmpty ? "Exercice sans nom" : widget.row.exercise,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.quicksand(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: isLocked ? GliftColors.greyMedium : GliftColors.brandPrimary,
                      decoration: isLocked ? null : TextDecoration.underline,
                      decorationColor: GliftColors.brandPrimary,
                    ),
                  ),
                )
              : Text(
                  widget.row.exercise.trim().isEmpty ? "Exercice sans nom" : widget.row.exercise,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.quicksand(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: isLocked ? GliftColors.greyMedium : GliftColors.brandStrong,
                  ),
                ),
        ),
        if (isLocked) ...[
          const SizedBox(width: 20),
          SvgPicture.asset(
            'assets/icons/locked.svg',
            colorMapper: GliftColors.iconColorMapper,
            width: 24,
            height: 24,
            colorFilter: ColorFilter.mode(GliftColors.greyMedium, BlendMode.srcIn),
          ),
        ] else ...[
          const SizedBox(width: 20),
          Row(
            children: [
              if (widget.showTimer) ...[
                GestureDetector(
                  onTap: () {
                    int duration = int.tryParse(widget.row.rest) ?? 0;
                    if (duration == 0) {
                      duration = SettingsService.instance.getDefaultRestTime();
                    }
                    widget.onOpenTimer(widget.index, duration);
                  },
                  child: SvgPicture.asset(
                    widget.row.isHidden
                        ? (hasRest ? 'assets/icons/timer_on_grey.svg' : 'assets/icons/timer_off_grey.svg')
                        : (hasRest ? 'assets/icons/timer_on.svg' : 'assets/icons/timer_off.svg'),
                    colorMapper: GliftColors.svgColorMapperFor(widget.row.isHidden
                        ? (hasRest ? 'assets/icons/timer_on_grey.svg' : 'assets/icons/timer_off_grey.svg')
                        : (hasRest ? 'assets/icons/timer_on.svg' : 'assets/icons/timer_off.svg')),
                    width: 24,
                    height: 24,
                  ),
                ),
                const SizedBox(width: 20),
              ],
              if (SettingsService.instance.getShowNotes())
                GestureDetector(
                  onTap: _showNoteModal,
                  child: SvgPicture.asset(
                    widget.row.isHidden
                        ? (hasNote ? 'assets/icons/note_on_grey.svg' : 'assets/icons/note_off_grey.svg')
                        : (hasNote ? 'assets/icons/note_on.svg' : 'assets/icons/note_off.svg'),
                    colorMapper: GliftColors.svgColorMapperFor(widget.row.isHidden
                        ? (hasNote ? 'assets/icons/note_on_grey.svg' : 'assets/icons/note_off_grey.svg')
                        : (hasNote ? 'assets/icons/note_on.svg' : 'assets/icons/note_off.svg')),
                    width: 24,
                    height: 24,
                  ),
                ),
            ],
          ),
        ],
      ],
    );

    final gridContent = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header Row
        Row(
          children: [
            _GridHeader('Sets', flex: 40),
            const SizedBox(width: 10),
            _GridHeader('Reps.', flex: 86),
            const SizedBox(width: 10),
            _GridHeader('Poids', flex: 86),
            if (widget.showEffort) ...[
              const SizedBox(width: 10),
              _GridHeader('Effort', flex: 68),
            ],
            if (SettingsService.instance.getShowSuivi()) ...[
              const SizedBox(width: 10),
              widget.showSuivi
                  ? const _GridHeader('Suivi', flex: 40)
                  : const Expanded(flex: 40, child: SizedBox.shrink()),
            ],
          ],
        ),
        const SizedBox(height: 10),

        // Sets Rows
        ...List.generate(widget.row.series, (index) {
          final reps = index < _repetitions.length ? _repetitions[index] : '-';
          final weight = index < _weights.length ? _weights[index] : '-';
          final visuals = widget.showEffort
              ? _visualsForState(_effortStates[index])
              : _visualsForState(_EffortState.neutral);

          final lockedColor = GliftColors.surfaceMuted;

          final bgColor = widget.row.locked ? lockedColor : visuals.backgroundColor;
          final textColor = widget.row.locked ? GliftColors.greyMedium : visuals.textColor;
          final borderColor = widget.row.locked ? GliftColors.surfaceSubtle : (
             (index == _activeRepsIndex ? GliftColors.focusRing : GliftColors.surfaceSubtle)
          );
          final borderWidth = (!widget.row.locked && _activeRepsIndex == index) ? 2.0 : 1.0;
          final isCompleted = _completedSets[index];

          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              children: [
                // Set Number
                Expanded(
                  flex: 40,
                  child: Center(
                    child: SizedBox(
                      width: 40,
                      height: 40,
                      child: Container(
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: isLocked ? GliftColors.surfaceHighlight : GliftColors.surfaceMuted,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '${index + 1}',
                          style: GoogleFonts.quicksand(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: isLocked ? GliftColors.greyMedium : GliftColors.brandStrong,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),

                // Reps
                Expanded(
                  flex: 86,
                  child: GestureDetector(
                    onTap: () => isLocked ? null : _activateCell(context, index, 'reps'),
                    child: Container(
                      height: 40,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: bgColor,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: borderColor,
                          width: borderWidth,
                        ),
                      ),
                      child: Text(
                        reps,
                        style: GoogleFonts.quicksand(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: textColor,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),

                // Weight
                Expanded(
                  flex: 86,
                  child: GestureDetector(
                    onTap: () => isLocked ? null : _activateCell(context, index, 'weight'),
                    child: Container(
                      height: 40,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: bgColor,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: widget.row.locked ? GliftColors.surfaceSubtle : (
                            _activeWeightIndex == index ? GliftColors.focusRing : GliftColors.surfaceSubtle
                          ),
                          width: (!widget.row.locked && _activeWeightIndex == index) ? 2 : 1,
                        ),
                      ),
                      child: ValueListenableBuilder<String>(
                        valueListenable: SettingsService.instance.weightUnitNotifier,
                        builder: (context, weightUnit, _) {
                          final displayWeight = _activeWeightIndex == index
                              ? _editingWeightText
                              : WeightUtils.formatWeightForDisplay(weight, weightUnit);
                          return Text(
                            displayWeight,
                            style: GoogleFonts.quicksand(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: textColor,
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
                if (widget.showEffort) ...[
                  const SizedBox(width: 10),

                  // Effort toggle
                  Expanded(
                    flex: 68,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => isLocked ? null : _cycleEffortState(index),
                      child: Container(
                        height: 40,
                        decoration: BoxDecoration(
                          color: widget.row.locked ? lockedColor : Colors.white,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: GliftColors.surfaceSubtle,
                            width: 1,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: isLocked
                         ? Image.asset(
                          visuals.iconPath.replaceAll('.png', '_nb.png'),
                          width: 26,
                          height: 26,
                         )
                         : Image.asset(
                          visuals.iconPath,
                          width: 26,
                          height: 26,
                        ),
                      ),
                    ),
                  ),
                ],
                if (SettingsService.instance.getShowSuivi()) ...[
                  const SizedBox(width: 10),

                  // Suivi (Completion)
                  Expanded(
                    flex: 40,
                    child: widget.showSuivi
                      ? GestureDetector(
                          onTap: () => isLocked ? null : _toggleSetCompletion(index),
                          child: SvgPicture.asset(
                            isLocked
                              ? 'assets/icons/Suivi_gris.svg' // Or a locked version if exists? Using gray as fallback
                              : (isCompleted ? 'assets/icons/Suivi_vert.svg' : 'assets/icons/Suivi_gris.svg'),
                            colorMapper: GliftColors.svgColorMapperFor(isLocked
                              ? 'assets/icons/Suivi_gris.svg' // Or a locked version if exists? Using gray as fallback
                              : (isCompleted ? 'assets/icons/Suivi_vert.svg' : 'assets/icons/Suivi_gris.svg')),
                            width: 24,
                            height: 24,
                            colorFilter: isLocked 
                                ? ColorFilter.mode(GliftColors.greyMedium, BlendMode.srcIn) 
                                : null,
                          ),
                        )
                      : const SizedBox.shrink(),
                  ),
                ],
              ],
            ),
          );
        }),
      ],
    );

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        headerContent,
        const SizedBox(height: 20),
        AnimatedOpacity(
          duration: const Duration(milliseconds: 300),
          opacity: _isCompleting ? 0.3 : 1.0,
          child: gridContent,
        ),
        if (widget.showActions) ...[
          const SizedBox(height: 5),

          // Action Buttons
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              ActionButton(
                label: 'Ignorer',
                icon: 'assets/icons/croix_small.svg',
                iconWidth: 12,
                iconHeight: 12,
                color: effectiveIsCompleted || isLocked
                    ? GliftColors.surfaceSubtle
                    : (effectiveIsIgnored ? Colors.white : GliftColors.greyMedium),
                backgroundColor:
                    effectiveIsIgnored ? GliftColors.greyMedium : Colors.white,
                isDisabled: effectiveIsCompleted || isLocked,
                onTap: (effectiveIsCompleted || _isIgnoring || isLocked)
                    ? null
                    : () {
                        _handleIgnore();
                      },
              ),
              ActionButton(
                label: 'Déplacer',
                icon: 'assets/icons/arrow_small.svg',
                iconWidth: 12,
                iconHeight: 12,
                color: (widget.isLast || effectiveIsCompleted || isLocked)
                    ? GliftColors.surfaceSubtle
                    : GliftColors.greyMedium,
                isDisabled: widget.isLast || effectiveIsCompleted || _isIgnoring || isLocked,
                onTap: (widget.isLast || effectiveIsCompleted || _isIgnoring || isLocked)
                    ? null
                    : () {
                        _handleMoveDown();
                      },
              ),
                ActionButton(
                  label: 'Terminé',
                  icon: 'assets/icons/check_small.svg',
                  iconWidth: 12,
                  iconHeight: 12,
                  color: effectiveIsIgnored || isLocked
                      ? GliftColors.surfaceSubtle
                      : (effectiveIsCompleted ? Colors.white : GliftColors.accentSuccess),
                  backgroundColor:
                      effectiveIsCompleted ? GliftColors.accentSuccess : Colors.white,
                  isPrimary: true,
                  isDisabled: effectiveIsIgnored || isLocked,
                  onTap: isLocked ? null : _handleComplete,
                ),
            ],
          ),
        ],
      ],
    );

    final padding = EdgeInsets.fromLTRB(20, 20, 20, widget.showActions ? 15 : 5);

    if (widget.showDecoration) {
      return Stack(
        alignment: Alignment.center,
        children: [
          Container(
            padding: padding,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(15),
              border: Border.all(color: GliftColors.borderSoft, width: 1),
            ),
            child: content,
          ),
          if (_isCompleting)
            AnimatedCheckmark(
              onAnimationComplete: () async {
                await Future.delayed(const Duration(milliseconds: 200));
                if (mounted) {
                   widget.onComplete();
                   // Determine if we should reset state or if row disappears
                   // Usually widget moves, so we might not need to reset, but safer to do so
                   setState(() {
                      _isCompleting = false;
                   });
                }
              },
            ),
        ],
      );
    }

    return Padding(
      padding: padding,
      child: content,
    );
  }

  Future<void> _cycleEffortState(int index) async {
    setState(() {
      _effortStates[index] = switch (_effortStates[index]) {
        _EffortState.neutral => _EffortState.positive,
        _EffortState.positive => _EffortState.negative,
        _EffortState.negative => _EffortState.neutral,
      };
    });

    await widget.onUpdate(_repetitions, _weights, _effortsAsStrings());
  }

  _EffortVisuals _visualsForState(_EffortState state) {
    switch (state) {
      case _EffortState.neutral:
        return _EffortVisuals(
          backgroundColor: Colors.white,
          textColor: GliftColors.brandStrong,
          iconPath: 'assets/icons/smiley_jaune.png',
        );
      case _EffortState.positive:
        return const _EffortVisuals(
          backgroundColor: Color(0xFFF6FDF7),
          textColor: Color(0xFF57AE5B),
          iconPath: 'assets/icons/smiley_vert.png',
        );
      case _EffortState.negative:
        return _EffortVisuals(
          backgroundColor: GliftColors.dangerSurface,
          textColor: GliftColors.accentDanger,
          iconPath: 'assets/icons/smiley_rouge.png',
        );
    }
  }

  Future<void> _handleIgnore() async {
    HapticFeedback.lightImpact();
    setState(() {
      _isIgnoring = true;
    });

    await Future.delayed(const Duration(milliseconds: 500));

    widget.onIgnore();

    if (mounted) {
      setState(() {
        _isIgnoring = false;
      });
    }
  }

  void _handleMoveDown() {
    HapticFeedback.lightImpact();
    widget.onMoveDown();
  }

  Future<void> _handleComplete() async {
    // Immediate feedback for button tap
    HapticFeedback.lightImpact();

    if (widget.isCompleted) {
      widget.onComplete();
      return;
    }
    
    // Trigger the animation sequence in build()
    setState(() {
      _isCompleting = true;
    });
  }
}

class _FinishButton extends StatelessWidget {
  const _FinishButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 200,
      height: 48,
      decoration: BoxDecoration(
        color: GliftColors.accentSuccess,
        borderRadius: BorderRadius.circular(25),
        boxShadow: [
          BoxShadow(
            color: GliftColors.accentSuccess.withValues(alpha: 0.2471),
            blurRadius: 10,
            offset: Offset(0, 5),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(25),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SvgPicture.asset(
                'assets/icons/check_small.svg',
                colorMapper: GliftColors.iconColorMapper,
                width: 16,
                height: 16,
                colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
              ),
              const SizedBox(width: 8),
              Text(
                'J\'ai terminé !',
                style: GoogleFonts.quicksand(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

enum _EffortState { neutral, positive, negative }

class _EffortVisuals {
  const _EffortVisuals({
    required this.backgroundColor,
    required this.textColor,
    required this.iconPath,
  });

  final Color backgroundColor;
  final Color textColor;
  final String iconPath;
}

class _GridHeader extends StatelessWidget {
  final String text;
  final int flex;

  const _GridHeader(this.text, {required this.flex});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      flex: flex,
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: GoogleFonts.redHatText(
          fontSize: 14,
          color: GliftColors.greyMedium,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}
