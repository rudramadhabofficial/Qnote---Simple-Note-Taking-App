import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:share_plus/share_plus.dart';
import 'package:audioplayers/audioplayers.dart';

void main() {
  runApp(const InstaNoteApp());
}

/* ============================
   Data Model (backward compatible)
   ============================ */

class ChatMessage {
  final String id;
  final String type; // 'text' or 'image'
  final String content; // text or local file path
  final int timestamp; // epoch millis

  ChatMessage({
    required this.id,
    required this.type,
    required this.content,
    required this.timestamp,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type,
        'content': content,
        'timestamp': timestamp,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
        id: (json['id'] ?? UniqueKey().toString()).toString(),
        type: (json['type'] ?? 'text').toString(),
        content: (json['content'] ?? '').toString(),
        timestamp: (json['timestamp'] ?? DateTime.now().millisecondsSinceEpoch)
            as int,
      );

  // Create from a legacy plain string (old storage)
  factory ChatMessage.fromLegacyString(String text) => ChatMessage(
        id: UniqueKey().toString(),
        type: 'text',
        content: text,
        timestamp: DateTime.now().millisecondsSinceEpoch,
      );
}

/* ============================
   File Model (for creation date tracking)
   ============================ */

class NoteFile {
  final String name;
  final int creationDate;
  final List<ChatMessage> messages;

  NoteFile({
    required this.name,
    required this.creationDate,
    required this.messages,
  });

  Map<String, dynamic> toJson() => {
        'name': name,
        'creationDate': creationDate,
        'messages': messages.map((m) => m.toJson()).toList(),
      };

  factory NoteFile.fromJson(Map<String, dynamic> json) => NoteFile(
        name: json['name']?.toString() ?? '',
        creationDate: json['creationDate'] as int? ?? DateTime.now().millisecondsSinceEpoch,
        messages: (json['messages'] as List?)
                ?.map((m) => ChatMessage.fromJson(m as Map<String, dynamic>))
                .toList() ??
            <ChatMessage>[],
      );

  // Create from legacy data (fileName -> List<ChatMessage>)
  factory NoteFile.fromLegacy(String fileName, List<ChatMessage> messages) => NoteFile(
        name: fileName,
        creationDate: messages.isNotEmpty 
            ? messages.first.timestamp 
            : DateTime.now().millisecondsSinceEpoch,
        messages: messages,
      );
}

/* ============================
   App
   ============================ */

class InstaNoteApp extends StatefulWidget {
  const InstaNoteApp({super.key});

  @override
  State<InstaNoteApp> createState() => _InstaNoteAppState();
}

class _InstaNoteAppState extends State<InstaNoteApp> {
  bool _isDarkMode = false;
  static const String themeKey = 'is_dark_mode';

  @override
  void initState() {
    super.initState();
    _loadThemePreference();
  }

  Future<void> _loadThemePreference() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _isDarkMode = prefs.getBool(themeKey) ?? false;
    });
  }

  Future<void> _toggleTheme() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _isDarkMode = !_isDarkMode;
    });
    await prefs.setBool(themeKey, _isDarkMode);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Insta Note',
      debugShowCheckedModeBanner: false,
      theme: _isDarkMode ? _darkTheme() : _lightTheme(),
      home: NotesHomePage(
        isDarkMode: _isDarkMode,
        onThemeToggle: _toggleTheme,
      ),
    );
  }

  ThemeData _lightTheme() {
    return ThemeData(
      primaryColor: Colors.blueAccent,
      scaffoldBackgroundColor: const Color(0xFFF7F9FC),
      textTheme: GoogleFonts.latoTextTheme(),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.blueAccent,
        foregroundColor: Colors.white,
        elevation: 0,
      ),
      useMaterial3: false,
    );
  }

  ThemeData _darkTheme() {
    return ThemeData(
      primaryColor: Colors.grey[800],
      scaffoldBackgroundColor: Colors.black,
      textTheme: GoogleFonts.latoTextTheme(
        const TextTheme(
          bodyLarge: TextStyle(color: Color(0xFF833ab4)),
          bodyMedium: TextStyle(color: Color(0xFF833ab4)),
          titleLarge: TextStyle(color: Color(0xFFfd1d1d)),
          titleMedium: TextStyle(color: Color(0xFFfd1d1d)),
          titleSmall: TextStyle(color: Color(0xFFfd1d1d)),
        ),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.grey[800],
        foregroundColor: const Color(0xFFfd1d1d),
        elevation: 0,
      ),
      useMaterial3: false,
    );
  }
}

