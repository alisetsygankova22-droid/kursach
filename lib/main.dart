import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:nfc_manager/nfc_manager.dart';
import 'firebase_options.dart';
import 'package:flutter/services.dart';

const String teacherSecret = "PROF123";
const String inspectorSecret = "BOSS777";
final DateTime semesterStartDate = DateTime(DateTime.now().year, 2, 9);

String? extractNfcId(NfcTag tag) {
  final data = tag.data;

  // Пытаемся достать идентификатор из разных техник (стандартов)
  // Для Белкарт приоритет на iso7816 или nfca
  final List<int>? identifier = data['nfca']?['identifier'] ??
      data['iso7816']?['identifier'] ??
      data['mifareultralight']?['identifier'] ??
      data['id'];

  if (identifier == null) return null;

  // Превращаем массив байт в красивую строку HEX (например, A1B2C3D4)
  return identifier
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join()
      .toUpperCase();
}

Future<void> saveCardLogin(String cardId, String userId, String role) {
  return FirebaseFirestore.instance.collection('card_logins').doc(cardId).set({
    'userId': userId,
    'role': role,
    'updatedAt': FieldValue.serverTimestamp(),
  });
}

int compareAttendanceByTimestampDesc(
    QueryDocumentSnapshot a, QueryDocumentSnapshot b) {
  final aTimestamp = a['timestamp'];
  final bTimestamp = b['timestamp'];

  final aDate = aTimestamp is Timestamp ? aTimestamp.toDate() : DateTime(0);
  final bDate = bTimestamp is Timestamp ? bTimestamp.toDate() : DateTime(0);

  return bDate.compareTo(aDate);
}

List<String> groupsForCourse(String course) {
  if (course == '1') {
    return List.generate(10, (i) => (i + 1).toString());
  }

  return const ['1', '2', '3', '4', '5', '601', '602', '8'];
}

String dateKey(DateTime date) {
  final year = date.year.toString().padLeft(4, '0');
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '$year-$month-$day';
}

String readableDate(DateTime date) {
  final day = date.day.toString().padLeft(2, '0');
  final month = date.month.toString().padLeft(2, '0');
  return '$day.$month.${date.year}';
}

DateTime weekStartDate(int week) {
  return semesterStartDate.add(Duration(days: (week - 1) * 7));
}

List<DateTime> datesForSemesterWeek(int week) {
  final start = weekStartDate(week);
  return List.generate(7, (i) => start.add(Duration(days: i)));
}

int currentSemesterWeek() {
  final now = DateTime.now();
  final normalizedToday = DateTime(now.year, now.month, now.day);
  if (normalizedToday.isBefore(semesterStartDate)) return 1;

  return normalizedToday.difference(semesterStartDate).inDays ~/ 7 + 1;
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  runApp(const AttendanceApp());
}

class AttendanceApp extends StatelessWidget {
  const AttendanceApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
          useMaterial3: true),
      home: const WelcomeScreen(),
    );
  }
}

// --- 1. ЭКРАН ПРИВЕТСТВИЯ ---
class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key});
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.account_balance, size: 100, color: Colors.indigo),
            const SizedBox(height: 30),
            const Text('СИСТЕМА ПОСЕЩАЕМОСТИ',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
            const SizedBox(height: 50),
            ElevatedButton(
              style: ElevatedButton.styleFrom(minimumSize: const Size(250, 50)),
              onPressed: () => Navigator.push(context,
                  MaterialPageRoute(builder: (context) => const LoginScreen())),
              child: const Text('ВОЙТИ'),
            ),
            const SizedBox(height: 15),
            OutlinedButton(
              style: OutlinedButton.styleFrom(minimumSize: const Size(250, 50)),
              onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                      builder: (context) => const RegisterScreen())),
              child: const Text('РЕГИСТРАЦИЯ'),
            ),
          ],
        ),
      ),
    );
  }
}

