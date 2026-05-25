import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:nfc_manager/nfc_manager.dart';
import 'firebase_options.dart';
import 'dart:typed_data';
import 'package:flutter/services.dart'; // Добавь эту строку
const String teacherSecret = "PROF123";
const String inspectorSecret = "BOSS777";

String? extractNfcId(NfcTag tag) {
  final data = tag.data;

  // Пытаемся достать идентификатор из разных техник (стандартов)
  // Для Белкарт приоритет на iso7816 или nfca
  final List<int>? identifier =
      data['nfca']?['identifier'] ??
          data['iso7816']?['identifier'] ??
          data['mifareultralight']?['identifier'] ??
          data['id'];

  if (identifier == null) return null;

  // Превращаем массив байт в красивую строку HEX (например, A1B2C3D4)
  return identifier.map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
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
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo), useMaterial3: true),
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
            const Text('СИСТЕМА ПОСЕЩАЕМОСТИ', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
            const SizedBox(height: 50),
            ElevatedButton(
              style: ElevatedButton.styleFrom(minimumSize: const Size(250, 50)),
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (context) => const LoginScreen())),
              child: const Text('ВОЙТИ'),
            ),
            const SizedBox(height: 15),
            OutlinedButton(
              style: OutlinedButton.styleFrom(minimumSize: const Size(250, 50)),
              onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (context) => const RegisterScreen())),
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
  bool _isAgreed = false;
  String _selectedRole = 'Студент';
  String? _scannedCardId;
  final List<String> _roles = ['Студент', 'Преподаватель', 'Проверяющий'];

  // --- УЛУЧШЕННЫЙ МЕТОД ИЗВЛЕЧЕНИЯ ID ---
  String? _extractId(NfcTag tag) {
    final data = tag.data;

    // Ищем идентификатор в разных стандартах (IsoDep идеален для банковских карт)
    final List<int>? identifier =
        data['isodep']?['identifier'] ??
            data['nfca']?['identifier'] ??
            data['iso7816']?['identifier'] ??
            data['id'];

    if (identifier == null) return null;

    return identifier.map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
  }

  // --- МЕТОД СКАНИРОВАНИЯ ---
  Future<void> _scanCard() async {
    print("--- [NFC] Нажата кнопка сканирования ---");

    bool isAvailable = await NfcManager.instance.isAvailable();
    if (!isAvailable) {
      print("--- [NFC] Железо NFC недоступно или выключено ---");
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Включите NFC в настройках телефона!')),
      );
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Поднесите карту к камере (задней крышке)...')),
    );

    // Запускаем сессию
    NfcManager.instance.startSession(
      pollingOptions: {
        NfcPollingOption.iso14443, // Стандарт для банковских карт
        NfcPollingOption.iso15693,
      },
      onDiscovered: (NfcTag tag) async {
        print("--- [NFC] Чип обнаружен! Данные: ${tag.data} ---");

        final id = _extractId(tag);
        print("--- [NFC] Извлеченный ID: $id ---");

        if (id == null) {
          print("--- [NFC] Не удалось получить ID из этой карты ---");
          return;
        }

        // Вибрируем, чтобы пользователь понял, что считалось
        HapticFeedback.heavyImpact();

        setState(() {
          _scannedCardId = id;
        });

        await NfcManager.instance.stopSession();
        print("--- [NFC] Сессия успешно завершена ---");
      },
      onError: (e) async {
        print("--- [NFC] Ошибка сессии: $e ---");
      },
    );
  }

  Future<void> _register() async {
    if (!_isAgreed) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Нужно согласие на ОПД')));
      return;
    }

    if (_selectedRole == 'Студент' && _scannedCardId == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Сначала приложите карту')));
      return;
    }

    try {
      final res = await FirebaseAuth.instance.createUserWithEmailAndPassword(
        email: _emailController.text.trim(),
        password: _passwordController.text.trim(),
      );

      await FirebaseFirestore.instance.collection('users').doc(res.user!.uid).set({
        'fio': _fioController.text.trim(),
        'role': _selectedRole,
        'cardId': _scannedCardId,
        'email': _emailController.text.trim(),
      });

      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Ошибка: $e')));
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
            TextField(controller: _fioController, decoration: const InputDecoration(labelText: 'ФИО')),
            TextField(controller: _emailController, decoration: const InputDecoration(labelText: 'Email')),
            TextField(controller: _passwordController, obscureText: true, decoration: const InputDecoration(labelText: 'Пароль')),
            const SizedBox(height: 20),
            DropdownButtonFormField(
              value: _selectedRole,
              decoration: const InputDecoration(labelText: 'Ваша роль'),
              items: _roles.map((r) => DropdownMenuItem(value: r, child: Text(r))).toList(),
              onChanged: (val) => setState(() {
                _selectedRole = val.toString();
                _scannedCardId = null; // Сбрасываем карту при смене роли
              }),
            ),
            const SizedBox(height: 20),

            // Кнопка сканирования
            if (_selectedRole == 'Студент') ...[
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 50),
                  backgroundColor: _scannedCardId == null ? Colors.indigo : Colors.green,
                ),
                onPressed: _scanCard,
                icon: Icon(_scannedCardId == null ? Icons.nfc : Icons.check, color: Colors.white),
                label: Text(
                  _scannedCardId == null ? 'ПРИВЯЗАТЬ КАРТУ БГУ' : 'КАРТА ПРИВЯЗАНА ($_scannedCardId)',
                  style: const TextStyle(color: Colors.white),
                ),
              ),
              const Text('Используйте вашу карту Белкарт (пропуск БГУ)', style: TextStyle(fontSize: 12, color: Colors.grey)),
            ],

            if (_selectedRole != 'Студент')
              TextField(controller: _secretController, decoration: const InputDecoration(labelText: 'Секретный код')),

            const SizedBox(height: 20),
            CheckboxListTile(
                value: _isAgreed,
                onChanged: (v) => setState(() => _isAgreed = v!),
                title: const Text('Согласен на обработку персональных данных')
            ),
            const SizedBox(height: 20),
            ElevatedButton(
                style: ElevatedButton.styleFrom(minimumSize: const Size(double.infinity, 50)),
                onPressed: _register,
                child: const Text('СОЗДАТЬ АККАУНТ')
            ),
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

      final data = doc.data() as Map<String, dynamic>;
      final role = data['role'] as String?;

      if (role == null) {
        throw Exception('Роль не указана');
      }

      if (mounted) {
        Widget next;
        if (role == 'Студент') {
          next = const StudentDashboard();
        } else if (role == 'Преподаватель') {
          next = const TeacherDashboard();
        } else {
          next = const InspectorDashboard();
        }

        Navigator.pushReplacement(
          context,
          MaterialPageRoute(builder: (context) => next),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Ошибка: $e')),
        );
      }
    }
  }


  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Вход')),
      body: Padding(padding: const EdgeInsets.all(30), child: Column(children: [
        TextField(controller: _emailController, decoration: const InputDecoration(labelText: 'Email')),
        TextField(controller: _passwordController, obscureText: true, decoration: const InputDecoration(labelText: 'Пароль')),
        ElevatedButton(onPressed: _login, child: const Text('ВОЙТИ')),
      ])),
    );
  }
}

