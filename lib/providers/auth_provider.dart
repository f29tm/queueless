import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'dart:convert';
import '../services/encryption_service.dart';

class AuthProvider with ChangeNotifier {
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  User? currentUser;
  String? userRole;
  String? userName;

  AuthProvider() {
    _auth.authStateChanges().listen((user) async {
      currentUser = user;

      if (user != null) {
        await _loadUserData();
      } else {
        userRole = null;
        userName = null;
      }

      notifyListeners();
    });
  }

  String? get userId => currentUser?.uid;

  // ✅ PATIENT SIGN-UP
  Future<String?> signUpWithDetails({
    required String name,
    required String email,
    required String password,
    required String phone,
    required Map<String, dynamic> extraData,
    Map<String, dynamic>? sensitiveData,
  }) async {
    try {
      UserCredential cred = await _auth.createUserWithEmailAndPassword(
        email: email.trim(),
        password: password.trim(),
      );

      currentUser = cred.user;

      // ✅ Set display name so %DISPLAY_NAME% shows correctly in verification email
      await currentUser!.updateDisplayName(name);

      // Build plaintext doc — omit name, email, fullName (they go through encryption)
      final filteredExtra = Map<String, dynamic>.from(extraData)..remove('fullName');
      Map<String, dynamic> userData = {
        "uid": currentUser!.uid,
        "phone": phone,
        "role": "patient",
        "emailVerified": false,
        "createdAt": FieldValue.serverTimestamp(),
      };
      userData.addAll(filteredExtra);

      await _firestore.collection("users").doc(currentUser!.uid).set(userData);

      // Encrypt all sensitive PII via Cloud Function — name and email included
      final mergedSensitive = <String, dynamic>{
        'name': name,
        'email': email.trim(),
        'fullName': name,
        ...?sensitiveData,
      };
      await EncryptionService.saveUserPII(
        uid: currentUser!.uid,
        data: mergedSensitive,
      );

      await currentUser!.sendEmailVerification();
      await _auth.signOut();
      currentUser = null;
      userRole = null;
      userName = null;

      return null;
    } catch (e) {
      return e.toString();
    }
  }

  // ✅ PATIENT LOGIN
  Future<String?> signIn({
    required String email,
    required String password,
  }) async {
    try {
      UserCredential cred = await _auth.signInWithEmailAndPassword(
        email: email.trim(),
        password: password.trim(),
      );

      currentUser = cred.user;

      await currentUser!.reload();
      currentUser = _auth.currentUser;

      if (currentUser != null && !currentUser!.emailVerified) {
        await _auth.signOut();
        currentUser = null;
        userRole = null;
        userName = null;
        return "Please verify your email before logging in.";
      }

      await _syncEmailVerification();
      await _loadUserData();

      return null;
    } catch (e) {
      return e.toString();
    }
  }

  // ✅ STAFF LOGIN
  Future<String?> staffSignIn({
    required String staffId,
    required String password,
  }) async {
    try {
      final lookupDoc = await _firestore
          .collection("staff_lookup")
          .doc(staffId)
          .get();

      if (!lookupDoc.exists) {
        return "Staff ID not found.";
      }
      final email = lookupDoc.data()?["email"];
      UserCredential cred = await _auth.signInWithEmailAndPassword(
        email: email,
        password: password,
      );

      currentUser = cred.user;

      await _loadUserData();
      await _encryptStaffPIIIfNeeded();

      return null;
    } on FirebaseAuthException catch (_) {
      // Staff ID was found but the password is wrong
      return "WRONG_PASSWORD";
    } catch (e) {
      return "Invalid Staff ID or password.";
    }
  }

  // ✅ LOAD USER DATA
  Future<void> _loadUserData() async {
    if (currentUser == null) return;
    try {
      final decrypted = await EncryptionService.getDecryptedData(
        collection: 'users',
        docId: currentUser!.uid,
        fields: ['name', 'fullName'],
      );
      userRole = decrypted['role'];
      userName = decrypted['name'] ?? decrypted['fullName'];
    } catch (_) {
      // Fallback: direct read (returns encrypted string for new records,
      // or plaintext for staff whose records haven't been migrated yet)
      final doc = await _firestore.collection("users").doc(currentUser!.uid).get();
      userRole = doc.data()?["role"];
      userName = doc.data()?["name"] ?? doc.data()?["fullName"];
    }
  }

  // ─── Encrypt staff PII on first login (migrates manually-created records) ──
  Future<void> _encryptStaffPIIIfNeeded() async {
    if (currentUser == null) return;
    final doc = await _firestore.collection("users").doc(currentUser!.uid).get();
    final data = doc.data();
    if (data == null) return;

    final name = data['name'];
    if (name == null) return;
    // Already encrypted — nothing to do
    if (name is String && name.split(':').length == 3) return;

    final staffPII = <String, dynamic>{};
    for (final field in ['name', 'nameAr', 'email']) {
      if (data[field] != null) staffPII[field] = data[field];
    }
    if (staffPII.isNotEmpty) {
      await EncryptionService.saveStaffPII(uid: currentUser!.uid, data: staffPII);
    }
  }

  // ✅ SYNC EMAIL
  Future<void> _syncEmailVerification() async {
    if (currentUser == null) return;

    await currentUser!.reload();
    currentUser = _auth.currentUser;

    await _firestore.collection("users").doc(currentUser!.uid).update({
      "emailVerified": currentUser!.emailVerified,
    });
  }

  // ✅ RESEND EMAIL

  Future<void> resendEmailVerification() async {

    if (currentUser != null && !currentUser!.emailVerified) {
      await currentUser!.sendEmailVerification();
    }
  }

  // ✅ LOGOUT
  Future<void> signOut() async {
    await _auth.signOut();
    currentUser = null;
    userRole = null;
    userName = null;
    notifyListeners();
  }

  // ✅ PASSWORD RESET
  Future<void> sendPasswordResetEmail(String email) async {
    await _auth.sendPasswordResetEmail(email: email);
  }

  // ✅ STAFF RESET
  Future<String?> staffResetPassword({
    required String staffId,
    required String email,
  }) async {
    try {
      final lookupDoc = await _firestore
          .collection("staff_lookup")
          .doc(staffId)
          .get();

      if (!lookupDoc.exists) {
        return "Staff ID not found.";
      }

      final storedEmail = lookupDoc.data()?["email"];

      if (storedEmail != email) {
        return "Email does not match this Staff ID.";
      }

      await _auth.sendPasswordResetEmail(email: email);

      return null;
    } catch (e) {
      return e.toString();
    }
  }

  // ✅ HASH FUNCTION
  String hashData(String input) {
    final bytes = utf8.encode(input);
    final hash = sha256.convert(bytes);
    return hash.toString();
  }
}
