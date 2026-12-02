import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_facebook_auth/flutter_facebook_auth.dart';
import 'package:google_sign_in/google_sign_in.dart';

enum BuyerLoginMethod { google, facebook }

Future<User?> authenticateBuyer(BuyerLoginMethod method) async {
  final auth = FirebaseAuth.instance;
  if (kIsWeb) {
    final provider = method == BuyerLoginMethod.google
        ? GoogleAuthProvider()
        : (FacebookAuthProvider()..addScope('email'));
    return (await auth.signInWithPopup(provider)).user;
  }
  if (method == BuyerLoginMethod.google) {
    const client = String.fromEnvironment('GOOGLE_WEB_CLIENT_ID');
    final account = await GoogleSignIn(
      serverClientId: client.isEmpty ? null : client,
    ).signIn();
    if (account == null) return null;
    final tokens = await account.authentication;
    return (await auth.signInWithCredential(
      GoogleAuthProvider.credential(
        accessToken: tokens.accessToken,
        idToken: tokens.idToken,
      ),
    )).user;
  }
  if (defaultTargetPlatform == TargetPlatform.android &&
      (const String.fromEnvironment('FACEBOOK_APP_ID').isEmpty ||
          const String.fromEnvironment('FACEBOOK_CLIENT_TOKEN').isEmpty)) {
    throw StateError(
      'لم يُفعّل دخول Facebook لهذه النسخة بعد. يمكنك الدخول برقم الهاتف.',
    );
  }
  final result = await FacebookAuth.instance.login(
    permissions: ['public_profile', 'email'],
  );
  if (result.status == LoginStatus.cancelled) return null;
  final token = result.accessToken;
  if (result.status != LoginStatus.success || token == null)
    throw StateError('تعذّر تسجيل الدخول باستخدام Facebook');
  return (await auth.signInWithCredential(
    FacebookAuthProvider.credential(token.tokenString),
  )).user;
}