// --- 2. ЭКРАН РЕГИСТРАЦИИ ---
class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});
  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _fioController = TextEditingController();
  final _secretController = TextEditingController();
  final _subjectController = TextEditingController();
  bool _isAgreed = false;
  bool _isPasswordVisible = false;
  bool _isSecretVisible = false;
  String _selectedRole = 'Студент';
  String _selectedCourse = '1';
  String _selectedGroup = '1';
  final Set<String> _selectedTeacherCourses = {'1'};
  String? _scannedCardId;
  final List<String> _roles = ['Студент', 'Преподаватель', 'Проверяющий'];

  // --- УЛУЧШЕННЫЙ МЕТОД ИЗВЛЕЧЕНИЯ ID ---
  String? _extractId(NfcTag tag) {
    final data = tag.data;

    // Ищем идентификатор в разных стандартах (IsoDep идеален для банковских карт)
    final List<int>? identifier = data['isodep']?['identifier'] ??
        data['nfca']?['identifier'] ??
        data['iso7816']?['identifier'] ??
        data['id'];

    if (identifier == null) return null;

    return identifier
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
  }

  // --- МЕТОД СКАНИРОВАНИЯ ---
  Future<void> _scanCard() async {
    debugPrint("--- [NFC] Нажата кнопка сканирования ---");

    bool isAvailable = await NfcManager.instance.isAvailable();
    if (!mounted) return;

    if (!isAvailable) {
      debugPrint("--- [NFC] Железо NFC недоступно или выключено ---");
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Включите NFC в настройках телефона!')),
      );
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
          content: Text('Поднесите карту к камере (задней крышке)...')),
    );

    // Запускаем сессию
    NfcManager.instance.startSession(
      pollingOptions: {
        NfcPollingOption.iso14443, // Стандарт для банковских карт
        NfcPollingOption.iso15693,
      },
      onDiscovered: (NfcTag tag) async {
        debugPrint("--- [NFC] Чип обнаружен! Данные: ${tag.data} ---");

        final id = _extractId(tag);
        debugPrint("--- [NFC] Извлеченный ID: $id ---");

        if (id == null) {
          debugPrint("--- [NFC] Не удалось получить ID из этой карты ---");
          return;
        }

        // Вибрируем, чтобы пользователь понял, что считалось
        HapticFeedback.heavyImpact();

        setState(() {
          _scannedCardId = id;
        });

        await NfcManager.instance.stopSession();
        debugPrint("--- [NFC] Сессия успешно завершена ---");
      },
      onError: (e) async {
        debugPrint("--- [NFC] Ошибка сессии: $e ---");
      },
    );
  }

  Future<void> _register() async {
    if (!_isAgreed) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Нужно согласие на ОПД')));
      return;
    }

    if (_selectedRole == 'Студент' && _scannedCardId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Сначала приложите карту')));
      return;
    }

    if (_selectedRole == 'Проверяющий' &&
        _secretController.text.trim() != inspectorSecret) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Неверный код проверяющего')));
      return;
    }

    if (_selectedRole == 'Преподаватель' &&
        _secretController.text.trim() != teacherSecret) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Неверный код преподавателя')));
      return;
    }

    if (_selectedRole == 'Преподаватель' &&
        _subjectController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Введите предмет преподавателя')));
      return;
    }

    if (_selectedRole == 'Преподаватель' && _selectedTeacherCourses.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Выберите хотя бы один курс')));
      return;
    }

    try {
      final res = await FirebaseAuth.instance.createUserWithEmailAndPassword(
        email: _emailController.text.trim(),
        password: _passwordController.text.trim(),
      );

      await FirebaseFirestore.instance
          .collection('users')
          .doc(res.user!.uid)
          .set({
        'fio': _fioController.text.trim(),
        'role': _selectedRole,
        'cardId': _scannedCardId,
        'email': _emailController.text.trim(),
        'course': _selectedRole == 'Студент' ? _selectedCourse : null,
        'group': _selectedRole == 'Студент' ? _selectedGroup : null,
        'subject': _selectedRole == 'Преподаватель'
            ? _subjectController.text.trim()
            : null,
        'courses': _selectedRole == 'Преподаватель'
            ? (_selectedTeacherCourses.toList()..sort())
            : null,
      });

      if (_scannedCardId != null) {
        await saveCardLogin(_scannedCardId!, res.user!.uid, _selectedRole);
      }

      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Ошибка: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Регистрация')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(30),
        child: Column(
          children: [
            TextField(
                controller: _fioController,
                decoration: const InputDecoration(labelText: 'ФИО')),
            TextField(
                controller: _emailController,
                decoration: const InputDecoration(labelText: 'Email')),
            TextField(
                controller: _passwordController,
                obscureText: !_isPasswordVisible,
                decoration: InputDecoration(
                  labelText: 'Пароль',
                  suffixIcon: IconButton(
                    tooltip: _isPasswordVisible
                        ? 'Скрыть пароль'
                        : 'Показать пароль',
                    onPressed: () => setState(
                        () => _isPasswordVisible = !_isPasswordVisible),
                    icon: Icon(_isPasswordVisible
                        ? Icons.visibility_off
                        : Icons.visibility),
                  ),
                )),
            const SizedBox(height: 20),
            DropdownButtonFormField(
              value: _selectedRole,
              decoration: const InputDecoration(labelText: 'Ваша роль'),
              items: _roles
                  .map((r) => DropdownMenuItem(value: r, child: Text(r)))
                  .toList(),
              onChanged: (val) => setState(() {
                _selectedRole = val.toString();
                _scannedCardId = null; // Сбрасываем карту при смене роли
              }),
            ),
            const SizedBox(height: 20),

            if (_selectedRole == 'Студент') ...[
              Row(children: [
                Expanded(
                  child: DropdownButtonFormField(
                    value: _selectedCourse,
                    decoration: const InputDecoration(labelText: 'Курс'),
                    items: ['1', '2', '3', '4']
                        .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                        .toList(),
                    onChanged: (v) => setState(() {
                      _selectedCourse = v!;
                      _selectedGroup = groupsForCourse(_selectedCourse).first;
                    }),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: DropdownButtonFormField(
                    value: _selectedGroup,
                    decoration: const InputDecoration(labelText: 'Группа'),
                    items: groupsForCourse(_selectedCourse)
                        .map((g) => DropdownMenuItem(value: g, child: Text(g)))
                        .toList(),
                    onChanged: (v) => setState(() => _selectedGroup = v!),
                  ),
                ),
              ]),
              const SizedBox(height: 20),
            ],

            if (_selectedRole == 'Преподаватель') ...[
              TextField(
                controller: _subjectController,
                decoration: const InputDecoration(labelText: 'Предмет'),
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Курсы, у которых ведет',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: ['1', '2', '3', '4'].map((course) {
                  final selected = _selectedTeacherCourses.contains(course);
                  return FilterChip(
                    label: Text('$course курс'),
                    selected: selected,
                    onSelected: (value) => setState(() {
                      if (value) {
                        _selectedTeacherCourses.add(course);
                      } else {
                        _selectedTeacherCourses.remove(course);
                      }
                    }),
                  );
                }).toList(),
              ),
              const SizedBox(height: 20),
            ],

            // Кнопка сканирования
            if (_selectedRole == 'Студент' ||
                _selectedRole == 'Проверяющий' ||
                _selectedRole == 'Преподаватель') ...[
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 50),
                  backgroundColor:
                      _scannedCardId == null ? Colors.indigo : Colors.green,
                ),
                onPressed: _scanCard,
                icon: Icon(_scannedCardId == null ? Icons.nfc : Icons.check,
                    color: Colors.white),
                label: Text(
                  _scannedCardId == null
                      ? (_selectedRole == 'Студент'
                          ? 'ПРИВЯЗАТЬ КАРТУ БГУ'
                          : 'ПРИВЯЗАТЬ КАРТУ (НЕОБЯЗАТЕЛЬНО)')
                      : 'КАРТА ПРИВЯЗАНА ($_scannedCardId)',
                  style: const TextStyle(color: Colors.white),
                ),
              ),
              Text(
                _selectedRole == 'Студент'
                    ? 'Используйте вашу карту Белкарт (пропуск БГУ)'
                    : 'Можно входить без карты, но карту можно привязать',
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],

            if (_selectedRole != 'Студент')
              TextField(
                  controller: _secretController,
                  obscureText: !_isSecretVisible,
                  decoration: InputDecoration(
                    labelText: 'Секретный код',
                    suffixIcon: IconButton(
                      tooltip: _isSecretVisible
                          ? 'Скрыть секретный код'
                          : 'Показать секретный код',
                      onPressed: () =>
                          setState(() => _isSecretVisible = !_isSecretVisible),
                      icon: Icon(_isSecretVisible
                          ? Icons.visibility_off
                          : Icons.visibility),
                    ),
                  )),

            const SizedBox(height: 20),
            CheckboxListTile(
                value: _isAgreed,
                onChanged: (v) => setState(() => _isAgreed = v!),
                title: const Text('Согласен на обработку персональных данных')),
            const SizedBox(height: 20),
            ElevatedButton(
                style: ElevatedButton.styleFrom(
                    minimumSize: const Size(double.infinity, 50)),
                onPressed: _register,
                child: const Text('СОЗДАТЬ АККАУНТ')),
          ],
        ),
      ),
    );
  }
}

