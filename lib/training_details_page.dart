import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/program.dart';
import '../models/training.dart';
import '../models/training_row.dart';
import '../repositories/program_repository.dart';
import 'package:flutter/services.dart';
import 'widgets/unlock_exercise_modal.dart';
import 'widgets/edit_name_modal.dart';
import 'widgets/delete_confirmation_modal.dart';
import 'widgets/unnamed_exercise_warning_modal.dart';
import 'widgets/all_exercises_masked_modal.dart';
import 'widgets/glift_loader.dart';
import 'utils/dialog_utils.dart';
import 'utils/weight_utils.dart';
import 'visibility_training_detail_page.dart';

import 'widgets/glift_page_layout.dart';
import 'widgets/glift_pull_to_refresh.dart';
import 'widgets/note_modal.dart';
import 'widgets/superset_group_card.dart';
import 'widgets/numeric_keypad.dart';
import 'active_training_page.dart';
import '../theme/glift_theme.dart';
import '../timer_page.dart';
import '../services/settings_service.dart';
import '../auth/auth_repository.dart';
import '../auth/biometric_auth_service.dart';
import 'package:glift_mobile/theme/glift_colors.dart';

class TrainingDetailsPage extends StatefulWidget {
  const TrainingDetailsPage({
    super.key,
    this.program,
    required this.training,
    required this.supabase,
    required this.authRepository,
    required this.biometricAuthService,
  });

  final Program? program;
  final Training training;
  final SupabaseClient supabase;
  final AuthRepository authRepository;
  final BiometricAuthService biometricAuthService;

  @override
  State<TrainingDetailsPage> createState() => _TrainingDetailsPageState();
}

class _TrainingDetailsPageState extends State<TrainingDetailsPage> {
  late final ProgramRepository _programRepository;
  List<TrainingRow>? _rows;
  bool _isLoading = true;
  String? _error;
  bool _isScrolling = false;
  final ScrollController _scrollController = ScrollController();

  Timer? _scrollEndTimer;
  
  // Single active focus manager
  final ValueNotifier<String?> _activeFocusId = ValueNotifier(null);

  late String _trainingName;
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
  bool _wasEdited = false;

  @override
  void dispose() {
    SettingsService.instance.visibilityChangedNotifier.removeListener(_onVisibilityChanged);
    SettingsService.instance.starterMaxExercisesNotifier.removeListener(_onVisibilityChanged);
    _activeFocusId.dispose();
    _scrollEndTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _programRepository = ProgramRepository(widget.supabase);
    _trainingName = widget.training.name;
    _currentTraining = widget.training;
    SettingsService.instance.visibilityChangedNotifier.addListener(_onVisibilityChanged);
    SettingsService.instance.starterMaxExercisesNotifier.addListener(_onVisibilityChanged);
    _fetchDetails();
  }

  void _onVisibilityChanged() {
    if (mounted) {
      _fetchDetails();
    }
  }

