import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:intl/intl.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'repositories/dashboard_repository.dart';
import 'services/settings_service.dart';
import 'auth/auth_repository.dart';
import 'auth/biometric_auth_service.dart';
import 'models/program.dart';
import 'models/training_row.dart';
import 'widgets/glift_loader.dart';
import 'widgets/glift_page_layout.dart';
import 'widgets/glift_pull_to_refresh.dart';
import 'widgets/empty_programs_widget.dart';
import 'models/dashboard_preferences.dart';
import 'visibility_programs_page.dart';
import 'package:glift_mobile/theme/glift_colors.dart';
import 'package:glift_mobile/theme/glift_theme.dart';

class DashboardPage extends StatefulWidget {


  const DashboardPage({
    super.key,
    required this.supabase,
    required this.authRepository,
    required this.biometricAuthService,
    this.initialProgramId,
    this.initialTrainingId,
    this.onNavigationVisibilityChanged,
    this.onNavigateToStore,
    this.onNavigateToHome,
  });

  final SupabaseClient supabase;
  final AuthRepository authRepository;
  final BiometricAuthService biometricAuthService;
  final String? initialProgramId;
  final String? initialTrainingId;
  final ValueChanged<bool>? onNavigationVisibilityChanged;
  final VoidCallback? onNavigateToStore;
  final VoidCallback? onNavigateToHome;

  @override
  State<DashboardPage> createState() => DashboardPageState();
}

class DashboardPageState extends State<DashboardPage> {
  late final DashboardRepository _repository;
  late final PageController _programPageController;
  late final ScrollController _programScrollController;
  final List<GlobalKey> _programKeys = [];

  List<Program> _programs = [];
  String? _selectedProgramId;
  
  DashboardPreferences _preferences = DashboardPreferences(); // Initialize with defaults
  String _defaultCurveType = 'poids-maximum';

  List<Map<String, dynamic>> _trainings = [];
  int _selectedTrainingIndex = 0;

  List<TrainingRow> _exercises = [];
  bool _isLoading = true;
  int _exercisesRequestId = 0;
  final Map<String, List<TrainingRow>> _exercisesCache = {};

  bool _isNavigationVisible = true;
  double _lastScrollOffset = 0;
  final ValueNotifier<String?> _activeTooltipExerciseId = ValueNotifier<String?>(null);

  @override
  void initState() {
    super.initState();
    _repository = DashboardRepository(widget.supabase);
    _programPageController = PageController();
    _programScrollController = ScrollController();
    _selectedProgramId = widget.initialProgramId;
    SettingsService.instance.visibilityChangedNotifier.addListener(_onVisibilityChanged);
    _loadData();
  }

  void _onVisibilityChanged() {
    if (mounted) {
      _loadData();
    }
  }

  @override
  void dispose() {
    SettingsService.instance.visibilityChangedNotifier.removeListener(_onVisibilityChanged);
    _activeTooltipExerciseId.dispose();
    _programPageController.dispose();
    _programScrollController.dispose();
    super.dispose();
  }

  Future<void> refreshData({String? programId}) async {
    if (_programs.isEmpty && _exercises.isEmpty) {
      setState(() => _isLoading = true);
    }
    await _loadData(programId: programId);
  }

  // The existing refresh method is now replaced by refreshData,
  // and _loadData is kept private.
  // The original refresh method was:
  // Future<void> refresh({String? programId, String? trainingId}) async {
  //   setState(() => _isLoading = true);
  //   await _loadData(programId: programId, trainingId: trainingId);
  // }

