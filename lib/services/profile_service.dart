import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:snellum/models/transaction_model.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import '../models/user_profile_model.dart';
import 'notification_service.dart';

class UsernameAlreadyTakenException implements Exception {
  final String message;
  UsernameAlreadyTakenException([
    this.message = 'This username is already taken. Please choose another one.',
  ]);

  @override
  String toString() => message;
}

class ProfileService {
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  // Collection Reference
  CollectionReference get _usersCollection => _firestore.collection('users');
  CollectionReference get _usernamesCollection =>
      _firestore.collection('usernames');

  /// Normalizes a username for case-insensitive uniqueness checks.
  static String normalizeUsername(String username) =>
      username.trim().toLowerCase();

  /// Returns true if [username] is not claimed by any other user.
  Future<bool> isUsernameAvailable(
    String username, {
    String? excludeUid,
  }) async {
    final trimmed = username.trim();
    final normalized = normalizeUsername(trimmed);
    if (normalized.isEmpty) return false;

    try {
      // 1. Check the dedicated usernames index (case-insensitive)
      try {
        final usernameDoc = await _usernamesCollection.doc(normalized).get();
        if (usernameDoc.exists) {
          final data = usernameDoc.data() as Map<String, dynamic>?;
          final ownerUid = data?['uid']?.toString();
          if (ownerUid != null && ownerUid != excludeUid) {
            debugPrint('Username "$trimmed" taken (usernames index)');
            return false;
          }
        }
      } catch (e) {
        debugPrint('Username index lookup skipped: $e');
      }

      // 2. Check users with normalized field (catches legacy/unsynced records)
      final normalizedQuery = await _usersCollection
          .where('firstNameNormalized', isEqualTo: normalized)
          .limit(2)
          .get();
      for (final doc in normalizedQuery.docs) {
        if (doc.id != excludeUid) {
          debugPrint('Username "$trimmed" taken (firstNameNormalized)');
          return false;
        }
      }

      // 3. Fallback check for legacy users without firstNameNormalized across common casings
      final titleCase = trimmed
          .split(RegExp(r'\s+'))
          .where((part) => part.isNotEmpty)
          .map(
            (part) =>
                part[0].toUpperCase() + part.substring(1).toLowerCase(),
          )
          .join(' ');
      final variants = <String>{
        trimmed,
        normalized,
        trimmed.toUpperCase(),
        titleCase,
      }.toList();

      final exactQuery = await _usersCollection
          .where('firstName', whereIn: variants)
          .limit(5)
          .get();
      for (final doc in exactQuery.docs) {
        if (doc.id != excludeUid) {
          debugPrint('Username "$trimmed" taken (legacy firstName)');
          return false;
        }
      }

      debugPrint('Username "$trimmed" is available');
      return true;
    } catch (e) {
      debugPrint('Error checking username availability: $e');
      rethrow;
    }
  }