// --- 4. ЭКРАН СТУДЕНТА ---
class StudentDashboard extends StatelessWidget {
  const StudentDashboard({super.key});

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
    final uid = FirebaseAuth.instance.currentUser!.uid;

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
      body: StreamBuilder<QuerySnapshot>(
        stream: FirebaseFirestore.instance
            .collection('attendance')
            .where('studentId', isEqualTo: uid)
            .orderBy('timestamp', descending: true)
            .snapshots(),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(child: Text('Ошибка: ${snapshot.error}'));
          }

          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }

          final docs = snapshot.data!.docs;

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
                leading: const Icon(Icons.check_circle, color: Colors.green),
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
    );
  }
}


// --- 5. ЭКРАН ПРЕПОДАВАТЕЛЯ (УПРОЩЕН) ---
class TeacherDashboard extends StatelessWidget {
  const TeacherDashboard({super.key});
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Панель преподавателя'), actions: [IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.logout))]),
      body: const Center(child: Text('Преподаватель видит статистику своих групп')),
    );
  }
}

// --- 6. ЭКРАН ПРОВЕРЯЮЩЕГО (2 ОКНА) ---
class InspectorDashboard extends StatefulWidget {
  const InspectorDashboard({super.key});
  @override
  State<InspectorDashboard> createState() => _InspectorDashboardState();
}

