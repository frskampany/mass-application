import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

/// Default Firebase options for Mass Register (`mass-register-b9715`).
///
/// NOTE: Running `flutterfire configure` will automatically regenerate this
/// file with your exact registered app credentials.
class DefaultFirebaseOptions {
  static FirebaseOptions get currentPlatform {
    if (kIsWeb) {
      return web;
    }
    switch (defaultTargetPlatform) {
      case TargetPlatform.android:
        return android;
      case TargetPlatform.iOS:
        return ios;
      default:
        throw UnsupportedError(
          'DefaultFirebaseOptions are not supported for this platform.',
        );
    }
  }

  static const FirebaseOptions web = FirebaseOptions(
    apiKey: String.fromEnvironment('FIREBASE_WEB_API_KEY', defaultValue: ''),
    appId: '1:987133106693:web:a3e0b1c0776329e48c9a6c',
    messagingSenderId: '987133106693',
    projectId: 'mass-register-b9715',
    authDomain: 'mass-register-b9715.firebaseapp.com',
    storageBucket: 'mass-register-b9715.firebasestorage.app',
  );

  static const FirebaseOptions android = FirebaseOptions(
    apiKey: String.fromEnvironment('FIREBASE_ANDROID_API_KEY', defaultValue: ''),
    appId: '1:987133106693:android:default',
    messagingSenderId: '987133106693',
    projectId: 'mass-register-b9715',
    storageBucket: 'mass-register-b9715.firebasestorage.app',
  );

  static const FirebaseOptions ios = FirebaseOptions(
    apiKey: String.fromEnvironment('FIREBASE_IOS_API_KEY', defaultValue: ''),
    appId: '1:987133106693:ios:default',
    messagingSenderId: '987133106693',
    projectId: 'mass-register-b9715',
    storageBucket: 'mass-register-b9715.firebasestorage.app',
    iosBundleId: 'com.massregister.massRegister',
  );
}
