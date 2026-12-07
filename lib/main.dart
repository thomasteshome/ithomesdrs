import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'firebase_options.dart';

// Import all screens
import 'firestore_safe.dart';
import 'login_screen.dart';
import 'signup_screen.dart';
import 'expert_dashboard.dart'; 
import 'dean_dashboard.dart'; 
import 'dept_head_dashboard.dart'; 

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );

  // Enable Offline Persistence so experts don't lose data in low-signal areas
  FirebaseFirestore.instance.settings = const Settings(
    persistenceEnabled: true,
    cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
  );

  runApp(const GicApp());
}

class GicApp extends StatelessWidget {
  const GicApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'GIC - Gofa Industrial College',
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0D47A1),
          primary: const Color(0xFF0D47A1),
          secondary: const Color(0xFFFFB300), 
        ),
      ),
      // The AuthGate handles all entry logic
      home: const AuthGate(),
      // Signup remains a named route because it's a sub-page of Login
      routes: {
        '/signup': (context) => const SignupScreen(),
      },
    );
  }
}

// --- THE SMART AUTH GATE ---
class AuthGate extends StatelessWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: FirebaseAuth.instance.authStateChanges(),
      builder: (context, snapshot) {
        // 1. If the user is NOT logged in, show the Login Screen
        if (!snapshot.hasData) {
          return const LoginScreen();
        }

        // 2. If the user IS logged in, determine their role
        return const RoleBaseWrapper();
      },
    );
  }
}

// --- THE ROLE WRAPPER (Replaces the old SplashScreen) ---
//
// The profile document is fetched once per signed-in user (cached in state).
// Previously the future was created inside build() and ANY error - a Firestore
// permission-denied, a lost connection, a rules change - called signOut() and
// bounced the user straight back to the login screen. That made a successful
// password look like a failed login. Errors are now shown, with a retry.
class RoleBaseWrapper extends StatefulWidget {
  const RoleBaseWrapper({super.key});

  @override
  State<RoleBaseWrapper> createState() => _RoleBaseWrapperState();
}

class _RoleBaseWrapperState extends State<RoleBaseWrapper> {
  late Future<DocumentSnapshot> _profile;

  @override
  void initState() {
    super.initState();
    _profile = _loadProfile();
  }

  Future<DocumentSnapshot> _loadProfile() {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) {
      return Future.error(StateError('No signed-in user'));
    }
    return FirebaseFirestore.instance.collection('users').doc(uid).get();
  }

  void _retry() => setState(() => _profile = _loadProfile());

  Future<void> _signOut() => FirebaseAuth.instance.signOut();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<DocumentSnapshot>(
      future: _profile,
      builder: (context, snapshot) {
        // Show the branding/loading screen while fetching the role
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const LoadingSplash();
        }

        if (snapshot.hasError) {
          final error = snapshot.error;
          return _ProfileProblemScreen(
            title: 'Could not load your profile',
            detail: error is FirebaseException
                ? '${error.code}: ${error.message ?? ''}'.trim()
                : error.toString(),
            onRetry: _retry,
            onSignOut: _signOut,
          );
        }

        if (!snapshot.hasData || !snapshot.data!.exists) {
          // Signed in, but no users/{uid} document: route nowhere useful, but
          // say so instead of silently signing the user out mid-flow.
          return _ProfileProblemScreen(
            title: 'No staff profile found',
            detail:
                'Your sign-in worked, but there is no users/${FirebaseAuth.instance.currentUser?.uid} '
                'document in Firestore for this account. Ask an administrator to register your profile.',
            onRetry: _retry,
            onSignOut: _signOut,
          );
        }

        // Route to the correct dashboard based on Firestore role.
        // Use safe Map access: .get('role') throws a StateError when a legacy
        // user document has no role field, which would crash the whole app.
        final role = docStr(snapshot.data!, 'role');

        if (role == 'dean') return const DeanDashboard();
        if (role == 'deptHead') return const DeptHeadDashboard();
        return const ExpertDashboard();
      },
    );
  }
}

/// Shown when a signed-in user cannot be routed to a dashboard. Offers retry
/// and a clean sign-out instead of an endless login bounce.
class _ProfileProblemScreen extends StatelessWidget {
  const _ProfileProblemScreen({
    required this.title,
    required this.detail,
    required this.onRetry,
    required this.onSignOut,
  });

  final String title;
  final String detail;
  final VoidCallback onRetry;
  final Future<void> Function() onSignOut;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F9),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 460),
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.error_outline, color: Color(0xFFB3261E), size: 36),
                const SizedBox(height: 12),
                Text(
                  title,
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                SelectableText(
                  detail,
                  style: const TextStyle(color: Colors.black87, fontSize: 13),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    ElevatedButton(
                      onPressed: onRetry,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF0F172A),
                        foregroundColor: Colors.white,
                      ),
                      child: const Text('Retry'),
                    ),
                    const SizedBox(width: 12),
                    TextButton(
                      onPressed: () => onSignOut(),
                      child: const Text('Back to sign in'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// --- STATIC LOADING SCREEN ---
class LoadingSplash extends StatelessWidget {
  const LoadingSplash({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        width: double.infinity,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xFF1565C0), Color(0xFF0D47A1), Color(0xFF002171)],
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
          ),
        ),
        child: const Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(color: Color(0xFFFFB300)),
            SizedBox(height: 25),
            Text(
              "GIC SYSTEM",
              style: TextStyle(
                color: Colors.white,
                fontSize: 28,
                letterSpacing: 2,
                fontWeight: FontWeight.bold,
              ),
            ),
            Text(
              "Authenticating...",
              style: TextStyle(color: Colors.white70, fontSize: 14),
            ),
          ],
        ),
      ),
    );
  }
}