  Future<void> _loadData({String? programId, String? trainingId}) async {
    try {
      final userId = widget.supabase.auth.currentUser?.id;
      if (userId == null) return;

      final programs = await _repository.getDashboardPrograms(userId);
      if (!mounted) return;

      if (programs.isEmpty) {
        setState(() {
          _programs = [];
          _trainings = [];
          _exercises = [];
          _selectedProgramId = null;
          _isLoading = false;
        });
        return;
      }

      final prefs = await SharedPreferences.getInstance();
      final savedProgramId = prefs.getString('dashboard_last_program_id_$userId');

      setState(() {
        _programs = programs;
        // Priority: explicit programId -> current selection -> saved local programId -> first
        if (programId != null && programs.any((p) => p.id == programId)) {
          _selectedProgramId = programId;
        } else if (_selectedProgramId != null && programs.any((p) => p.id == _selectedProgramId)) {
          // keep current selection
        } else if (savedProgramId != null && programs.any((p) => p.id == savedProgramId)) {
          _selectedProgramId = savedProgramId;
        } else {
          _selectedProgramId = programs.first.id;
        }
        _programKeys
          ..clear()
          ..addAll(List.generate(programs.length, (_) => GlobalKey()));
      });

      if (_selectedProgramId != null) {
        await prefs.setString('dashboard_last_program_id_$userId', _selectedProgramId!);
      }

      
      // Fetch preferences in parallel or after programs
      // Fetch preferences in parallel or after programs
      final prefsResults = await Future.wait([_repository.getDashboardPreferences(userId), _repository.getDefaultCurveType(userId)]); _preferences = prefsResults[0] as DashboardPreferences; _defaultCurveType = prefsResults[1] as String;
      if (!mounted) return;

      final selectedProgramIndex =
          programs.indexWhere((program) => program.id == _selectedProgramId);

      if (selectedProgramIndex != -1) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (_programPageController.hasClients) {
            _programPageController.jumpToPage(selectedProgramIndex);
          }
        });
      }

      await _loadTrainings(_selectedProgramId!, trainingId: trainingId ?? (_selectedProgramId == widget.initialProgramId ? widget.initialTrainingId : null));
      if (!mounted) return;
      
      // Scroll to selected program if needed
      if (_selectedProgramId != null) {
        // Small delay to ensure layout is built
        Future.delayed(const Duration(milliseconds: 100), () {
          if (mounted) _scrollProgramIntoView(_selectedProgramId!);
        });
      }
    } catch (e) {
      debugPrint('Error loading dashboard data: $e');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadTrainings(String programId, {String? trainingId}) async {
    try {
      final trainings = await _repository.getDashboardTrainings(
        programId,
        widget.supabase.auth.currentUser?.id,
      );
      if (!mounted) return;

      if (trainings.isEmpty) {
        setState(() {
          _trainings = [];
          _exercises = [];
          _isLoading = false;
        });
        return;
      }

      String? effectiveTrainingId = trainingId;
      if (effectiveTrainingId == null) {
        final userId = widget.supabase.auth.currentUser?.id;
        if (userId != null) {
          final prefs = await SharedPreferences.getInstance();
          effectiveTrainingId = prefs.getString('dashboard_last_training_id_${userId}_$programId');
        }
      }
      if (!mounted) return;

      setState(() {
        _trainings = trainings;
        _selectedTrainingIndex = effectiveTrainingId != null
            ? trainings.indexWhere((training) => training['id'] == effectiveTrainingId)
            : 0;
        if (_selectedTrainingIndex < 0 ||
            _selectedTrainingIndex >= trainings.length) {
          _selectedTrainingIndex = 0;
        }
      });

      _saveLastTrainingId(programId, trainings[_selectedTrainingIndex]['id']);

      await _loadExercises(trainings[_selectedTrainingIndex]['id']);
    } catch (e) {
      debugPrint('Error loading trainings: $e');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadExercises(String trainingId) async {
    final reqId = ++_exercisesRequestId;
    try {
      final exercises = await _repository.getDashboardExercises(trainingId);
      if (!mounted || reqId != _exercisesRequestId) return;

      final userId = widget.supabase.auth.currentUser?.id;
      if (userId != null && exercises.isNotEmpty) {
        await Future.wait(
          exercises.map((exercise) async {
            final curveType = _preferences
                .getSettingsFor(exercise.id, defaultCurveType: _defaultCurveType)
                .curveType;
            final cacheKey = '${exercise.id}_$curveType';
            if (_ExerciseChartCardState._historyCache.containsKey(cacheKey)) {
              return;
            }
            try {
              final rawHistory =
                  _ExerciseChartCardState._rawHistoryCache[exercise.id] ??
                      await _repository.getExerciseHistory(exercise.id, userId);
              _ExerciseChartCardState._rawHistoryCache[exercise.id] = rawHistory;
              _ExerciseChartCardState._historyCache[cacheKey] =
                  _processExerciseHistory(rawHistory, curveType);
            } catch (e) {
              debugPrint('Error preloading history for ${exercise.id}: $e');
            }
          }),
        );
        if (!mounted || reqId != _exercisesRequestId) return;
      }

      _exercisesCache[trainingId] = exercises;
      setState(() {
        _exercises = exercises;
        _isLoading = false;
      });
    } catch (e) {
      debugPrint('Error loading exercises: $e');
      if (mounted && reqId == _exercisesRequestId) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _saveLastProgramId(String programId) async {
    final userId = widget.supabase.auth.currentUser?.id;
    if (userId == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('dashboard_last_program_id_$userId', programId);
  }

  void _onProgramSelected(String programId) {
    if (_selectedProgramId == programId) return;
    _saveLastProgramId(programId);
    setState(() {
      _selectedProgramId = programId;
      _isLoading = true;
    });
    final targetIndex = _programs.indexWhere(
      (program) => program.id == programId,
    );
    if (targetIndex != -1) {
      _programPageController.animateToPage(
        targetIndex,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    }
    _loadTrainings(programId);
    _scrollProgramIntoView(programId);
  }

  void _onProgramPageChanged(int index) {
    if (index < 0 || index >= _programs.length) return;

    final programId = _programs[index].id;
    if (_selectedProgramId == programId) return;
    _saveLastProgramId(programId);

    setState(() {
      _selectedProgramId = programId;
      _isLoading = true;
    });

    _scrollProgramIntoView(programId);
    _loadTrainings(programId);
  }

  void _scrollProgramIntoView(String programId) {
    final index = _programs.indexWhere((program) => program.id == programId);
    if (index == -1) return;

    if (_programScrollController.hasClients && index < _programKeys.length) {
      final context = _programKeys[index].currentContext;

      if (context != null) {
        Scrollable.ensureVisible(
          context,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeInOut,
          alignment: 0.5,
        );
      } else {
        _programScrollController.animateTo(
          _programScrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeInOut,
        );
      }
    }
  }

  Future<void> _saveLastTrainingId(String programId, String trainingId) async {
    final userId = widget.supabase.auth.currentUser?.id;
    if (userId == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('dashboard_last_training_id_${userId}_$programId', trainingId);
  }

  void _onTrainingChanged(int delta) {
    if (_trainings.isEmpty) return;

    final newIndex =
        (_selectedTrainingIndex + delta) % _trainings.length;
    final normalizedIndex =
        newIndex < 0 ? newIndex + _trainings.length : newIndex;

    final selectedTrainingId = _trainings[normalizedIndex]['id'] as String;
    final cachedExercises = _exercisesCache[selectedTrainingId];
    setState(() {
      _selectedTrainingIndex = normalizedIndex;
      if (cachedExercises != null) {
        _exercises = cachedExercises;
        _isLoading = false;
      } else {
        _isLoading = true;
      }
    });
    if (_selectedProgramId != null) {
      _saveLastTrainingId(_selectedProgramId!, selectedTrainingId);
    }
    _loadExercises(selectedTrainingId);
  }

  Future<void> _onExerciseSettingsChanged(String exerciseId, ExerciseDisplaySetting newSetting) async {
    final newExerciseSettings = Map<String, ExerciseDisplaySetting>.from(_preferences.exerciseSettings);
    newExerciseSettings[exerciseId] = newSetting;
    
    final newPrefs = _preferences.copyWith(exerciseSettings: newExerciseSettings);
    
    setState(() {
      _preferences = newPrefs;
    });

    try {
      await _repository.updateDashboardPreferences(
        widget.supabase.auth.currentUser!.id,
        newPrefs,
      );
    } catch (e) {
      debugPrint('Failed to save preferences: $e');
    }
  }

  void _showNavigation() {
    if (_isNavigationVisible) return;

    setState(() {
      _isNavigationVisible = true;
    });

    widget.onNavigationVisibilityChanged?.call(true);
  }

  void _hideNavigation() {
    if (!_isNavigationVisible) return;

    setState(() {
      _isNavigationVisible = false;
    });

    widget.onNavigationVisibilityChanged?.call(false);
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    final axisDirection = notification.metrics.axisDirection;

    // Ignore horizontal scrolls (e.g., program page swipes) to keep navigation
    // visibility unchanged during page transitions.
    if (axisDirection == AxisDirection.left ||
        axisDirection == AxisDirection.right) {
      return false;
    }

    if (notification is ScrollUpdateNotification) {
      final currentOffset = max(notification.metrics.pixels, 0.0).toDouble();

      if (currentOffset <= 0) {
        _lastScrollOffset = 0;
        _showNavigation();
        return false;
      }

      final delta = currentOffset - _lastScrollOffset;

      if (delta > 10) {
        _hideNavigation();
      } else if (delta < -10) {
        _showNavigation();
      }

      _lastScrollOffset = currentOffset;
    }

    return false;
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: _handleScrollNotification,
      child: GliftPageLayout(
        header: _buildHeader(),
        scrollable: false,
        padding: EdgeInsets.zero,
        headerPadding: EdgeInsets.zero,
        child: _buildProgramPager(),
      ),
    );
  }

  Widget _buildProgramPager() {
    if (_isLoading && _programs.isEmpty) {
      return const GliftLoader();
    }

    if (_programs.isEmpty) {
      return GliftPullToRefresh(
        onRefresh: () async {
          await refreshData(programId: _selectedProgramId);
        },
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverFillRemaining(
              hasScrollBody: false,
              child: widget.onNavigateToStore != null
                  ? EmptyProgramsWidget(
                      onGoToStore: widget.onNavigateToStore!,
                      onManageTrainings: widget.onNavigateToHome,
                      onManageVisibility: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (context) => VisibilityProgramsPage(
                              supabase: widget.supabase,
                            ),
                          ),
                        ).then((_) => refreshData());
                      },
                      isAllMasked: _programs.isEmpty &&
                          _repository.totalProgramsInAccount > 0,
                      isDashboard: true,
                    )
                  : Center(
                      child: Text(
                        'Aucun programme disponible',
                        style: GoogleFonts.quicksand(
                          color: GliftColors.brandStrong,
                          fontSize: 16,
                        ),
                      ),
                    ),
            ),
          ],
        ),
      );
    }

    return PageView.builder(
      controller: _programPageController,
      physics: const AlwaysScrollableScrollPhysics(),
      onPageChanged: _onProgramPageChanged,
      itemCount: _programs.length,
      itemBuilder: (context, index) {
        final programId = _programs[index].id;
        final isCurrentProgram = programId == _selectedProgramId;

        if (!isCurrentProgram) {
          return const SizedBox.shrink();
        }

        if (_isLoading) {
          return const GliftLoader();
        }

        return GliftPullToRefresh(
          onRefresh: () async {
            await refreshData(programId: _selectedProgramId);
          },
          child: _exercises.isEmpty
              ? ListView(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
                  children: [
                    if (_trainings.isNotEmpty) ...[
                      Row(
                        children: [
                          _buildArrowButton(
                            icon: Icons.chevron_left,
                            onTap: _trainings.length > 1
                                ? () => _onTrainingChanged(-1)
                                : null,
                          ),
                          const SizedBox(width: 20),
                          Expanded(
                            child: Text(
                              _trainings[_selectedTrainingIndex]['name'],
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.quicksand(
                                color: GliftColors.brandStrong,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 20),
                          _buildArrowButton(
                            icon: Icons.chevron_right,
                            onTap: _trainings.length > 1
                                ? () => _onTrainingChanged(1)
                                : null,
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                    ],
                    Center(
                      child: Text(
                        'Aucun exercice trouvé',
                        style: GoogleFonts.quicksand(
                          color: GliftColors.brandStrong,
                          fontSize: 16,
                        ),
                      ),
                    ),
                  ],
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
                  itemCount: _exercises.length + (_trainings.isNotEmpty ? 1 : 0),
                  separatorBuilder: (context, index) => const SizedBox(height: 20),
                  itemBuilder: (context, index) {
                    if (_trainings.isNotEmpty && index == 0) {
                      return Row(
                        children: [
                          _buildArrowButton(
                            icon: Icons.chevron_left,
                            onTap: _trainings.length > 1
                                ? () => _onTrainingChanged(-1)
                                : null,
                          ),
                          const SizedBox(width: 20),
                          Expanded(
                            child: Text(
                              _trainings[_selectedTrainingIndex]['name'],
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: GoogleFonts.quicksand(
                                color: GliftColors.brandStrong,
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          const SizedBox(width: 20),
                          _buildArrowButton(
                            icon: Icons.chevron_right,
                            onTap: _trainings.length > 1
                                ? () => _onTrainingChanged(1)
                                : null,
                          ),
                        ],
                      );
                    }

                    final exerciseIndex = _trainings.isNotEmpty ? index - 1 : index;
                    final exercise = _exercises[exerciseIndex];

                    return RepaintBoundary(
                      child: _ExerciseChartCard(
                        key: ValueKey('${exercise.id}_${_preferences.getSettingsFor(exercise.id, defaultCurveType: _defaultCurveType).curveType}'),
                        exercise: exercise,
                        repository: _repository,
                        userId: widget.supabase.auth.currentUser!.id,
                        settings: _preferences.getSettingsFor(exercise.id, defaultCurveType: _defaultCurveType),
                        onSettingsChanged: (newSetting) => _onExerciseSettingsChanged(exercise.id, newSetting),
                        activeTooltipExerciseId: _activeTooltipExerciseId,
                      ),
                    );
                  },
                ),
        );
      },
    );
  }

  Widget _buildHeader() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 20, right: 20, top: 10),
          child: Text(
            'Tableau de bord',
            style: GoogleFonts.quicksand(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (_programs.isNotEmpty) ...[
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            controller: _programScrollController,
            child: Row(
              children: [
                const SizedBox(width: 20),
                ..._programs.asMap().entries.map((entry) {
                  final index = entry.key;
                  final program = entry.value;
                  final isSelected = program.id == _selectedProgramId;
                  return GestureDetector(
                    onTap: () => _onProgramSelected(program.id),
                    child: Padding(
                      padding: const EdgeInsets.only(right: 20),
                      child: Text(
                        program.name,
                        key: _programKeys[index],
                        style: GoogleFonts.quicksand(
                          color: isSelected
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.5),
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  );
                }),
              ],
            ),
          ),
        ] else ...[
          Padding(
            padding: const EdgeInsets.only(left: 20, top: 8),
            child: Text(
              'Aucun programme',
              style: GoogleFonts.quicksand(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
        const SizedBox(height: 20),
      ],
    );
  }

  Widget _buildArrowButton({required IconData icon, VoidCallback? onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: Colors.white,
          shape: BoxShape.circle,
          border: Border.all(color: GliftColors.borderSoft),
        ),
        child: Icon(
          icon,
          color: onTap != null
              ? GliftColors.brandStrong
              : GliftColors.borderSoft,
          size: 20,
        ),
      ),
    );
  }
}

class _ExerciseChartCard extends StatefulWidget {
  final TrainingRow exercise;
  final DashboardRepository repository;
  final String userId;
  final ExerciseDisplaySetting settings;
  final Function(ExerciseDisplaySetting) onSettingsChanged;
  final ValueNotifier<String?> activeTooltipExerciseId;

  const _ExerciseChartCard({
    super.key,
    required this.exercise,
    required this.repository,
    required this.userId,
    required this.settings,
    required this.onSettingsChanged,
    required this.activeTooltipExerciseId,
  });

  @override
  State<_ExerciseChartCard> createState() => _ExerciseChartCardState();
}

List<Map<String, dynamic>> _processExerciseHistory(
  List<Map<String, dynamic>> history,
  String curveType,
) {
  final processed = history.map((session) {
    final sets = (session['sets'] as List?) ?? [];
    double value = 0;

    switch (curveType) {
      case 'poids-maximum':
        for (final set in sets) {
          final weights = (set['weights'] as List?) ?? [];
          for (final w in weights) {
            final weight = double.tryParse(w.toString()) ?? 0;
            if (weight > value) value = weight;
          }
        }
        break;

      case 'poids-moyen':
        double totalWeight = 0;
        int count = 0;
        for (final set in sets) {
          final weights = (set['weights'] as List?) ?? [];
          for (final w in weights) {
            totalWeight += double.tryParse(w.toString()) ?? 0;
            count++;
          }
        }
        if (count > 0) value = totalWeight / count;
        break;

      case 'poids-total':
        for (final set in sets) {
          final weights = (set['weights'] as List?) ?? [];
          double setWeightSum = 0;
          for (final w in weights) {
            setWeightSum += double.tryParse(w.toString()) ?? 0;
          }
          value += setWeightSum;
        }
        break;

      case 'repetition-maximum':
        for (final set in sets) {
          final reps = int.tryParse(set['repetitions']?.toString() ?? '0');
          final weights = (set['weights'] as List?) ?? [];
          final effectiveReps = reps ?? weights.length;
          if (effectiveReps > value) value = effectiveReps.toDouble();
        }
        break;

      case 'repetition-moyenne':
        double totalReps = 0;
        int setCount = 0;
        for (final set in sets) {
          final reps = int.tryParse(set['repetitions']?.toString() ?? '0');
          final weights = (set['weights'] as List?) ?? [];
          final effectiveReps = reps ?? weights.length;
          if (effectiveReps > 0) {
            totalReps += effectiveReps;
            setCount++;
          }
        }
        if (setCount > 0) value = totalReps / setCount;
        break;

      case 'repetitions-totales':
        for (final set in sets) {
          final reps = int.tryParse(set['repetitions']?.toString() ?? '0');
          final weights = (set['weights'] as List?) ?? [];
          final effectiveReps = reps ?? weights.length;
          value += effectiveReps;
        }
        break;

      default:
        for (final set in sets) {
          final weights = (set['weights'] as List?) ?? [];
          for (final w in weights) {
            final weight = double.tryParse(w.toString()) ?? 0;
            if (weight > value) value = weight;
          }
        }
    }

    return {
      'date': DateTime.parse(session['session']['performed_at']),
      'value': value,
    };
  }).toList();

  processed.sort(
    (a, b) => (a['date'] as DateTime).compareTo(b['date'] as DateTime),
  );
  return processed;
}

class _ExerciseChartCardState extends State<_ExerciseChartCard> {
  static final Map<String, List<Map<String, dynamic>>> _rawHistoryCache = {};
  static final Map<String, List<Map<String, dynamic>>> _historyCache = {};
  List<Map<String, dynamic>> _allHistory = [];
  List<Map<String, dynamic>> _history = [];
  int _historyOffset = 0;
  bool _isDragging = false;
  double _dragDeltaPx = 0.0;
  int? _lastHapticStep;

  static const int _batchSize = 7;

  List<Map<String, dynamic>> _sliceHistory(
    List<Map<String, dynamic>> source,
    int offset,
  ) {
    final total = source.length;
    final maxOffset = (total - _batchSize).clamp(0, total);
    final clampedOffset = offset.clamp(0, maxOffset);
    final end = total - clampedOffset;
    final start = (end - _batchSize).clamp(0, total);
    return source.sublist(start, end);
  }
  bool _isLoading = true;
  LineBarSpot? _touchedSpot;

  String _formatWeight(double value) {
    final text = value.toString();
    if (!text.contains('.')) return text;

    return text
        .replaceFirst(RegExp(r'\.0+$'), '')
        .replaceFirst(RegExp(r'(\.\d*?)0+$'), r'$1');
  }

  @override
  void initState() {
    super.initState();
    widget.activeTooltipExerciseId.addListener(_handleActiveTooltipChanged);
    final cacheKey = '${widget.exercise.id}_${widget.settings.curveType}';
    final cached = _historyCache[cacheKey];
    if (cached != null) {
      _allHistory = cached;
      _history = _sliceHistory(cached, _historyOffset);
      _isLoading = false;
    } else {
      final rawCached = _rawHistoryCache[widget.exercise.id];
      if (rawCached != null) {
        final processed = _processExerciseHistory(
          rawCached,
          widget.settings.curveType,
        );
        _historyCache[cacheKey] = processed;
        _allHistory = processed;
        _history = _sliceHistory(processed, _historyOffset);
        _isLoading = false;
      }
    }
    _loadHistory();
  }

  @override
  void didUpdateWidget(covariant _ExerciseChartCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeTooltipExerciseId != widget.activeTooltipExerciseId) {
      oldWidget.activeTooltipExerciseId.removeListener(_handleActiveTooltipChanged);
      widget.activeTooltipExerciseId.addListener(_handleActiveTooltipChanged);
    }
    if (widget.exercise != oldWidget.exercise ||
        widget.userId != oldWidget.userId) {
      _historyOffset = 0;
      _isDragging = false;
      _dragDeltaPx = 0.0;
      _touchedSpot = null;
      _loadHistory();
    }
  }

  @override
  void dispose() {
    widget.activeTooltipExerciseId.removeListener(_handleActiveTooltipChanged);
    super.dispose();
  }

  void _handleActiveTooltipChanged() {
    if (widget.activeTooltipExerciseId.value != widget.exercise.id &&
        _touchedSpot != null) {
      setState(() {
        _touchedSpot = null;
      });
    }
  }

  void _selectSpot(LineBarSpot spot) {
    widget.activeTooltipExerciseId.value = widget.exercise.id;
    setState(() {
      _touchedSpot = spot;
    });
  }

  void _showCurveTypeModal() {
    HapticFeedback.lightImpact();
    const curveOptions = [
      {
        'value': 'poids-moyen',
        'label': 'Poids moyen',
        'description': 'Poids moyen soulevé par série lors de la séance.',
      },
      {
        'value': 'poids-maximum',
        'label': 'Poids maximum',
        'description': 'Poids le plus élevé atteint sur une série lors de la séance.',
      },
      {
        'value': 'poids-total',
        'label': 'Poids total',
        'description': 'Somme de tous les poids soulevés sur l’ensemble des séries de la séance.',
      },
      {
        'value': 'repetition-moyenne',
        'label': 'Répétition moyenne',
        'description': 'Nombre moyen de répétitions effectuées par série lors de la séance.',
      },
      {
        'value': 'repetition-maximum',
        'label': 'Répétition maximum',
        'description': 'Nombre maximal de répétitions effectuées sur une série lors de la séance.',
      },
      {
        'value': 'repetitions-totales',
        'label': 'Répétitions totales',
        'description': 'Nombre total de répétitions effectuées sur l’ensemble de la séance.',
      },
    ];

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      barrierColor: GliftTheme.barrierColor,
      isScrollControlled: true,
      builder: (sheetContext) {
        final bottomPadding = MediaQuery.of(sheetContext).padding.bottom;
        return Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
          ),
          padding: EdgeInsets.fromLTRB(20, 12, 20, bottomPadding + 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: GliftColors.brandStrong,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Text(
                'TYPE DE COURBE',
                style: GoogleFonts.quicksand(
                  color: GliftColors.greyMedium,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.4,
                ),
              ),
              const SizedBox(height: 12),
              Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: GliftColors.borderSoft),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: curveOptions.map((option) {
                    final isSelected = widget.settings.curveType == option['value'];
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () {
                        HapticFeedback.lightImpact();
                        Navigator.of(sheetContext).pop();
                        if (!isSelected) {
                          widget.onSettingsChanged(
                            widget.settings.copyWith(curveType: option['value']),
                          );
                        }
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    option['label']!,
                                    style: GoogleFonts.quicksand(
                                      color: GliftColors.brandStrong,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    option['description']!,
                                    style: GoogleFonts.quicksand(
                                      color: GliftColors.textBody,
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      height: 1.3,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            SvgPicture.asset(
                              isSelected
                                  ? 'assets/icons/Suivi_vert.svg'
                                  : 'assets/icons/Suivi_gris.svg',
                              colorMapper: GliftColors.svgColorMapperFor(
                                isSelected
                                    ? 'assets/icons/Suivi_vert.svg'
                                    : 'assets/icons/Suivi_gris.svg',
                              ),
                              width: 24,
                              height: 24,
                            ),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  void _clearTooltip() {
    if (_touchedSpot != null) {
      setState(() {
        _touchedSpot = null;
      });
    }
    if (widget.activeTooltipExerciseId.value == widget.exercise.id) {
      widget.activeTooltipExerciseId.value = null;
    }
  }

  Future<void> _loadHistory() async {
    try {
      final history = await widget.repository.getExerciseHistory(
        widget.exercise.id,
        widget.userId,
      );

      _rawHistoryCache[widget.exercise.id] = history;
      final allProcessedHistory = _processExerciseHistory(
        history,
        widget.settings.curveType,
      );

      final chartHistory = _sliceHistory(allProcessedHistory, _historyOffset);

      final cacheKey = '${widget.exercise.id}_${widget.settings.curveType}';
      _historyCache[cacheKey] = allProcessedHistory;
      if (mounted) {
        setState(() {
          _allHistory = allProcessedHistory;
          _history = chartHistory;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('Error loading history: $e');
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: SettingsService.instance.weightUnitNotifier,
      builder: (context, weightUnit, _) {
        const int desiredGridLines = 5;
        const double gridLineSpacingPx = 38;
        const double chartOverheadHeight = 140;

        double minX = 0;
        double maxX = 6;
        int xOffset = 0;
        final int maxOffset = (_allHistory.length - _batchSize).clamp(0, _allHistory.length);
        final int clampedOffset = _historyOffset.clamp(0, maxOffset);

        double realMinY = 0;
        double interval = 25;
        double chartMaxY = 100;

        final isWeightCurve = widget.settings.curveType.startsWith('poids');
        final isImperial = weightUnit == 'imperial' && isWeightCurve;
        final double conversion = isImperial ? 2.20462 : 1.0;
        final String unitLabel = isWeightCurve 
            ? (isImperial ? 'lb' : 'kg')
            : 'rép';

        if (_history.isNotEmpty) {
          double convertValue(double v) => isImperial ? (v * conversion).roundToDouble() : v;
          final values = _history.map((e) => convertValue(e['value'] as double)).toList();
          double minV = values.reduce((a, b) => a < b ? a : b);
          double maxV = values.reduce((a, b) => a > b ? a : b);

          // Initial range estimate
          double minFloor = minV.floorToDouble();
          double maxCeil = maxV.ceilToDouble();
          if (minFloor == maxCeil) maxCeil += 5;

          double range = maxCeil - minFloor;
          double rawInterval = range / (desiredGridLines - 1);
          if (rawInterval < 1) rawInterval = 1;
          interval = rawInterval.ceilToDouble();

          // Snap min to interval and ensure padding from bottom
          // We want the lowest point to be at least 20% of an interval above the bottom line
          double snappedMin = (minFloor / interval).floorToDouble() * interval;
          if (minV - snappedMin < interval * 0.2) {
            snappedMin -= interval;
          }
          realMinY = max(0, snappedMin);

          // Recalculate interval to ensure we cover the max value
          // We have fixed number of lines starting from realMinY
          double neededRange = maxV - realMinY;
          rawInterval = neededRange / (desiredGridLines - 1);
          if (rawInterval < 1) rawInterval = 1;
          interval = rawInterval.ceilToDouble();

          // Enforce multiples of 5 if interval is large enough
          if (interval >= 5) {
            interval = ((interval / 5).ceil() * 5).toDouble();
          }

          chartMaxY = interval * (desiredGridLines - 1);

          // Ensure the highest point has headroom from the top line (symmetrical to bottom padding)
          if ((chartMaxY + realMinY) - maxV < interval * 0.2) {
            interval += interval >= 5 ? 5 : 1;
            chartMaxY = interval * (desiredGridLines - 1);
          }

          const int windowSize = _batchSize;
          xOffset = (windowSize - _history.length) ~/ 2;
          minX = 0;
          maxX = (windowSize - 1).toDouble();
        }

        // Dynamic width calculation
        double reservedWidth = 65; // Default fallback
        if (_history.isNotEmpty) {
           final textStyle = GoogleFonts.quicksand(
              color: GliftColors.brandStrong,
              fontSize: 12,
              fontWeight: FontWeight.w700,
           );

           // Measure the widest possible label
           // We check 0, max, and maybe a middle value.
           // Usually max value is the widest unless negative (not here) or decimal formatting changes length.
           // Let's measure the max value label.
           String maxLabel = '${_formatWeight(chartMaxY + realMinY)} $unitLabel';
           
           final TextPainter textPainter = TextPainter(
             text: TextSpan(text: maxLabel, style: textStyle),
             maxLines: 1,
             textDirection: ui.TextDirection.ltr,
           )..layout();
           
           // Calculate reservedSize: text width + 24px gap (matching yAxisGap on glift-web)
           // The text is aligned left, so adding 24px creates a clean separation before the grid/curve begins.
           reservedWidth = textPainter.width + 24;
           // Minimum width fallback
           if (reservedWidth < 50) reservedWidth = 50;
        }

        return Container(
      width: double.infinity,
      height: chartOverheadHeight + (desiredGridLines - 1) * gridLineSpacingPx,
      padding: const EdgeInsets.fromLTRB(20, 20, 25, 20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: GliftColors.borderSoft),
      ),
      child: Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.exercise.exercise.trim().isEmpty ? "Exercice sans nom" : widget.exercise.exercise,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.quicksand(
                        color: GliftColors.brandStrong,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  GestureDetector(
                    onTap: _showCurveTypeModal,
                    child: SvgPicture.asset(
                      widget.settings.curveType.startsWith('poids')
                          ? 'assets/icons/Poids.svg'
                          : 'assets/icons/Rép.svg',
                      colorMapper: GliftColors.svgColorMapperFor(widget.settings.curveType.startsWith('poids')
                          ? 'assets/icons/Poids.svg'
                          : 'assets/icons/Rép.svg'),
                      width: 20,
                      height: 20,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Expanded(
                child: _isLoading
                    ? const GliftLoader()
                    : _history.isEmpty
                        ? const SizedBox.shrink()
                        : LayoutBuilder(
                            builder: (context, constraints) {
                              double? tooltipLeft;
                              double? tooltipTop;

                              if (_touchedSpot != null) {
                                final spot = _touchedSpot!;
                                final chartWidth = constraints.maxWidth - reservedWidth; // Subtract reservedSize
                                final chartHeight = constraints.maxHeight - 41; // Subtract bottomTitles reservedSize

                                // Calculate xPercent based on the fixed view range (minX to maxX)
                                final double targetMinX = _allHistory.length >= _batchSize
                                    ? (_allHistory.length - _batchSize - clampedOffset).toDouble()
                                    : minX;
                                final double targetMaxX = _allHistory.length >= _batchSize
                                    ? targetMinX + (_batchSize - 1)
                                    : maxX;
                                final xPercent = (spot.x - targetMinX) / (targetMaxX - targetMinX);

                                final yPercent = spot.y / chartMaxY;

                                // spotPxX starts after reservedWidth
                                const double edgePad = 14.0;
                                final spotPxX = reservedWidth + edgePad + xPercent * (chartWidth - edgePad * 2).clamp(1.0, double.infinity);
                                final spotPxY = chartHeight * (1 - yPercent);

                                tooltipLeft = spotPxX;
                                tooltipTop = spotPxY -
                                    16; // 10px spacing + 6px dot radius
                              }

                              return TapRegion(
                                enabled: _touchedSpot != null,
                                onTapOutside: (_) => _clearTooltip(),
                                child: Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                  SizedBox.expand(
                                    child: Stack(
                                      children: [
                                        // Fixed Y-axis labels aligned to the 5 horizontal grid lines
                                        Positioned(
                                          left: 0,
                                          top: 0,
                                          width: reservedWidth,
                                          height: constraints.maxHeight - 41,
                                          child: Stack(
                                            clipBehavior: Clip.none,
                                            children: List.generate(desiredGridLines, (i) {
                                              final double gridValue = realMinY + (desiredGridLines - 1 - i) * interval;
                                              final int displayValue = gridValue.round();
                                              final double plotHeight = constraints.maxHeight - 41;
                                              final double yPos = (i / (desiredGridLines - 1)) * plotHeight;
                                              return Positioned(
                                                left: 0,
                                                top: yPos - 8,
                                                child: Text(
                                                  '$displayValue $unitLabel',
                                                  style: GoogleFonts.quicksand(
                                                    color: GliftColors.brandStrong,
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                  textAlign: TextAlign.left,
                                                ),
                                              );
                                            }),
                                          ),
                                        ),
                                        Positioned.fill(
                                          left: reservedWidth,
                                          child: Stack(
                                            children: [
                                              ...List.generate(desiredGridLines, (i) {
                                                final double plotHeight = constraints.maxHeight - 41;
                                                final double yPos = (i / (desiredGridLines - 1)) * plotHeight;
                                                return Positioned(
                                                  left: 0,
                                                  right: 0,
                                                  top: i == desiredGridLines - 1 ? yPos - 1 : yPos,
                                                  child: Container(
                                                    height: 1,
                                                    color: GliftColors.surfaceSubtle,
                                                  ),
                                                );
                                              }),
                                              Builder(
                                            builder: (context) {
                                              const double edgePad = 14.0;
                                              final double plotWidth = (constraints.maxWidth - reservedWidth).clamp(1.0, double.infinity);
                                              final double innerPlotWidth = (plotWidth - edgePad * 2).clamp(1.0, double.infinity);
                                              final bool useFullTimeline = _allHistory.length >= _batchSize;
                                              final double slotWidth = innerPlotWidth / (_batchSize - 1);
                                              final int targetStartIndex = useFullTimeline
                                                  ? (_allHistory.length - _batchSize - clampedOffset)
                                                  : 0;
                                              final double baseTranslateX = useFullTimeline ? -(targetStartIndex * slotWidth) : 0.0;
                                              final double minTranslateX = useFullTimeline ? -((_allHistory.length - _batchSize) * slotWidth) : 0.0;
                                              final double targetTranslateX = useFullTimeline
                                                  ? (baseTranslateX + (_isDragging ? _dragDeltaPx : 0.0)).clamp(minTranslateX, 0.0)
                                                  : 0.0;
                                              final List<Map<String, dynamic>> sourceHistory = useFullTimeline ? _allHistory : _history;
                                              final int effOffset = useFullTimeline ? 0 : xOffset;
                                              final double effMinX = 0.0;
                                              final double effMaxX = useFullTimeline
                                                  ? (sourceHistory.length - 1).toDouble()
                                                  : maxX;
                                              final double innerChartWidth = useFullTimeline
                                                  ? (sourceHistory.length - 1) * slotWidth
                                                  : innerPlotWidth;
                                              final double fullChartWidth = innerChartWidth + edgePad * 2;

                                              return GestureDetector(
                                                behavior: HitTestBehavior.translucent,
                                                onHorizontalDragStart: useFullTimeline
                                                    ? (_) {
                                                        _clearTooltip();
                                                        _lastHapticStep = (baseTranslateX / slotWidth).round();
                                                        setState(() {
                                                          _isDragging = true;
                                                          _dragDeltaPx = 0.0;
                                                        });
                                                      }
                                                    : null,
                                                onHorizontalDragUpdate: useFullTimeline
                                                    ? (details) {
                                                        final double nextDelta = _dragDeltaPx + details.delta.dx;
                                                        final double nextTranslateX = (baseTranslateX + nextDelta).clamp(minTranslateX, 0.0);
                                                        final int currentStep = (nextTranslateX / slotWidth).round();
                                                        if (_lastHapticStep != null && currentStep != _lastHapticStep) {
                                                          _lastHapticStep = currentStep;
                                                          HapticFeedback.selectionClick();
                                                        }
                                                        setState(() {
                                                          _dragDeltaPx = nextDelta;
                                                        });
                                                      }
                                                    : null,
                                                onHorizontalDragEnd: useFullTimeline
                                                    ? (details) {
                                                        final double velocity = details.primaryVelocity ?? 0.0;
                                                        final double projectedDeltaPx = _dragDeltaPx + velocity * 0.12;
                                                        final int deltaSessions = (projectedDeltaPx / slotWidth).round();
                                                        final int nextOffset = (clampedOffset + deltaSessions).clamp(0, maxOffset);
                                                        _lastHapticStep = null;
                                                        setState(() {
                                                          _isDragging = false;
                                                          _dragDeltaPx = 0.0;
                                                          _historyOffset = nextOffset;
                                                          _history = _sliceHistory(_allHistory, nextOffset);
                                                        });
                                                      }
                                                    : null,
                                                onHorizontalDragCancel: useFullTimeline
                                                    ? () {
                                                        _lastHapticStep = null;
                                                        setState(() {
                                                          _isDragging = false;
                                                          _dragDeltaPx = 0.0;
                                                        });
                                                      }
                                                    : null,
                                                child: ClipRect(
                                                  child: TweenAnimationBuilder<double>(
                                                    tween: Tween<double>(
                                                      begin: targetTranslateX,
                                                      end: targetTranslateX,
                                                    ),
                                                    duration: _isDragging ? Duration.zero : const Duration(milliseconds: 220),
                                                    curve: Curves.easeOutCubic,
                                                    builder: (context, animatedTranslateX, child) {
                                                      return Stack(
                                                        clipBehavior: Clip.hardEdge,
                                                        children: [
                                                          Positioned(
                                                            left: animatedTranslateX,
                                                            top: 0,
                                                            width: fullChartWidth,
                                                            height: constraints.maxHeight,
                                                            child: child!,
                                                          ),
                                                        ],
                                                      );
                                                    },
                                                    child: Padding(
                                                        padding: const EdgeInsets.symmetric(horizontal: edgePad),
                                                        child: SizedBox(
                                                          width: innerChartWidth,
                                                          height: constraints.maxHeight,
                                                          child: LineChart(
                                      LineChartData(
                                                  clipData: realMinY > 0
                                                      ? const FlClipData(top: true, bottom: true, left: false, right: false)
                                                      : const FlClipData.none(),
                                                  gridData: const FlGridData(show: false),
                                titlesData: FlTitlesData(
                                  show: true,
                                  rightTitles: const AxisTitles(
                                    sideTitles: SideTitles(showTitles: false),
                                  ),
                                  topTitles: const AxisTitles(
                                    sideTitles: SideTitles(showTitles: false),
                                  ),
                                  bottomTitles: AxisTitles(
                                    sideTitles: SideTitles(
                                      showTitles: true,
                                      reservedSize:
                                          41, // Reduced to 41px as requested
                                      interval: 1,
                                      getTitlesWidget: (value, meta) {
                                        // Strictly enforce integer labels
                                        if (value % 1 != 0) return const SizedBox.shrink(); final int offset = effOffset;
                                          final index = (value - offset).round();
                                          if (index >= 0 && index < sourceHistory.length) {
                                            final date = sourceHistory[index]['date'] as DateTime;
                                          return Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              const SizedBox(height: 10),
                                              Text(
                                                DateFormat('dd').format(date),
                                                style: GoogleFonts.quicksand(
                                                  color: GliftColors.brandStrong,
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                              Text(
                                                DateFormat(
                                                  'MMM',
                                                  'fr_FR',
                                                ).format(date),
                                                style: GoogleFonts.quicksand(
                                                  color: GliftColors.greyMedium,
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ],
                                          );
                                        }
                                        return const SizedBox.shrink();
                                      },
                                    ),
                                  ),
                                  leftTitles: const AxisTitles(
                                    sideTitles: SideTitles(showTitles: false),
                                  ),
                                ),
                                borderData: FlBorderData(show: false),
                                minX: effMinX,
                                maxX: effMaxX,
                                minY: 0, // Chart starts at 0
                                maxY: chartMaxY, // Chart ends at range
                                lineBarsData: [
                                  LineChartBarData(
                                    showingIndicators: () {
                                      if (_touchedSpot == null) return <int>[];
                                      final int offset = effOffset;
                                      final index = (_touchedSpot!.x - offset).round();
                                      if (index >= 0 && index < sourceHistory.length) {
                                        return [index];
                                      }
                                      return <int>[];
                                    }(),
                                    spots: sourceHistory.asMap().entries.map((e) {
                                      final int offset = effOffset;
                                      return FlSpot(
                                        e.key.toDouble() + offset,
                                        ((e.value['value'] as double) * conversion) - realMinY,
                                      );
                                    }).toList(),
                                    isCurved: true,
                                    curveSmoothness: 0.35,
                                    preventCurveOverShooting:
                                        true, // Prevent curve from dipping below lines
                                    color: GliftColors.focusRing,
                                    barWidth: 2,
                                    isStrokeCapRound: true,
                                    dotData: FlDotData(
                                      show: _history.length <= 20,
                                      getDotPainter:
                                          (spot, percent, barData, index) {
                                            return FlDotCirclePainter(
                                              radius: 4,
                                              color: GliftColors.brandPrimary,
                                              strokeWidth: 2,
                                              strokeColor: Colors.white,
                                            );
                                          },
                                    ),
                                    belowBarData: BarAreaData(
                                      show: true,
                                      gradient: LinearGradient(
                                        begin: Alignment.topCenter,
                                        end: Alignment.bottomCenter,
                                        colors: [
                                          GliftColors.brandPrimary.withValues(alpha: 0.2),
                                          GliftColors.brandPrimary.withValues(alpha: 0.0),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                                lineTouchData: LineTouchData(
                                  enabled: true,
                                  handleBuiltInTouches: false,
                                  touchSpotThreshold: 25,
                                  getTouchedSpotIndicator:
                                      (barData, spotIndexes) {
                                        return spotIndexes.map((barSpot) {
                                          return TouchedSpotIndicatorData(
                                            const FlLine(
                                              color: Colors.transparent,
                                              strokeWidth: 0,
                                            ),
                                            FlDotData(
                                              show: true,
                                              getDotPainter:
                                                  (
                                                    spot,
                                                    percent,
                                                    barData,
                                                    index,
                                                  ) {
                                                    return FlDotCirclePainter(
                                                      radius: 6,
                                                      color: GliftColors.brandPrimary,
                                                      strokeWidth: 2,
                                                      strokeColor: Colors.white,
                                                    );
                                                  },
                                            ),
                                          );
                                        }).toList();
                                      },
                                  touchCallback: (event, response) {
                                    if (response != null &&
                                        response.lineBarSpots != null &&
                                        response.lineBarSpots!.isNotEmpty) {
                                      final spot = response.lineBarSpots!.first;

                                      if (event is FlTapDownEvent) {
                                        final isSameSpot = _touchedSpot != null &&
                                            _touchedSpot!.x == spot.x &&
                                            _touchedSpot!.y == spot.y;

                                        if (isSameSpot) {
                                          _clearTooltip();
                                        } else {
                                          _selectSpot(spot);
                                          HapticFeedback.lightImpact();
                                        }
                                        return;
                                      }

                                      if (event is FlPanStartEvent || event is FlPanUpdateEvent) {
                                        final isNewSpot = _touchedSpot == null ||
                                            _touchedSpot!.x != spot.x ||
                                            _touchedSpot!.y != spot.y;

                                        if (isNewSpot) {
                                          _selectSpot(spot);
                                          HapticFeedback.lightImpact();
                                        }
                                        return;
                                      }
                                    } else if (event is FlTapDownEvent || event is FlPanDownEvent) {
                                      _clearTooltip();
                                    }
                                  },
                                  touchTooltipData: LineTouchTooltipData(
                                    tooltipPadding: EdgeInsets.zero,
                                    tooltipMargin: 0,
                                    getTooltipItems: (touchedSpots) =>
                                        touchedSpots
                                            .map(
                                              (_) => const LineTooltipItem(
                                                '',
                                                TextStyle(
                                                  color: Colors.transparent,
                                                ),
                                              ),
                                            )
                                            .toList(),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                          if (_touchedSpot != null &&
                              tooltipLeft != null &&
                              tooltipTop != null)
                            Positioned(
                              left: tooltipLeft,
                              top: tooltipTop,
                              child: FractionalTranslation(
                                translation: const Offset(-0.5, -1.0),
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTapDown: (_) => _clearTooltip(),
                                  child: Builder(
                                    builder: (context) {
                                      final List<Map<String, dynamic>> sourceHistory = _allHistory.length >= _batchSize ? _allHistory : _history;
                                      final int offset = _allHistory.length >= _batchSize ? 0 : xOffset;
                                      final index = (_touchedSpot!.x - offset).round();
                                      final bool hasPoint = index >= 0 && index < sourceHistory.length;
                                      final String valueLabel = hasPoint
                                          ? '${_formatWeight((sourceHistory[index]['value'] as double) * conversion)} $unitLabel'
                                          : '';
                                      final String dateLabel = hasPoint
                                          ? DateFormat('dd/MM/yyyy').format(sourceHistory[index]['date'] as DateTime)
                                          : '';
                                      return _TooltipWithArrow(
                                        backgroundColor: GliftColors.navyDeep,
                                        dateLabel: dateLabel,
                                        label: valueLabel,
                                      );
                                    },
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    );
                    },
                  ),
          ),
            ],
          ),
          if (!_isLoading && _history.isEmpty)
            Positioned.fill(
              child: Center(
                child: Text(
                  'Aucune donnée disponible',
                  style: GoogleFonts.quicksand(
                    color: GliftColors.greyMedium,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
      },
    );
  }
}

class _TooltipWithArrow extends StatelessWidget {
  final Color backgroundColor;
  final String? dateLabel;
  final String label;

  const _TooltipWithArrow({
    required this.backgroundColor,
    this.dateLabel,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: backgroundColor,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (dateLabel != null && dateLabel!.isNotEmpty) ...[
                Text(
                  dateLabel!,
                  textAlign: TextAlign.center,
                  style: GoogleFonts.quicksand(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w500,
                    height: 1.0,
                  ),
                ),
                const SizedBox(height: 6),
              ],
              Text(
                label,
                textAlign: TextAlign.center,
                style: GoogleFonts.quicksand(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  height: 1.0,
                ),
              ),
            ],
          ),
        ),
        CustomPaint(
          size: const Size(12, 6),
          painter: _TooltipArrowPainter(backgroundColor),
        ),
      ],
    );
  }
}

class _TooltipArrowPainter extends CustomPainter {
  final Color color;

  const _TooltipArrowPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width / 2, size.height)
      ..lineTo(size.width, 0)
      ..close();

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