  Future<void> _fetchDetails() async {
    // If user is currently editing a cell with the keypad, don't overwrite their active input
    if (_activeFocusId.value != null) return;
    try {
      // Sync settings to ensure UI reflects latest preferences
      await SettingsService.instance.syncFromSupabase();
      
      final rows = await _programRepository.getTrainingDetails(widget.training.id);
      final columnsSettings = await _programRepository.getTrainingColumnsSettings(
        widget.training.id,
        fallback: _currentTraining.columnsSettings,
      );
      _currentTraining = _currentTraining.copyWith(columnsSettings: columnsSettings);
      if (mounted) {
        setState(() {
          _rows = rows;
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

  ValueChanged<String>? _currentInputHandler;
  VoidCallback? _currentBackspaceHandler;
  VoidCallback? _currentDecimalHandler;
  VoidCallback? _currentCloseHandler;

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

  void _handleScrollNotification(ScrollNotification notification) {
    if (notification is ScrollUpdateNotification) {
      final delta = notification.scrollDelta ?? 0;
      if (delta > 0 &&
          notification.metrics.extentBefore > 0 &&
          notification.metrics.extentAfter > 0) {
        if (!_isScrolling) {
          setState(() {
            _isScrolling = true;
          });
        }
      } else if (delta < 0 && _isScrolling) {
        setState(() {
          _isScrolling = false;
        });
      }
      _startInactivityTimer();
    } else if (notification is OverscrollNotification) {
      _startInactivityTimer();
      if (notification.overscroll < 0 && _isScrolling) {
        setState(() {
          _isScrolling = false;
        });
      }
    }

    if (notification is ScrollEndNotification ||
        (notification is UserScrollNotification &&
            notification.direction == ScrollDirection.idle)) {
      _startInactivityTimer();
    }
  }

  void _startInactivityTimer() {
    _scrollEndTimer?.cancel();
    _scrollEndTimer = Timer(const Duration(seconds: 2), () {
      if (mounted && _isScrolling) {
        setState(() {
          _isScrolling = false;
        });
      }
    });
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
    // Reset focus tracking
    _activeFocusId.value = null;
  }

  Future<void> _openActiveTraining() async {
    final activeExercises = _rows?.where((row) => !row.isHidden && !row.locked).toList() ?? [];

    if (activeExercises.isEmpty) {
      final allExercisesLocked = _rows != null &&
          _rows!.isNotEmpty &&
          _rows!.every((row) => row.locked);

      if (allExercisesLocked) {
        showFadeDialog(
          context: context,
          builder: (context) => const UnlockExerciseModal(),
        );
        return;
      }

      final allPlayableMasked = _rows != null &&
          _rows!.isNotEmpty &&
          _rows!.where((row) => !row.locked).every((row) => row.isHidden);

      if (allPlayableMasked) {
        final goToSettings = await showFadeDialog<bool>(
          context: context,
          builder: (context) => const AllExercisesMaskedModal(),
        );

        if (goToSettings == true && mounted) {
          Program? targetProgram = widget.program;
          if (targetProgram == null) {
            final allPrograms = await _programRepository.getAllProgramsRaw();
            targetProgram = allPrograms.firstWhere(
              (p) => p.id == widget.training.programId,
              orElse: () => Program(
                id: widget.training.programId ?? '',
                name: '',
                trainings: [_currentTraining],
                position: 0,
                dashboard: true,
                app: true,
              ),
            );
          }

          if (mounted) {
            await Navigator.of(context).push(
              MaterialPageRoute(
                builder: (context) => VisibilityTrainingDetailPage(
                  program: targetProgram!,
                  training: _currentTraining,
                  supabase: widget.supabase,
                ),
              ),
            );
            _fetchDetails();
          }
        }
        return;
      }

      return;
    }

    final hasUnnamedExercises = activeExercises.any((row) {
      final name = row.exercise.trim().replaceAll('’', "'");
      return name.isEmpty || name.toLowerCase() == "nom de l'exercice";
    });

    if (hasUnnamedExercises) {
      final shouldStart = await showFadeDialog<bool>(
        context: context,
        builder: (context) => const UnnamedExerciseWarningModal(),
      );

      if (shouldStart != true || !mounted) {
        return;
      }
    }

    if (!mounted) return;

    final result = await Navigator.of(context).push(
      PageRouteBuilder(
        pageBuilder: (_, _, _) => ActiveTrainingPage(
          training: _currentTraining,
          supabase: widget.supabase,
          authRepository: widget.authRepository,
          biometricAuthService: widget.biometricAuthService,
        ),
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        transitionsBuilder: (_, _, _, child) => child,
      ),
    );

    if (result == true && mounted) {
      Navigator.of(context).pop({'finished': true});
    }
  }

  Future<void> _handleAddExercise() async {
    await HapticFeedback.lightImpact();
    if (!mounted) return;
    final isPremium = SettingsService.instance.isPremium();
    final maxExercises = SettingsService.instance.getStarterMaxExercises();

    if (!isPremium && _rows != null && _rows!.length >= maxExercises) {
      showFadeDialog(
        context: context,
        builder: (context) => UnlockExerciseModal(
          title: "Ajout d'exercice impossible",
          description: "Ta formule d’abonnement actuelle te limite à $maxExercises exercices utilisables.",
        ),
      );
      return;
    }

    try {
      final newRow = await _programRepository.addTrainingRow(widget.training.id, _rows?.length ?? 0);
      if (!mounted) return;
      setState(() {
        _rows!.add(newRow);
        _wasEdited = true;
      });
    } catch (e) {
      debugPrint('Error adding exercise: $e');
    }
  }

  Future<void> _handleDeleteRow(int index) async {
    if (_rows == null || index < 0 || index >= _rows!.length) return;

    final rowToDelete = _rows![index];
    try {
      await _programRepository.deleteTrainingRow(rowToDelete.id);
      if (!mounted) return;
      setState(() {
        _rows!.removeAt(index);
        _wasEdited = true;
      });

      // If no rows left, add a new empty one automatically
      if (_rows!.isEmpty) {
        await _handleAddExercise();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erreur lors de la suppression: $e')),
        );
      }
    }
  }

  Future<void> _handleEditName() async {
    await HapticFeedback.lightImpact();
    if (!mounted) return;

    final newName = await showFadeDialog<String>(
      context: context,
      builder: (context) => EditNameModal(
        initialName: _trainingName,
        title: 'Nom de l’entraînement',
        description: 'Tu peux modifier le nom de cet entraînement ci-dessous.',
        fieldLabel: 'Nom de l’entraînement',
        onDelete: () async {
          final navigator = Navigator.of(context);
          // Close EditNameModal first
          navigator.pop();

          if (!mounted) return;
          final confirm = await showFadeDialog<bool>(
            context: context,
            builder: (context) => const DeleteConfirmationModal(
              subtitle: 'La suppression d’un entraînement est définitive.',
              objectName: 'l’entraînement',
            ),
          );
          if (confirm == true && mounted) {
            await _programRepository.deleteTraining(widget.training.id);
            if (mounted) navigator.pop({'edited': true});
          }
        },
      ),
    );

    if (newName != null && newName != _trainingName && mounted) {
      try {
        await _programRepository.updateTrainingName(widget.training.id, newName);
        if (!mounted) return;
        setState(() {
          _trainingName = newName;
          _wasEdited = true;
        });
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Erreur lors de la mise à jour: $e')),
          );
        }
      }
    }
  }

  void _openFreeTimer() {
    HapticFeedback.lightImpact();
    final duration = SettingsService.instance.getFreeTimerDuration();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => TimerPage(
          durationInSeconds: duration,
          storedDurationInSeconds: duration,
          autoStart: false,
          enableVibration: SettingsService.instance.getVibrationEnabled(),
          enableSound: SettingsService.instance.getSoundEnabled(),
          saveButtonLabel: 'Mémoriser ce temps',
          onSave: (newDuration) async {
            await SettingsService.instance.saveFreeTimerDuration(newDuration);
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        Navigator.of(context).pop(_wasEdited ? {'edited': true} : null);
      },
      child: GliftPageLayout(
        resizeToAvoidBottomInset: false, // Prevent resize
      header: Row(
        children: [
          GestureDetector(
            onTap: () => Navigator.of(context).pop(_wasEdited ? {'edited': true} : null),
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
                GestureDetector(
                  onLongPress: _handleEditName,
                  child: Text(
                    _trainingName,
                    style: GoogleFonts.quicksand(
                      fontSize: 16,
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                      height: 1.62,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          GestureDetector(
            onTap: _openFreeTimer,
            child: Container(
              width: 42,
              height: 42,
              decoration: const BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
              ),
              child: Center(
                child: SvgPicture.asset(
                  'assets/icons/timer_libre.svg',
                  colorMapper: GliftColors.iconColorMapper,
                  width: 24,
                  height: 24,
                ),
              ),
            ),
          ),
        ],
      ),
      scrollable: false,
      padding: EdgeInsets.zero,
      child: Stack(
        children: [
          GestureDetector(
            onTap: _closeKeypad, // Close keypad on outside tap
            behavior: HitTestBehavior.translucent,
            child: _buildBody(),
          ),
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
          Positioned(
            left: 0,
            right: 0,
            bottom: 30, // Adjust as needed for safe area/padding
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: AnimatedAlign(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeInOut,
                alignment:
                    _isScrolling ? Alignment.centerRight : Alignment.center,
                child: _StartButton(
                  onTap: _openActiveTraining,
                  isCollapsed: _isScrolling,
                ),
              ),
            ),
          ),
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
      ),
    );
  }



  Widget _buildBody() {
    if (_isLoading) {
      return const GliftLoader();
    }

    if (_error != null) {
      return Center(child: Text('Erreur: $_error', style: const TextStyle(color: Colors.red)));
    }

    final reorderableItems = <Widget>[];
    
    if (_rows != null && _rows!.isNotEmpty) {
      int i = 0;
      while (i < _rows!.length) {
        final row = _rows![i];
        if (row.supersetId != null && SettingsService.instance.getShowSuperset()) {
          final group = <TrainingRow>[row];
          int j = i + 1;
          while (j < _rows!.length && _rows![j].supersetId == row.supersetId) {
            group.add(_rows![j]);
            j++;
          }

          final hasLocked = group.any((r) => r.locked);
          final hasUnlocked = group.any((r) => !r.locked);

          // If a superset spans across the lock boundary (some locked, some unlocked),
          // it must NOT be grouped as a superset (matches glift-web behavior).
          if (group.length >= 2 && !(hasLocked && hasUnlocked)) {
            final isLocked = hasLocked;
            final groupIndices = group.map((r) => _rows!.indexOf(r)).toList();
            
            reorderableItems.add(Padding(
              key: ValueKey('superset_${row.supersetId}'),
              padding: const EdgeInsets.only(bottom: 20),
              child: _SupersetGroupContainer(
                isLocked: isLocked,
                series: group.first.series,
                onAddSet: () => _handleSupersetSetsUpdate(groupIndices, true),
                onRemoveSet: () => _handleSupersetSetsUpdate(groupIndices, false),
                children: group.map<Widget>((r) {
                  final rIndex = _rows!.indexOf(r);
                  return _ExerciseCard(
                    key: ValueKey(r.id),
                    row: r,
                    onFocus: _handleFocus,
                    onUpdate: (series, reps, weights, efforts) =>
                        _handleRowUpdate(rIndex, series, reps, weights, efforts),
                    onExerciseUpdate: (name, link) => _handleExerciseUpdate(rIndex, name, link),
                    onDelete: () => _handleDeleteRow(rIndex),
                    onRestUpdate: (newDuration) => _handleRestUpdate(rIndex, newDuration),
                    onNoteUpdate: (note) => _handleNoteUpdate(rIndex, note),
                    onMaterialUpdate: (material) => _handleMaterialUpdate(rIndex, material),
                    onDeleteSuperset: (supersetId) => _handleDeleteSuperset(supersetId),
                    showDecoration: false,
                    hideSetControls: true, 
                    showTimer: group.indexOf(r) == 0 && _showRepos,
                    showEffort: _showEffort,
                    showMaterial: _showMaterial,
                    activeFocusId: _activeFocusId,
                    isLast: _rows!.length == 1,
                  );
                }).toList(),
              ),
            ));
            i = j;
            continue;
          }
        }
        final rowIndex = i;
        reorderableItems.add(Padding(
          key: ValueKey(row.id),
          padding: const EdgeInsets.only(bottom: 20),
          child: _ExerciseCard(
            row: row,
            onFocus: _handleFocus,
            onUpdate: (series, reps, weights, efforts) =>
                _handleRowUpdate(rowIndex, series, reps, weights, efforts),
            onExerciseUpdate: (name, link) => _handleExerciseUpdate(rowIndex, name, link),
            onDelete: () => _handleDeleteRow(rowIndex),
            onRestUpdate: (newDuration) =>
                _handleRestUpdate(rowIndex, newDuration),
            onNoteUpdate: (note) => _handleNoteUpdate(rowIndex, note),
            onMaterialUpdate: (material) =>
                _handleMaterialUpdate(rowIndex, material),
            onDeleteSuperset: (_) async {}, 
            showDecoration: true,
            showTimer: _showRepos,
            showEffort: _showEffort,
            showMaterial: _showMaterial,
            activeFocusId: _activeFocusId,
            isLast: _rows!.length == 1,
          ),
        ));
        i++;
      }
    }

    final isPremium = SettingsService.instance.isPremium();
    final isAddExerciseLocked = !isPremium && _rows != null && _rows!.length >= 10;
    final addExerciseColor = isAddExerciseLocked ? GliftColors.borderSoft : GliftColors.focusRing;

    final addButton = Padding(
      padding: EdgeInsets.only(bottom: _currentInputHandler != null ? MediaQuery.of(context).size.height * 0.8 : 100.0),
      child: GestureDetector(
        onTap: _handleAddExercise,
        child: CustomPaint(
          foregroundPainter: DashedBorderPainter(
            color: addExerciseColor,
          ),
          child: Container(
            height: 60,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(15),
            ),
            child: Text(
              '+ Ajouter un exercice',
              style: GoogleFonts.quicksand(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: addExerciseColor,
              ),
            ),
          ),
        ),
      ),
    );

    final emptyPlaceholder = (_rows == null || _rows!.isEmpty) 
      ? Padding(
          padding: const EdgeInsets.symmetric(vertical: 20),
          child: Center(
            child: Text(
              'Aucun exercice dans cet entraînement',
              style: GoogleFonts.quicksand(
                fontSize: 16,
                color: GliftTheme.title,
              ),
            ),
          ),
        )
      : null;

    Widget proxyDecorator(Widget child, int index, Animation<double> animation) {
      return AnimatedBuilder(
        animation: animation,
        builder: (BuildContext context, Widget? child) {
          return Material(
            elevation: 0,
            color: Colors.transparent,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(15),
                boxShadow: [
                  BoxShadow(
                    color: GliftColors.textBody.withValues(alpha: 0.15),
                    blurRadius: 21,
                    offset: const Offset(0, 5),
                  ),
                ],
              ),
              child: child,
            ),
          );
        },
        child: child,
      );
    }

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollUpdateNotification ||
            notification is OverscrollNotification ||
            notification is ScrollEndNotification ||
            notification is UserScrollNotification) {
          _handleScrollNotification(notification);
        }
        return false;
      },
      child: GliftPullToRefresh(
        onRefresh: _fetchDetails,
        child: ReorderableListView(
          onReorder: _handleReorder,
          onReorderStart: (index) => HapticFeedback.mediumImpact(),
          proxyDecorator: proxyDecorator,
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
          header: emptyPlaceholder,
          footer: addButton,
          children: reorderableItems,
        ),
      ),
    );
  }