class NotesHomePage extends StatefulWidget {
  final bool isDarkMode;
  final VoidCallback onThemeToggle;

  const NotesHomePage({
    super.key,
    required this.isDarkMode,
    required this.onThemeToggle,
  });

  @override
  State<NotesHomePage> createState() => _NotesHomePageState();
}

class _NotesHomePageState extends State<NotesHomePage> {
  /// Map of fileName -> NoteFile
  Map<String, NoteFile> files = {};
  String? currentFile;

  final TextEditingController _msgController = TextEditingController();
  final ImagePicker _picker = ImagePicker();
  
  // Multiple audio players for concurrent sound playback
  final List<AudioPlayer> _audioPlayers = [];
  int _currentPlayerIndex = 0;
  static const int _maxAudioPlayers = 5; // Pool of audio players

  static const String storageKey = 'notes_files_v2';
  static const String legacyStorageKey = 'notes_files';
  static const String defaultFileName = 'Chat 1';

  @override
  void initState() {
    super.initState();
    _initializeAudioPlayers();
    _loadFiles();
  }

  @override
  void dispose() {
    // Dispose all audio players
    for (final player in _audioPlayers) {
      player.dispose();
    }
    _msgController.dispose();
    super.dispose();
  }

  /* ============================
          Audio Helper
     ============================ */

  void _initializeAudioPlayers() {
    // Create a pool of audio players for concurrent playback
    for (int i = 0; i < _maxAudioPlayers; i++) {
      final player = AudioPlayer();
      // Set player mode for low latency
      player.setPlayerMode(PlayerMode.lowLatency);
      _audioPlayers.add(player);
    }
  }

  Future<void> _playSendSound() async {
    try {
      // Get the next available player from the pool
      final player = _audioPlayers[_currentPlayerIndex];
      _currentPlayerIndex = (_currentPlayerIndex + 1) % _maxAudioPlayers;
      
      // Stop any current playback on this player and immediately start new sound
      await player.stop();
      
      // Play the sound with immediate execution (no await to prevent blocking)
      player.play(AssetSource('no.mp3')).catchError((error) {
        debugPrint('Failed to play sound: $error');
      });
      
    } catch (e) {
      debugPrint('Failed to play sound: $e');
    }
  }

  /* ============================
          Persistence
     ============================ */

  Future<void> _loadFiles() async {
    final prefs = await SharedPreferences.getInstance();
    
    // Try to load from new format first
    final raw = prefs.getString(storageKey);
    
    if (raw != null) {
      // Load from new format
      await _loadFromNewFormat(raw);
      return;
    }

    // Try to migrate from legacy format
    final legacyRaw = prefs.getString(legacyStorageKey);
    if (legacyRaw != null) {
      await _migrateFromLegacyFormat(legacyRaw);
      return;
    }

    // First run: create a default file
    _createDefaultFile();
  }

  Future<void> _loadFromNewFormat(String raw) async {
    try {
      final decoded = jsonDecode(raw);
      
      if (decoded is Map<String, dynamic>) {
        final mapped = <String, NoteFile>{};
        
        for (final entry in decoded.entries) {
          final key = entry.key;
          final value = entry.value;
          
          if (value is Map<String, dynamic>) {
            mapped[key] = NoteFile.fromJson(value);
          }
        }

        if (mapped.isEmpty) {
          _createDefaultFile();
          return;
        }

        setState(() {
          files = mapped;
          currentFile = files.keys.first;
        });
      } else {
        _createDefaultFile();
      }
    } catch (_) {
      _createDefaultFile();
    }
  }

