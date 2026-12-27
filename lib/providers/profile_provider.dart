import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/user_profile_model.dart';
import '../services/connectivity_service.dart';
import '../services/profile_service.dart';
import '../services/chat_service.dart';
import '../services/notification_service.dart';

class ProfileProvider with ChangeNotifier, WidgetsBindingObserver {
  final ProfileService _profileService = ProfileService();
  final ChatService _chatService = ChatService();
  final FirebaseAuth _auth = FirebaseAuth.instance;
  UserProfile? _userProfile;
  User? _currentUser;
  StreamSubscription<User?>? _userSubscription;
  StreamSubscription<UserProfile?>? _profileSubscription;
  int _currentTabIndex = 0;
  int _likesCount = 0;
  int _visitorsCount = 0;
  int _matchesCount = 0;
  int _unreadMessageCount = 0;
  int _sentLikesCount = 0;
  int _swipesVersion = 0;
  int _initialPremiumTab = 0;
  StreamSubscription<int>? _likesCountSubscription;
  StreamSubscription<int>? _sentLikesCountSubscription;
  StreamSubscription<int>? _visitorsCountSubscription;
  StreamSubscription<int>? _matchesCountSubscription;
  StreamSubscription<int>? _unreadMessageCountSubscription;
  double _swipeOffset = 0.0;
  String? _lastSwipedUserId;
  String? _selectedExploreCategory;
  int _exploreSwipesVersion = 0;
  Timer? _expiryTimer;
  int _pendingCreditsDeduction = 0;
  bool _isSyncingCredits = false;

  int get pendingCreditsDeduction => _pendingCreditsDeduction;

  /// Available credits accounting for any offline deductions not yet synced.
  int get effectiveCredits {
    final base = _userProfile?.credits ?? 0;
    final remaining = base - _pendingCreditsDeduction;
    return remaining < 0 ? 0 : remaining;
  }

  String _pendingCreditsKey(String uid) => 'pending_credits_deduction_$uid';

  Future<void> _loadPendingCredits(String uid) async {
    final prefs = await SharedPreferences.getInstance();
    _pendingCreditsDeduction = prefs.getInt(_pendingCreditsKey(uid)) ?? 0;
    notifyListeners();
  }

  Future<void> _savePendingCredits(String uid, int amount) async {
    _pendingCreditsDeduction = amount < 0 ? 0 : amount;
    final prefs = await SharedPreferences.getInstance();
    if (_pendingCreditsDeduction == 0) {
      await prefs.remove(_pendingCreditsKey(uid));
    } else {
      await prefs.setInt(_pendingCreditsKey(uid), _pendingCreditsDeduction);
    }
  }

  // Usage tracking
  DateTime? _sessionStartTime;

  ProfileProvider() {
    WidgetsBinding.instance.addObserver(this);
    _sessionStartTime = DateTime.now();
    _expiryTimer =
        Timer.periodic(const Duration(minutes: 1), (_) => _checkMembershipExpiry());

    _userSubscription = FirebaseAuth.instance.userChanges().listen((user) {
      _currentUser = user;
      _profileSubscription?.cancel();

      if (user != null) {
        _loadPendingCredits(user.uid);
        _profileSubscription = _profileService
            .getUserProfileStream(user.uid)
            .listen((profile) {
          _userProfile = profile;
          if (profile != null) {
            _enforceMembershipExpiry(profile, user.uid);
          }
          notifyListeners();
        });

        _likesCountSubscription?.cancel();
        _likesCountSubscription = _profileService
            .getLikesCountStream(user.uid)
            .listen((count) {
          _likesCount = count;
          notifyListeners();
        });

        _visitorsCountSubscription?.cancel();
        _visitorsCountSubscription = _profileService
            .getViewCountStream(user.uid)
            .listen((count) {
          _visitorsCount = count;
          notifyListeners();
        });

        _matchesCountSubscription?.cancel();
        _matchesCountSubscription = _profileService
            .getMatchesCountStream(user.uid)
            .listen((count) {
          _matchesCount = count;
          notifyListeners();
        });

        _unreadMessageCountSubscription?.cancel();
        _unreadMessageCountSubscription = _chatService
            .getUnreadMessageCountStream(user.uid)
            .listen((count) {
          _unreadMessageCount = count;
          notifyListeners();
        });

        _sentLikesCountSubscription?.cancel();
        _sentLikesCountSubscription = _profileService
            .getSentLikesCountStream(user.uid)
            .listen((count) {
          _sentLikesCount = count;
          notifyListeners();
        });
      } else {
        _userProfile = null;
        _likesCount = 0;
        _visitorsCount = 0;
        _matchesCount = 0;
        _unreadMessageCount = 0;
        _sentLikesCount = 0;
        _likesCountSubscription?.cancel();
        _sentLikesCountSubscription?.cancel();
        _visitorsCountSubscription?.cancel();
        _matchesCountSubscription?.cancel();
        _unreadMessageCountSubscription?.cancel();
        notifyListeners();
      }
    });
  }

