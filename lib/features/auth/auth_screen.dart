import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/backend.dart';
import '../../core/theme/spacing.dart';
import '../../core/utils/figma_scale.dart';
import '../../shared/sondr_action.dart';
import '../../shared/sondr_error.dart';
import '../../shared/sondr_field.dart';
import '../../shared/sondr_header.dart';
import '../debug/position_readout.dart';
import 'apple_sign_in_button.dart';
import 'account_switch.dart';
import 'auth_landing.dart';
import 'auth_repository.dart';
import 'guest_prompts.dart';
import 'handle_screen.dart';
import 'legal_lines.dart';

/// Email/password sign-up and sign-in. Sign-up links to a guest account in
/// place (preserving its data); on success a new account without a handle is
/// sent to [HandleScreen].
///
/// Sign in with Apple will be added beneath the form later as an alternate
/// action — the form and its flows don't need to change.
class AuthScreen extends ConsumerStatefulWidget {
  const AuthScreen({
    super.key,
    required this.startInSignUp,
    this.landing = AuthLanding.home,
  });

  final bool startInSignUp;

  /// Where finishing leaves the person: Home, or the flow that opened it.
  final AuthLanding landing;

  @override
  ConsumerState<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends ConsumerState<AuthScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  late bool _signUp = widget.startInSignUp;
  bool _busy = false;
  String? _error;


  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  String? _validate() {
    final email = _email.text.trim();
    final pw = _password.text;
    final emailOk = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email);
    if (!emailOk) return 'That email address looks invalid.';
    if (pw.length < 6) return 'Password must be at least 6 characters.';
    return null;
  }

  Future<void> _submit() async {
    final validation = _validate();
    if (validation != null) {
      setState(() => _error = validation);
      return;
    }
    // Signing into an existing account abandons the guest's data — confirm.
    if (!_signUp && !await confirmReplaceGuestData(context, ref)) return;
    if (!mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });

    final auth = ref.read(authRepositoryProvider);
    try {
      if (_signUp) {
        await auth.signUpWithEmail(_email.text, _password.text);
        // A guest became an account in place: the uid did not change, so
        // nothing that follows it re-reads. Ask "guest?" again now.
        ref.read(authRefreshProvider.notifier).bump();
        if (!mounted) return;
        // A brand-new account never has a handle yet → straight to setup,
        // which carries the landing on to the end of the flow.
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => HandleScreen(afterSignUp: true, landing: widget.landing),
          ),
        );
      } else {
        // Blank until the account's own data is in: no frame of the
        // guest's is drawn over it.
        // The guest is left behind, and whatever session it had going
        // with it.
        await switchAccount(
          ref,
          () => auth.signInWithEmail(_email.text, _password.text),
          replacesGuest: true,
        );
        if (!mounted) return;
        landAfterAuth(context, ref, widget.landing);
      }
    } on FirebaseAuthException catch (e) {
      setState(() => _error = _messageFor(e.code));
    } catch (_) {
      setState(() => _error = 'Something went wrong. Try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _messageFor(String code) {
    switch (code) {
      case 'email-already-in-use':
      case 'credential-already-in-use':
        return 'That email is already in use. Sign in instead.';
      case 'invalid-email':
        return 'That email address looks invalid.';
      case 'weak-password':
        return 'Password must be at least 6 characters.';
      case 'wrong-password':
      case 'invalid-credential':
        return 'Incorrect email or password.';
      case 'user-not-found':
        return 'No account found for that email.';
      case 'network-request-failed':
        return 'Network error. Check your connection.';
      default:
        return 'Something went wrong. Try again.';
    }
  }

  @override
  Widget build(BuildContext context) {
    final scale = figmaScale(context);

    return Scaffold(
      body: PositionReadout(
        title: 'AUTH',
        targets: () => [
          ReadoutTarget('apple    ', probeText('Sign in with Apple')),
          ReadoutTarget('appleBtn ', probeType('AppleSignInButton')),
          ReadoutTarget('Back     ', probeText('Back')),
        ],
        child: SafeArea(
        // The keyboard needs room, so this screen scrolls — that is a
        // legitimate reason, unlike Profile's page scroll.
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            24 * scale,
            kSpacingBase * scale,
            24 * scale,
            kSpacingSection * scale,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // The primary action below says which of the two this is
              // — "Create account" or "Sign in" — so the page said it
              // twice. The space it took is kept, the way Blocked and the
              // handle screen keep theirs, so nothing below moves.
              Visibility(
                visible: false,
                maintainSize: true,
                maintainAnimation: true,
                maintainState: true,
                child: SondrHeader(
                  title: _signUp ? 'Create account' : 'Sign in',
                ),
              ),
              SizedBox(height: kSpacingBase * scale),
              SondrField(
                label: 'Email',
                controller: _email,
                enabled: !_busy,
                keyboardType: TextInputType.emailAddress,
                autocorrect: false,
                textInputAction: TextInputAction.next,
              ),
              SizedBox(height: kSpacingBase * scale),
              SondrField(
                label: 'Password',
                controller: _password,
                enabled: !_busy,
                obscureText: true,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _busy ? null : _submit(),
              ),
              if (_error != null) ...[
                SizedBox(height: kSpacingBase * scale),
                // Supporting SIZE, emphasis TONE. At 13/regular/secondary a
                // failure was byte-identical to the passive guest hint and
                // read as a footnote. Colour is not available to mark it, so
                // weight and tone do the work.
                SondrError(_error!),
              ],
              // SondrAction carries 12 of its own padding (its tap target), so
              // the declared gap is the tier minus that — the gap you SEE is
              // what has to be on-tier, not the number in the source.
              SizedBox(height: kSpacingBase * scale),
              // In flight, the action STAYS — same widget, same height, same
              // place — and says what it is doing. Swapping it for a spinner
              // removed 45pt of action and lifted everything below it by ~55
              // at the exact moment the user was waiting. State by text and
              // tone, never a glyph.
              Center(
                child: SondrAction(
                  label: _busy
                      ? (_signUp ? 'Creating account…' : 'Signing in…')
                      : (_signUp ? 'Create account' : 'Sign in'),
                  onPressed: _busy ? null : _submit,
                ),
              ),
              // Nothing between two stacked actions: their own paddings meet
              // at 24, which is the section unit already.
              Center(
                child: SondrAction(
                  label: _signUp
                      ? 'I already have an account'
                      : 'Create a new account',
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                            _signUp = !_signUp;
                            _error = null;
                          }),
                ),
              ),
              SizedBox(height: kSpacingBase * scale),
              AppleSignInButton(
                enabled: !_busy,
                onError: (message) => setState(() => _error = message),
                // The same door, so the same landing.
                landing: widget.landing,
              ),
              // 12, so the gap you SEE below the Apple button matches the
              // 24 above it: this one declares 12 and "Back" adds its own 12
              // of tap padding, where the button above declares 12 against
              // the action's 12 beneath it. Nothing declared at all left
              // Back sitting 12 under a 44 capsule and 24 under everything
              // else in the stack.
              SizedBox(height: kSpacingBase * scale),
              // Leaving is an exit: supporting grey, last in the action
              // stack, the same "Back" Friends and Blocked use. Not pinned —
              // this screen scrolls, so there is no footer to pin it to.
              //
              // Only when there is something to go back TO. Auth is always pushed from the
              // landing, so in practice this is always true.
              if (Navigator.of(context).canPop())
                Center(
                  child: SondrAction(
                    label: 'Back',
                    supporting: true,
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ),
              // What continuing agrees to. LAST, under every action, so that
              // adding it moved nothing — and in both modes: the Apple button
              // above creates an account for somebody who has none whether
              // the form says "Create account" or "Sign in". Base against
              // Back's own 12 of padding: the section unit, as seen.
              SizedBox(height: kSpacingBase * scale),
              const TermsNotice(),
            ],
          ),
        ),
        ),
      ),
    );
  }
}
