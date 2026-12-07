import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const QuranApp());
}

class AyahItem {
  final int numberInSurah;
  final int globalNumber;
  final String text;
  final int juz;
  final int page;

  const AyahItem({
    required this.numberInSurah,
    required this.globalNumber,
    required this.text,
    required this.juz,
    required this.page,
  });

  factory AyahItem.fromJson(Map<String, dynamic> json) {
    return AyahItem(
      numberInSurah: json['numberInSurah'] as int? ?? 1,
      globalNumber: json['number'] as int? ?? 1,
      text: (json['text'] as String? ?? '').trim(),
      juz: json['juz'] as int? ?? 1,
      page: json['page'] as int? ?? 1,
    );
  }
}

class SurahItem {
  final int number;
  final String name;
  final String englishName;
  final String revelationType;
  final List<AyahItem> ayahs;

  const SurahItem({
    required this.number,
    required this.name,
    required this.englishName,
    required this.revelationType,
    required this.ayahs,
  });

  factory SurahItem.fromJson(Map<String, dynamic> json) {
    final rawAyahs = (json['ayahs'] as List<dynamic>? ?? [])
        .map((e) => AyahItem.fromJson(e as Map<String, dynamic>))
        .toList();
    return SurahItem(
      number: json['number'] as int? ?? 1,
      name: (json['name'] as String? ?? '').trim(),
      englishName: (json['englishName'] as String? ?? '').trim(),
      revelationType: (json['revelationType'] as String? ?? '').trim(),
      ayahs: rawAyahs,
    );
  }
}

class QuranRepository {
  static const String _cacheKey = 'full_quran_uthmani_v1';
  static const String _apiUrl = 'https://api.alquran.cloud/v1/quran/quran-uthmani';

  Future<List<SurahItem>> loadQuran({bool forceRefresh = false}) async {
    final prefs = await SharedPreferences.getInstance();

    if (!forceRefresh) {
      final cached = prefs.getString(_cacheKey);
      if (cached != null && cached.isNotEmpty) {
        try {
          return _parseSurahs(cached);
        } catch (_) {
          await prefs.remove(_cacheKey);
        }
      }
    }

    try {
      final response = await http
          .get(Uri.parse(_apiUrl))
          .timeout(const Duration(seconds: 30));

      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final data = decoded['data'] as Map<String, dynamic>?;
        final surahsJson = data?['surahs'] as List<dynamic>?;
        if (surahsJson != null && surahsJson.isNotEmpty) {
          await prefs.setString(_cacheKey, response.body);
          return surahsJson
              .map((s) => SurahItem.fromJson(s as Map<String, dynamic>))
              .toList();
        }
      }
      throw HttpException('تعذر جلب نص القرآن الكريم (${response.statusCode})');
    } on SocketException {
      final fallback = prefs.getString(_cacheKey);
      if (fallback != null && fallback.isNotEmpty) {
        return _parseSurahs(fallback);
      }
      throw const SocketException('لا يوجد اتصال بالإنترنت');
    } on TimeoutException {
      final fallback = prefs.getString(_cacheKey);
      if (fallback != null && fallback.isNotEmpty) {
        return _parseSurahs(fallback);
      }
      throw TimeoutException('انتهت مهلة الاتصال بالخادم');
    }
  }

  List<SurahItem> _parseSurahs(String rawBody) {
    final decoded = jsonDecode(rawBody) as Map<String, dynamic>;
    final data = decoded['data'] as Map<String, dynamic>?;
    final surahsJson = data?['surahs'] as List<dynamic>? ?? [];
    return surahsJson
        .map((s) => SurahItem.fromJson(s as Map<String, dynamic>))
        .toList();
  }
}

class QuranApp extends StatelessWidget {
  const QuranApp({super.key});

  @override
  Widget build(BuildContext context) {
    const seedColor = Color(0xFF0F5132);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'القرآن الكريم',
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: seedColor,
          brightness: Brightness.light,
          surface: const Color(0xFFF7F4EB),
        ),
        scaffoldBackgroundColor: const Color(0xFFF7F4EB),
        appBarTheme: const AppBarTheme(
          centerTitle: true,
          backgroundColor: Color(0xFF0F5132),
          foregroundColor: Colors.white,
          elevation: 0,
        ),
      ),
      builder: (context, child) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: const QuranHomeScreen(),
    );
  }
}

class QuranHomeScreen extends StatefulWidget {
  const QuranHomeScreen({super.key});