  UserProfile? get userProfile => _userProfile;
  User? get currentUser => _currentUser;
  int get currentTabIndex => _currentTabIndex;
  int get likesCount => _likesCount;
  
  /// Returns the count for the Likes badge: New likes since last seen.
  int get newLikesCount {
    if (_userProfile == null) return 0;
    final count = _likesCount - _userProfile!.lastSeenLikesCount;
    return count > 0 ? count : 0;
  }

  /// Returns the count for the Likes badge: Total received likes.
  int get unlockedLikesCount => _likesCount;

  int get visitorsCount => _visitorsCount;
  int get matchesCount => _matchesCount;
  int get unreadMessageCount => _unreadMessageCount;
  int get sentLikesCount => _sentLikesCount;
  int get swipesVersion => _swipesVersion;
  double get swipeOffset => _swipeOffset;
  int get initialPremiumTab => _initialPremiumTab;
  String? get selectedExploreCategory => _selectedExploreCategory;
  int get exploreSwipesVersion => _exploreSwipesVersion;

  void setTabIndex(int index) {
    _currentTabIndex = index;
    // If user visits the Likes screen (index 2), mark likes as seen
    if (index == 2) {
      markLikesAsSeen();
    }
    notifyListeners();
  }

  Future<void> markLikesAsSeen() async {
    final uid = _currentUser?.uid;
    final profile = _userProfile;
    if (uid == null || profile == null) return;

    if (profile.lastSeenLikesCount != _likesCount) {
      profile.lastSeenLikesCount = _likesCount;
      notifyListeners();
      try {
        await _profileService.saveUserProfile(uid, profile);
      } catch (e) {
        debugPrint('ProfileProvider: Error marking likes as seen: $e');
      }
    }
  }

  void setExploreCategory(String? category) {
    _selectedExploreCategory = category;
    _exploreSwipesVersion++;
    notifyListeners();
  }

  void navigateToPremium(int subTabIndex) {
    _currentTabIndex = 5; // Premium Tab
    _initialPremiumTab = subTabIndex;
    notifyListeners();
  }

  /// Resets swipe history in Firestore and signals SwipeView to reload.
  Future<void> resetSwipes() async {
    final uid = _currentUser?.uid;
    if (uid == null) return;
    await _profileService.resetSwipes(uid);
    _swipesVersion++;
    notifyListeners();
  }

  void updateSwipeOffset(double offset) {
    _swipeOffset = offset;
    notifyListeners();
  }

  void resetSwipeOffset() {
    _swipeOffset = 0.0;
    notifyListeners();
  }

  /// Saves or updates a UserProfile in Firestore
  Future<void> saveUserProfile(
    String uid,
    UserProfile profile, {
    bool checkUsernameUniqueness = false,
    String? previousUsername,
  }) async {
    try {
      await _profileService.saveUserProfile(
        uid,
        profile,
        checkUsernameUniqueness: checkUsernameUniqueness,
        previousUsername: previousUsername,
      );
      // Local profile is updated via the stream listener in constructor
    } catch (e) {
      debugPrint('ProfileProvider: Error saving profile: $e');
      rethrow;
    }
  }