// --- 3. ЭКРАН ВХОДА ---
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _inspectorSecretController = TextEditingController();
  bool _isCardLoginScanning = false;
  bool _isPasswordVisible = false;
  bool _isInspectorSecretVisible = false;

  void _showMessage(String message, {Color? backgroundColor}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: backgroundColor),
    );
  }

  Widget _dashboardForUser(DocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data();
    final role = data?['role'] as String?;

    if (role == null) {
      throw Exception('Роль не указана');
    }

    if (role == 'Студент') {
      return StudentDashboard(studentId: doc.id);
    } else if (role == 'Преподаватель') {
      return const TeacherDashboard();
    }

    return const InspectorDashboard();
  }

  Future<void> _login() async {
    try {
      final res = await FirebaseAuth.instance.signInWithEmailAndPassword(
        email: _emailController.text.trim(),
        password: _passwordController.text.trim(),
      );

      final doc = await FirebaseFirestore.instance
          .collection('users')
          .doc(res.user!.uid)
          .get();

      if (!doc.exists) {
        throw Exception('Профиль пользователя не найден');
      }

      final role = doc.data()?['role'] as String?;
      if (role == 'Проверяющий' &&
          _inspectorSecretController.text.trim() != inspectorSecret) {
        await FirebaseAuth.instance.signOut();
        throw Exception('Неверный код проверяющего');
      }

      if (mounted) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(builder: (context) => _dashboardForUser(doc)),
        );
      }
    } catch (e) {
      _showMessage('Ошибка: $e');
    }
  }

  Future<void> _loginWithCard() async {
    final isAvailable = await NfcManager.instance.isAvailable();
    if (!mounted) return;

    if (!isAvailable) {
      _showMessage('Включите NFC в настройках телефона!');
      return;
    }

    setState(() => _isCardLoginScanning = true);
    _showMessage('Поднесите карту студента к телефону...');

    NfcManager.instance.startSession(
      pollingOptions: {
        NfcPollingOption.iso14443,
        NfcPollingOption.iso15693,
      },
      onDiscovered: (tag) async {
        final cardId = extractNfcId(tag);
        await NfcManager.instance.stopSession();

        if (cardId == null) {
          if (mounted) {
            setState(() => _isCardLoginScanning = false);
            _showMessage('Не удалось прочитать ID карты');
          }
          return;
        }

        try {
          final cardLogin = await FirebaseFirestore.instance
              .collection('card_logins')
              .doc(cardId)
              .get();

          DocumentSnapshot<Map<String, dynamic>>? userDoc;
          String? role;

          if (cardLogin.exists) {
            final cardData = cardLogin.data();
            final userId = cardData?['userId'] as String?;
            role = cardData?['role'] as String?;

            if (userId == null) {
              throw Exception('У карты не указан пользователь');
            }

            userDoc = await FirebaseFirestore.instance
                .collection('users')
                .doc(userId)
                .get();
          } else {
            if (FirebaseAuth.instance.currentUser == null) {
              await FirebaseAuth.instance.signInAnonymously();
            }

            final users = await FirebaseFirestore.instance
                .collection('users')
                .where('cardId', isEqualTo: cardId)
                .limit(1)
                .get();

            if (users.docs.isEmpty) {
              throw Exception('Карта не найдена в базе');
            }

            userDoc = users.docs.first;
            role = userDoc.data()?['role'] as String?;
            await saveCardLogin(cardId, userDoc.id, role ?? 'Студент');
          }

          if (role != 'Студент') {
            throw Exception('Вход по карте доступен только студентам');
          }

          if (!userDoc.exists) {
            throw Exception('Пользователь карты не найден');
          }

          HapticFeedback.heavyImpact();

          if (mounted) {
            setState(() => _isCardLoginScanning = false);
            Navigator.pushReplacement(
              context,
              MaterialPageRoute(
                builder: (context) => StudentDashboard(studentId: userDoc!.id),
              ),
            );
          }
        } catch (e) {
          if (mounted) {
            setState(() => _isCardLoginScanning = false);
            _showMessage('Ошибка входа по карте: $e');
          }
        }
      },
      onError: (e) async {
        if (mounted) {
          setState(() => _isCardLoginScanning = false);
          _showMessage('Ошибка NFC: $e');
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Вход')),
      body: Padding(
        padding: const EdgeInsets.all(30),
        child: Column(
          children: [
            TextField(
                controller: _emailController,
                decoration: const InputDecoration(labelText: 'Email')),
            TextField(
                controller: _passwordController,
                obscureText: !_isPasswordVisible,
                decoration: InputDecoration(
                  labelText: 'Пароль',
                  suffixIcon: IconButton(
                    tooltip: _isPasswordVisible
                        ? 'Скрыть пароль'
                        : 'Показать пароль',
                    onPressed: () => setState(
                        () => _isPasswordVisible = !_isPasswordVisible),
                    icon: Icon(_isPasswordVisible
                        ? Icons.visibility_off
                        : Icons.visibility),
                  ),
                )),
            TextField(
                controller: _inspectorSecretController,
                obscureText: !_isInspectorSecretVisible,
                decoration: InputDecoration(
                  labelText: 'Код проверяющего (если нужен)',
                  suffixIcon: IconButton(
                    tooltip: _isInspectorSecretVisible
                        ? 'Скрыть код проверяющего'
                        : 'Показать код проверяющего',
                    onPressed: () => setState(() =>
                        _isInspectorSecretVisible = !_isInspectorSecretVisible),
                    icon: Icon(_isInspectorSecretVisible
                        ? Icons.visibility_off
                        : Icons.visibility),
                  ),
                )),
            const SizedBox(height: 16),
            ElevatedButton(onPressed: _login, child: const Text('ВОЙТИ')),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _isCardLoginScanning ? null : _loginWithCard,
              icon:
                  Icon(_isCardLoginScanning ? Icons.hourglass_top : Icons.nfc),
              label: Text(_isCardLoginScanning
                  ? 'ОЖИДАНИЕ КАРТЫ...'
                  : 'ВОЙТИ ПО КАРТЕ'),
            ),
          ],
        ),
      ),
    );
  }
}

// --- 4. ЭКРАН СТУДЕНТА ---
class StudentDashboard extends StatefulWidget {
  const StudentDashboard({super.key, this.studentId});

  final String? studentId;

  @override
  State<StudentDashboard> createState() => _StudentDashboardState();
}