  Future<void> _migrateFromLegacyFormat(String raw) async {
    try {
      final decoded = jsonDecode(raw);

      if (decoded is Map<String, dynamic>) {
        final mapped = <String, NoteFile>{};

        for (final entry in decoded.entries) {
          final key = entry.key;
          final value = entry.value;

          if (value is List) {
            final List<ChatMessage> msgs = [];
            for (final item in value) {
              if (item is String) {
                msgs.add(ChatMessage.fromLegacyString(item));
              } else if (item is Map) {
                msgs.add(ChatMessage.fromJson(
                    item.map((k, v) => MapEntry(k.toString(), v))));
              }
            }
            mapped[key] = NoteFile.fromLegacy(key, msgs);
          }
        }

        if (mapped.isEmpty) {
          _createDefaultFile();
          return;
        }

        setState(() {
          files = mapped;
          currentFile = files.keys.first;
        });

        // Save in new format and remove legacy
        await _saveFiles();
        await SharedPreferences.getInstance().then((prefs) => prefs.remove(legacyStorageKey));
      } else {
        _createDefaultFile();
      }
    } catch (_) {
      _createDefaultFile();
    }
  }

  void _createDefaultFile() {
    setState(() {
      files = {
        defaultFileName: NoteFile(
          name: defaultFileName,
          creationDate: DateTime.now().millisecondsSinceEpoch,
          messages: <ChatMessage>[],
        )
      };
      currentFile = defaultFileName;
    });
    _saveFiles();
  }