  /// Updates a specific field in the user profile
  Future<void> updateProfileField(String field, dynamic value) async {
    final uid = _currentUser?.uid;
    final profile = _userProfile;
    if (uid == null || profile == null) return;

    try {
      final map = profile.toMap();
      map[field] = value;
      final updatedProfile = UserProfile.fromMap(map);
      await saveUserProfile(uid, updatedProfile);
      // Local state updates via stream
    } catch (e) {
      debugPrint('ProfileProvider: Error updating $field: $e');
      rethrow;
    }
  }

  Future<void> updateFilters(
    int minAge, 
    int maxAge, 
    double maxDistance, 
    String gender, 
    bool ageStrict, 
    bool distanceStrict, {
    String filterRelationshipStatus = 'Any',
    String filterReligion = 'Any',
    String filterSmoking = 'Any',
    String filterDrinking = 'Any',
    String filterZodiac = 'Any',
    String filterEducationLevel = 'Any',
    bool filterVerifiedOnly = false,
    bool filterOnlineOnly = false,
    String filterKids = 'Any',
    String filterPets = 'Any',
    String filterIntrovertExtrovert = 'Any',
    String filterLookingFor = 'Any',
    int filterMaxPhotos = 9,
    bool filterHasBio = false,
    String filterFamilyPlans = 'Any',
    String filterCommunicationStyle = 'Any',
    String filterLoveStyle = 'Any',
    String filterCountry = 'Any',
  }) async {
    if (_userProfile == null || _currentUser == null) return;
    
    _userProfile!.filterMinAge = minAge;
    _userProfile!.filterMaxAge = maxAge;
    _userProfile!.filterMaxDistance = maxDistance;
    _userProfile!.filterGender = gender;
    _userProfile!.filterAgeStrict = ageStrict;
    _userProfile!.filterDistanceStrict = distanceStrict;
    _userProfile!.filterRelationshipStatus = filterRelationshipStatus;
    _userProfile!.filterReligion = filterReligion;
    _userProfile!.filterSmoking = filterSmoking;
    _userProfile!.filterDrinking = filterDrinking;
    _userProfile!.filterZodiac = filterZodiac;
    _userProfile!.filterEducationLevel = filterEducationLevel;
    _userProfile!.filterVerifiedOnly = filterVerifiedOnly;
    _userProfile!.filterOnlineOnly = filterOnlineOnly;
    _userProfile!.filterKids = filterKids;
    _userProfile!.filterPets = filterPets;
    _userProfile!.filterIntrovertExtrovert = filterIntrovertExtrovert;
    _userProfile!.filterLookingFor = filterLookingFor;
    _userProfile!.filterMaxPhotos = filterMaxPhotos;
    _userProfile!.filterHasBio = filterHasBio;
    _userProfile!.filterFamilyPlans = filterFamilyPlans;
    _userProfile!.filterCommunicationStyle = filterCommunicationStyle;
    _userProfile!.filterLoveStyle = filterLoveStyle;
    _userProfile!.filterCountry = filterCountry;
    
    notifyListeners();
    
    try {
      await saveUserProfile(_currentUser!.uid, _userProfile!);
      // Increment swipes version to force a reload of the swiping stack with new filters
      _swipesVersion++;
      _exploreSwipesVersion++;
      notifyListeners();
    } catch (e) {
      debugPrint('ProfileProvider: Error saving filters: $e');
      rethrow;
    }
  }