  /// Atomically claims [newUsername] for [uid] and releases [previousUsername] if owned by [uid].
  Future<void> claimUsername(
    String uid,
    String newUsername, {
    String? previousUsername,
  }) async {
    final trimmed = newUsername.trim();
    final newKey = normalizeUsername(trimmed);
    if (newKey.isEmpty) {
      throw UsernameAlreadyTakenException('Username cannot be empty.');
    }

    // Check legacy user documents that may not yet have a doc in `usernames`.
    final available = await isUsernameAvailable(trimmed, excludeUid: uid);
    if (!available) {
      throw UsernameAlreadyTakenException();
    }

    final oldKey = previousUsername != null
        ? normalizeUsername(previousUsername)
        : '';

    await _firestore.runTransaction((transaction) async {
      final newRef = _usernamesCollection.doc(newKey);
      final newSnap = await transaction.get(newRef);

      if (newSnap.exists) {
        final data = newSnap.data() as Map<String, dynamic>?;
        final ownerUid = data?['uid']?.toString();
        if (ownerUid != null && ownerUid != uid) {
          throw UsernameAlreadyTakenException();
        }
      }

      if (oldKey.isNotEmpty && oldKey != newKey) {
        final oldRef = _usernamesCollection.doc(oldKey);
        final oldSnap = await transaction.get(oldRef);
        if (oldSnap.exists) {
          final oldData = oldSnap.data() as Map<String, dynamic>?;
          if (oldData?['uid']?.toString() == uid) {
            transaction.delete(oldRef);
          }
        }
      }

      transaction.set(newRef, {
        'uid': uid,
        'username': trimmed,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  /// Fetches a UserProfile from Firestore
  Future<UserProfile?> getUserProfile(String uid) async {
    try {
      DocumentSnapshot doc = await _usersCollection.doc(uid).get();
      if (doc.exists && doc.data() != null) {
        final data = doc.data() as Map<String, dynamic>;
        data['uid'] = doc.id;
        return UserProfile.fromMap(data);
      }
      return null;
    } catch (e) {
      debugPrint('Error fetching user profile: $e');
      return null;
    }
  }

  /// Looks up a user in Firestore by matching their phone number.
  /// Handles variations (+265..., 265..., 0...) to ensure robust matching.
  Future<UserProfile?> findUserByPhoneNumber(String rawPhoneNumber) async {
    try {
      final clean = rawPhoneNumber.replaceAll(RegExp(r'[\s\-()]'), '');
      final candidates = <String>{clean};

      if (clean.startsWith('+265')) {
        candidates.add(clean.substring(1)); // 265...
        candidates.add('0${clean.substring(4)}'); // 0...
      } else if (clean.startsWith('265')) {
        candidates.add('+$clean'); // +265...
        candidates.add('0${clean.substring(3)}'); // 0...
      } else if (clean.startsWith('0')) {
        candidates.add('+265${clean.substring(1)}');
        candidates.add('265${clean.substring(1)}');
      }

      for (final candidate in candidates) {
        final querySnap = await _usersCollection
            .where('phoneNumber', isEqualTo: candidate)
            .limit(1)
            .get();

        if (querySnap.docs.isNotEmpty) {
          final doc = querySnap.docs.first;
          final data = doc.data() as Map<String, dynamic>;
          data['uid'] = doc.id;
          return UserProfile.fromMap(data);
        }
      }
      return null;
    } catch (e) {
      debugPrint('Error finding user by phone number: $e');
      return null;
    }
  }

  /// Saves 6-digit phone verification OTP directly in the user document
  Future<void> savePhoneOtp({
    required String uid,
    required String code,
  }) async {
    try {
      await _usersCollection.doc(uid).set({
        'phoneVerificationCode': code,
        'phoneVerificationUpdatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('Error saving phone OTP: $e');
      rethrow;
    }
  }

  /// Removes a pending OTP when delivery fails.
  Future<void> clearPhoneOtp({required String uid}) async {
    await _usersCollection.doc(uid).set({
      'phoneVerificationCode': FieldValue.delete(),
      'phoneVerificationUpdatedAt': FieldValue.delete(),
    }, SetOptions(merge: true));
  }

  /// Verifies the OTP stored in the user document
  Future<bool> verifyPhoneOtp({
    required String uid,
    required String code,
  }) async {
    try {
      final doc = await _usersCollection.doc(uid).get();
      if (!doc.exists || doc.data() == null) return false;

      final data = doc.data() as Map<String, dynamic>;
      final savedCode = data['phoneVerificationCode']?.toString();

      if (savedCode != null && savedCode.trim() == code.trim()) {
        // Clear the OTP code after successful verification
        await _usersCollection.doc(uid).update({
          'phoneVerificationCode': FieldValue.delete(),
        });
        return true;
      }
      return false;
    } catch (e) {
      debugPrint('Error verifying phone OTP: $e');
      return false;
    }
  }

  /// Saves or updates a UserProfile in Firestore
  Future<void> saveUserProfile(
    String uid,
    UserProfile profile, {
    bool checkUsernameUniqueness = false,
    String? previousUsername,
  }) async {
    try {
      final data = profile.toMap();
      final trimmedName = profile.firstName?.trim();
      if (trimmedName != null && trimmedName.isNotEmpty) {
        profile.firstName = trimmedName;
        data['firstName'] = trimmedName;
        data['firstNameNormalized'] = normalizeUsername(trimmedName);

        if (checkUsernameUniqueness) {
          await claimUsername(
            uid,
            trimmedName,
            previousUsername: previousUsername,
          );
        }
      }
      await _usersCollection.doc(uid).set(data, SetOptions(merge: true));
    } catch (e) {
      debugPrint('Error saving user profile: $e');
      rethrow;
    }
  }

  /// Updates account deactivation without overwriting the rest of the profile.
  Future<void> setAccountDeactivated(String uid, bool isDeactivated) async {
    await _usersCollection.doc(uid).set({
      'isAccountDeactivated': isDeactivated,
      if (isDeactivated) 'isOnline': false,
    }, SetOptions(merge: true));
  }

  /// Reactivates only accounts explicitly marked as deactivated.
  Future<void> reactivateAccountIfNeeded(String uid) async {
    final document = await _usersCollection.doc(uid).get();
    final data = document.data() as Map<String, dynamic>?;
    if (data?['isAccountDeactivated'] == true) {
      await setAccountDeactivated(uid, false);
    }
  }

  /// Listens for changes to a UserProfile from Firestore
  Stream<UserProfile?> getUserProfileStream(String uid) {
    return _usersCollection.doc(uid).snapshots().map((doc) {
      if (doc.exists && doc.data() != null) {
        final data = doc.data() as Map<String, dynamic>;
        data['uid'] = doc.id;
        return UserProfile.fromMap(data);
      }
      return null;
    });
  }

  /// Fetches a list of other users for swiping, excluding those already swiped on
  List<UserProfile> _applyProfileFiltering(
    UserProfile? currentUserProfile,
    List<UserProfile> rawProfiles,
  ) {
    if (currentUserProfile == null) return rawProfiles;

    final minAge = currentUserProfile.filterMinAge ?? 18;
    final maxAge = currentUserProfile.filterMaxAge ?? 60;
    final maxDistance = currentUserProfile.filterMaxDistance ?? 50.0;

    String filterGender = currentUserProfile.filterGender ?? 'Everyone';
    if ((currentUserProfile.filterGender == null ||
            currentUserProfile.filterGender!.isEmpty) &&
        currentUserProfile.gender != null) {
      if (currentUserProfile.gender == 'Male') filterGender = 'Women';
      if (currentUserProfile.gender == 'Female') filterGender = 'Men';
    }

    final ageStrict = currentUserProfile.filterAgeStrict;
    final distanceStrict = currentUserProfile.filterDistanceStrict;
    final filterRelationshipStatus =
        currentUserProfile.filterRelationshipStatus ?? 'Any';
    final filterReligion = currentUserProfile.filterReligion ?? 'Any';
    final filterSmoking = currentUserProfile.filterSmoking ?? 'Any';
    final filterDrinking = currentUserProfile.filterDrinking ?? 'Any';
    final filterZodiac = currentUserProfile.filterZodiac ?? 'Any';
    final filterEducationLevel =
        currentUserProfile.filterEducationLevel ?? 'Any';
    final filterVerifiedOnly =
        currentUserProfile.isElite && currentUserProfile.filterVerifiedOnly;
    final filterOnlineOnly = currentUserProfile.filterOnlineOnly;
    final filterKids = currentUserProfile.filterKids ?? 'Any';
    final filterPets = currentUserProfile.filterPets ?? 'Any';
    final filterIntrovertExtrovert =
        currentUserProfile.filterIntrovertExtrovert ?? 'Any';
    final filterLookingFor = currentUserProfile.filterLookingFor ?? 'Any';
    final filterMaxPhotos = currentUserProfile.filterMaxPhotos ?? 9;
    final filterHasBio = currentUserProfile.filterHasBio;
    final filterFamilyPlans = currentUserProfile.filterFamilyPlans ?? 'Any';
    final filterCommunicationStyle =
        currentUserProfile.filterCommunicationStyle ?? 'Any';
    final filterLoveStyle = currentUserProfile.filterLoveStyle ?? 'Any';
    final filterCountry = currentUserProfile.isElite
        ? (currentUserProfile.filterCountry ?? 'Any')
        : 'Any';

    List<UserProfile> strictProfiles = [];
    List<UserProfile> relaxedProfiles = [];

    for (var profile in rawProfiles) {
      if (profile.hideProfile == true || profile.isAccountDeactivated) continue;

      // Apply gender filter (always strict)
      if (filterGender != 'Everyone' && filterGender.isNotEmpty) {
        String targetGender = filterGender;
        if (filterGender == 'Men') targetGender = 'Male';
        if (filterGender == 'Women') targetGender = 'Female';
        if (profile.gender != targetGender) continue;
      }

      // Apply advanced relationship, lifestyle, and background filters
      if (filterRelationshipStatus != 'Any' &&
          filterRelationshipStatus.isNotEmpty) {
        if (profile.relationshipStatus != filterRelationshipStatus) continue;
      }
      if (filterReligion != 'Any' && filterReligion.isNotEmpty) {
        if (profile.religion != filterReligion) continue;
      }
      if (filterSmoking != 'Any' && filterSmoking.isNotEmpty) {
        if (profile.smoking != filterSmoking) continue;
      }
      if (filterDrinking != 'Any' && filterDrinking.isNotEmpty) {
        if (profile.drinking != filterDrinking) continue;
      }
      if (filterZodiac != 'Any' && filterZodiac.isNotEmpty) {
        if (profile.zodiac != filterZodiac) continue;
      }
      if (filterEducationLevel != 'Any' && filterEducationLevel.isNotEmpty) {
        if (profile.educationLevel != filterEducationLevel) continue;
      }
      if (filterVerifiedOnly) {
        if (profile.isVerified != true) continue;
      }
      if (filterOnlineOnly) {
        if (profile.isOnline != true) continue;
      }
      if (filterKids != 'Any' && filterKids.isNotEmpty) {
        if (profile.wantKids != filterKids) continue;
      }
      if (filterPets != 'Any' && filterPets.isNotEmpty) {
        if (profile.pets != filterPets) continue;
      }
      if (filterIntrovertExtrovert != 'Any' &&
          filterIntrovertExtrovert.isNotEmpty) {
        if (profile.introvertExtrovert != filterIntrovertExtrovert) continue;
      }
      if (filterLookingFor != 'Any' && filterLookingFor.isNotEmpty) {
        if (!profile.lookingFor.contains(filterLookingFor)) continue;
      }
      if (filterHasBio) {
        if (profile.bio == null || profile.bio!.trim().isEmpty) continue;
      }
      if (filterMaxPhotos != 9) {
        if (profile.photos.length > filterMaxPhotos) continue;
      }
      if (filterFamilyPlans != 'Any' && filterFamilyPlans.isNotEmpty) {
        if (profile.familyPlans != filterFamilyPlans) continue;
      }
      if (filterCommunicationStyle != 'Any' &&
          filterCommunicationStyle.isNotEmpty) {
        if (profile.communicationStyle != filterCommunicationStyle) continue;
      }
      if (filterLoveStyle != 'Any' && filterLoveStyle.isNotEmpty) {
        if (profile.loveStyle != filterLoveStyle) continue;
      }
      if (filterCountry != 'Any' && filterCountry.isNotEmpty) {
        final loc = (profile.location ?? '').toLowerCase();
        final cCode = (profile.countryCode ?? '').toLowerCase();
        final target = filterCountry.toLowerCase();
        final isMatch = loc.contains(target) || cCode.contains(target) || target.contains(loc);
        if (!isMatch) continue;
      }

      bool isStrictMatch = true;

      // Apply age filter
      final age = profile.age;
      if (age != null) {
        if (age < minAge || age > maxAge) {
          if (ageStrict) continue;
          isStrictMatch = false;
        }
      }

      // Apply distance filter
      if (currentUserProfile.latitude != null &&
          currentUserProfile.longitude != null &&
          profile.latitude != null &&
          profile.longitude != null) {
        double distanceInMeters = Geolocator.distanceBetween(
          currentUserProfile.latitude!,
          currentUserProfile.longitude!,
          profile.latitude!,
          profile.longitude!,
        );
        double distanceInKm = distanceInMeters / 1000;
        if (distanceInKm > maxDistance) {
          if (distanceStrict) continue;
          isStrictMatch = false;
        }
      }

      if (isStrictMatch) {
        strictProfiles.add(profile);
      } else {
        relaxedProfiles.add(profile);
      }
    }

    strictProfiles.addAll(relaxedProfiles);

    // Boosted profiles get priority visibility — sort them to the front
    strictProfiles.sort((a, b) {
      if (a.isBoosted && !b.isBoosted) return -1;
      if (!a.isBoosted && b.isBoosted) return 1;
      return 0;
    });

    return strictProfiles;
  }

  Future<List<UserProfile>> getSwipeProfiles(String currentUserId) async {
    try {
      debugPrint('Fetching swipe profiles for user: $currentUserId');

      // Get UIDs of users already swiped on (likes/dislikes)
      final swipedQuery = await _firestore
          .collection('swipes')
          .where('fromId', isEqualTo: currentUserId)
          .get();

      final swipedIds = swipedQuery.docs
          .map((doc) => doc['toId'] as String)
          .toSet();
      debugPrint('Users already swiped on: ${swipedIds.length}');

      // Basic implementation: fetch all users (ideal for this scale)
      QuerySnapshot snapshot = await _usersCollection.get();
      debugPrint('Total users in Firestore: ${snapshot.docs.length}');

      final filteredDocs = snapshot.docs.where((doc) {
        final isSelf = doc.id == currentUserId;
        final isSwiped = swipedIds.contains(doc.id);

        return !isSelf && !isSwiped;
      }).toList();

      debugPrint(
        'Users after filtering out swiped/self: ${filteredDocs.length}',
      );

      List<UserProfile> rawProfiles = [];
      for (var doc in filteredDocs) {
        try {
          final data = doc.data() as Map<String, dynamic>;
          data['uid'] = doc.id;
          final profile = UserProfile.fromMap(data);
          rawProfiles.add(profile);
        } catch (e) {
          debugPrint('Error parsing user ${doc.id}: $e');
        }
      }

      final currentUserProfile = await getUserProfile(currentUserId);
      return _applyProfileFiltering(currentUserProfile, rawProfiles);
    } catch (e) {
      debugPrint('Error fetching swipe profiles globally: $e');
      return [];
    }
  }

  /// Checks if two users are matched
  Future<bool> checkMatchStatus(String uid1, String uid2) async {
    try {
      final matchId = uid1.compareTo(uid2) < 0
          ? '${uid1}_$uid2'
          : '${uid2}_$uid1';
      final matchDoc = await _firestore
          .collection('matches')
          .doc(matchId)
          .get();
      return matchDoc.exists;
    } catch (e) {
      debugPrint('Error checking match status: $e');
      return false;
    }
  }

  /// Records a swipe (like/dislike) in Firestore. Returns true if it results in a new MATCH.
  Future<bool> swipeUser(
    String fromId,
    String toId,
    String type, {
    String? senderName,
  }) async {
    try {
      bool isNewMatch = false;
      final swipeId = '${fromId}_$toId';
      await _firestore.collection('swipes').doc(swipeId).set({
        'fromId': fromId,
        'toId': toId,
        'type': type,
        'timestamp': FieldValue.serverTimestamp(),
      });

      if (type == 'like') {
        // Check for mutual like (a "Match")
        final reverseLike = await _firestore
            .collection('swipes')
            .where('fromId', isEqualTo: toId)
            .where('toId', isEqualTo: fromId)
            .where('type', isEqualTo: 'like')
            .limit(1)
            .get();

        if (reverseLike.docs.isNotEmpty) {
          // It's a MATCH!
          debugPrint(
            'ProfileService: IT\'S A MATCH between $fromId and $toId!',
          );
          final matchId = fromId.compareTo(toId) < 0
              ? '${fromId}_$toId'
              : '${toId}_$fromId';

          final matchDoc = await _firestore
              .collection('matches')
              .doc(matchId)
              .get();

          if (!matchDoc.exists) {
            await _firestore.collection('matches').doc(matchId).set({
              'uids': [fromId, toId],
              'timestamp': FieldValue.serverTimestamp(),
            });

            // Notify opposite user of the match
            await NotificationService().sendNotification(
              recipientId: toId,
              senderId: fromId,
              senderName: senderName ?? 'Someone',
              type: 'match',
            );
            isNewMatch = true;
          }
        } else {
          // Regular like notification
          // We can skip checking old like existence for now since swipeId .set() prevents DB duplication
          debugPrint(
            'ProfileService: Sending like notification to $toId from $fromId ($senderName)',
          );
          await NotificationService().sendNotification(
            recipientId: toId,
            senderId: fromId,
            senderName: senderName ?? 'Someone',
            type: 'like',
          );
        }
      } // end if (type == 'like')

      if (type == 'dislike') {
        final reverseLike = await _firestore
            .collection('swipes')
            .where('fromId', isEqualTo: toId)
            .where('toId', isEqualTo: fromId)
            .where('type', isEqualTo: 'like')
            .limit(1)
            .get();
        if (reverseLike.docs.isNotEmpty) {
          return true; // Missed match
        }
      }
      return isNewMatch;
    } catch (e) {
      debugPrint('Error recording swipe: $e');
      return false;
    }
  }

  /// Removes a swipe record and associated match if it exists
  Future<void> undoLastSwipe(String fromId, String toId) async {
    try {
      final swipeId = '${fromId}_$toId';
      final matchId = fromId.compareTo(toId) < 0
          ? '${fromId}_$toId'
          : '${toId}_$fromId';

      final batch = _firestore.batch();

      // Delete swipe doc
      batch.delete(_firestore.collection('swipes').doc(swipeId));

      // Attempt to delete match doc (it might not exist, but batch.delete is safe if we have the ref)
      batch.delete(_firestore.collection('matches').doc(matchId));

      await batch.commit();
      debugPrint('ProfileService: Undo swipe and match for $swipeId');
    } catch (e) {
      debugPrint('Error undoing swipe: $e');
      rethrow;
    }
  }

  /// Returns a stream of mutual matches for a user
  Stream<List<UserProfile>> getMatchesStream(String userId) {
    return _firestore
        .collection('matches')
        .where('uids', arrayContains: userId)
        // Note: orderBy('timestamp') here requires a composite index.
        // We'll sort in memory to avoid index requirements for now.
        .snapshots()
        .asyncMap((snapshot) async {
          List<Map<String, dynamic>> matchData = [];

          for (var doc in snapshot.docs) {
            final data = doc.data();
            final List<dynamic> uids = data['uids'] ?? [];
            final otherId = uids.firstWhere(
              (id) => id != userId,
              orElse: () => null,
            );

            if (otherId != null) {
              final profile = await getUserProfile(otherId);
              if (profile != null) {
                matchData.add({
                  'profile': profile,
                  'timestamp':
                      (data['timestamp'] as Timestamp?)?.toDate() ??
                      DateTime.now(),
                });
              }
            }
          }

          // Sort in memory by timestamp descending
          matchData.sort(
            (a, b) => (b['timestamp'] as DateTime).compareTo(
              a['timestamp'] as DateTime,
            ),
          );

          return matchData.map((m) => m['profile'] as UserProfile).toList();
        });
  }

  /// Deletes all swipe records made by the user — resets who they can see
  Future<void> resetSwipes(String userId) async {
    try {
      final batch = _firestore.batch();
      final snapshot = await _firestore
          .collection('swipes')
          .where('fromId', isEqualTo: userId)
          .where('type', isEqualTo: 'dislike')
          .get();
      for (final doc in snapshot.docs) {
        batch.delete(doc.reference);
      }
      await batch.commit();
      debugPrint(
        'Dislikes reset for user: $userId (${snapshot.docs.length} records deleted)',
      );
    } catch (e) {
      debugPrint('Error resetting swipes: $e');
      rethrow;
    }
  }

  /// Returns a stream of profiles who liked the current user
  Stream<List<UserProfile>> getReceivedLikesStream(String userId) {
    return _firestore
        .collection('swipes')
        .where('toId', isEqualTo: userId)
        .where('type', isEqualTo: 'like')
        .orderBy('timestamp', descending: true)
        .snapshots()
        .asyncMap((swipedSnapshot) async {
          List<UserProfile> profiles = [];
          for (var doc in swipedSnapshot.docs) {
            final fromId = doc['fromId'] as String;
            final profile = await getUserProfile(fromId);
            if (profile != null) {
              profiles.add(profile);
            }
          }
          return profiles;
        });
  }

  /// Returns a stream of the number of likes the current user has sent
  Stream<int> getSentLikesCountStream(String userId) {
    return _firestore
        .collection('swipes')
        .where('fromId', isEqualTo: userId)
        .where('type', isEqualTo: 'like')
        .snapshots()
        .map((snapshot) => snapshot.docs.length);
  }

  /// Returns a stream of the number of likes the current user has received
  Stream<int> getLikesCountStream(String userId) {
    return _firestore
        .collection('swipes')
        .where('toId', isEqualTo: userId)
        .where('type', isEqualTo: 'like')
        .snapshots()
        .map((snapshot) => snapshot.docs.length);
  }

  /// Returns a stream of the number of matches for the current user
  Stream<int> getMatchesCountStream(String userId) {
    return _firestore
        .collection('matches')
        .where('uids', arrayContains: userId)
        .snapshots()
        .map((snapshot) => snapshot.docs.length);
  }

  /// Returns a stream of profiles who are looking for a specific category
  Stream<List<UserProfile>> getProfilesByCategory(
    String category,
    String currentUserId,
  ) {
    return _usersCollection
        .where('lookingFor', arrayContains: category)
        .snapshots()
        .map((snapshot) {
          return snapshot.docs
              .where((doc) => doc.id != currentUserId)
              .map((doc) {
                final data = doc.data() as Map<String, dynamic>;
                data['uid'] = doc.id;
                return UserProfile.fromMap(data);
              })
              .where((profile) =>
                  profile.hideProfile != true && !profile.isAccountDeactivated)
              .toList();
        });
  }

  Future<List<UserProfile>> getSwipeProfilesByCategory(
    String currentUserId,
    String category,
  ) async {
    try {
      final swipedQuery = await _firestore
          .collection('swipes')
          .where('fromId', isEqualTo: currentUserId)
          .get();
      final swipedIds = swipedQuery.docs
          .map((doc) => doc['toId'] as String)
          .toSet();

      final snapshot = await _usersCollection
          .where('lookingFor', arrayContains: category)
          .get();

      List<UserProfile> rawProfiles = [];
      for (var doc in snapshot.docs) {
        if (doc.id == currentUserId) continue;
        if (swipedIds.contains(doc.id)) continue;
        try {
          final data = doc.data() as Map<String, dynamic>;
          data['uid'] = doc.id;
          final profile = UserProfile.fromMap(data);
          rawProfiles.add(profile);
        } catch (e) {
          debugPrint('Error parsing profile ${doc.id}: $e');
        }
      }

      final currentUserProfile = await getUserProfile(currentUserId);
      return _applyProfileFiltering(currentUserProfile, rawProfiles);
    } catch (e) {
      debugPrint('Error fetching category swipe profiles: $e');
      return [];
    }
  }

  /// Returns a stream of the number of users in a specific category
  Stream<int> getCategoryCountStream(String category) {
    return _usersCollection
        .where('lookingFor', arrayContains: category)
        .snapshots()
        .map((snapshot) => snapshot.docs.length);
  }

  /// Records a profile view in Firestore - Ensures it only happens once per viewer/target pair
  Future<void> recordProfileView(
    String viewerId,
    String targetId, {
    String? senderName,
  }) async {
    if (viewerId == targetId) return;

    try {
      final viewId = 'view_${viewerId}_$targetId';
      final docRef = _firestore.collection('profile_views').doc(viewId);

      // Check if this specific view has already been recorded in the new format
      final doc = await docRef.get();
      if (doc.exists) {
        debugPrint(
          'ProfileService: view $viewId already exists, skipping write.',
        );
        return;
      }

      // Record the deterministic view only if it doesn't exist
      await docRef.set({
        'fromId': viewerId,
        'toId': targetId,
        'timestamp': FieldValue.serverTimestamp(),
      });

      debugPrint('ProfileService: recorded new view $viewId');
    } catch (e) {
      debugPrint('Error recording profile view: $e');
    }
  }

  /// Returns a stream of the number of views a user has received
  Stream<int> getViewCountStream(String userId) {
    return _firestore
        .collection('profile_views')
        .where('toId', isEqualTo: userId)
        .snapshots()
        .map((snapshot) => snapshot.docs.length);
  }

  /// Returns a stream of profiles and viewing timestamps for the current user
  Stream<List<Map<String, dynamic>>> getViewersStream(String userId) {
    return _firestore
        .collection('profile_views')
        .where('toId', isEqualTo: userId)
        .orderBy('timestamp', descending: true)
        .snapshots()
        .asyncMap((snapshot) async {
          final List<Map<String, dynamic>> viewerData = [];
          final Set<String> processedIds = {};

          for (var doc in snapshot.docs) {
            final fromId = doc['fromId'] as String;
            final timestamp = doc['timestamp'] as Timestamp?;

            if (!processedIds.contains(fromId)) {
              final profile = await getUserProfile(fromId);
              if (profile != null) {
                viewerData.add({'profile': profile, 'timestamp': timestamp});
                processedIds.add(fromId);
              }
            }
          }
          return viewerData;
        });
  }

  /// Updates or queues a user's premium status in Firestore.
  /// If the user already has an active subscription, the new one is queued so it will
  /// activate automatically when the current subscription expires.
  Future<void> updatePremiumStatus(
    String uid,
    String plan,
    bool isMonthly,
  ) async {
    try {
      final doc = await _usersCollection.doc(uid).get();
      final now = DateTime.now();
      final days = isMonthly ? 30 : 7;
      final isElitePlan = plan.trim().toUpperCase().contains('ELITE');

      Map<String, dynamic> currentData = {};
      if (doc.exists && doc.data() != null) {
        currentData = doc.data() as Map<String, dynamic>;
      }

      final isCurrentlyPremium = currentData['isPremium'] == true;
      DateTime? currentExpiry;
      if (currentData['premiumExpiry'] is Timestamp) {
        currentExpiry = (currentData['premiumExpiry'] as Timestamp).toDate();
      }

      final isCurrentActive = isCurrentlyPremium &&
          currentExpiry != null &&
          currentExpiry.isAfter(now);

      if (isCurrentActive) {
        // Queue the subscription to activate when the current one expires
        final queuedItem = {
          'plan': plan,
          'isMonthly': isMonthly,
          'days': days,
          'purchasedAt': Timestamp.fromDate(now),
        };

        Map<String, dynamic> updates = {
          'queuedSubscriptions': FieldValue.arrayUnion([queuedItem]),
        };

        // If Elite, add 2000 sparks immediately upon purchase
        if (isElitePlan) {
          updates['credits'] = FieldValue.increment(2000);
        }

        await _usersCollection.doc(uid).update(updates);
        debugPrint(
            'ProfileService: Queued subscription $plan for $uid (active until $currentExpiry)');
      } else {
        // Activate immediately
        final expiry = now.add(Duration(days: days));

        Map<String, dynamic> updates = {
          'isPremium': true,
          'premiumType': plan,
          'premiumPurchasedAt': Timestamp.fromDate(now),
          'premiumExpiry': Timestamp.fromDate(expiry),
          'isPlanMonthly': isMonthly,
        };

        // If Elite, add 2000 sparks immediately
        if (isElitePlan) {
          updates['credits'] = FieldValue.increment(2000);
        }

        await _usersCollection.doc(uid).update(updates);
        debugPrint(
            'ProfileService: Activated premium status for $uid to $plan (expires $expiry)');
      }
    } catch (e) {
      debugPrint('Error updating premium status: $e');
      rethrow;
    }
  }

  /// Checks if the current subscription expired and activates the next queued subscription if available
  Future<void> checkAndActivateQueuedSubscription(String uid) async {
    try {
      final doc = await _usersCollection.doc(uid).get();
      if (!doc.exists || doc.data() == null) return;
      final data = doc.data() as Map<String, dynamic>;

      final now = DateTime.now();
      DateTime? currentExpiry;
      if (data['premiumExpiry'] is Timestamp) {
        currentExpiry = (data['premiumExpiry'] as Timestamp).toDate();
      }

      final isExpired = currentExpiry != null && now.isAfter(currentExpiry);
      final List<dynamic> queued = data['queuedSubscriptions'] as List<dynamic>? ?? [];

      if ((isExpired || data['isPremium'] != true) && queued.isNotEmpty) {
        // Pop the first queued subscription
        final nextSub = Map<String, dynamic>.from(queued.first as Map);
        final remainingQueued = List<dynamic>.from(queued)..removeAt(0);

        final plan = nextSub['plan']?.toString() ?? 'Premium';
        final isMonthly = nextSub['isMonthly'] == true;
        final days = (nextSub['days'] as num?)?.toInt() ?? (isMonthly ? 30 : 7);
        final expiry = now.add(Duration(days: days));

        final updates = <String, dynamic>{
          'isPremium': true,
          'premiumType': plan,
          'premiumPurchasedAt': nextSub['purchasedAt'] ?? Timestamp.fromDate(now),
          'premiumExpiry': Timestamp.fromDate(expiry),
          'isPlanMonthly': isMonthly,
          'queuedSubscriptions': remainingQueued,
        };

        await _usersCollection.doc(uid).update(updates);
        debugPrint('ProfileService: Activated queued subscription $plan for $uid');
      }
    } catch (e) {
      debugPrint('Error checking queued subscription: $e');
    }
  }

  /// Reverts an expired (or otherwise inactive) membership back to free tier.
  /// Used when a subscription expires and no queued subscription is available.
  Future<void> resetExpiredMembership(String uid) async {
    try {
      final updates = <String, dynamic>{
        'isPremium': false,
        'premiumType': null,
        'premiumExpiry': null,
        'premiumPurchasedAt': null,
        'isPlanMonthly': false,
      };

      await _usersCollection.doc(uid).update(updates);
      debugPrint(
          'ProfileService: Reverted expired membership to free tier for $uid');
    } catch (e) {
      debugPrint('ProfileService: Error resetting expired membership: $e');
    }
  }

  /// Cancels a user's active subscription in Firestore.
  /// If [clearQueuedSubscriptions] is true, also clears any queued memberships.
  Future<void> cancelSubscription(
    String uid, {
    bool clearQueuedSubscriptions = true,
  }) async {
    try {
      final updates = <String, dynamic>{
        'isPremium': false,
        'premiumType': null,
        'premiumExpiry': null,
        'premiumPurchasedAt': null,
        'isPlanMonthly': false,
      };

      if (clearQueuedSubscriptions) {
        updates['queuedSubscriptions'] = <dynamic>[];
      }

      await _usersCollection.doc(uid).update(updates);
      debugPrint(
          'ProfileService: Cancelled subscription for $uid (clearedQueue: $clearQueuedSubscriptions)');
    } catch (e) {
      debugPrint('Error cancelling subscription: $e');
      rethrow;
    }
  }

  /// Removes a single queued subscription by index
  Future<void> removeQueuedSubscription(String uid, int index) async {
    try {
      final doc = await _usersCollection.doc(uid).get();
      if (!doc.exists || doc.data() == null) return;
      final data = doc.data() as Map<String, dynamic>;
      final List<dynamic> queued =
          List<dynamic>.from(data['queuedSubscriptions'] as List<dynamic>? ?? []);
      if (index >= 0 && index < queued.length) {
        queued.removeAt(index);
        await _usersCollection.doc(uid).update({'queuedSubscriptions': queued});
        debugPrint(
            'ProfileService: Removed queued subscription at index $index for $uid');
      }
    } catch (e) {
      debugPrint('Error removing queued subscription: $e');
      rethrow;
    }
  }

  /// Swaps the currently active plan with one from the queued list, preserving remaining days.
  Future<void> switchQueuedSubscription(
    String uid,
    dynamic currentProfile,
    Map<String, dynamic> selectedPlan,
    int index,
  ) async {
    try {
      final now = DateTime.now();
      final currentExpiry = currentProfile.premiumExpiry as DateTime?;
      int remainingDays = 0;
      if (currentExpiry != null && currentExpiry.isAfter(now)) {
        remainingDays = currentExpiry.difference(now).inDays;
        if (remainingDays < 1) remainingDays = 1;
      } else {
        remainingDays = (currentProfile.isPlanMonthly == true) ? 30 : 7;
      }

      final demotedPlan = <String, dynamic>{
        'plan': currentProfile.premiumType ?? 'Premium',
        'isMonthly': currentProfile.isPlanMonthly == true,
        'days': remainingDays,
        'purchasedAt': currentProfile.premiumPurchasedAt != null
            ? Timestamp.fromDate(currentProfile.premiumPurchasedAt!)
            : Timestamp.fromDate(now),
      };

      final newPlanName = selectedPlan['plan']?.toString() ?? 'Premium';
      final isNewMonthly = selectedPlan['isMonthly'] == true;
      final newDays =
          (selectedPlan['days'] as num?)?.toInt() ?? (isNewMonthly ? 30 : 7);
      final newExpiry = now.add(Duration(days: newDays));

      final updatedQueue = List<Map<String, dynamic>>.from(
        (currentProfile.queuedSubscriptions as List)
            .map((e) => Map<String, dynamic>.from(e as Map)),
      );
      if (index >= 0 && index < updatedQueue.length) {
        updatedQueue.removeAt(index);
      }
      updatedQueue.add(demotedPlan);

      final updates = <String, dynamic>{
        'isPremium': true,
        'premiumType': newPlanName,
        'premiumExpiry': Timestamp.fromDate(newExpiry),
        'premiumPurchasedAt':
            selectedPlan['purchasedAt'] ?? Timestamp.fromDate(now),
        'isPlanMonthly': isNewMonthly,
        'queuedSubscriptions': updatedQueue,
      };

      await _usersCollection.doc(uid).update(updates);
      debugPrint(
          'ProfileService: Swapped active subscription to $newPlanName for $uid');
    } catch (e) {
      debugPrint('Error switching queued subscription: $e');
      rethrow;
    }
  }

  /// Adds sparks to a user's account
  Future<void> addCredits(String uid, int amount) async {
    try {
      await _usersCollection.doc(uid).update({
        'credits': FieldValue.increment(amount),
      });
      debugPrint('ProfileService: Added $amount sparks to $uid');
    } catch (e) {
      debugPrint('Error adding sparks: $e');
      rethrow;
    }
  }

  /// Deducts sparks from a user's account
  Future<void> deductCredits(String uid, int amount) async {
    try {
      await _usersCollection.doc(uid).update({
        'credits': FieldValue.increment(-amount),
      });
      debugPrint('ProfileService: Deducted $amount sparks from $uid');
    } catch (e) {
      debugPrint('Error deducting sparks: $e');
      rethrow;
    }
  }

  /// Saves a payment transaction to Firestore
  Future<String> saveTransaction(Map<String, dynamic> txMap) async {
    try {
      final docRef = await _firestore.collection('transactions').add({
        ...txMap,
        'timestamp': FieldValue.serverTimestamp(),
      });
      debugPrint('ProfileService: Saved transaction record: ${docRef.id}');
      return docRef.id;
    } catch (e) {
      debugPrint('Error saving transaction: $e');
      rethrow;
    }
  }

  /// Updates an existing transaction status in Firestore
  Future<void> updateTransactionStatus(String docId, String status) async {
    try {
      await _firestore.collection('transactions').doc(docId).update({
        'status': status,
        'lastUpdated': FieldValue.serverTimestamp(),
      });
      debugPrint('ProfileService: Updated transaction $docId to $status');
    } catch (e) {
      debugPrint('Error updating transaction: $e');
      rethrow;
    }
  }

  /// Returns a stream of transactions for a specific user
  Stream<List<TransactionModel>> getUserTransactions(String uid) {
    return _firestore
        .collection('transactions')
        .where('uid', isEqualTo: uid)
        .orderBy('timestamp', descending: true)
        .snapshots()
        .map((snapshot) {
          return snapshot.docs
              .map((doc) => TransactionModel.fromMap(doc.data(), doc.id))
              .toList();
        });
  }

  /// Adds a target UID to the user's unlockedLikes list
  Future<void> unlockProfile(String uid, String targetId) async {
    try {
      await _usersCollection.doc(uid).update({
        'unlockedLikes': FieldValue.arrayUnion([targetId]),
      });
      debugPrint('ProfileService: Unlocked profile $targetId for user $uid');
    } catch (e) {
      debugPrint('Error unlocking profile: $e');
      rethrow;
    }
  }

  /// Adds a target UID to the user's unlockedViewers list
  Future<void> unlockViewer(String uid, String targetId) async {
    try {
      await _usersCollection.doc(uid).update({
        'unlockedViewers': FieldValue.arrayUnion([targetId]),
      });
      debugPrint('ProfileService: Unlocked viewer $targetId for user $uid');
    } catch (e) {
      debugPrint('Error unlocking viewer: $e');
      rethrow;
    }
  }

  /// Claims a specific reward atomically
  Future<void> claimReward({
    required String uid,
    required String rewardId,
    required int amount,
    required bool isDaily,
    required String todayDate,
  }) async {
    try {
      final Map<String, dynamic> updates = {
        'credits': FieldValue.increment(amount),
      };

      if (isDaily) {
        updates['lastDailyRewardDate'] = todayDate;
      }
      updates['claimedRewards'] = FieldValue.arrayUnion([rewardId]);

      await _usersCollection.doc(uid).update(updates);
      debugPrint(
        'ProfileService: Claimed $rewardId for $uid (+$amount sparks)',
      );
    } catch (e) {
      debugPrint('Error claiming reward in service: $e');
      rethrow;
    }
  }

  /// Ensures the user has a referral code (creates one if missing).
  /// The code is the first 8 characters of the UID (uppercased).
  Future<String> ensureReferralCode(String uid) async {
    try {
      final doc = await _usersCollection.doc(uid).get();
      if (doc.exists) {
        final data = doc.data() as Map<String, dynamic>;
        final existing = data['referralCode']?.toString();
        if (existing != null && existing.isNotEmpty) return existing;
      }
      final code = uid.substring(0, uid.length >= 8 ? 8 : uid.length).toUpperCase();
      await _usersCollection.doc(uid).update({'referralCode': code});
      return code;
    } catch (e) {
      debugPrint('Error ensuring referral code: $e');
      return uid.substring(0, uid.length >= 8 ? 8 : uid.length).toUpperCase();
    }
  }

  /// Returns a live stream of users who joined via this user's referral code.
  Stream<List<Map<String, dynamic>>> getInvitedUsersStream(String referralCode) {
    return _usersCollection
        .where('referredBy', isEqualTo: referralCode)
        .snapshots()
        .map(
          (snap) => snap.docs.map((doc) {
            final data = doc.data() as Map<String, dynamic>;
            return {
              'uid': doc.id,
              'firstName': data['firstName'] ?? 'User',
              'isEmailVerified': data['isEmailVerified'] == true,
              'photos': data['photos'] ?? [],
            };
          }).toList(),
        );
  }

  /// Claims 500 sparks for each invited user who has verified their email.
  /// Idempotent: will not award twice for the same invited user.
  Future<void> claimReferralReward({
    required String inviterUid,
    required String invitedUid,
    required int rewardAmount,
  }) async {
    try {
      final rewardId = 'referral_$invitedUid';
      final doc = await _usersCollection.doc(inviterUid).get();
      if (doc.exists) {
        final data = doc.data() as Map<String, dynamic>;
        final claimed = List<String>.from(data['claimedRewards'] ?? []);
        if (claimed.contains(rewardId)) {
          throw Exception('Reward already claimed for this user');
        }
      }
      await _usersCollection.doc(inviterUid).update({
        'credits': FieldValue.increment(rewardAmount),
        'claimedRewards': FieldValue.arrayUnion([rewardId]),
        'referralRewardCount': FieldValue.increment(1),
      });
      debugPrint('ProfileService: Claimed referral reward (+$rewardAmount) for inviting $invitedUid');
    } catch (e) {
      debugPrint('Error claiming referral reward: $e');
      rethrow;
    }
  }
}
