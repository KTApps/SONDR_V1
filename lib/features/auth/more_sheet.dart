import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_version.dart';
import '../../core/debug_tools.dart';
import '../../core/theme/greyscale_tokens.dart';
import '../../core/utils/figma_scale.dart';
import '../../shared/blur_sheet.dart';
import '../../shared/legal.dart';
import '../debug/debug_panel.dart';
import '../photos/camera_access.dart';
import '../photos/open_app_settings.dart';
import '../presence/presence_repository.dart';
import '../push/push_ask.dart';
import '../push/push_platform.dart';
import '../push/push_settings.dart';
import '../shell/how_it_works.dart';
import 'auth_repository.dart';
import 'delete_account.dart';
import 'sign_out_action.dart';

/// What the More sheet offers.
///
/// The three pages first — the App Store wants them reachable from inside
/// the app, and they are the ones most likely to be wanted — then the
/// camera's permission, which is the phone's setting rather than ours.
/// Session status — whether friends see you as in a session — sits with it,
/// for an account only: a guest has no friends to be seen by.
/// Then, under a rule, the two that act on the account itself. Debug is QA-only and sits
/// last, just above Cancel, where it cannot be mistaken for either group.
enum MoreChoice {
  support,
  privacy,
  terms,
  cameraAccess,
  sessionStatus,
  notifications,
  howItWorks,
  signOut,
  deleteAccount,
  debug;

  String get label => switch (this) {
    MoreChoice.support => 'Support',
    MoreChoice.privacy => 'Privacy',
    MoreChoice.terms => 'Terms',
    MoreChoice.cameraAccess => 'Camera access',
    MoreChoice.sessionStatus => 'Session status',
    MoreChoice.notifications => 'Notifications',
    MoreChoice.howItWorks => kHowSondrWorks,
    MoreChoice.signOut => 'Sign out',
    MoreChoice.deleteAccount => 'Delete account',
    MoreChoice.debug => 'Debug',
  };

  String? get url => switch (this) {
    MoreChoice.support => kSupportUrl,
    MoreChoice.privacy => kPrivacyUrl,
    MoreChoice.terms => kTermsUrl,
    _ => null,
  };
}

/// "· On" while friends can see you are in a session, "· Off" when not —
/// Camera access's pattern.
String sessionStatusDetail(bool on) => on ? '· On' : '· Off';

/// "· On" only when iOS allows them and the account wants them.
String notificationsDetail(PushPermission? permission, bool enabled) =>
    permission == PushPermission.authorized && enabled ? '· On' : '· Off';

/// The three pages, which a guest sees as well.
const List<MoreChoice> kMorePages = [
  MoreChoice.support,
  MoreChoice.privacy,
  MoreChoice.terms,
];

/// What the sheet offers, by who is asking.
///
/// A guest has no account to sign out of and nothing to delete, so they are
/// offered the pages alone. Debug is for the listed test account in a
/// DEBUG_TOOLS build and nobody else — see [debugToolsProvider].
List<MoreChoice> moreChoicesFor({required bool signedIn, bool debug = false}) => [
  ...kMorePages,
  // A guest takes photos too.
  MoreChoice.cameraAccess,
  if (signedIn) MoreChoice.sessionStatus,
  // Directly under it, the same kind of row.
  if (signedIn) MoreChoice.notifications,
  MoreChoice.howItWorks,
  if (signedIn) MoreChoice.signOut,
  if (signedIn) MoreChoice.deleteAccount,
  if (debug) MoreChoice.debug,
];