  Future<void> _saveFiles() async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = <String, dynamic>{};
    for (final entry in files.entries) {
      encoded[entry.key] = entry.value.toJson();
    }
    await prefs.setString(storageKey, jsonEncode(encoded));
  }

  /* ============================
             Actions
     ============================ */

  void _addFile(String fileName) {
    final name = fileName.trim();
    if (name.isEmpty) return;

    final noteFile = NoteFile(
      name: name,
      creationDate: DateTime.now().millisecondsSinceEpoch,
      messages: <ChatMessage>[],
    );

    setState(() {
      files[name] = noteFile;
      currentFile = name;
    });
    _saveFiles();
  }

  void _deleteFile(String fileName) {
    setState(() {
      files.remove(fileName);
      if (currentFile == fileName) {
        currentFile = files.isNotEmpty ? files.keys.first : null;
      }
    });
    
    if (files.isEmpty) {
      _createDefaultFile();
      return;
    }
    
    _saveFiles();
  }

  void _addTextMessage(String text) {
    final t = text.trim();
    if (currentFile == null || t.isEmpty) return;

    final msg = ChatMessage(
      id: UniqueKey().toString(),
      type: 'text',
      content: t,
      timestamp: DateTime.now().millisecondsSinceEpoch,
    );

    setState(() {
      files[currentFile]!.messages.add(msg);
    });
    _msgController.clear();
    
    // Play sound immediately after adding message (non-blocking)
    _playSendSound();
    
    // Save files asynchronously without blocking UI
    _saveFiles();
  }

  Future<void> _addImageMessage() async {
    if (currentFile == null) return;

    final picked = await _picker.pickImage(source: ImageSource.gallery);
    if (picked == null) return;

    // Persist a copy so it remains available
    final appDir = await getApplicationDocumentsDirectory();
    final imagesDir = Directory('${appDir.path}/instanote_images');
    if (!await imagesDir.exists()) {
      await imagesDir.create(recursive: true);
    }
    final savedPath =
        '${imagesDir.path}/img_${DateTime.now().millisecondsSinceEpoch}${_extFromPath(picked.path)}';
    await File(picked.path).copy(savedPath);

    final msg = ChatMessage(
      id: UniqueKey().toString(),
      type: 'image',
      content: savedPath,
      timestamp: DateTime.now().millisecondsSinceEpoch,
    );

    setState(() {
      files[currentFile]!.messages.add(msg);
    });
    
    // Play sound immediately after adding message (non-blocking)
    _playSendSound();
    
    // Save files asynchronously
    _saveFiles();
  }

  void _deleteMessage(String fileName, ChatMessage msg) {
    setState(() {
      files[fileName]?.messages.removeWhere((m) => m.id == msg.id);
    });
    _saveFiles();
  }

  void _confirm({
    required String title,
    required VoidCallback onYes,
  }) {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: widget.isDarkMode ? Colors.grey[900] : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          title,
          style: TextStyle(
            color: widget.isDarkMode ? const Color(0xFFfd1d1d) : Colors.black,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              'No',
              style: TextStyle(
                color: widget.isDarkMode ? const Color(0xFF833ab4) : Colors.black,
              ),
            ),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              onYes();
            },
            child: const Text('Yes', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
  }

  void _showAddFileDialog() {
    final c = TextEditingController();
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: widget.isDarkMode ? Colors.grey[900] : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(
          'New Note',
          style: TextStyle(
            color: widget.isDarkMode ? const Color(0xFFfd1d1d) : Colors.black,
          ),
        ),
        content: TextField(
          controller: c,
          style: TextStyle(
            color: widget.isDarkMode ? const Color(0xFF833ab4) : Colors.black,
          ),
          decoration: InputDecoration(
            hintText: 'Enter note name',
            hintStyle: TextStyle(
              color: widget.isDarkMode ? const Color(0xFF833ab4) : Colors.grey,
            ),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(
                color: widget.isDarkMode ? const Color(0xFF833ab4) : Colors.grey,
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(
                color: widget.isDarkMode ? const Color(0xFFfd1d1d) : Colors.blueAccent,
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              'Cancel',
              style: TextStyle(
                color: widget.isDarkMode ? const Color(0xFF833ab4) : Colors.black,
              ),
            ),
          ),
          ElevatedButton(
            onPressed: () {
              _addFile(c.text);
              Navigator.pop(context);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: widget.isDarkMode ? const Color(0xFF833ab4) : Colors.blueAccent,
            ),
            child: const Text('Add', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  /* ============================
            PDF Export
     ============================ */

  Future<void> _generateAndSharePDF(String fileName) async {
    final noteFile = files[fileName];
    if (noteFile == null) return;
    
    final msgs = List<ChatMessage>.from(noteFile.messages);
    if (msgs.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No notes to export in "$fileName"')),
      );
      return;
    }

    // Sort by timestamp
    msgs.sort((a, b) => a.timestamp.compareTo(b.timestamp));

    // Group by date (yyyy-MM-dd)
    String dayKey(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

    final byDate = <String, List<ChatMessage>>{};
    for (final m in msgs) {
      final d = DateTime.fromMillisecondsSinceEpoch(m.timestamp);
      final k = dayKey(d);
      byDate.putIfAbsent(k, () => []).add(m);
    }

    final pdf = pw.Document();

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.symmetric(horizontal: 24, vertical: 28),
        build: (context) {
          final widgets = <pw.Widget>[];

          widgets.add(
            pw.Header(
              level: 0,
              decoration: const pw.BoxDecoration(
                border: pw.Border(
                  bottom: pw.BorderSide(width: 1, color: PdfColors.grey300),
                ),
              ),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('Insta Note • $fileName',
                      style: pw.TextStyle(
                          fontSize: 22, fontWeight: pw.FontWeight.bold)),
                  pw.Text(
                    _formatFull(DateTime.now()),
                    style:
                        const pw.TextStyle(fontSize: 10, color: PdfColors.grey700),
                  ),
                ],
              ),
            ),
          );

          byDate.forEach((dateKey, items) {
            widgets.add(pw.SizedBox(height: 12));
            widgets.add(pw.Text(
              _formatDateTitle(dateKey),
              style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold),
            ));
            widgets.add(pw.SizedBox(height: 6));

            for (final m in items) {
              final timeStr =
                  _formatTime(DateTime.fromMillisecondsSinceEpoch(m.timestamp));

              if (m.type == 'text') {
                widgets.add(
                  pw.Container(
                    padding: const pw.EdgeInsets.all(10),
                    margin: const pw.EdgeInsets.symmetric(vertical: 4),
                    decoration: pw.BoxDecoration(
                      color: PdfColors.blue100,
                      borderRadius: pw.BorderRadius.circular(10),
                    ),
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                      children: [
                        pw.Text(m.content,
                            style: const pw.TextStyle(
                                fontSize: 12, color: PdfColors.black)),
                        pw.SizedBox(height: 4),
                        pw.Align(
                          alignment: pw.Alignment.centerRight,
                          child: pw.Text(timeStr,
                              style: const pw.TextStyle(
                                  fontSize: 9, color: PdfColors.grey700)),
                        ),
                      ],
                    ),
                  ),
                );
              } else if (m.type == 'image') {
                final f = File(m.content);
                if (f.existsSync()) {
                  final img = pw.MemoryImage(f.readAsBytesSync());
                  widgets.add(
                    pw.Container(
                      padding: const pw.EdgeInsets.all(8),
                      margin: const pw.EdgeInsets.symmetric(vertical: 6),
                      decoration: pw.BoxDecoration(
                        color: PdfColors.white,
                        border:
                            pw.Border.all(color: PdfColors.grey300, width: 0.5),
                        borderRadius: pw.BorderRadius.circular(8),
                      ),
                      child: pw.Column(
                        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                        children: [
                          pw.ClipRRect(
                            horizontalRadius: 8,
                            verticalRadius: 8,
                            child: pw.Image(img,
                                fit: pw.BoxFit.contain, height: 260),
                          ),
                          pw.SizedBox(height: 4),
                          pw.Align(
                            alignment: pw.Alignment.centerRight,
                            child: pw.Text(timeStr,
                                style: const pw.TextStyle(
                                    fontSize: 9, color: PdfColors.grey700)),
                          ),
                        ],
                      ),
                    ),
                  );
                } else {
                  widgets.add(
                    pw.Text(
                      '[Missing image: ${m.content}]',
                      style:
                          const pw.TextStyle(color: PdfColors.red, fontSize: 10),
                    ),
                  );
                }
              }
            }
          });

          return widgets;
        },
      ),
    );

    final dir = await getTemporaryDirectory();
    final safeName = fileName.replaceAll(RegExp(r'[^\w\s-]'), '_').trim();
    final path = '${dir.path}/$safeName.pdf';
    final out = File(path);
    await out.writeAsBytes(await pdf.save());

    await Share.shareXFiles([XFile(path)],
        text: 'Notes from "$fileName" via Insta Note');
  }

  /* ============================
            UI Helpers
     ============================ */

  static String _two(int n) => n.toString().padLeft(2, '0');

  static String _formatFull(DateTime dt) {
    final d = _two(dt.day);
    final m = _two(dt.month);
    final y = dt.year;
    final t = _formatTime(dt);
    return '$d/$m/$y • $t';
  }

  static String _formatDateTitle(String ymd) {
    final parts = ymd.split('-');
    if (parts.length != 3) return ymd;
    final y = parts[0], m = parts[1], d = parts[2];
    return '$d/$m/$y';
  }

  static String _formatTime(DateTime dt) {
    final h = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final m = _two(dt.minute);
    final ampm = dt.hour >= 12 ? 'PM' : 'AM';
    return '$h:$m $ampm';
  }

  static String _formatCreationDate(int timestamp) {
    final dt = DateTime.fromMillisecondsSinceEpoch(timestamp);
    final d = _two(dt.day);
    final m = _two(dt.month);
    final y = dt.year;
    return '$d/$m/$y';
  }

  static String _extFromPath(String p) {
    final i = p.lastIndexOf('.');
    if (i == -1) return '.png';
    return p.substring(i);
  }

  /* ============================
                UI
     ============================ */

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      drawer: Drawer(
        backgroundColor: widget.isDarkMode ? Colors.black : Colors.blue[50],
        child: Column(
          children: [
            DrawerHeader(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: widget.isDarkMode 
                    ? [Colors.grey[800]!, Colors.grey[700]!]
                    : [Colors.blueAccent, Colors.lightBlueAccent],
                ),
              ),
              child: Align(
                alignment: Alignment.bottomLeft,
                child: Text(
                  'Insta Note',
                  style: GoogleFonts.pacifico(
                    color: widget.isDarkMode ? const Color(0xFFfd1d1d) : Colors.white,
                    fontSize: 30,
                  ),
                ),
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: files.keys.length,
                itemBuilder: (context, index) {
                  final fileName = files.keys.elementAt(index);
                  final noteFile = files[fileName]!;
                  final creationDateStr = _formatCreationDate(noteFile.creationDate);
                  
                  return Container(
                    margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: widget.isDarkMode ? Colors.grey[900] : Colors.white,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: ListTile(
                      title: Text(
                        fileName,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: widget.isDarkMode ? const Color(0xFFfd1d1d) : Colors.black,
                        ),
                      ),
                      subtitle: Text(
                        'Created: $creationDateStr',
                        style: TextStyle(
                          fontSize: 12,
                          color: widget.isDarkMode ? const Color(0xFF833ab4) : Colors.grey[600],
                        ),
                      ),
                      trailing: IconButton(
                        tooltip: 'Export as PDF & Share',
                        icon: Icon(
                          Icons.download, 
                          color: widget.isDarkMode ? const Color(0xFF833ab4) : Colors.blueAccent,
                        ),
                        onPressed: () => _generateAndSharePDF(fileName),
                      ),
                      onTap: () {
                        setState(() {
                          currentFile = fileName;
                        });
                        Navigator.pop(context);
                      },
                      onLongPress: () {
                        _confirm(
                          title: 'Delete "$fileName"?',
                          onYes: () => _deleteFile(fileName),
                        );
                      },
                    ),
                  );
                },
              ),
            ),
            // Fixed footer with proper SafeArea handling
            SafeArea(
              top: false,
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: ListTile(
                  leading: Icon(
                    Icons.add, 
                    color: widget.isDarkMode ? const Color(0xFF833ab4) : Colors.blueAccent,
                  ),
                  title: Text(
                    'Add Note',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: widget.isDarkMode ? const Color(0xFFfd1d1d) : Colors.black,
                    ),
                  ),
                  onTap: () {
                    Navigator.pop(context);
                    _showAddFileDialog();
                  },
                ),
              ),
            ),
          ],
        ),
      ),
      appBar: AppBar(
        title: Text(
          currentFile ?? 'Insta Note',
          style: GoogleFonts.pacifico(
            fontSize: 24,
            color: widget.isDarkMode ? const Color(0xFFfd1d1d) : Colors.white,
          ),
        ),
        leading: Builder(
          builder: (context) => IconButton(
            icon: const Icon(Icons.more_vert), // "3 dots" opener
            onPressed: () => Scaffold.of(context).openDrawer(),
          ),
        ),
        actions: [
          // Theme toggle button
          GestureDetector(
            onTap: widget.onThemeToggle,
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
              width: 60,
              height: 30,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(15),
                color: widget.isDarkMode ? Colors.grey[700] : Colors.white,
                border: Border.all(
                  color: widget.isDarkMode ? const Color(0xFF833ab4) : Colors.grey[300]!,
                  width: 1,
                ),
              ),
              child: Stack(
                children: [
                  AnimatedAlign(
                    duration: const Duration(milliseconds: 200),
                    alignment: widget.isDarkMode ? Alignment.centerRight : Alignment.centerLeft,
                    child: Container(
                      width: 26,
                      height: 26,
                      margin: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: LinearGradient(
                          colors: widget.isDarkMode 
                            ? [const Color(0xFF833ab4), const Color(0xFFfd1d1d)]
                            : [Colors.blueAccent, Colors.lightBlueAccent],
                        ),
                      ),
                      child: Icon(
                        widget.isDarkMode ? Icons.dark_mode : Icons.light_mode,
                        size: 14,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: currentFile == null
                ? _emptyState()
                : _chatList(files[currentFile]!.messages),
          ),
          _composerBar(),
        ],
      ),
    );
  }

  Widget _emptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Text(
          'Swipe from left or tap the menu to create/open a note.\nWrite anything to start capturing your thoughts.',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: widget.isDarkMode ? const Color(0xFF833ab4) : Colors.grey[600], 
            fontSize: 16,
          ),
        ),
      ),
    );
  }

  Widget _chatList(List<ChatMessage> messages) {
    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      itemCount: messages.length,
      itemBuilder: (_, i) {
        final msg = messages[i];
        final time =
            _formatTime(DateTime.fromMillisecondsSinceEpoch(msg.timestamp));
        return GestureDetector(
          onLongPress: () => _confirm(
            title: 'Delete this message?',
            onYes: () => _deleteMessage(currentFile!, msg),
          ),
          child: Align(
            alignment: Alignment.centerRight,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeInOut,
              margin: const EdgeInsets.symmetric(vertical: 4),
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: widget.isDarkMode 
                    ? [Colors.grey[700]!, Colors.grey[600]!]
                    : [Colors.blue[200]!, Colors.blue[300]!],
                ),
                borderRadius: BorderRadius.circular(16),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black12,
                    blurRadius: 4,
                    offset: Offset(1, 2),
                  )
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (msg.type == 'text')
                    Text(
                      msg.content,
                      style: TextStyle(
                        fontSize: 16, 
                        color: widget.isDarkMode ? const Color.fromARGB(255, 255, 255, 255) : Colors.grey[900],
                      ),
                    )
                  else
                    _imageBubble(msg.content),
                  const SizedBox(height: 2),
                  Text(
                    time,
                    style: TextStyle(
                      fontSize: 10, 
                      color: widget.isDarkMode ? const Color(0xFFfd1d1d) : Colors.grey[800],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _imageBubble(String path) {
    final f = File(path);
    if (!f.existsSync()) {
      return Text(
        '[Image missing]', 
        style: TextStyle(color: Colors.red[300]),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Image.file(
        f,
        width: 240,
        fit: BoxFit.cover,
      ),
    );
  }

  Widget _composerBar() {
    final canSend = currentFile != null;
    return SafeArea(
      top: false,
      bottom: true,
      child: Container(
        color: widget.isDarkMode ? Colors.black : Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          children: [
            IconButton(
              tooltip: 'Add image',
              onPressed: canSend ? _addImageMessage : null,
              icon: Icon(
                Icons.attach_file, 
                color: widget.isDarkMode ? const Color(0xFF833ab4) : Colors.blueAccent,
              ),
            ),
            Expanded(
              child: TextField(
                controller: _msgController,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _addTextMessage(_msgController.text),
                style: TextStyle(
                  color: widget.isDarkMode ? const Color(0xFF833ab4) : Colors.black,
                ),
                decoration: InputDecoration(
                  hintText: 'Write anything to start capturing notes…',
                  hintStyle: TextStyle(
                    color: widget.isDarkMode ? const Color(0xFF833ab4) : Colors.grey,
                  ),
                  border: InputBorder.none,
                ),
              ),
            ),
            IconButton(
              tooltip: 'Send',
              onPressed:
                  canSend ? () => _addTextMessage(_msgController.text) : null,
              icon: Icon(
                Icons.send, 
                color: widget.isDarkMode ? const Color(0xFFfd1d1d) : Colors.blueAccent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}