class _InspectorDashboardState extends State<InspectorDashboard> {
  // Поля для настройки сканирования
  final _roomController = TextEditingController();
  String _selectedCourse = '1';
  String _selectedGroup = '1';
  bool _isProcessing = false;
  // Логика сканирования
  void _startAttendanceScan() async {
    if (_roomController.text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Введите аудиторию!')));
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Сканер запущен. Поднесите карту...')));

    NfcManager.instance.startSession(onDiscovered: (tag) async {
      if (_isProcessing) return; // Если мы уже заняты обработкой карты — игнорируем новое касание

      var cardId = extractNfcId(tag);
      if (cardId == null) return;

      _isProcessing = true; // Запрещаем сканировать следующую карту пока не закончим с этой
      HapticFeedback.lightImpact(); // Легкая вибрация — телефон "увидел" чип

      try {
        var userQuery = await FirebaseFirestore.instance
            .collection('users')
            .where('cardId', isEqualTo: cardId)
            .get();

        if (userQuery.docs.isNotEmpty) {
          var studentData = userQuery.docs.first;

          await FirebaseFirestore.instance.collection('attendance').add({
            'studentName': studentData['fio'],
            'studentId': studentData.id,
            'room': _roomController.text,
            'course': _selectedCourse,
            'group': _selectedGroup,
            'timestamp': FieldValue.serverTimestamp(),
          });

          HapticFeedback.heavyImpact(); // Сильная вибрация — успех!
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              backgroundColor: Colors.green,
              duration: const Duration(seconds: 1), // Короткое уведомление
              content: Text('ОТМЕЧЕН: ${studentData['fio']}'),
            ));
          }
        } else {
          HapticFeedback.vibrate(); // Длинная вибрация — ошибка
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              backgroundColor: Colors.red,
              content: Text('КАРТА НЕ НАЙДЕНА В БАЗЕ!'),
            ));
          }
        }
      } catch (e) {
        print("Ошибка при записи: $e");
      }

      // Ждем 2 секунды перед тем как разрешить сканировать следующую карту
      // Чтобы не было случайных повторных срабатываний
      await Future.delayed(const Duration(seconds: 2));
      _isProcessing = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Панель Проверяющего'),
          bottom: const TabBar(tabs: [
            Tab(icon: Icon(Icons.list), text: 'Пропуски'),
            Tab(icon: Icon(Icons.nfc), text: 'Сканирование'),
          ]),
          actions: [IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.logout))],
        ),
        body: TabBarView(
          children: [
            // ОКНО 1: ПРОСМОТР ПРОПУСКОВ
            StreamBuilder(
              stream: FirebaseFirestore.instance.collection('attendance').orderBy('timestamp', descending: true).snapshots(),
              builder: (context, snapshot) {
                if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
                var docs = snapshot.data!.docs;
                return ListView.builder(
                  itemCount: docs.length,
                  itemBuilder: (context, i) => ListTile(
                    leading: const Icon(Icons.person),
                    title: Text(docs[i]['studentName']),
                    subtitle: Text('Ауд: ${docs[i]['room']} | Группа: ${docs[i]['group']} (${docs[i]['course']} курс)'),
                    trailing: const Text('Был', style: TextStyle(color: Colors.green)),
                  ),
                );
              },
            ),
            // ОКНО 2: НАЧАЛО СКАНЕРА
            SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  TextField(controller: _roomController, decoration: const InputDecoration(labelText: 'Номер аудитории', border: OutlineInputBorder())),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(child: DropdownButtonFormField(
                      value: _selectedCourse,
                      decoration: const InputDecoration(labelText: 'Курс'),
                      items: ['1','2','3','4'].map((c) => DropdownMenuItem(value: c, child: Text(c))).toList(),
                      onChanged: (v) => setState(() => _selectedCourse = v!),
                    )),
                    const SizedBox(width: 10),
                    Expanded(child: DropdownButtonFormField(
                      value: _selectedGroup,
                      decoration: const InputDecoration(labelText: 'Группа'),
                      items: List.generate(10, (i) => (i+1).toString()).map((g) => DropdownMenuItem(value: g, child: Text(g))).toList(),
                      onChanged: (v) => setState(() => _selectedGroup = v!),
                    )),
                  ]),
                  const SizedBox(height: 30),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(minimumSize: const Size(double.infinity, 80), backgroundColor: Colors.indigo, foregroundColor: Colors.white),
                    onPressed: _startAttendanceScan,
                    icon: const Icon(Icons.play_arrow, size: 30),
                    label: const Text('НАЧАТЬ ПРОВЕРКУ (NFC)'),
                  ),
                  const SizedBox(height: 10),
                  const Text('После нажатия просто подносите карты студентов одну за другой', textAlign: TextAlign.center, style: TextStyle(color: Colors.grey)),
                  ElevatedButton(onPressed: () => NfcManager.instance.stopSession(), child: const Text('ОСТАНОВИТЬ СКАНЕР')),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}