/// The one word in the account block, and everything behind it.
///
/// Returns the line to show under it, or null when there is nothing to say
/// — which is every case but a sign-out that could not save and a deletion
/// that stopped partway.
Future<String?> showMoreSheet(
  BuildContext context,
  WidgetRef ref, {
  required bool signedIn,
}) async {
  String? said;
  final debug = ref.read(debugToolsProvider);
  // Whose account this is, for the foot of the sheet. Read once as it
  // opens: the sheet closes before the account can change under it.
  final email = signedIn
      ? ref.read(authRepositoryProvider).currentUser?.email
      : null;
  // Read afresh each time the sheet opens, and again whenever the app comes
  // back from Settings; the row follows without the sheet fading.
  final camera = ref.read(cameraAccessProvider.notifier);
  unawaited(camera.refresh());
  BlurSheetHandle? open;
  late BlurView Function() view;
  // Only while the list is what is showing: a status read on the way back
  // from Settings must not pull How sondr works out from under the reader.
  var onList = true;
  final following = ref.listenManual(cameraAccessProvider, (_, _) {
    if (onList) open?.update(view());
  });
  // The same for Session status: a tap writes the setting, and the row
  // says what it now is.
  final showing = ref.listenManual(showInSessionProvider, (_, _) {
    if (onList) open?.update(view());
  });
  // And Notifications: iOS's answer, read afresh — it may have changed in
  // Settings — and the account's setting.
  unawaited(ref.read(pushPermissionProvider.notifier).refresh());
  final pushing = ref.listenManual(pushPermissionProvider, (_, _) {
    if (onList) open?.update(view());
  });
  final wanting = ref.listenManual(pushEnabledProvider, (_, _) {
    if (onList) open?.update(view());
  });

  await showBlurSheet(context, (handle) {
    open = handle;
    Future<void> choose(MoreChoice chosen) async {
      final url = chosen.url;
      if (url != null) {
        handle.close();
        await ref.read(legalPagesProvider).open(url);
        return;
      }
      switch (chosen) {
        case MoreChoice.signOut:
          // Inside the same blur: a running session's prompt cross-fades
          // in place rather than lifting the blur and bringing it back.
          final result = await runSignOut(context, ref, within: handle);
          said = result.error;
          // Whatever happened, the flow is over. close() is a no-op on a
          // sheet that has already gone — which it has, if the person
          // cancelled or the flow closed it on its way to doing work.
          handle.close();
        case MoreChoice.deleteAccount:
          final outcome = await deleteAccount(context, ref, within: handle);
          said = outcome == DeleteAccountOutcome.failed
              ? (lastDeleteError ?? kDeleteAccountFailed)
              : null;
          handle.close();
        case MoreChoice.debug:
          handle.close();
          if (context.mounted) {
            await Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const DebugPanel()),
            );
          }
        case MoreChoice.cameraAccess:
          // Never asked: ask, here, and the row says what was answered.
          // Asked before, either way: only Settings can change it now.
          if (ref.read(cameraAccessProvider).value == CameraAccess.notDetermined) {
            await camera.request();
          } else {
            await ref.read(appSettingsOpenerProvider)();
          }
        case MoreChoice.sessionStatus:
          // In place: the row flips, the sheet stays.
          final on = ref.read(showInSessionProvider).value ?? true;
          await ref.read(presenceBackendProvider)?.setShowInSession(!on);
        case MoreChoice.notifications:
          final permission = await ref.read(pushPermissionProvider.future);
          switch (permission) {
            case PushPermission.notDetermined:
              // Never asked: our question, in this same blur, and back to
              // the list with the row saying what was answered.
              onList = false;
              handle.show(pushAskView(
                onTurnOn: () async {
                  await turnOnPush(ref);
                  onList = true;
                  handle.show(view());
                },
                onNotNow: () {
                  onList = true;
                  handle.show(view());
                },
              ));
            case PushPermission.denied:
              // Only Settings can change it now.
              await ref.read(appSettingsOpenerProvider)();
            case PushPermission.authorized:
              // In place: the row flips, the sheet stays.
              final on = ref.read(pushEnabledProvider).value ?? true;
              await ref.read(pushBackendProvider)?.setEnabled(!on);
          }
        case MoreChoice.howItWorks:
          // In the same blur: the list cross-fades to the three tabs.
          onList = false;
          handle.show(kHowSondrWorksView);
        case MoreChoice.support:
        case MoreChoice.privacy:
        case MoreChoice.terms:
          handle.close();
      }
    }

    view = () => BlurView(
      // Whose account it is, then the build at the very bottom, for anyone
      // writing to us about it.
      footer: MoreFooter(signedIn: signedIn, email: email),
      items: [
        for (final choice in moreChoicesFor(signedIn: signedIn, debug: debug))
          BlurItem(
            label: choice.label,
            detail: switch (choice) {
              MoreChoice.cameraAccess =>
                cameraAccessDetail(ref.read(cameraAccessProvider).value),
              MoreChoice.sessionStatus =>
                sessionStatusDetail(ref.read(showInSessionProvider).value ?? true),
              MoreChoice.notifications => notificationsDetail(
                ref.read(pushPermissionProvider).value,
                ref.read(pushEnabledProvider).value ?? true,
              ),
              _ => null,
            },
            // The two that act on the account, and Debug with them: the
            // not-done grey, against the three pages' white.
            quiet: choice == MoreChoice.signOut ||
                choice == MoreChoice.deleteAccount ||
                choice == MoreChoice.debug,
            onTap: () => choose(choice),
          ),
      ],
    );
    return view();
  });
  following.close();
  showing.close();
  pushing.close();
  wanting.close();

  return said;
}