  @override
  State<QuranHomeScreen> createState() => _QuranHomeScreenState();
}

class _QuranHomeScreenState extends State<QuranHomeScreen> {
  final QuranRepository _repository = QuranRepository();
  final AudioPlayer _audioPlayer = AudioPlayer();

  List<SurahItem> _surahs = [];
  bool _isLoading = true;
  String? _errorMessage;

  int _selectedSurahIndex = 0;
  int _selectedAyahIndex = 0;
  bool _isBlindMode = false;
  bool _revealFullAyah = false;
  bool _isPlayingAudio = false;
  bool _isAudioLoading = false;
  String? _audioError;
  String _selectedReciterFolder = 'Abdul_Basit_Murattal_64kbps';

  StreamSubscription<PlayerState>? _playerStateSub;
  StreamSubscription<void>? _playerCompleteSub;

  static const Map<String, String> _reciters = {
    'Abdul_Basit_Murattal_64kbps': 'عبد الباسط عبد الصمد (مرتل)',
    'Alafasy_128kbps': 'مشاري راشد العفاسي',
    'Husary_64kbps': 'محمود خليل الحصري',
    'Minshawi_Murattal_128kbps': 'محمد صديق المنشاوي (مرتل)',
  };

  @override
  void initState() {
    super.initState();
    _playerStateSub = _audioPlayer.onPlayerStateChanged.listen((state) {
      if (!mounted) return;
      setState(() {
        _isPlayingAudio = state == PlayerState.playing;
        if (state == PlayerState.playing || state == PlayerState.stopped || state == PlayerState.completed) {
          _isAudioLoading = false;
        }
      });
    });
    _playerCompleteSub = _audioPlayer.onPlayerComplete.listen((_) {
      if (!mounted) return;
      setState(() {
        _isPlayingAudio = false;
        _isAudioLoading = false;
      });
      _moveToNextAyah(autoPlay: _isPlayingAudio);
    });
    _loadProgressAndQuran();
  }

  @override
  void dispose() {
    _playerStateSub?.cancel();
    _playerCompleteSub?.cancel();
    _audioPlayer.dispose();
    super.dispose();
  }

  Future<void> _loadProgressAndQuran({bool forceRefresh = false}) async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    final prefs = await SharedPreferences.getInstance();
    final savedSurah = prefs.getInt('saved_surah_index') ?? 0;
    final savedAyah = prefs.getInt('saved_ayah_index') ?? 0;
    final savedReciter = prefs.getString('saved_reciter') ?? 'Abdul_Basit_Murattal_64kbps';