  void _scrollIntoView(BuildContext focusContext) {
    // Use Scrollable.of(focusContext) to get the nearest scrollable (the ListView)
    final scrollable = Scrollable.of(focusContext);

    final renderObject = focusContext.findRenderObject();
    if (renderObject is! RenderBox) return;

    final objectOffset = renderObject.localToGlobal(Offset.zero);
    final screenHeight = MediaQuery.of(focusContext).size.height;
    
    // Define safe zone: below header (approx 80-100) and STRONGLY above keypad
    // Keypad is approx 35-40% of screen. We want a buffer.
    // Setting safeBottom to 40% ensures anything in the bottom half gets scrolled up.
    const safeTop = 90.0;
    final safeBottom = screenHeight * 0.40; 

    debugPrint("DEBUG: Cell Y: ${objectOffset.dy}, Safe Zone: $safeTop - $safeBottom");

    // If cell is already in the safe zone (visible and above keypad), do NOT scroll
    if (objectOffset.dy >= safeTop && objectOffset.dy <= safeBottom) {
       debugPrint("DEBUG: Cell in safe zone, skipping scroll");
       return;
    }

    // Target position: Center of the safe zone (more comfortable than top)
    final targetTop = (safeTop + safeBottom) / 2;
    
    final scrollDelta = objectOffset.dy - targetTop;
    
    debugPrint("DEBUG: Details Delta: $scrollDelta (Target: $targetTop)");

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

  Future<void> _handleExerciseUpdate(int index, String exercise, String? link) async {
    if (_rows == null) return;

    setState(() {
      final oldRow = _rows![index];
      _rows![index] = oldRow.copyWith(
        exercise: exercise,
        videoUrl: link,
      );
      _wasEdited = true;
    });

    try {
      await _programRepository.updateTrainingRow(_rows![index].id, exercise: exercise, videoUrl: link, updateVideoUrl: true);
    } catch (e) {
      debugPrint('Error updating exercise name: $e');
    }
  }

  Future<void> _handleRestUpdate(int index, int newDuration) async {
    if (_rows == null) return;

    setState(() {
      final oldRow = _rows![index];
      _rows![index] = oldRow.copyWith(
        rest: newDuration.toString(),
      );
      _wasEdited = true;
    });

    try {
      await _programRepository.updateRestDuration(_rows![index].id, newDuration);
    } catch (e) {
      setState(() {
        _error = e.toString();
      });
    }
  }

  Future<void> _handleRowUpdate(
    int index,
    int series,
    List<String> repetitions,
    List<String> weights,
    List<String> efforts,
  ) async {
    if (_rows == null || index < 0 || index >= _rows!.length) return;

    setState(() {
      final oldRow = _rows![index];
      _rows![index] = oldRow.copyWith(
        series: series,
        repetitions: repetitions,
        weights: weights,
        efforts: efforts,
      );
      _wasEdited = true;
    });

    try {
      await _programRepository.updateTrainingRow(
        _rows![index].id,
        series: series,
        repetitions: repetitions,
        weights: weights,
        efforts: efforts,
      );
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
      _wasEdited = true;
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

  Future<void> _handleNoteUpdate(int index, String note) async {
    if (_rows == null) return;

    setState(() {
      final oldRow = _rows![index];
      _rows![index] = oldRow.copyWith(
        note: note,
      );
      _wasEdited = true;
    });

    try {
      await _programRepository.updateTrainingRow(_rows![index].id, note: note);
    } catch (e) {
      setState(() {
        _error = e.toString();
      });
    }
  }

  Future<void> _handleReorder(int oldIndex, int newIndex) async {
    if (_rows == null) return;

    // Logic to handle reordering of logical units (single rows or supersets)
    final units = <List<TrainingRow>>[];
    int i = 0;
    while (i < _rows!.length) {
      final row = _rows![i];
      if (row.supersetId != null && SettingsService.instance.getShowSuperset()) {
        final group = <TrainingRow>[row];
        int j = i + 1;
        while (j < _rows!.length && _rows![j].supersetId == row.supersetId) {
          group.add(_rows![j]);
          j++;
        }
        final hasLocked = group.any((r) => r.locked);
        final hasUnlocked = group.any((r) => !r.locked);
        if (group.length >= 2 && !(hasLocked && hasUnlocked)) {
          units.add(group);
          i = j;
          continue;
        }
      }
      units.add([row]);
      i++;
    }

    if (newIndex > oldIndex) {
      newIndex -= 1;
    }

    setState(() {
      final unit = units.removeAt(oldIndex);
      units.insert(newIndex, unit);

      // Flatten and update order
      final newRows = units.expand((u) => u).toList();
      _rows = newRows;
      _wasEdited = true;
    });

    try {
      final rowIds = _rows!.map((r) => r.id).toList();
      await _programRepository.updateRowsOrder(rowIds);
    } catch (e) {
      debugPrint('Error updating order: $e');
    }
  }

  Future<void> _handleSupersetSetsUpdate(List<int> rowIndexes, bool isAddition) async {
    await HapticFeedback.lightImpact();
    if (_rows == null) return;

    final updatedRows = List<TrainingRow>.from(_rows!);
    final List<Future> updates = [];

    for (final index in rowIndexes) {
      final row = updatedRows[index];
      if (row.locked) continue;

      int newSeries = row.series;
      List<String> newReps = List<String>.from(row.repetitions);
      List<String> newWeights = List<String>.from(row.weights);
      List<String> newEfforts = List<String>.from(row.efforts);

      if (isAddition) {
        if (newSeries >= 6) continue;
        newSeries++;
        newReps.add('-');
        newWeights.add('-');
        newEfforts.add('parfait');
      } else {
        if (newSeries <= 1) continue;
        newSeries--;
        if (newReps.isNotEmpty) newReps.removeLast();
        if (newWeights.isNotEmpty) newWeights.removeLast();
        if (newEfforts.isNotEmpty) newEfforts.removeLast();
      }

      updatedRows[index] = row.copyWith(
        series: newSeries,
        repetitions: newReps,
        weights: newWeights,
        efforts: newEfforts,
      );

      updates.add(_programRepository.updateTrainingRow(
        row.id,
        series: newSeries,
        repetitions: newReps,
        weights: newWeights,
        efforts: newEfforts,
      ));
    }

    setState(() {
      _rows = updatedRows;
      _wasEdited = true;
    });

    try {
      await Future.wait(updates);
    } catch (e) {
      debugPrint('Error updating superset sets: $e');
    }
  }

  Future<void> _handleDeleteSuperset(String supersetId) async {
    if (_rows == null) return;

    // Filter rows that belong to this superset
    final rowsToDelete = _rows!.where((r) => r.supersetId == supersetId).toList();
    
    try {
      // Delete from repository
      for (final row in rowsToDelete) {
        await _programRepository.deleteTrainingRow(row.id);
      }
      
      setState(() {
        // Remove from local state
        _rows!.removeWhere((r) => r.supersetId == supersetId);
        _wasEdited = true;
      });

      // If no rows left, add a new empty one automatically
      if (_rows!.isEmpty) {
        await _handleAddExercise();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erreur lors de la suppression du superset: $e')),
        );
      }
    }
  }
}

class _ExerciseCard extends StatefulWidget {
  const _ExerciseCard({
    super.key,
    required this.row,
    required this.onFocus,
    required this.onUpdate,
    required this.onExerciseUpdate,
    required this.onDelete,
    required this.onRestUpdate,
    required this.onNoteUpdate,
    required this.onMaterialUpdate,
    required this.onDeleteSuperset,
    required this.activeFocusId,
    this.showDecoration = true,
    this.showTimer = true,
    this.showEffort = true,
    this.showMaterial = true,
    this.isLast = false,
    this.hideSetControls = false,
  });

  final TrainingRow row;
  final bool isLast;
  final bool hideSetControls;
  final Function({
    required ValueChanged<String> onInput,
    required VoidCallback onBackspace,
    required VoidCallback onDecimal,
    required VoidCallback onClose,
    required BuildContext focusContext,
  }) onFocus;
  final Future<void> Function(int, List<String>, List<String>, List<String>) onUpdate;
  final Future<void> Function(String, String?) onExerciseUpdate;
  final Future<void> Function() onDelete;
  final Future<void> Function(int) onRestUpdate;
  final Future<void> Function(String) onNoteUpdate;
  final Future<void> Function(String) onMaterialUpdate;
  final Future<void> Function(String) onDeleteSuperset;
  final bool showDecoration;

  final bool showTimer;
  final bool showEffort;
  final bool showMaterial;
  final ValueNotifier<String?> activeFocusId;

  @override
  State<_ExerciseCard> createState() => _ExerciseCardState();
}

class _ExerciseCardState extends State<_ExerciseCard>
    with AutomaticKeepAliveClientMixin<_ExerciseCard> {
  @override
  bool get wantKeepAlive => true;

  late List<_EffortState> _effortStates;
  late List<String> _repetitions;
  late List<String> _weights;
  
  // Track active cell for highlighting
  int? _activeRepsIndex;
  int? _activeWeightIndex;
  String _editingWeightText = '';
  bool _isFirstInput = true;

  @override
  void initState() {
    super.initState();
    _initializeState();

    widget.activeFocusId.addListener(_handleFocusChange);
  }
  
  @override
  void dispose() {
    widget.activeFocusId.removeListener(_handleFocusChange);
    super.dispose();
  }

  void _handleFocusChange() {
    // If global focus is NOT us (or is null), clear local
    if (widget.activeFocusId.value == null || !widget.activeFocusId.value!.startsWith('${widget.row.id}_')) {
       if (_activeRepsIndex != null || _activeWeightIndex != null) {
          setState(() {
            _activeRepsIndex = null;
            _activeWeightIndex = null;
          });
       }
    } else {
       // Check if specific index matches
       final parts = widget.activeFocusId.value!.split('_');
       if (parts.length >= 3) {
         final type = parts[1];
         final index = int.tryParse(parts[2]);
         if (index != null) {
           if (type == 'reps') {
             if (_activeRepsIndex != index) {
                setState(() {
                  _activeRepsIndex = index;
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

  @override
  void didUpdateWidget(covariant _ExerciseCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.row != oldWidget.row) {
      _initializeState();
    }
  }

  void _initializeState() {
    _effortStates = List<_EffortState>.generate(
      widget.row.series,
      (index) => index < widget.row.efforts.length
          ? _effortValueToState(widget.row.efforts[index])
          : _EffortState.neutral,
    );
    _repetitions = List<String>.from(widget.row.repetitions);
    _weights = List<String>.from(widget.row.weights);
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
    // Notify others
    final uniqueId = '${widget.row.id}_${type}_$index';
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
      _isFirstInput = true; // Reset flag when activating a cell
    });

    widget.onFocus(
      onInput: (value) => _handleInput(index, type, value),
      onBackspace: () => _handleBackspace(index, type),
      onDecimal: () => _handleInput(index, type, '.'),
      onClose: () => _handleClose(index, type),
      focusContext: focusContext,
    );
  }

  void _handleInput(int index, String type, String value) async {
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
      
      // Reset smiley
      if (index < _effortStates.length) {
        _effortStates[index] = _EffortState.neutral;
      }
    });

    try {
      await widget.onUpdate(widget.row.series, _repetitions, _weights, _effortsAsStrings());
    } catch (e) {
      debugPrint('Error saving input: $e');
    }
  }

  void _handleBackspace(int index, String type) async {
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
      
      // Reset smiley
      if (index < _effortStates.length) {
        _effortStates[index] = _EffortState.neutral;
      }
    });

    try {
      await widget.onUpdate(widget.row.series, _repetitions, _weights, _effortsAsStrings());
    } catch (e) {
      debugPrint('Error saving backspace: $e');
    }
  }

  Future<void> _handleClose(int index, String type) async {
    setState(() {
      _activeRepsIndex = null;
      _activeWeightIndex = null;
    });

    await widget.onUpdate(widget.row.series, _repetitions, _weights, _effortsAsStrings());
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

  void _showLockedModal() {
    showFadeDialog(
      context: context,
      builder: (context) => const UnlockExerciseModal(),
    );
  }

  Future<void> _showExerciseNameModal() async {
    await HapticFeedback.lightImpact();
    if (!mounted) return;

    final result = await showFadeDialog<dynamic>(
      context: context,
      builder: (context) => EditNameModal(
        initialName: widget.row.exercise,
        title: 'Nom de l’exercice',
        description: 'Tu peux modifier le nom de cet exercice et/ou ajouter un lien ci-dessous.',
        fieldLabel: 'Nom de l’exercice',
        showLinkField: true,
        initialLink: widget.row.videoUrl,
        isDeleteEnabled: !(widget.isLast && widget.row.exercise.isEmpty),
        onDelete: () async {
          // Close EditNameModal first
          Navigator.of(context).pop();

          final isSuperset = !widget.showDecoration && widget.row.supersetId != null && SettingsService.instance.getShowSuperset();
          
          final confirm = await showFadeDialog<bool>(
            context: context,
            builder: (context) => DeleteConfirmationModal(
              subtitle: isSuperset 
                  ? 'La suppression de ces exercices en superset est définitive.'
                  : 'La suppression d’un exercice est définitive.',
              objectName: isSuperset ? 'le superset' : 'l’exercice',
            ),
          );
          if (confirm == true) {
            if (isSuperset) {
              widget.onDeleteSuperset(widget.row.supersetId!);
            } else {
              widget.onDelete();
            }
          }
        },
      ),
    );

    if (result != null && result is Map) {
      final newName = result['name'] as String;
      final newLink = result['link'] as String?;
      if (newName != widget.row.exercise || newLink != widget.row.videoUrl) {
        widget.onExerciseUpdate(newName, newLink);
      }
    }
  }

  Future<void> _handleAddSet() async {
    await HapticFeedback.lightImpact();
    if (widget.row.locked) {
      _showLockedModal();
      return;
    }
    
    if (widget.row.series >= 6) return;

    final newSeries = widget.row.series + 1;
    final newReps = List<String>.from(_repetitions)..add('-');
    final newWeights = List<String>.from(_weights)..add('-');
    final newEffortsStr = _effortsAsStrings()..add('parfait');

    _repetitions = newReps;
    _weights = newWeights;
    _effortStates.add(_EffortState.neutral);

    await widget.onUpdate(newSeries, newReps, newWeights, newEffortsStr);
  }

  Future<void> _handleRemoveSet() async {
    await HapticFeedback.lightImpact();
    if (widget.row.locked) {
      _showLockedModal();
      return;
    }

    if (widget.row.series <= 1) return;

    final newSeries = widget.row.series - 1;
    final newReps = List<String>.from(_repetitions);
    if (newReps.isNotEmpty) newReps.removeLast();
    
    final newWeights = List<String>.from(_weights);
    if (newWeights.isNotEmpty) newWeights.removeLast();
    
    final newEffortsStr = _effortsAsStrings();
    if (newEffortsStr.isNotEmpty) newEffortsStr.removeLast();

    _repetitions = newReps;
    _weights = newWeights;
    if (_effortStates.isNotEmpty) _effortStates.removeLast();

    await widget.onUpdate(newSeries, newReps, newWeights, newEffortsStr);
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
    final isGreyed = widget.row.locked || widget.row.isHidden;

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: GestureDetector(
                onTap: () {
                  if (widget.row.locked) {
                    _showLockedModal();
                  } else if (hasLink) {
                    _launchVideoUrl();
                  }
                },
                onLongPress: () {
                  if (!widget.row.locked) {
                    _showExerciseNameModal();
                  }
                },
                child: Text(
                  widget.row.exercise.isEmpty ? "Nom de l'exercice" : widget.row.exercise,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.quicksand(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: isGreyed || widget.row.exercise.isEmpty
                        ? GliftColors.greyMedium
                        : (hasLink ? GliftColors.brandPrimary : GliftColors.brandStrong),
                    decoration: (hasLink && !isGreyed) ? TextDecoration.underline : null,
                    decorationColor: GliftColors.brandPrimary,
                  ),
                ),
              ),
            ),
            if (widget.row.locked) ...[
              const SizedBox(width: 8),
              SvgPicture.asset(
                'assets/icons/locked.svg',
                colorMapper: GliftColors.iconColorMapper,
                width: 20,
                height: 20,
                colorFilter: ColorFilter.mode(GliftColors.greyMedium, BlendMode.srcIn),
              ),
            ] else ...[
              const SizedBox(width: 20),
              Row(
                children: [
                  if (widget.showTimer) ...[
                    GestureDetector(
                      onTap: () {
                        int storedDuration = int.tryParse(widget.row.rest) ?? 0;
                        int duration = storedDuration;
                        if (duration == 0) {
                          duration = SettingsService.instance.getDefaultRestTime();
                        }
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (context) => TimerPage(
                              durationInSeconds: duration,
                              storedDurationInSeconds: storedDuration,
                              autoStart: false,
                              enableVibration: SettingsService.instance.getVibrationEnabled(),
                              enableSound: SettingsService.instance.getSoundEnabled(),
                              onSave: widget.onRestUpdate,
                            ),
                          ),
                        );
                      },
                      child: SvgPicture.asset(
                        widget.row.isHidden
                            ? (hasRest
                                ? 'assets/icons/timer_on_grey.svg'
                                : 'assets/icons/timer_off_grey.svg')
                            : (hasRest
                                ? 'assets/icons/timer_on.svg'
                                : 'assets/icons/timer_off.svg'),
                        colorMapper: GliftColors.svgColorMapperFor(widget.row.isHidden
                            ? (hasRest
                                ? 'assets/icons/timer_on_grey.svg'
                                : 'assets/icons/timer_off_grey.svg')
                            : (hasRest
                                ? 'assets/icons/timer_on.svg'
                                : 'assets/icons/timer_off.svg')),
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
                            ? (hasNote
                                ? 'assets/icons/note_on_grey.svg'
                                : 'assets/icons/note_off_grey.svg')
                            : (hasNote
                                ? 'assets/icons/note_on.svg'
                                : 'assets/icons/note_off.svg'),
                        colorMapper: GliftColors.svgColorMapperFor(widget.row.isHidden
                            ? (hasNote
                                ? 'assets/icons/note_on_grey.svg'
                                : 'assets/icons/note_off_grey.svg')
                            : (hasNote
                                ? 'assets/icons/note_on.svg'
                                : 'assets/icons/note_off.svg')),
                        width: 24,
                        height: 24,
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            const _GridHeader('Sets', flex: 40),
            const SizedBox(width: 10),
            const _GridHeader('Reps.', flex: 86),
            const SizedBox(width: 10),
            const _GridHeader('Poids', flex: 86),
            if (widget.showEffort) ...[
              const SizedBox(width: 10),
              const _GridHeader('Effort', flex: 68),
            ],
          ],
        ),
        const SizedBox(height: 10),
        ...List.generate(widget.row.series, (index) {
          final reps = index < _repetitions.length ? _repetitions[index] : '-';
          final weight = index < _weights.length ? _weights[index] : '-';
          final visuals = widget.showEffort
              ? _visualsForState(_effortStates[index])
              : _visualsForState(_EffortState.neutral);

          // Override for locked or hidden
          final lockedColor = GliftColors.surfaceMuted;

          final bgColor = isGreyed ? lockedColor : visuals.backgroundColor;
          final textColor = isGreyed ? GliftColors.greyMedium : visuals.textColor;

          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              children: [
                Expanded(
                  flex: 40,
                  child: Center(
                    child: SizedBox(
                      width: 40,
                      height: 40,
                      child: Container(
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: isGreyed ? GliftColors.surfaceHighlight : GliftColors.surfaceMuted,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          '${index + 1}',
                          style: GoogleFonts.quicksand(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: GliftColors.borderSoft,
                          ).copyWith(color: isGreyed ? GliftColors.greyMedium : GliftColors.brandStrong),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 86,
                  child: GestureDetector(
                    onTap: () => widget.row.locked ? _showLockedModal() : _activateCell(context, index, 'reps'),
                    child: Container(
                      height: 40,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: bgColor,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: (!widget.row.locked && _activeRepsIndex == index) ? GliftColors.focusRing : GliftColors.surfaceSubtle,
                          width: (!widget.row.locked && _activeRepsIndex == index) ? 2 : 1,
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
                Expanded(
                  flex: 86,
                  child: GestureDetector(
                    onTap: () => widget.row.locked ? _showLockedModal() : _activateCell(context, index, 'weight'),
                    child: Container(
                      height: 40,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: bgColor,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: (!widget.row.locked && _activeWeightIndex == index) ? GliftColors.focusRing : GliftColors.surfaceSubtle,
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
                  Expanded(
                    flex: 68,
                    child: GestureDetector(
                      onTap: () => widget.row.locked ? _showLockedModal() : _cycleEffortState(index),
                      child: Container(
                        height: 40,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: isGreyed ? lockedColor : Colors.white,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: GliftColors.surfaceSubtle,
                            width: 1,
                          ),
                        ),
                        child: isGreyed 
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
              ],
            ),
          );
        }),
        if (!widget.hideSetControls) ...[
          const SizedBox(height: 5),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              GestureDetector(
                onTap: widget.row.series > 1 && !widget.row.locked ? _handleRemoveSet : null,
                child: SvgPicture.asset(
                  (widget.row.series > 1 && !widget.row.locked)
                      ? (widget.row.isHidden ? 'assets/icons/supp_exo_grey.svg' : 'assets/icons/supp_exo_purple.svg')
                      : 'assets/icons/supp_exo_grey.svg',
                  colorMapper: GliftColors.svgColorMapperFor((widget.row.series > 1 && !widget.row.locked)
                      ? (widget.row.isHidden ? 'assets/icons/supp_exo_grey.svg' : 'assets/icons/supp_exo_purple.svg')
                      : 'assets/icons/supp_exo_grey.svg'),
                  width: 24,
                  height: 24,
                ),
              ),
              const SizedBox(width: 20),
              GestureDetector(
                onTap: (widget.row.series >= 6 || widget.row.locked) ? null : _handleAddSet,
                child: SvgPicture.asset(
                  (widget.row.series >= 6 || widget.row.locked)
                      ? 'assets/icons/add_exo_grey.svg'
                      : (widget.row.isHidden ? 'assets/icons/add_exo_grey.svg' : 'assets/icons/add_exo_purple.svg'),
                  colorMapper: GliftColors.svgColorMapperFor((widget.row.series >= 6 || widget.row.locked)
                      ? 'assets/icons/add_exo_grey.svg'
                      : (widget.row.isHidden ? 'assets/icons/add_exo_grey.svg' : 'assets/icons/add_exo_purple.svg')),
                  width: 24,
                  height: 24,
                ),
              ),
            ],
          ),
        ],
      ],
    );

    if (widget.showDecoration) {
      return Container(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 15),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(15),
          border: Border.all(color: GliftColors.borderSoft, width: 1),
        ),
        child: content,
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 15),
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

    await widget.onUpdate(widget.row.series, _repetitions, _weights, _effortsAsStrings());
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

class _StartButton extends StatelessWidget {
  const _StartButton({
    required this.onTap,
    required this.isCollapsed,
  });

  final VoidCallback onTap;
  final bool isCollapsed;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      width: isCollapsed ? 48 : 200,
      height: 48,
      decoration: BoxDecoration(
        color: GliftColors.accentSuccess,
        borderRadius: BorderRadius.circular(isCollapsed ? 24 : 25),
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
          borderRadius: BorderRadius.circular(isCollapsed ? 24 : 25),
          child: ClipRect(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final showExpandedContent =
                    !isCollapsed && constraints.maxWidth >= 120;

                return AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: child,
                  ),
                  layoutBuilder: (currentChild, previousChildren) =>
                      currentChild ?? const SizedBox.shrink(),
                  child: showExpandedContent
                      ? Center(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Row(
                              key: const ValueKey('expanded_button'),
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Text(
                                  'Commencer',
                                  style: GoogleFonts.quicksand(
                                    color: Colors.white,
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                SvgPicture.asset(
                                  'assets/icons/arrow.svg',
                                  colorMapper: GliftColors.iconColorMapper,
                                  width: 26,
                                  height: 26,
                                ),
                              ],
                            ),
                          ),
                        )
                      : Center(
                          child: SvgPicture.asset(
                            'assets/icons/arrow.svg',
                            colorMapper: GliftColors.iconColorMapper,
                            key: const ValueKey('collapsed_arrow'),
                            width: 26,
                            height: 26,
                          ),
                        ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _GridHeader extends StatelessWidget {
  final String text;
  final int flex;

  const _GridHeader(this.text, {required this.flex});

  @override
  Widget build(BuildContext context) {
    if (flex > 0) {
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
    } else {
      return SizedBox(
        width: 40, // Fixed width for "Sets" if needed, but using flex is safer for responsiveness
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
}

class _SupersetGroupContainer extends StatelessWidget {
  final List<Widget> children;
  final bool isLocked;
  final VoidCallback? onAddSet;
  final VoidCallback? onRemoveSet;
  final int series;

  const _SupersetGroupContainer({
    required this.children,
    this.isLocked = false,
    this.onAddSet,
    this.onRemoveSet,
    required this.series,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(15),
      ),
      child: CustomPaint(
        foregroundPainter: DashedBorderPainter(
          color: isLocked ? GliftColors.borderSoft : GliftColors.brandPrimary,
        ),
        child: Column(
          children: [
            ...children,
            const SizedBox(height: 5),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                GestureDetector(
                  onTap: (series > 1 && !isLocked) ? onRemoveSet : null,
                  child: SvgPicture.asset(
                    (series > 1 && !isLocked) ? 'assets/icons/supp_exo_purple.svg' : 'assets/icons/supp_exo_grey.svg',
                    colorMapper: GliftColors.svgColorMapperFor((series > 1 && !isLocked) ? 'assets/icons/supp_exo_purple.svg' : 'assets/icons/supp_exo_grey.svg'),
                    width: 24,
                    height: 24,
                  ),
                ),
                const SizedBox(width: 20),
                GestureDetector(
                  onTap: (series >= 6 || isLocked) ? null : onAddSet,
                  child: SvgPicture.asset(
                    (series >= 6 || isLocked) ? 'assets/icons/add_exo_grey.svg' : 'assets/icons/add_exo_purple.svg',
                    colorMapper: GliftColors.svgColorMapperFor((series >= 6 || isLocked) ? 'assets/icons/add_exo_grey.svg' : 'assets/icons/add_exo_purple.svg'),
                    width: 24,
                    height: 24,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 15),
          ],
        ),
      ),
    );
  }
}