class _StudentDashboardState extends State<StudentDashboard> {
  String? get _studentId =>
      widget.studentId ?? FirebaseAuth.instance.currentUser?.uid;

  void _showMessage(String message, {Color? backgroundColor}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: backgroundColor),
    );
  }

  Future<void> _scanAndSaveCard() async {
    final studentId = _studentId;
    if (studentId == null) {
      _showMessage('Не удалось определить студента');
      return;
    }

    final isAvailable = await NfcManager.instance.isAvailable();
    if (!mounted) return;

    if (!isAvailable) {
      _showMessage('Включите NFC в настройках телефона!');
      return;
    }

    _showMessage('Поднесите карту, которую нужно привязать...');

    NfcManager.instance.startSession(
      pollingOptions: {
        NfcPollingOption.iso14443,
        NfcPollingOption.iso15693,
      },
      onDiscovered: (tag) async {
        final cardId = extractNfcId(tag);
        await NfcManager.instance.stopSession();

        if (cardId == null) {
          _showMessage('Не удалось прочитать ID карты');
          return;
        }

        try {
          final userRef =
              FirebaseFirestore.instance.collection('users').doc(studentId);
          final userSnapshot = await userRef.get();
          final oldCardId = userSnapshot.data()?['cardId'] as String?;

          final existingCard = await FirebaseFirestore.instance
              .collection('users')
              .where('cardId', isEqualTo: cardId)
              .limit(1)
              .get();

          if (existingCard.docs.isNotEmpty &&
              existingCard.docs.first.id != studentId) {
            throw Exception('Эта карта уже привязана к другому пользователю');
          }

          await userRef.update({'cardId': cardId});
          await saveCardLogin(cardId, studentId, 'Студент');

          if (oldCardId != null &&
              oldCardId.isNotEmpty &&
              oldCardId != cardId) {
            await FirebaseFirestore.instance
                .collection('card_logins')
                .doc(oldCardId)
                .delete();
          }

          HapticFeedback.heavyImpact();
          _showMessage('Карта привязана: $cardId',
              backgroundColor: Colors.green);
        } catch (e) {
          _showMessage('Ошибка привязки карты: $e');
        }
      },
      onError: (e) async => _showMessage('Ошибка NFC: $e'),
    );
  }

  Future<void> _logout(BuildContext context) async {
    if (FirebaseAuth.instance.currentUser != null) {
      await FirebaseAuth.instance.signOut();
    }
    if (context.mounted) {
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (context) => const WelcomeScreen()),
        (route) => false,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final uid = _studentId;

    if (uid == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Мои посещения')),
        body: const Center(child: Text('Студент не найден')),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Мои посещения'),
        actions: [
          IconButton(
            onPressed: () => _logout(context),
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: Column(
        children: [
          StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
            stream: FirebaseFirestore.instance
                .collection('users')
                .doc(uid)
                .snapshots(),
            builder: (context, snapshot) {
              final data = snapshot.data?.data();
              final fio = data?['fio'] as String? ?? 'Студент';
              final cardId = data?['cardId'] as String?;
              final course = data?['course'] as String?;
              final group = data?['group'] as String?;
              final studentGroupText = course != null && group != null
                  ? 'Курс: $course | Группа: $group\n'
                  : '';

              return ListTile(
                leading: const Icon(Icons.badge),
                title: Text(fio),
                subtitle: Text(
                  '$studentGroupText${cardId == null || cardId.isEmpty ? 'Карта не привязана' : 'Карта: $cardId'}',
                ),
                trailing: IconButton(
                  onPressed: _scanAndSaveCard,
                  icon: const Icon(Icons.nfc),
                  tooltip: 'Привязать карту',
                ),
              );
            },
          ),
          const Divider(height: 1),
          Expanded(
            child: StreamBuilder<QuerySnapshot>(
              stream: FirebaseFirestore.instance
                  .collection('attendance')
                  .where('studentId', isEqualTo: uid)
                  .snapshots(),
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Center(child: Text('Ошибка: ${snapshot.error}'));
                }

                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }

                final docs = snapshot.data!.docs.toList()
                  ..sort(compareAttendanceByTimestampDesc);

                if (docs.isEmpty) {
                  return const Center(
                    child: Text('Пока нет отметок посещаемости'),
                  );
                }

                return ListView.builder(
                  itemCount: docs.length,
                  itemBuilder: (context, i) {
                    final d = docs[i];
                    final timestamp = d['timestamp'];

                    DateTime? dateTime;
                    if (timestamp != null) {
                      dateTime = (timestamp as Timestamp).toDate();
                    }

                    return ListTile(
                      leading:
                          const Icon(Icons.check_circle, color: Colors.green),
                      title: Text('Аудитория: ${d['room']}'),
                      subtitle: Text(
                        'Курс: ${d['course']} | Группа: ${d['group']}\n'
                        '${dateTime != null ? dateTime.toString() : ''}',
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

// --- 5. ЭКРАН ПРЕПОДАВАТЕЛЯ ---
class TeacherDashboard extends StatelessWidget {
  const TeacherDashboard({super.key});

  Future<void> _logout(BuildContext context) async {
    await FirebaseAuth.instance.signOut();
    if (context.mounted) {
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (context) => const WelcomeScreen()),
        (route) => false,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final uid = FirebaseAuth.instance.currentUser?.uid;

    if (uid == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Панель преподавателя')),
        body: const Center(child: Text('Преподаватель не найден')),
      );
    }

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream:
          FirebaseFirestore.instance.collection('users').doc(uid).snapshots(),
      builder: (context, snapshot) {
        final data = snapshot.data?.data();
        final fio = data?['fio'] as String? ?? 'Преподаватель';
        final subject = data?['subject'] as String? ?? 'Предмет не указан';
        final courses = (data?['courses'] as List?)?.cast<String>() ?? ['1'];

        return Scaffold(
          appBar: AppBar(
            title: const Text('Панель преподавателя'),
            actions: [
              IconButton(
                onPressed: () => _logout(context),
                icon: const Icon(Icons.logout),
              )
            ],
          ),
          drawer: Drawer(
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                DrawerHeader(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text(fio, style: Theme.of(context).textTheme.titleLarge),
                      Text(subject),
                    ],
                  ),
                ),
                Tooltip(
                  message: 'Заполнить расписание предмета по неделям',
                  child: ListTile(
                    leading: const Icon(Icons.edit_calendar),
                    title: const Text('Расписание'),
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => TeacherScheduleScreen(
                            teacherId: uid,
                            subject: subject,
                            courses: courses,
                          ),
                        ),
                      );
                    },
                  ),
                ),
                Tooltip(
                  message: 'Посмотреть пропуски по предмету за день недели',
                  child: ListTile(
                    leading: const Icon(Icons.fact_check),
                    title: const Text('Пропуски'),
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (context) => TeacherAbsencesScreen(
                            teacherId: uid,
                            subject: subject,
                            courses: courses,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          body: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(fio, style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: 8),
                Text('Предмет: $subject'),
                Text('Курсы: ${courses.join(', ')}'),
                const SizedBox(height: 24),
                const Text('Откройте меню слева, чтобы перейти к функциям.'),
              ],
            ),
          ),
        );
      },
    );
  }
}

class TeacherScheduleScreen extends StatefulWidget {
  const TeacherScheduleScreen({
    super.key,
    required this.teacherId,
    required this.subject,
    required this.courses,
  });

  final String teacherId;
  final String subject;
  final List<String> courses;

  @override
  State<TeacherScheduleScreen> createState() => _TeacherScheduleScreenState();
}

class _TeacherScheduleScreenState extends State<TeacherScheduleScreen> {
  late String _course = widget.courses.first;
  int _week = currentSemesterWeek();
  int _dayIndex = 0;
  String _lesson = '1';

  Future<void> _saveSchedule() async {
    final date = datesForSemesterWeek(_week)[_dayIndex];

    await FirebaseFirestore.instance.collection('teacher_schedules').add({
      'teacherId': widget.teacherId,
      'subject': widget.subject,
      'course': _course,
      'week': _week,
      'date': dateKey(date),
      'lesson': _lesson,
      'createdAt': FieldValue.serverTimestamp(),
    });

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Пара добавлена в расписание')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final weekDates = datesForSemesterWeek(_week);

    return Scaffold(
      appBar: AppBar(title: const Text('Расписание предмета')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Row(children: [
              Expanded(
                child: DropdownButtonFormField(
                  value: _course,
                  decoration: const InputDecoration(labelText: 'Курс'),
                  items: widget.courses
                      .map((course) =>
                          DropdownMenuItem(value: course, child: Text(course)))
                      .toList(),
                  onChanged: (v) => setState(() => _course = v!),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: DropdownButtonFormField(
                  value: _week,
                  decoration: const InputDecoration(labelText: 'Неделя'),
                  items: List.generate(24, (i) => i + 1)
                      .map((week) =>
                          DropdownMenuItem(value: week, child: Text('$week')))
                      .toList(),
                  onChanged: (v) => setState(() => _week = v!),
                ),
              ),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: DropdownButtonFormField(
                  value: _dayIndex,
                  decoration: const InputDecoration(labelText: 'День'),
                  items: List.generate(7, (i) {
                    final date = weekDates[i];
                    return DropdownMenuItem(
                      value: i,
                      child: Text(readableDate(date)),
                    );
                  }),
                  onChanged: (v) => setState(() => _dayIndex = v!),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: DropdownButtonFormField(
                  value: _lesson,
                  decoration: const InputDecoration(labelText: 'Пара'),
                  items: List.generate(10, (i) => (i + 1).toString())
                      .map((lesson) =>
                          DropdownMenuItem(value: lesson, child: Text(lesson)))
                      .toList(),
                  onChanged: (v) => setState(() => _lesson = v!),
                ),
              ),
            ]),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              onPressed: _saveSchedule,
              icon: const Icon(Icons.add),
              label: Text('Добавить: ${widget.subject}'),
            ),
            const SizedBox(height: 20),
            StreamBuilder<QuerySnapshot>(
              stream: FirebaseFirestore.instance
                  .collection('teacher_schedules')
                  .where('teacherId', isEqualTo: widget.teacherId)
                  .snapshots(),
              builder: (context, snapshot) {
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }

                final docs = snapshot.data!.docs.where((doc) {
                  return doc['course'] == _course && doc['week'] == _week;
                }).toList()
                  ..sort((a, b) => '${a['date']}${a['lesson']}'
                      .compareTo('${b['date']}${b['lesson']}'));

                if (docs.isEmpty) {
                  return const Text('На этой неделе расписание не заполнено');
                }

                return ListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: docs.length,
                  itemBuilder: (context, i) => ListTile(
                    leading: const Icon(Icons.event_note),
                    title: Text('${docs[i]['subject']}'),
                    subtitle:
                        Text('${docs[i]['date']} | ${docs[i]['lesson']} пара'),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class TeacherAbsencesScreen extends StatefulWidget {
  const TeacherAbsencesScreen({
    super.key,
    required this.teacherId,
    required this.subject,
    required this.courses,
  });

  final String teacherId;
  final String subject;
  final List<String> courses;

  @override
  State<TeacherAbsencesScreen> createState() => _TeacherAbsencesScreenState();
}

class _TeacherAbsencesScreenState extends State<TeacherAbsencesScreen> {
  late String _course = widget.courses.first;
  int _week = currentSemesterWeek();
  int _dayIndex = 0;

  @override
  Widget build(BuildContext context) {
    final selectedDate = datesForSemesterWeek(_week)[_dayIndex];
    final selectedDateKey = dateKey(selectedDate);

    return Scaffold(
      appBar: AppBar(title: const Text('Пропуски по предмету')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Row(children: [
                  Expanded(
                    child: DropdownButtonFormField(
                      value: _course,
                      decoration: const InputDecoration(labelText: 'Курс'),
                      items: widget.courses
                          .map((course) => DropdownMenuItem(
                              value: course, child: Text(course)))
                          .toList(),
                      onChanged: (v) => setState(() => _course = v!),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: DropdownButtonFormField(
                      value: _week,
                      decoration: const InputDecoration(labelText: 'Неделя'),
                      items: List.generate(24, (i) => i + 1)
                          .map((week) => DropdownMenuItem(
                              value: week, child: Text('$week')))
                          .toList(),
                      onChanged: (v) => setState(() => _week = v!),
                    ),
                  ),
                ]),
                const SizedBox(height: 12),
                DropdownButtonFormField(
                  value: _dayIndex,
                  decoration: const InputDecoration(labelText: 'День недели'),
                  items: List.generate(7, (i) {
                    final date = datesForSemesterWeek(_week)[i];
                    return DropdownMenuItem(
                      value: i,
                      child: Text(readableDate(date)),
                    );
                  }),
                  onChanged: (v) => setState(() => _dayIndex = v!),
                ),
              ],
            ),
          ),
          Expanded(
            child: FutureBuilder<List<Map<String, dynamic>>>(
              future: _loadAbsences(selectedDateKey),
              builder: (context, snapshot) {
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }

                final absences = snapshot.data!;

                if (absences.isEmpty) {
                  return const Center(child: Text('Пропусков не найдено'));
                }

                return ListView.builder(
                  itemCount: absences.length,
                  itemBuilder: (context, i) {
                    final item = absences[i];
                    return ListTile(
                      leading: const Icon(Icons.person_off),
                      title: Text('${item['fio']}'),
                      subtitle: Text(
                          'Группа: ${item['group']} | Пара: ${item['lesson']}'),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<List<Map<String, dynamic>>> _loadAbsences(
      String selectedDateKey) async {
    final schedules = await FirebaseFirestore.instance
        .collection('teacher_schedules')
        .where('teacherId', isEqualTo: widget.teacherId)
        .get();

    final lessons = schedules.docs
        .where((doc) =>
            doc['course'] == _course &&
            doc['date'] == selectedDateKey &&
            doc['subject'] == widget.subject)
        .map((doc) => '${doc['lesson']}')
        .toSet();

    if (lessons.isEmpty) return [];

    final students = await FirebaseFirestore.instance
        .collection('users')
        .where('role', isEqualTo: 'Студент')
        .get();

    final attendance = await FirebaseFirestore.instance
        .collection('attendance')
        .where('date', isEqualTo: selectedDateKey)
        .get();

    final presentByLesson = <String, Set<String>>{};
    for (final doc in attendance.docs) {
      if (doc['course'] != _course) continue;
      if (doc.data().containsKey('subject') &&
          doc['subject'] != widget.subject) {
        continue;
      }
      final lesson = '${doc['lesson'] ?? ''}';
      if (!lessons.contains(lesson)) continue;
      presentByLesson.putIfAbsent(lesson, () => {}).add('${doc['studentId']}');
    }

    final result = <Map<String, dynamic>>[];
    for (final student in students.docs) {
      final data = student.data();
      if (data['course'] != _course) continue;

      for (final lesson in lessons) {
        final present = presentByLesson[lesson]?.contains(student.id) ?? false;
        if (!present) {
          result.add({
            'fio': data['fio'] ?? 'Студент',
            'group': data['group'] ?? '-',
            'lesson': lesson,
          });
        }
      }
    }

    result.sort((a, b) => '${a['group']}${a['fio']}${a['lesson']}'
        .compareTo('${b['group']}${b['fio']}${b['lesson']}'));
    return result;
  }
}

// --- 6. ЭКРАН ПРОВЕРЯЮЩЕГО ---
class InspectorDashboard extends StatefulWidget {
  const InspectorDashboard({super.key});

  @override
  State<InspectorDashboard> createState() => _InspectorDashboardState();
}

class _InspectorDashboardState extends State<InspectorDashboard> {
  final _roomController = TextEditingController();
  final _subjectController = TextEditingController();
  String _selectedCourse = '1';
  Set<String> _selectedGroups = {'1'};
  String _selectedLesson = '1';
  DateTime _selectedDate = DateTime.now();

  Future<void> _logout(BuildContext context) async {
    await FirebaseAuth.instance.signOut();
    if (context.mounted) {
      Navigator.pushAndRemoveUntil(
        context,
        MaterialPageRoute(builder: (context) => const WelcomeScreen()),
        (route) => false,
      );
    }
  }

  void _openScanner() {
    if (_roomController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Введите аудиторию')),
      );
      return;
    }

    if (_subjectController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Введите предмет')),
      );
      return;
    }

    if (_selectedGroups.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Выберите хотя бы одну группу')),
      );
      return;
    }

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => InspectorScanScreen(
          room: _roomController.text.trim(),
          subject: _subjectController.text.trim(),
          course: _selectedCourse,
          groups: _selectedGroups.toList()..sort(),
          lesson: _selectedLesson,
          attendanceDate: _selectedDate,
        ),
      ),
    );
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );

    if (picked != null && mounted) {
      setState(() => _selectedDate = picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final groupOptions = groupsForCourse(_selectedCourse);

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Кабинет проверяющего'),
          bottom: const TabBar(tabs: [
            Tab(icon: Icon(Icons.nfc), text: 'Проверка'),
            Tab(icon: Icon(Icons.history), text: 'История'),
          ]),
          actions: [
            IconButton(
              onPressed: () => _logout(context),
              icon: const Icon(Icons.logout),
            )
          ],
        ),
        body: TabBarView(
          children: [
            SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  TextField(
                    controller: _roomController,
                    decoration: const InputDecoration(
                      labelText: 'Номер аудитории',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _subjectController,
                    decoration: const InputDecoration(
                      labelText: 'Предмет',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _pickDate,
                        icon: const Icon(Icons.calendar_today),
                        label: Text(readableDate(_selectedDate)),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: DropdownButtonFormField(
                        value: _selectedLesson,
                        decoration: const InputDecoration(labelText: 'Пара'),
                        items: List.generate(10, (i) => (i + 1).toString())
                            .map((lesson) => DropdownMenuItem(
                                value: lesson, child: Text(lesson)))
                            .toList(),
                        onChanged: (v) => setState(() => _selectedLesson = v!),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 16),
                  DropdownButtonFormField(
                    value: _selectedCourse,
                    decoration: const InputDecoration(labelText: 'Курс'),
                    items: ['1', '2', '3', '4']
                        .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                        .toList(),
                    onChanged: (v) => setState(() {
                      _selectedCourse = v!;
                      _selectedGroups = {
                        groupsForCourse(_selectedCourse).first
                      };
                    }),
                  ),
                  const SizedBox(height: 16),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Группы',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: groupOptions.map((group) {
                      final isSelected = _selectedGroups.contains(group);
                      return FilterChip(
                        label: Text(group),
                        selected: isSelected,
                        onSelected: (selected) => setState(() {
                          if (selected) {
                            _selectedGroups.add(group);
                          } else {
                            _selectedGroups.remove(group);
                          }
                        }),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 24),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      minimumSize: const Size(double.infinity, 64),
                      backgroundColor: Colors.indigo,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: _openScanner,
                    icon: const Icon(Icons.nfc),
                    label: const Text('ПЕРЕЙТИ К СКАНИРОВАНИЮ'),
                  ),
                  const SizedBox(height: 24),
                  StreamBuilder<QuerySnapshot>(
                    stream: FirebaseFirestore.instance
                        .collection('attendance')
                        .where('date', isEqualTo: dateKey(_selectedDate))
                        .snapshots(),
                    builder: (context, snapshot) {
                      if (!snapshot.hasData) {
                        return const Center(child: CircularProgressIndicator());
                      }

                      final docs = snapshot.data!.docs
                          .where((doc) =>
                              doc['course'] == _selectedCourse &&
                              _selectedGroups.contains(doc['group']))
                          .toList()
                        ..sort(compareAttendanceByTimestampDesc);

                      if (docs.isEmpty) {
                        return const Text(
                            'Пока нет отметок по выбранным группам');
                      }

                      return ListView.builder(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: docs.length,
                        itemBuilder: (context, i) => ListTile(
                          leading: const Icon(Icons.person),
                          title: Text('${docs[i]['studentName']}'),
                          subtitle: Text(
                              'Предмет: ${docs[i]['subject'] ?? '-'} | Группа: ${docs[i]['group']} | Пара: ${docs[i]['lesson'] ?? '-'} | Аудитория: ${docs[i]['room']}'),
                          trailing: const Text('Был',
                              style: TextStyle(color: Colors.green)),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
            const InspectorHistoryTab(),
          ],
        ),
      ),
    );
  }
}

class InspectorHistoryTab extends StatefulWidget {
  const InspectorHistoryTab({super.key});

  @override
  State<InspectorHistoryTab> createState() => _InspectorHistoryTabState();
}

class _InspectorHistoryTabState extends State<InspectorHistoryTab> {
  DateTime _selectedDate = DateTime.now();

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );

    if (picked != null && mounted) {
      setState(() => _selectedDate = picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final selectedDateKey = dateKey(_selectedDate);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: OutlinedButton.icon(
            onPressed: _pickDate,
            icon: const Icon(Icons.calendar_today),
            label: Text(readableDate(_selectedDate)),
          ),
        ),
        Expanded(
          child: StreamBuilder<QuerySnapshot>(
            stream: FirebaseFirestore.instance
                .collection('attendance')
                .where('date', isEqualTo: selectedDateKey)
                .snapshots(),
            builder: (context, snapshot) {
              if (!snapshot.hasData) {
                return const Center(child: CircularProgressIndicator());
              }

              final docs = snapshot.data!.docs.toList()
                ..sort(compareAttendanceByTimestampDesc);
              final courses = docs
                  .map((doc) => '${doc['course']}')
                  .toSet()
                  .toList()
                ..sort();

              if (courses.isEmpty) {
                return const Center(child: Text('За эту дату отметок нет'));
              }

              return ListView.builder(
                itemCount: courses.length,
                itemBuilder: (context, i) {
                  final course = courses[i];
                  final count =
                      docs.where((doc) => '${doc['course']}' == course).length;

                  return ListTile(
                    leading: const Icon(Icons.school),
                    title: Text('$course курс'),
                    subtitle: Text('Отметок: $count'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => CourseHistoryScreen(
                          date: _selectedDate,
                          course: course,
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

class CourseHistoryScreen extends StatelessWidget {
  const CourseHistoryScreen({
    super.key,
    required this.date,
    required this.course,
  });

  final DateTime date;
  final String course;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('${readableDate(date)}, $course курс')),
      body: StreamBuilder<QuerySnapshot>(
        stream: FirebaseFirestore.instance
            .collection('attendance')
            .where('date', isEqualTo: dateKey(date))
            .snapshots(),
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }

          final docs = snapshot.data!.docs.toList()
            ..removeWhere((doc) => '${doc['course']}' != course)
            ..sort(compareAttendanceByTimestampDesc);
          final rooms = docs.map((doc) => '${doc['room']}').toSet().toList()
            ..sort();

          if (rooms.isEmpty) {
            return const Center(child: Text('Кабинетов за эту дату нет'));
          }

          return ListView.builder(
            itemCount: rooms.length,
            itemBuilder: (context, i) {
              final room = rooms[i];
              final count =
                  docs.where((doc) => '${doc['room']}' == room).length;

              return ListTile(
                leading: const Icon(Icons.meeting_room),
                title: Text('Кабинет $room'),
                subtitle: Text('Отметок: $count'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => RoomHistoryScreen(
                      date: date,
                      course: course,
                      room: room,
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

class RoomHistoryScreen extends StatelessWidget {
  const RoomHistoryScreen({
    super.key,
    required this.date,
    required this.course,
    required this.room,
  });

  final DateTime date;
  final String course;
  final String room;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
          title: Text('${readableDate(date)}, $course курс, каб. $room')),
      body: StreamBuilder<QuerySnapshot>(
        stream: FirebaseFirestore.instance
            .collection('attendance')
            .where('date', isEqualTo: dateKey(date))
            .snapshots(),
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }

          final docs = snapshot.data!.docs.toList()
            ..removeWhere((doc) =>
                '${doc['course']}' != course || '${doc['room']}' != room)
            ..sort(compareAttendanceByTimestampDesc);

          if (docs.isEmpty) {
            return const Center(child: Text('В этом кабинете отметок нет'));
          }

          return ListView.builder(
            itemCount: docs.length,
            itemBuilder: (context, i) => ListTile(
              leading: const Icon(Icons.check_circle, color: Colors.green),
              title: Text('${docs[i]['studentName']}'),
              subtitle: Text(
                  'Предмет: ${docs[i]['subject'] ?? '-'} | Группа: ${docs[i]['group']} | Пара: ${docs[i]['lesson'] ?? '-'}'),
            ),
          );
        },
      ),
    );
  }
}

class InspectorScanScreen extends StatefulWidget {
  const InspectorScanScreen({
    super.key,
    required this.room,
    required this.subject,
    required this.course,
    required this.groups,
    required this.lesson,
    required this.attendanceDate,
  });

  final String room;
  final String subject;
  final String course;
  final List<String> groups;
  final String lesson;
  final DateTime attendanceDate;

  @override
  State<InspectorScanScreen> createState() => _InspectorScanScreenState();
}

class _InspectorScanScreenState extends State<InspectorScanScreen> {
  bool _isScanning = false;
  bool _isProcessing = false;
  String _lastStatus = 'Нажмите старт и поднесите карту студента';

  Future<void> _startScanner() async {
    final isAvailable = await NfcManager.instance.isAvailable();
    if (!mounted) return;

    if (!isAvailable) {
      _showMessage('Включите NFC в настройках телефона');
      return;
    }

    setState(() {
      _isScanning = true;
      _lastStatus = 'Сканер запущен. Поднесите карту...';
    });

    NfcManager.instance.startSession(
      pollingOptions: {
        NfcPollingOption.iso14443,
        NfcPollingOption.iso15693,
      },
      onDiscovered: (tag) async {
        if (_isProcessing) return;
        _isProcessing = true;

        final cardId = extractNfcId(tag);
        if (cardId == null) {
          _showMessage('Не удалось прочитать карту');
          _isProcessing = false;
          return;
        }

        await _handleCard(cardId);
        await Future.delayed(const Duration(seconds: 2));
        if (mounted && _isScanning) {
          setState(() => _lastStatus = 'Готов к следующей карте');
        }
        _isProcessing = false;
      },
      onError: (e) async => _showMessage('Ошибка NFC: $e'),
    );
  }

  Future<void> _stopScanner() async {
    await NfcManager.instance.stopSession();
    if (mounted) {
      setState(() {
        _isScanning = false;
        _lastStatus = 'Сканер остановлен';
      });
    }
  }

  Future<void> _handleCard(String cardId) async {
    try {
      final users = await FirebaseFirestore.instance
          .collection('users')
          .where('cardId', isEqualTo: cardId)
          .limit(1)
          .get();

      if (users.docs.isEmpty) {
        HapticFeedback.vibrate();
        if (mounted) {
          setState(() => _lastStatus = 'Карта не найдена: $cardId');
          await _showRegisterStudentDialog(cardId);
        }
        return;
      }

      final student = users.docs.first;
      final studentGroup = student.data()['group'] as String?;
      if (studentGroup != null && !widget.groups.contains(studentGroup)) {
        HapticFeedback.vibrate();
        if (mounted) {
          setState(() => _lastStatus =
              'Студент из другой группы: ${student.data()['fio']} ($studentGroup)');
          _showMessage('Студент из другой группы: $studentGroup');
        }
        return;
      }

      await _markAttendance(student.id, student.data());
    } catch (e) {
      _showMessage('Ошибка сканирования: $e');
    }
  }

  Future<void> _markAttendance(
      String studentId, Map<String, dynamic> data) async {
    final fio = data['fio'] as String? ?? 'Студент';
    final group = data['group'] as String? ?? widget.groups.first;

    await FirebaseFirestore.instance.collection('attendance').add({
      'studentName': fio,
      'studentId': studentId,
      'room': widget.room,
      'subject': widget.subject,
      'course': widget.course,
      'group': group,
      'lesson': widget.lesson,
      'date': dateKey(widget.attendanceDate),
      'timestamp': FieldValue.serverTimestamp(),
    });

    HapticFeedback.heavyImpact();
    if (mounted) {
      setState(() => _lastStatus = 'Отмечен: $fio');
      _showMessage('Отмечен: $fio', backgroundColor: Colors.green);
    }
  }

  Future<void> _showRegisterStudentDialog(String cardId) async {
    final fioController = TextEditingController();
    String course = widget.course;
    String group = widget.groups.first;

    final created = await showDialog<bool>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('Новая карта'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: fioController,
                      decoration: const InputDecoration(labelText: 'ФИО'),
                    ),
                    const SizedBox(height: 12),
                    Row(children: [
                      Expanded(
                        child: DropdownButtonFormField(
                          value: course,
                          decoration: const InputDecoration(labelText: 'Курс'),
                          items: [widget.course]
                              .map((c) =>
                                  DropdownMenuItem(value: c, child: Text(c)))
                              .toList(),
                          onChanged: null,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField(
                          value: group,
                          decoration:
                              const InputDecoration(labelText: 'Группа'),
                          items: widget.groups
                              .map((g) =>
                                  DropdownMenuItem(value: g, child: Text(g)))
                              .toList(),
                          onChanged: (v) => setDialogState(() => group = v!),
                        ),
                      ),
                    ]),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Отмена'),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Зарегистрировать'),
                ),
              ],
            );
          },
        );
      },
    );

    if (created != true || fioController.text.trim().isEmpty) return;

    final userRef = FirebaseFirestore.instance.collection('users').doc();
    final studentData = {
      'fio': fioController.text.trim(),
      'role': 'Студент',
      'cardId': cardId,
      'email': null,
      'course': course,
      'group': group,
      'createdBy': FirebaseAuth.instance.currentUser?.uid,
      'createdAt': FieldValue.serverTimestamp(),
    };

    await userRef.set(studentData);
    await saveCardLogin(cardId, userRef.id, 'Студент');
    await _markAttendance(userRef.id, studentData);
  }

  void _showMessage(String message, {Color? backgroundColor}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: backgroundColor,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  void dispose() {
    NfcManager.instance.stopSession();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
            '${readableDate(widget.attendanceDate)}, ${widget.lesson} пара'),
      ),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            ListTile(
              leading: const Icon(Icons.meeting_room),
              title: Text('${widget.subject} | Аудитория: ${widget.room}'),
              subtitle: Text(
                  '${widget.course} курс: ${widget.groups.join(', ')}\n$_lastStatus'),
            ),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                minimumSize: const Size(double.infinity, 80),
                backgroundColor: _isScanning ? Colors.red : Colors.indigo,
                foregroundColor: Colors.white,
              ),
              onPressed: _isScanning ? _stopScanner : _startScanner,
              icon: Icon(_isScanning ? Icons.stop : Icons.play_arrow),
              label: Text(
                  _isScanning ? 'ОСТАНОВИТЬ СКАНЕР' : 'НАЧАТЬ СКАНИРОВАНИЕ'),
            ),
            const SizedBox(height: 20),
            Expanded(
              child: StreamBuilder<QuerySnapshot>(
                stream: FirebaseFirestore.instance
                    .collection('attendance')
                    .where('date', isEqualTo: dateKey(widget.attendanceDate))
                    .snapshots(),
                builder: (context, snapshot) {
                  if (!snapshot.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }

                  final docs = snapshot.data!.docs
                      .where((doc) =>
                          doc['course'] == widget.course &&
                          widget.groups.contains(doc['group']))
                      .toList()
                    ..sort(compareAttendanceByTimestampDesc);

                  if (docs.isEmpty) {
                    return const Center(child: Text('Еще никто не отмечен'));
                  }

                  return ListView.builder(
                    itemCount: docs.length,
                    itemBuilder: (context, i) => ListTile(
                      leading:
                          const Icon(Icons.check_circle, color: Colors.green),
                      title: Text('${docs[i]['studentName']}'),
                      subtitle: Text(
                          'Предмет: ${docs[i]['subject'] ?? '-'} | Группа: ${docs[i]['group']} | Пара: ${docs[i]['lesson'] ?? '-'} | Аудитория: ${docs[i]['room']}'),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
