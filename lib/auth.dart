import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'data.dart';
import 'ui.dart';

class SignInPage extends StatefulWidget {
  const SignInPage({super.key});

  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _creating = false;
  bool _busy = false;
  String? _error;
  String? _info;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final email = _email.text.trim();
    final password = _password.text;
    if (!email.contains('@')) {
      setState(() => _error = 'Enter your email address.');
      return;
    }
    if (password.length < 8) {
      setState(() => _error = 'Your password needs at least 8 characters.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      if (_creating) {
        final res = await db.auth.signUp(email: email, password: password, emailRedirectTo: webAppUrl);
        if (res.session == null) {
          _info = 'Almost done: open the email we just sent to $email and tap the link to confirm, then sign in here.';
          _creating = false;
        }
      } else {
        await db.auth.signInWithPassword(email: email, password: password);
      }
    } on AuthException catch (e) {
      final m = e.message.toLowerCase();
      _error = m.contains('invalid login')
          ? 'That email and password don\'t match.'
          : m.contains('not confirmed')
              ? 'Confirm your email first: tap the link in the email we sent you.'
              : m.contains('already registered')
                  ? 'That email already has an account. Sign in instead.'
                  : e.message;
    } catch (_) {
      _error = 'Couldn\'t connect. Check your internet and try again.';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _google() async {
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      // Opens Google's sign-in page; you come back here signed in.
      await db.auth.signInWithOAuth(OAuthProvider.google, redirectTo: kIsWeb ? webAppUrl : null);
    } on AuthException catch (e) {
      _error = e.message.toLowerCase().contains('not enabled')
          ? 'Sign in with Google isn\'t switched on yet.'
          : e.message;
    } catch (_) {
      _error = 'Couldn\'t open Google sign-in. Try again.';
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _forgot() async {
    final email = _email.text.trim();
    if (!email.contains('@')) {
      setState(() => _error = 'Type your email above first, then tap "Forgot password?" again.');
      return;
    }
    try {
      await db.auth.resetPasswordForEmail(email, redirectTo: webAppUrl);
      setState(() {
        _error = null;
        _info = 'If $email has an account, a reset link is on its way.';
      });
    } catch (_) {
      setState(() => _error = 'Couldn\'t send the reset email. Try again in a minute.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(24),
              children: [
                const Text('Homework',
                    style: TextStyle(fontSize: 34, fontWeight: FontWeight.w800, letterSpacing: -0.5, color: cInk)),
                const SizedBox(height: 6),
                Text(
                  _creating
                      ? 'Create an account so your deadlines follow you to every device.'
                      : 'Sign in to see your deadlines.',
                  style: const TextStyle(fontSize: 15, height: 1.4, color: cMuted),
                ),
                const SizedBox(height: 24),
                if (kIsWeb) ...[
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(52),
                      backgroundColor: Colors.white,
                      foregroundColor: cInk,
                    ),
                    onPressed: _busy ? null : _google,
                    icon: const Text('G', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: cAccent)),
                    label: const Text('Continue with Google'),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Row(
                      children: [
                        Expanded(child: Divider()),
                        Padding(
                          padding: EdgeInsets.symmetric(horizontal: 10),
                          child: Text('or use email', style: TextStyle(fontSize: 13, color: cMuted)),
                        ),
                        Expanded(child: Divider()),
                      ],
                    ),
                  ),
                ],
                AutofillGroup(
                  child: Column(
                    children: [
                      TextField(
                        controller: _email,
                        keyboardType: TextInputType.emailAddress,
                        autofillHints: const [AutofillHints.email],
                        autocorrect: false,
                        decoration: const InputDecoration(
                          labelText: 'Email',
                          filled: true,
                          fillColor: Colors.white,
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _password,
                        obscureText: true,
                        autofillHints: [_creating ? AutofillHints.newPassword : AutofillHints.password],
                        onSubmitted: (_) => _busy ? null : _submit(),
                        decoration: InputDecoration(
                          labelText: _creating ? 'Choose a password (8+ characters)' : 'Password',
                          filled: true,
                          fillColor: Colors.white,
                          border: const OutlineInputBorder(),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(_error!, style: const TextStyle(color: cUrgent, fontSize: 14)),
                ],
                if (_info != null) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: cGoodSoft, borderRadius: BorderRadius.circular(12)),
                    child: Text(_info!, style: const TextStyle(color: cGood, fontSize: 14, height: 1.4)),
                  ),
                ],
                const SizedBox(height: 20),
                FilledButton(
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52), backgroundColor: cAccent),
                  onPressed: _busy ? null : _submit,
                  child: _busy
                      ? const SizedBox(
                          width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : Text(_creating ? 'Create account' : 'Sign in'),
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                            _creating = !_creating;
                            _error = null;
                            _info = null;
                          }),
                  child: Text(_creating ? 'I already have an account' : 'New here? Create an account'),
                ),
                if (!_creating)
                  TextButton(onPressed: _busy ? null : _forgot, child: const Text('Forgot password?')),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