  /// Deducts sparks from the current user (offline-first).
  /// When offline, deductions are queued locally and synced once connectivity restores.
  Future<void> useCredits(int amount) async {
    final uid = _currentUser?.uid;
    if (uid == null) return;

    if (effectiveCredits < amount) {
      throw Exception('Insufficient Sparks. You need $amount Sparks.');
    }

    final isOnline = await ConnectivityService().checkConnectivity();
    if (!isOnline) {
      await _savePendingCredits(uid, _pendingCreditsDeduction + amount);
      debugPrint(
        'Offline: queued $amount spark deduction (pending total: $_pendingCreditsDeduction).',
      );
      notifyListeners();
      return;
    }

    try {
      await _profileService
          .deductCredits(uid, amount)
          .timeout(const Duration(seconds: 8));
      // Local state will update via Firestore stream
    } catch (e) {
      debugPrint(
        'ProfileProvider: deductCredits deferred offline ($e); queueing $amount sparks.',
      );
      await _savePendingCredits(uid, _pendingCreditsDeduction + amount);
      notifyListeners();
    }
  }

  /// Syncs any locally queued offline spark deductions to Firestore.
  Future<void> syncPendingCredits() async {
    final uid = _currentUser?.uid;
    if (uid == null || _pendingCreditsDeduction <= 0 || _isSyncingCredits) {
      return;
    }

    final isOnline = await ConnectivityService().checkConnectivity();
    if (!isOnline) return;

    _isSyncingCredits = true;
    final amountToSync = _pendingCreditsDeduction;
    try {
      await _profileService
          .deductCredits(uid, amountToSync)
          .timeout(const Duration(seconds: 15));
      await _savePendingCredits(uid, _pendingCreditsDeduction - amountToSync);
      debugPrint('ProfileProvider: Synced $amountToSync pending sparks.');
      notifyListeners();
    } catch (e) {
      debugPrint('ProfileProvider: Failed to sync pending sparks: $e');
    } finally {
      _isSyncingCredits = false;
    }
  }

  /// Unlocks a specific profile for 20 sparks
  Future<void> unlockProfile(String targetId) async {
    final uid = _currentUser?.uid;
    if (uid == null) return;
    try {
      // 1. Deduct 20 sparks
      await useCredits(20);
      
      // 2. Add to unlockedLikes in Firestore
      await _profileService.unlockProfile(uid, targetId);
      
      // 3. Update local state
      _userProfile?.unlockedLikes.add(targetId);
      notifyListeners();
    } catch (e) {
      debugPrint('ProfileProvider: Error unlocking profile: $e');
      rethrow;
    }
  }

  /// Unlocks a specific viewer for 20 sparks
  Future<void> unlockViewer(String targetId) async {
    final uid = _currentUser?.uid;
    if (uid == null) return;
    try {
      // 1. Deduct 20 sparks
      await useCredits(20);
      
      // 2. Add to unlockedViewers in Firestore
      await _profileService.unlockViewer(uid, targetId);
      
      // 3. Update local state
      _userProfile?.unlockedViewers.add(targetId);
      notifyListeners();
    } catch (e) {
      debugPrint('ProfileProvider: Error unlocking viewer: $e');
      rethrow;
    }
  }

  /// Sets the last swiped user ID for potential rewind
  void setLastSwipedUserId(String? uid) {
    _lastSwipedUserId = uid;
    notifyListeners();
  }

  /// Performs the rewind action on the backend
  Future<void> rewindSwipe() async {
    final myUid = _auth.currentUser?.uid;
    if (myUid == null || _lastSwipedUserId == null) return;

    try {
      await _profileService.undoLastSwipe(myUid, _lastSwipedUserId!);
      _lastSwipedUserId = null;
      notifyListeners();
    } catch (e) {
      debugPrint('ProfileProvider: Error rewinding swipe: $e');
      rethrow;
    }
  }