    try {
      final surahs = await _repository.loadQuran(forceRefresh: forceRefresh);
      if (!mounted) return;
      final validSurah = surahs.isEmpty ? 0 : savedSurah.clamp(0, surahs.length - 1);
      final ayahCount = surahs.isEmpty ? 1 : surahs[validSurah].ayahs.length;
      final validAyah = savedAyah.clamp(0, ayahCount > 0 ? ayahCount - 1 : 0);

      setState(() {
        _surahs = surahs;
        _selectedSurahIndex = validSurah;
        _selectedAyahIndex = validAyah;
        _selectedReciterFolder = _reciters.containsKey(savedReciter)
            ? savedReciter
            : 'Abdul_Basit_Murattal_64kbps';
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = _formatError(e);
        _isLoading = false;
      });
    }
  }

  String _formatError(Object error) {
    if (error is SocketException) {
      return 'تعذر الاتصال بالإنترنت. تأكد من تشغيل الشبكة ثم أعد المحاولة.';
    }
    if (error is TimeoutException) {
      return 'استغرق الاتصال وقتًا أطول من المعتاد. أعد المحاولة.';
    }
    return 'حدث خطأ أثناء تحميل بيانات القرآن الكريم. أعد المحاولة.';
  }

  Future<void> _saveProgress() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('saved_surah_index', _selectedSurahIndex);
    await prefs.setInt('saved_ayah_index', _selectedAyahIndex);
    await prefs.setString('saved_reciter', _selectedReciterFolder);
  }

  SurahItem? get _currentSurah {
    if (_surahs.isEmpty || _selectedSurahIndex >= _surahs.length) return null;
    return _surahs[_selectedSurahIndex];
  }

  AyahItem? get _currentAyah {
    final surah = _currentSurah;
    if (surah == null || surah.ayahs.isEmpty || _selectedAyahIndex >= surah.ayahs.length) {
      return null;
    }
    return surah.ayahs[_selectedAyahIndex];
  }

  String _firstThreeWords(String ayahText) {
    final words = ayahText
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return '';
    return words.take(3).join(' ');
  }

  String _buildAudioUrl(int surahNumber, int ayahNumber) {
    final s = surahNumber.toString().padLeft(3, '0');
    final a = ayahNumber.toString().padLeft(3, '0');
    return 'https://everyayah.com/data/$_selectedReciterFolder/$s$a.mp3';
  }

  Future<void> _togglePlayCurrentAyah() async {
    final surah = _currentSurah;
    final ayah = _currentAyah;
    if (surah == null || ayah == null) return;

    setState(() {
      _audioError = null;
    });

    if (_isPlayingAudio) {
      await _audioPlayer.pause();
      return;
    }

    setState(() {
      _isAudioLoading = true;
    });

    try {
      final url = _buildAudioUrl(surah.number, ayah.numberInSurah);
      await _audioPlayer.stop();
      await _audioPlayer.play(UrlSource(url));
      if (_isBlindMode) {
        setState(() {
          _revealFullAyah = true;
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isAudioLoading = false;
        _isPlayingAudio = false;
        _audioError = 'تعذر تشغيل صوت الآية. تحقق من الاتصال بالإنترنت.';
      });
    }
  }

  Future<void> _selectSurah(int newSurahIndex) async {
    if (newSurahIndex < 0 || newSurahIndex >= _surahs.length) return;
    await _audioPlayer.stop();
    setState(() {
      _selectedSurahIndex = newSurahIndex;
      _selectedAyahIndex = 0;
      _revealFullAyah = false;
      _isPlayingAudio = false;
      _isAudioLoading = false;
      _audioError = null;
    });
    await _saveProgress();
  }

  Future<void> _selectAyah(int newAyahIndex) async {
    final surah = _currentSurah;
    if (surah == null || newAyahIndex < 0 || newAyahIndex >= surah.ayahs.length) {
      return;
    }
    await _audioPlayer.stop();
    setState(() {
      _selectedAyahIndex = newAyahIndex;
      _revealFullAyah = false;
      _isPlayingAudio = false;
      _isAudioLoading = false;
      _audioError = null;
    });
    await _saveProgress();
  }

  Future<void> _moveToNextAyah({bool autoPlay = false}) async {
    final surah = _currentSurah;
    if (surah == null) return;

    if (_selectedAyahIndex + 1 < surah.ayahs.length) {
      await _selectAyah(_selectedAyahIndex + 1);
      if (autoPlay) {
        await _togglePlayCurrentAyah();
      }
    } else if (_selectedSurahIndex + 1 < _surahs.length) {
      await _selectSurah(_selectedSurahIndex + 1);
      if (autoPlay) {
        await _togglePlayCurrentAyah();
      }
    }
  }

  Future<void> _moveToPreviousAyah() async {
    if (_selectedAyahIndex > 0) {
      await _selectAyah(_selectedAyahIndex - 1);
    } else if (_selectedSurahIndex > 0) {
      final prevSurahIndex = _selectedSurahIndex - 1;
      final prevAyahCount = _surahs[prevSurahIndex].ayahs.length;
      await _audioPlayer.stop();
      setState(() {
        _selectedSurahIndex = prevSurahIndex;
        _selectedAyahIndex = prevAyahCount > 0 ? prevAyahCount - 1 : 0;
        _revealFullAyah = false;
        _isPlayingAudio = false;
        _isAudioLoading = false;
        _audioError = null;
      });
      await _saveProgress();
    }
  }

  void _setMode(bool blindMode) {
    setState(() {
      _isBlindMode = blindMode;
      _revealFullAyah = false;
      _audioError = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final surah = _currentSurah;
    final ayah = _currentAyah;

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'القرآن الكريم',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 21),
        ),
        actions: [
          if (_surahs.isNotEmpty)
            PopupMenuButton<String>(
              tooltip: 'اختيار القارئ',
              icon: const Icon(Icons.record_voice_over),
              onSelected: (value) async {
                await _audioPlayer.stop();
                setState(() {
                  _selectedReciterFolder = value;
                  _isPlayingAudio = false;
                  _audioError = null;
                });
                await _saveProgress();
              },
              itemBuilder: (context) => _reciters.entries
                  .map(
                    (e) => PopupMenuItem<String>(
                      value: e.key,
                      child: Row(
                        children: [
                          Icon(
                            _selectedReciterFolder == e.key
                                ? Icons.check_circle
                                : Icons.radio_button_unchecked,
                            color: const Color(0xFF0F5132),
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Expanded(child: Text(e.value)),
                        ],
                      ),
                    ),
                  )
                  .toList(),
            ),
          IconButton(
            tooltip: 'تحديث النص القرآني',
            icon: const Icon(Icons.refresh),
            onPressed: () => _loadProgressAndQuran(forceRefresh: true),
          ),
        ],
      ),
      body: _isLoading
          ? const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircularProgressIndicator(color: Color(0xFF0F5132)),
                  SizedBox(height: 16),
                  Text(
                    'جاري تحميل نص القرآن الكريم...',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            )
          : _errorMessage != null
              ? _ErrorStateView(
                  message: _errorMessage!,
                  onRetry: () => _loadProgressAndQuran(forceRefresh: true),
                )
              : surah == null || ayah == null
                  ? _ErrorStateView(
                      message: 'لم يتم العثور على آيات للعرض.',
                      onRetry: () => _loadProgressAndQuran(forceRefresh: true),
                    )
                  : _buildQuranContent(context, surah, ayah),
    );
  }

  Widget _buildQuranContent(BuildContext context, SurahItem surah, AyahItem ayah) {
    final displayedText = (!_isBlindMode || _revealFullAyah)
        ? ayah.text
        : _firstThreeWords(ayah.text);

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _QuranOpeningBanner(
              surah: surah,
              ayah: ayah,
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: _ModeButton(
                    title: 'خاتم القرآن الكريم على الغيب',
                    subtitle: 'أول ٣ كلمات من الآية',
                    icon: Icons.visibility_off_rounded,
                    selected: _isBlindMode,
                    onTap: () => _setMode(true),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _ModeButton(
                    title: 'قراءة القرآن الكريم',
                    subtitle: 'الآية كاملة واستماع',
                    icon: Icons.menu_book_rounded,
                    selected: !_isBlindMode,
                    onTap: () => _setMode(false),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            _SelectorsCard(
              surahs: _surahs,
              currentSurah: surah,
              currentAyahIndex: _selectedAyahIndex,
              onSurahChanged: _selectSurah,
              onAyahChanged: _selectAyah,
            ),
            const SizedBox(height: 14),
            _AyahDisplayCard(
              surah: surah,
              ayah: ayah,
              displayedText: displayedText,
              isBlindMode: _isBlindMode,
              isRevealed: _revealFullAyah,
              onToggleReveal: () {
                setState(() {
                  _revealFullAyah = !_revealFullAyah;
                });
              },
              isPlaying: _isPlayingAudio,
              isAudioLoading: _isAudioLoading,
              audioError: _audioError,
              onPlayAudio: _togglePlayCurrentAyah,
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: (_selectedSurahIndex == 0 && _selectedAyahIndex == 0)
                        ? null
                        : _moveToPreviousAyah,
                    icon: const Icon(Icons.arrow_forward),
                    label: const Text('الآية السابقة'),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: (_selectedSurahIndex == _surahs.length - 1 &&
                            _selectedAyahIndex == surah.ayahs.length - 1)
                        ? null
                        : () => _moveToNextAyah(autoPlay: false),
                    icon: const Icon(Icons.arrow_back),
                    label: const Text('الآية التالية'),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF0F5132),
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _QuranOpeningBanner extends StatelessWidget {
  final SurahItem surah;
  final AyahItem ayah;

  const _QuranOpeningBanner({
    required this.surah,
    required this.ayah,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF0F5132), Color(0xFF196F46)],
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
        ),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'بِسْمِ اللَّهِ الرَّحْمَٰنِ الرَّحِيمِ',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Color(0xFFF7E3A1),
              fontSize: 22,
              fontWeight: FontWeight.bold,
              height: 1.7,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            '﴿ إِنَّ هَٰذَا الْقُرْآنَ يَهْدِي لِلَّتِي هِيَ أَقْوَمُ ﴾',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white,
              fontSize: 16,
              height: 1.6,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              _BadgeChip(label: surah.name),
              _BadgeChip(label: 'الآية ${ayah.numberInSurah} من ${surah.ayahs.length}'),
              _BadgeChip(label: 'الجزء ${ayah.juz}'),
              _BadgeChip(label: 'الصفحة ${ayah.page}'),
            ],
          ),
        ],
      ),
    );
  }
}

