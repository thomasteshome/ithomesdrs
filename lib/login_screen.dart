import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _isLoading = false;

  Future<void> _handleLogin() async {
    if (_isLoading) return;
    setState(() => _isLoading = true);
    try {
      await FirebaseAuth.instance.signInWithEmailAndPassword(
        email: _emailController.text.trim(),
        password: _passwordController.text, // keep password exactly as typed
      );
      // Navigation is handled by the Auth State Listener in main.dart
    } on FirebaseAuthException catch (e) {
      if (mounted) _showLoginError(_describeAuthError(e));
    } catch (e) {
      if (mounted) _showLoginError("Login failed: $e");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showLoginError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: const Color(0xFFB3261E),
        duration: const Duration(seconds: 8),
      ),
    );
  }

  /// Turns a Firebase error code into something actionable, instead of the
  /// old catch-all "check your credentials" which hid every real cause
  /// (disabled Email/Password provider, unauthorized web domain, offline, ...).
  String _describeAuthError(FirebaseAuthException e) {
    switch (e.code) {
      case 'invalid-email':
        return 'Login failed: "${_emailController.text.trim()}" is not a valid email address.';
      case 'user-not-found':
        return 'Login failed: no account exists for ${_emailController.text.trim()}.';
      case 'wrong-password':
      case 'invalid-credential':
        return 'Login failed: wrong password for ${_emailController.text.trim()}.';
      case 'user-disabled':
        return 'Login failed: this account has been disabled.';
      case 'too-many-requests':
        return 'Login failed: too many attempts. Wait a few minutes and try again.';
      case 'network-request-failed':
        return 'Login failed: no internet connection. Check the network and retry.';
      case 'operation-not-allowed':
        return 'Login failed: Email/Password sign-in is disabled in the Firebase console (Authentication > Sign-in method).';
      case 'unauthorized-domain':
        return 'Login failed: this site (${Uri.base.host}) is not an authorized domain in Firebase Authentication > Settings > Authorized domains.';
      case 'invalid-api-key':
      case 'api-key-not-valid':
        return 'Login failed: the Firebase API key is invalid for this project.';
      default:
        return 'Login failed (${e.code}): ${e.message ?? 'unknown error'}';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F9), // Light grey background
      body: Row(
        children: [
          // Left Side: Branding (Visible on Web/Tablet)
          if (MediaQuery.of(context).size.width > 800)
            Expanded(
              child: Container(
                color: const Color(0xFF0F172A), // Deep Navy from Gofa College brand
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.school, size: 100, color: Colors.white),
                    const SizedBox(height: 20),
                    const Text(
                      "ESDRS",
                      style: TextStyle(color: Colors.white, fontSize: 40, fontWeight: FontWeight.bold),
                    ),
                    const Text(
                      "Enterprise Service delivery and reporting system",
                      style: TextStyle(color: Colors.white70, fontSize: 16),
                    ),
                    const SizedBox(height: 10),
                    const Text("Gofa Industrial College", style: TextStyle(color: Colors.white54)),
                  ],
                ),
              ),
            ),

          // Right Side: Login Form
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                child: Container(
                constraints: const BoxConstraints(maxWidth: 400),
                padding: EdgeInsets.all(
                    MediaQuery.sizeOf(context).width < 768 ? 24 : 40),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text("Welcome Back",
                        style: TextStyle(
                            fontSize: MediaQuery.sizeOf(context).width < 768 ? 26 : 32,
                            fontWeight: FontWeight.bold)),
                    const Text("Login to your administrative account", style: TextStyle(color: Colors.grey)),
                    const SizedBox(height: 40),
                    
                    TextField(
                      controller: _emailController,
                      decoration: InputDecoration(
                        labelText: "Email Address",
                        prefixIcon: const Icon(Icons.email_outlined),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                    const SizedBox(height: 20),
                    
                    TextField(
                      controller: _passwordController,
                      obscureText: true,
                      decoration: InputDecoration(
                        labelText: "Password",
                        prefixIcon: const Icon(Icons.lock_outline),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                    const SizedBox(height: 30),
                    
                    SizedBox(
                      width: double.infinity,
                      height: 55,
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF0F172A),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        onPressed: _isLoading ? null : _handleLogin,
                        child: _isLoading 
                          ? const CircularProgressIndicator(color: Colors.white) 
                          : const Text("Sign In", style: TextStyle(color: Colors.white, fontSize: 16)),
                      ),
                    ),
                    const SizedBox(height: 20),
                    Center(
                      child: TextButton(
                        onPressed: () {},
                        child: const Text("Forgot Password?", style: TextStyle(color: Colors.blueGrey)),
                      ),
                    ),
                  ],
                ),
              ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}