/// The words before the address at the foot of More.
const String kSignedIn = 'Signed in';

/// What the signed-in line says: "Signed in · you@example.com", or the
/// two words alone for an account with no address to show (Apple can
/// withhold one). An Apple relay address is shown as it is — it is the
/// address the account has, and the one support would be told.
String signedInLine(String? email) {
  final address = email?.trim() ?? '';
  return address.isEmpty ? kSignedIn : '$kSignedIn · $address';
}

/// Between the signed-in line and the build.
const double kMoreFooterGap = 2;

const Key kMoreSignedInKey = ValueKey('more-signed-in');

/// The foot of More: for an account, whose it is — the line Profile's
/// account block used to carry — and under it the build. A guest has the
/// build alone, exactly where it was.
///
/// The sheet anchors its footer by the bottom, and the build is the last
/// line, so the build does not move when the line above it appears.
class MoreFooter extends StatelessWidget {
  const MoreFooter({super.key, required this.signedIn, this.email});

  final bool signedIn;
  final String? email;

  @override
  Widget build(BuildContext context) {
    if (!signedIn) return const AppVersionLine();
    final tokens = GreyscaleTokens.of(context);
    final scale = figmaScale(context);
    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(
      fontSize: 12 * scale,
      color: tokens.textTertiary,
    );
    final address = email?.trim() ?? '';
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(horizontal: kBlurSideInset * scale),
          child: Text.rich(
            TextSpan(
              text: address.isEmpty ? kSignedIn : '$kSignedIn · ',
              children: [
                if (address.isNotEmpty)
                  TextSpan(
                    text: address,
                    style: TextStyle(color: tokens.textSecondary),
                  ),
              ],
            ),
            key: kMoreSignedInKey,
            style: style,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
          ),
        ),
        // Two lines of one block of small print, and the tightest the
        // foot allows: at the largest text size on the tallest phone the
        // line above has to clear Back.
        SizedBox(height: kMoreFooterGap * scale),
        const AppVersionLine(),
      ],
    );
  }
}

/// "sondr 1.0 (98)": 12, quiet, not a tap target. Nothing until the
/// bundle has answered, which it has by the time anyone reads it.
class AppVersionLine extends ConsumerWidget {
  const AppVersionLine({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final line = ref.watch(appVersionLineProvider).value;
    if (line == null) return const SizedBox.shrink();
    final tokens = GreyscaleTokens.of(context);
    return Text(
      line,
      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
        fontSize: 12 * figmaScale(context),
        color: tokens.textTertiary,
      ),
    );
  }
}