class _BadgeChip extends StatelessWidget {
  final String label;

  const _BadgeChip({required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        label,
        style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _ModeButton extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _ModeButton({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final bg = selected ? const Color(0xFF0F5132) : Colors.white;
    final fg = selected ? Colors.white : const Color(0xFF1F2937);
    final subFg = selected ? const Color(0xFFE5F3EC) : const Color(0xFF4B5563);

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: selected ? const Color(0xFF0F5132) : const Color(0xFFD1D5DB),
              width: 1.5,
            ),
          ),
          child: Column(
            children: [
              Icon(icon, color: fg, size: 26),
              const SizedBox(height: 8),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: fg,
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: TextStyle(color: subFg, fontSize: 11.5),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SelectorsCard extends StatelessWidget {
  final List<SurahItem> surahs;
  final SurahItem currentSurah;
  final int currentAyahIndex;
  final ValueChanged<int> onSurahChanged;
  final ValueChanged<int> onAyahChanged;

  const _SelectorsCard({
    required this.surahs,
    required this.currentSurah,
    required this.currentAyahIndex,
    required this.onSurahChanged,
    required this.onAyahChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: DropdownButtonFormField<int>(
              value: currentSurah.number - 1,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'السورة',
                border: OutlineInputBorder(),
                contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
              items: List.generate(
                surahs.length,
                (index) => DropdownMenuItem<int>(
                  value: index,
                  child: Text(
                    '${surahs[index].number}. ${surahs[index].name}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              onChanged: (val) {
                if (val != null) onSurahChanged(val);
              },
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: 2,
            child: DropdownButtonFormField<int>(
              value: currentAyahIndex,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'الآية',
                border: OutlineInputBorder(),
                contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              ),
              items: List.generate(
                currentSurah.ayahs.length,
                (index) => DropdownMenuItem<int>(
                  value: index,
                  child: Text('آية ${currentSurah.ayahs[index].numberInSurah}'),
                ),
              ),
              onChanged: (val) {
                if (val != null) onAyahChanged(val);
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _AyahDisplayCard extends StatelessWidget {
  final SurahItem surah;
  final AyahItem ayah;
  final String displayedText;
  final bool isBlindMode;
  final bool isRevealed;
  final VoidCallback onToggleReveal;
  final bool isPlaying;
  final bool isAudioLoading;
  final String? audioError;
  final VoidCallback onPlayAudio;

  const _AyahDisplayCard({
    required this.surah,
    required this.ayah,
    required this.displayedText,
    required this.isBlindMode,
    required this.isRevealed,
    required this.onToggleReveal,
    required this.isPlaying,
    required this.isAudioLoading,
    required this.audioError,
    required this.onPlayAudio,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFD9D2BE), width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '${surah.name} • آية (${ayah.numberInSurah})',
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF0F5132),
                  fontSize: 15,
                ),
              ),
              Text(
                isBlindMode ? 'وضع الغيب' : 'وضع القراءة',
                style: const TextStyle(
                  color: Color(0xFF6B7280),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const Divider(height: 24),
          Text(
            displayedText,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 28,
              height: 1.9,
              fontWeight: FontWeight.w700,
              color: Color(0xFF111827),
            ),
          ),
          if (isBlindMode) ...[
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: onToggleReveal,
              icon: Icon(isRevealed ? Icons.visibility_off : Icons.visibility),
              label: Text(isRevealed ? 'إخفاء باقي الآية' : 'إظهار باقي الآية للتحقق'),
            ),
          ],
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: isAudioLoading ? null : onPlayAudio,
            icon: isAudioLoading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                  )
                : Icon(isPlaying ? Icons.pause_circle_filled : Icons.volume_up_rounded),
            label: Text(
              isAudioLoading
                  ? 'جاري تحميل التلاوة...'
                  : isPlaying
                      ? 'إيقاف التلاوة مؤقتًا'
                      : 'استماع إلى تلاوة الآية',
            ),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF14532D),
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 13),
            ),
          ),
          if (audioError != null) ...[
            const SizedBox(height: 10),
            Text(
              audioError!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.redAccent, fontWeight: FontWeight.w600),
            ),
          ],
        ],
      ),
    );
  }
}

class _ErrorStateView extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const _ErrorStateView({
    required this.message,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.wifi_off_rounded, size: 48, color: Color(0xFF0F5132)),
            const SizedBox(height: 12),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: const Text('إعادة المحاولة'),
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFF0F5132)),
            ),
          ],
        ),
      ),
    );
  }
}