  /// Activates a profile boost for 1 day, 1 week, or 3 weeks.
  /// Deducts sparks if using sparks (1 day = 200, 1 week = 500, 3 weeks = 1000).
  Future<bool> activateProfileBoost(
    int durationDays, {
    bool useSparks = false,
  }) async {
    final uid = _currentUser?.uid;
    if (_userProfile == null || uid == null) return false;

    final costs = {1: 200, 7: 500, 21: 1000};
    final cost = costs[durationDays] ?? 200;

    if (useSparks) {
      if (_userProfile!.sparks < cost) {
        throw Exception('Insufficient Sparks. You need $cost Sparks.');
      }
      _userProfile!.sparks -= cost;
    }

    final currentExpiry = _userProfile!.boostExpiry;
    final now = DateTime.now();
    final baseDate = (currentExpiry != null && now.isBefore(currentExpiry))
        ? currentExpiry
        : now;

    _userProfile!.boostExpiry = baseDate.add(Duration(days: durationDays));
    notifyListeners();

    try {
      await saveUserProfile(uid, _userProfile!);
      return true;
    } catch (e) {
      debugPrint('ProfileProvider: Error activating boost: $e');
      rethrow;
    }
  }

  String? get lastSwipedUserId => _lastSwipedUserId;

  /// Returns the display name with fallback logic:
  /// Firestore firstName -> Google displayName -> 'Guest User'
  String get displayName {
    if (_userProfile?.firstName != null && _userProfile!.firstName!.isNotEmpty) {
      return _userProfile!.firstName!;
    }
    return _currentUser?.displayName ?? 'Guest User';
  }

  /// Returns the photo URL with fallback logic:
  /// Firestore first photo -> Google photoURL -> null
  String? get photoURL {
    if (_userProfile?.photos != null && _userProfile!.photos.isNotEmpty) {
      return _userProfile!.photos.first;
    }
    if (_currentUser?.photoURL != null && _currentUser!.photoURL!.isNotEmpty) {
      return _currentUser!.photoURL;
    }
    return null;
  }

  @override
  void dispose() {
    _expiryTimer?.cancel();
    _userSubscription?.cancel();
    _profileSubscription?.cancel();
    _likesCountSubscription?.cancel();
    _visitorsCountSubscription?.cancel();
    _matchesCountSubscription?.cancel();
    _unreadMessageCountSubscription?.cancel();
    _sentLikesCountSubscription?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _sessionStartTime = DateTime.now();
      _checkMembershipExpiry();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _syncUsage();
    }
  }

  /// Detects an expired subscription and either activates the next queued plan
  /// or reverts the user to free membership. Returns true when the plan changed.
  bool _enforceMembershipExpiry(UserProfile profile, String uid) {
    if (!profile.isPremium) return false;

    final isExpired = profile.premiumExpiry != null &&
        DateTime.now().isAfter(profile.premiumExpiry!);
    if (!isExpired) return false;

    if (profile.queuedSubscriptions.isNotEmpty) {
      // Previous subscription expired -> activate the next queued one
      _profileService.checkAndActivateQueuedSubscription(uid);
    } else {
      // Expired with no queued subscription -> revert to free membership now
      profile.isPremium = false;
      profile.premiumType = null;
      profile.premiumExpiry = null;
      profile.premiumPurchasedAt = null;
      profile.isPlanMonthly = false;
      _profileService.resetExpiredMembership(uid);
    }
    return true;
  }

  /// Periodically checks (and re-checks) whether the active membership expired.
  void _checkMembershipExpiry() {
    final uid = _currentUser?.uid;
    final profile = _userProfile;
    if (uid == null || profile == null) return;

    final changed = _enforceMembershipExpiry(profile, uid);
    if (changed) notifyListeners();
  }

  Future<void> _syncUsage() async {
    final uid = _currentUser?.uid;
    final profile = _userProfile;
    if (uid == null || profile == null || _sessionStartTime == null) return;

    final now = DateTime.now();
    final elapsedSeconds = now.difference(_sessionStartTime!).inSeconds.toDouble();
    _sessionStartTime = now;

    final today = now.toIso8601String().split('T')[0];
    
    // Reset daily duration if it's a new day
    if (profile.lastUsageResetDate != today) {
      profile.dailyUsageDuration = 0.0;
      profile.dailyMessageCount = 0;
      profile.lastMessageResetDate = today;
      // Clear daily rewards from claimed list
      profile.claimedRewards.removeWhere((id) => id.startsWith('daily_'));
      profile.lastUsageResetDate = today;
    }

    profile.dailyUsageDuration += elapsedSeconds;

    // Save usage update to Firestore
    await _profileService.saveUserProfile(uid, profile);

    // Check for activity reward
    // _checkActivityReward(uid, profile, today); // Removed automatic awarding - now manual claim in UI
  }

  /// Claims a specific reward and grants sparks
  Future<void> claimReward(String rewardId, int amount) async {
    final uid = _currentUser?.uid;
    final profile = _userProfile;
    if (uid == null || profile == null) return;

    try {
      final now = DateTime.now();
      final today = now.toIso8601String().split('T')[0];
      final isDaily = rewardId == 'daily_explorer' || rewardId == 'daily_messenger';

      // 1. Unified Firestore Update via Service
      await _profileService.claimReward(
        uid: uid,
        rewardId: rewardId,
        amount: amount,
        isDaily: isDaily,
        todayDate: today,
      );

      // 2. Update local state for immediate UI reflection
      profile.credits += amount;
      if (isDaily) {
        profile.lastDailyRewardDate = today;
      } else {
        if (!profile.claimedRewards.contains(rewardId)) {
          profile.claimedRewards.add(rewardId);
        }
      }

      notifyListeners();

      // 3. Send Notification for history
      await NotificationService().sendNotification(
        recipientId: uid,
        senderId: 'system',
        senderName: 'Snellum',
        type: 'reward',
        message: '🎁 Challenge completed: $amount free sparks added!',
      );
      
      notifyListeners();
    } catch (e) {
      debugPrint('Error claiming reward $rewardId: $e');
      rethrow;
    }
  }

  /// Cancels the user's active membership in Firestore and updates local state.
  Future<void> cancelSubscription({bool clearQueuedSubscriptions = true}) async {
    final uid = _currentUser?.uid;
    if (uid == null) return;

    try {
      await _profileService.cancelSubscription(
        uid,
        clearQueuedSubscriptions: clearQueuedSubscriptions,
      );

      // Local state update for immediate responsiveness
      if (_userProfile != null) {
        _userProfile!.isPremium = false;
        _userProfile!.premiumType = null;
        _userProfile!.premiumExpiry = null;
        _userProfile!.premiumPurchasedAt = null;
        _userProfile!.isPlanMonthly = false;
        if (clearQueuedSubscriptions) {
          _userProfile!.queuedSubscriptions = [];
        }
        notifyListeners();
      }
    } catch (e) {
      debugPrint('ProfileProvider: Error cancelling subscription: $e');
      rethrow;
    }
  }

  /// Removes a single queued subscription by index
  Future<void> removeQueuedSubscription(int index) async {
    final uid = _currentUser?.uid;
    if (uid == null) return;

    try {
      await _profileService.removeQueuedSubscription(uid, index);
      if (_userProfile != null &&
          index >= 0 &&
          index < _userProfile!.queuedSubscriptions.length) {
        _userProfile!.queuedSubscriptions.removeAt(index);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('ProfileProvider: Error removing queued subscription: $e');
      rethrow;
    }
  }

  /// Swaps the currently active plan with one from the queued list
  Future<void> switchQueuedSubscription(
    Map<String, dynamic> selectedPlan,
    int index,
  ) async {
    final uid = _currentUser?.uid;
    final profile = _userProfile;
    if (uid == null || profile == null) return;

    try {
      await _profileService.switchQueuedSubscription(
        uid,
        profile,
        selectedPlan,
        index,
      );
      // Stream updates _userProfile automatically
    } catch (e) {
      debugPrint('ProfileProvider: Error switching queued subscription: $e');
      rethrow;
    }
  }
}
