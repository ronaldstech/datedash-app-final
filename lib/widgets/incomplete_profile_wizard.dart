import 'dart:async';
import 'dart:convert';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:iconsax/iconsax.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import '../models/user_profile_model.dart';
import '../providers/profile_provider.dart';
import '../providers/language_provider.dart';
import '../screens/landing_screen.dart';
import '../screens/auth/sign_in_screen.dart';
import '../services/auth_service.dart';
import '../services/profile_service.dart';
import '../widgets/username_availability_indicator.dart';
import '../config/app_config.dart';

class IncompleteProfileWizard extends StatefulWidget {
  final UserProfile profile;
  final int completion;

  const IncompleteProfileWizard({
    super.key,
    required this.profile,
    required this.completion,
  });

  @override
  State<IncompleteProfileWizard> createState() =>
      _IncompleteProfileWizardState();
}

class _IncompleteProfileWizardState extends State<IncompleteProfileWizard> {
  final PageController _pageController = PageController();
  int _currentPage = 0;
  bool _isSaving = false;

  late TextEditingController _firstNameController;
  late TextEditingController _bioController;
  String? _originalUsername;
  Timer? _usernameDebounce;
  int _usernameCheckId = 0;
  UsernameCheckStatus _usernameStatus = UsernameCheckStatus.idle;
  final ProfileService _profileService = ProfileService();

  static const String _askMeOption = 'Ask me';

  String? _selectedCountry;
  bool _isDetectingLocation = false;

  static const Map<String, String> _countryCodeToName = {
    'MW': 'Malawi',
    'US': 'United States',
    'KE': 'Kenya',
    'TZ': 'Tanzania',
    'GB': 'United Kingdom',
    'ES': 'Spain',
    'FR': 'France',
    'DE': 'Germany',
    'BR': 'Brazil',
    'CA': 'Canada',
    'AU': 'Australia',
    'IN': 'India',
    'JP': 'Japan',
    'IT': 'Italy',
    'MX': 'Mexico',
    'ZA': 'South Africa',
    'NG': 'Nigeria',
    'KR': 'South Korea',
    'CN': 'China',
    'ZM': 'Zambia',
    'ZW': 'Zimbabwe',
    'UG': 'Uganda',
    'RW': 'Rwanda',
    'GH': 'Ghana',
    'ET': 'Ethiopia',
    'EG': 'Egypt',
    'AR': 'Argentina',
    'CO': 'Colombia',
    'NL': 'Netherlands',
    'SE': 'Sweden',
    'CH': 'Switzerland',
    'AE': 'United Arab Emirates',
    'SA': 'Saudi Arabia',
    'PH': 'Philippines',
    'ID': 'Indonesia',
    'PK': 'Pakistan',
    'BD': 'Bangladesh',
    'PT': 'Portugal',
    'IE': 'Ireland',
    'NZ': 'New Zealand',
  };

  final List<String> _countries = [
    'Malawi',
    'United States',
    'Kenya',
    'Tanzania',
    'United Kingdom',
    'Spain',
    'France',
    'Germany',
    'Brazil',
    'Canada',
    'Australia',
    'India',
    'Japan',
    'Italy',
    'Mexico',
    'South Africa',
    'Nigeria',
    'South Korea',
    'China',
    'Zambia',
    'Zimbabwe',
    'Uganda',
    'Rwanda',
    'Ghana',
    'Ethiopia',
    'Egypt',
    'Argentina',
    'Colombia',
    'Netherlands',
    'Sweden',
    'Switzerland',
    'United Arab Emirates',
    'Saudi Arabia',
    'Philippines',
    'Indonesia',
    'Pakistan',
    'Bangladesh',
    'Portugal',
    'Ireland',
    'New Zealand',
  ];

  DateTime? _selectedDob;
  String? _selectedGender;
  String? _selectedInterestedIn;
  String? _selectedRelationshipStatus;
  String? _selectedLookingFor;
  String? _selectedBodyType;
  String? _selectedSmoking;
  String? _selectedDrinking;
  String? _selectedWantKids;
  String? _selectedEducationLevel;
  String? _selectedZodiac;
  String? _selectedHeight;
  String? _selectedOccupation;

  final ImagePicker _picker = ImagePicker();
  bool _isUploading = false;
  double _uploadProgress = 0.0;
  final String _uploadUrl = AppConfig.profileImageUploadUrl;

  final Color _primaryColor = const Color(0xFFFF4D85);

  @override
  void initState() {
    super.initState();
    _firstNameController = TextEditingController(
      text: widget.profile.firstName ?? '',
    );
    _originalUsername = widget.profile.firstName?.trim();
    _firstNameController.addListener(_onUsernameChanged);
    _bioController = TextEditingController(text: widget.profile.bio ?? '');

    _selectedCountry = (widget.profile.location != null &&
            widget.profile.location!.trim().isNotEmpty)
        ? widget.profile.location
        : null;

    _selectedDob = widget.profile.dob;
    _selectedGender = widget.profile.gender;
    _selectedInterestedIn = widget.profile.interestedIn;
    _selectedRelationshipStatus = widget.profile.relationshipStatus;
    _selectedLookingFor = widget.profile.lookingFor.isNotEmpty
        ? widget.profile.lookingFor.first
        : null;
    _selectedBodyType = widget.profile.bodyType;
    _selectedSmoking = widget.profile.smoking;
    _selectedDrinking = widget.profile.drinking;
    _selectedWantKids = widget.profile.wantKids;
    _selectedEducationLevel = widget.profile.educationLevel;
    _selectedZodiac = widget.profile.zodiac;
    _selectedHeight = widget.profile.height;
    _selectedOccupation = widget.profile.occupation;

    if (_selectedCountry == null || _selectedCountry!.isEmpty) {
      _autoDetectCountry();
    }
  }

  Future<void> _autoDetectCountry() async {
    if (_isDetectingLocation) return;
    _isDetectingLocation = true;

    String? detected;

    // 1. Fast, reliable system locale check (like MandatoryPhoneSheet)
    try {
      final String? localeCode =
          WidgetsBinding.instance.platformDispatcher.locale.countryCode;
      if (localeCode != null && localeCode.length == 2) {
        final match = _countryCodeToName[localeCode.toUpperCase()];
        if (match != null && match.isNotEmpty) {
          detected = match;
          _applyDetectedCountry(detected);
        }
      }
    } catch (e) {
      debugPrint('Error getting locale country: $e');
    }

    // 2. IP-based lookup (fast & non-intrusive, like MandatoryPhoneSheet)
    try {
      final response = await http.get(
        Uri.parse(AppConfig.ipApiUrl),
        headers: {'User-Agent': 'Snellum/1.0.0'},
      ).timeout(const Duration(seconds: 3));
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final String? cName = data['country'];
        final String? cCode = data['countryCode'];
        if (cName != null && cName.isNotEmpty) {
          detected = cName;
        } else if (cCode != null && _countryCodeToName.containsKey(cCode.toUpperCase())) {
          detected = _countryCodeToName[cCode.toUpperCase()];
        }
        if (detected != null) {
          _applyDetectedCountry(detected);
          _isDetectingLocation = false;
          return;
        }
      }
    } catch (_) {}

    // 3. Fallback: Secondary IP check
    try {
      final response = await http
          .get(Uri.parse(AppConfig.ipApiCoUrl))
          .timeout(const Duration(seconds: 3));
      if (response.statusCode == 200) {
        final data = json.decode(response.body);
        final countryName = data['country_name']?.toString();
        if (countryName != null && countryName.isNotEmpty) {
          detected = countryName;
          _applyDetectedCountry(detected);
          _isDetectingLocation = false;
          return;
        }
      }
    } catch (_) {}

    // 4. GPS Location check if permission already granted or available
    try {
      bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (serviceEnabled) {
        LocationPermission permission = await Geolocator.checkPermission();
        if (permission == LocationPermission.whileInUse ||
            permission == LocationPermission.always) {
          Position position = await Geolocator.getCurrentPosition(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.medium,
              timeLimit: Duration(seconds: 5),
            ),
          );

          widget.profile.latitude = position.latitude;
          widget.profile.longitude = position.longitude;

          final lat = position.latitude;
          final lng = position.longitude;

          if (lat > -17 && lat < -9 && lng > 32 && lng < 36) {
            detected = 'Malawi';
          } else if (lat > -5 && lat < 5 && lng > 34 && lng < 42) {
            detected = 'Kenya';
          } else if (lat > -12 && lat < -1 && lng > 29 && lng < 41) {
            detected = 'Tanzania';
          } else if (lat > -18 && lat < -8 && lng > 22 && lng < 34) {
            detected = 'Zambia';
          } else if (lat > -22 && lat < -15 && lng > 25 && lng < 33) {
            detected = 'Zimbabwe';
          } else if (lat > -35 && lat < -22 && lng > 16 && lng < 33) {
            detected = 'South Africa';
          } else if (lat > 4 && lat < 14 && lng > 2 && lng < 15) {
            detected = 'Nigeria';
          } else if (lat > 4 && lat < 12 && lng > -4 && lng < 2) {
            detected = 'Ghana';
          } else if (lat > -2 && lat < 5 && lng > 29 && lng < 35) {
            detected = 'Uganda';
          } else if (lat > -3 && lat < -1 && lng > 28 && lng < 31) {
            detected = 'Rwanda';
          } else if (lat > 24 && lat < 49 && lng > -125 && lng < -66) {
            detected = 'United States';
          } else if (lat > 49 && lat < 70 && lng > -141 && lng < -52) {
            detected = 'Canada';
          } else if (lat > 49 && lat < 61 && lng > -9 && lng < 2) {
            detected = 'United Kingdom';
          }

          if (detected != null) {
            _applyDetectedCountry(detected);
            _isDetectingLocation = false;
            return;
          }
        }
      }
    } catch (_) {}

    _isDetectingLocation = false;
  }

  void _applyDetectedCountry(String country) {
    if (!mounted) return;
    setState(() {
      _selectedCountry = country;
      if (!_countries.contains(country)) {
        _countries.insert(0, country);
      } else {
        _countries.remove(country);
        _countries.insert(0, country);
      }
    });
  }

  String _getCountryFlag(String? country) {
    if (country == null) return '🌐';
    switch (country) {
      case 'Malawi':
        return '🇲🇼';
      case 'United States':
        return '🇺🇸';
      case 'Kenya':
        return '🇰🇪';
      case 'Tanzania':
        return '🇹🇿';
      case 'United Kingdom':
        return '🇬🇧';
      case 'Spain':
        return '🇪🇸';
      case 'France':
        return '🇫🇷';
      case 'Germany':
        return '🇩🇪';
      case 'Brazil':
        return '🇧🇷';
      case 'Canada':
        return '🇨🇦';
      case 'Australia':
        return '🇦🇺';
      case 'India':
        return '🇮🇳';
      case 'Japan':
        return '🇯🇵';
      case 'Italy':
        return '🇮🇹';
      case 'Mexico':
        return '🇲🇽';
      case 'South Africa':
        return '🇿🇦';
      case 'Nigeria':
        return '🇳🇬';
      case 'South Korea':
        return '🇰🇷';
      case 'China':
        return '🇨🇳';
      case 'Zambia':
        return '🇿🇲';
      case 'Zimbabwe':
        return '🇿🇼';
      case 'Uganda':
        return '🇺🇬';
      case 'Rwanda':
        return '🇷🇼';
      case 'Ghana':
        return '🇬🇭';
      case 'Ethiopia':
        return '🇪🇹';
      case 'Egypt':
        return '🇪🇬';
      case 'Argentina':
        return '🇦🇷';
      case 'Colombia':
        return '🇨🇴';
      case 'Netherlands':
        return '🇳🇱';
      case 'Sweden':
        return '🇸🇪';
      case 'Switzerland':
        return '🇨🇭';
      case 'United Arab Emirates':
        return '🇦🇪';
      case 'Saudi Arabia':
        return '🇸🇦';
      case 'Philippines':
        return '🇵🇭';
      case 'Indonesia':
        return '🇮🇩';
      case 'Pakistan':
        return '🇵🇰';
      case 'Bangladesh':
        return '🇧🇩';
      case 'Portugal':
        return '🇵🇹';
      case 'Ireland':
        return '🇮🇪';
      case 'New Zealand':
        return '🇳🇿';
      default:
        return '📍';
    }
  }

  void _showCountryPicker(BuildContext context) {
    final lp = context.read<LanguageProvider>();
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) {
        String searchQuery = '';
        return StatefulBuilder(
          builder: (context, setModalState) {
            final filteredCountries = _countries
                .where(
                  (c) => c.toLowerCase().contains(searchQuery.toLowerCase()),
                )
                .toList();

            return Container(
              height: MediaQuery.of(context).size.height * 0.65,
              decoration: const BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.vertical(
                  top: Radius.circular(28),
                ),
              ),
              child: Column(
                children: [
                  const SizedBox(height: 12),
                  Container(
                    width: 40,
                    height: 5,
                    decoration: BoxDecoration(
                      color: Colors.black12,
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    lp.getString('select_your_country'),
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                      color: Colors.black87,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: TextField(
                      onChanged: (val) {
                        setModalState(() {
                          searchQuery = val;
                        });
                      },
                      style: const TextStyle(fontSize: 14),
                      decoration: InputDecoration(
                        hintText: lp.getString('search_country_hint'),
                        hintStyle: const TextStyle(color: Colors.black38),
                        prefixIcon: const Icon(Iconsax.search_normal, size: 18),
                        filled: true,
                        fillColor: Colors.black.withValues(alpha: 0.04),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: ListView.builder(
                      itemCount: filteredCountries.length,
                      itemBuilder: (context, index) {
                        final country = filteredCountries[index];
                        final isSelected = _selectedCountry == country;
                        return ListTile(
                          leading: Text(
                            _getCountryFlag(country),
                            style: const TextStyle(fontSize: 22),
                          ),
                          title: Text(
                            country,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: isSelected
                                  ? FontWeight.w900
                                  : FontWeight.w600,
                              color: isSelected ? _primaryColor : Colors.black87,
                            ),
                          ),
                          trailing: isSelected
                              ? Icon(
                                  Iconsax.tick_circle,
                                  color: _primaryColor,
                                  size: 20,
                                )
                              : null,
                          onTap: () {
                            setState(() {
                              _selectedCountry = country;
                            });
                            Navigator.pop(context);
                          },
                        );
                      },
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildCountrySelector() {
    final lp = context.read<LanguageProvider>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          lp.getString('your_country_location'),
          style: TextStyle(
            color: Colors.black.withValues(alpha: 0.8),
            fontSize: 14,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 8),
        InkWell(
          onTap: () => _showCountryPicker(context),
          borderRadius: BorderRadius.circular(16),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.04),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: Colors.black.withValues(alpha: 0.12),
                width: 1.5,
              ),
            ),
            child: Row(
              children: [
                Text(
                  _getCountryFlag(_selectedCountry),
                  style: const TextStyle(fontSize: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    _selectedCountry ?? lp.getString('select_country_hint'),
                    style: TextStyle(
                      color: _selectedCountry != null
                          ? Colors.black87
                          : Colors.black.withValues(alpha: 0.4),
                      fontWeight: _selectedCountry != null
                          ? FontWeight.bold
                          : FontWeight.normal,
                      fontSize: 14,
                    ),
                  ),
                ),
                const Icon(Iconsax.arrow_down_1, size: 18, color: Colors.black45),
              ],
            ),
          ),
        ),
      ],
    );
  }

  void _onUsernameChanged() {
    _usernameDebounce?.cancel();
    final trimmed = _firstNameController.text.trim();
    final normalized = ProfileService.normalizeUsername(trimmed);
    final originalNormalized = ProfileService.normalizeUsername(
      _originalUsername ?? '',
    );

    if (normalized.isEmpty || normalized == originalNormalized) {
      if (_usernameStatus != UsernameCheckStatus.idle) {
        setState(() => _usernameStatus = UsernameCheckStatus.idle);
      }
      return;
    }

    setState(() => _usernameStatus = UsernameCheckStatus.checking);
    final checkId = ++_usernameCheckId;
    final currentUid = FirebaseAuth.instance.currentUser?.uid;

    _usernameDebounce = Timer(const Duration(milliseconds: 450), () async {
      try {
        final available = await _profileService.isUsernameAvailable(
          trimmed,
          excludeUid: currentUid,
        );
        if (!mounted || checkId != _usernameCheckId) return;
        setState(() {
          _usernameStatus = available
              ? UsernameCheckStatus.available
              : UsernameCheckStatus.taken;
        });
      } catch (_) {
        if (!mounted || checkId != _usernameCheckId) return;
        setState(() => _usernameStatus = UsernameCheckStatus.error);
      }
    });
  }

  @override
  void dispose() {
    _usernameDebounce?.cancel();
    _firstNameController.removeListener(_onUsernameChanged);
    _pageController.dispose();
    _firstNameController.dispose();
    _bioController.dispose();
    super.dispose();
  }

  Future<void> _handleLogout() async {
    await AuthService().signOut();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const SignInScreen()),
      (route) => false,
    );
  }

  Future<void> _saveAndNext() async {
    final trimmedUsername = _firstNameController.text.trim();
    if (_currentPage == 0 && trimmedUsername.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please enter a username to continue.'),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    if (_currentPage == 0 && _usernameStatus == UsernameCheckStatus.taken) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'This username is already taken. Please choose another one.',
          ),
          backgroundColor: Colors.redAccent,
        ),
      );
      return;
    }

    final usernameChanged =
        trimmedUsername.isNotEmpty &&
        ProfileService.normalizeUsername(trimmedUsername) !=
            ProfileService.normalizeUsername(_originalUsername ?? '');

    setState(() {
      _isSaving = true;
    });

    final provider = context.read<ProfileProvider>();
    final profile = widget.profile;

    // Update local object
    profile.firstName = trimmedUsername;
    profile.bio = _bioController.text.trim();
    if (_selectedCountry != null && _selectedCountry!.isNotEmpty) {
      profile.location = _selectedCountry!.trim();
      profile.countryCode = _selectedCountry!.trim();
    }

    if (_selectedHeight != null) profile.height = _selectedHeight;
    if (_selectedOccupation != null) profile.occupation = _selectedOccupation;
    if (_selectedHeight != null) {
      profile.height = _selectedHeight;
    }
    if (_selectedOccupation != null) {
      profile.occupation = _selectedOccupation;
    }

    if (_selectedDob != null) {
      profile.dob = _selectedDob;
    }
    if (_selectedGender != null) {
      profile.gender = _selectedGender;
    }
    if (_selectedInterestedIn != null) {
      profile.interestedIn = _selectedInterestedIn;
    }
    if (_selectedRelationshipStatus != null) {
      profile.relationshipStatus = _selectedRelationshipStatus;
    }
    if (_selectedLookingFor != null) {
      profile.lookingFor = [_selectedLookingFor!];
    }
    if (_selectedBodyType != null) {
      profile.bodyType = _selectedBodyType;
    }
    if (_selectedSmoking != null) {
      profile.smoking = _selectedSmoking;
    }
    if (_selectedDrinking != null) {
      profile.drinking = _selectedDrinking;
    }
    if (_selectedWantKids != null) {
      profile.wantKids = _selectedWantKids;
    }
    if (_selectedEducationLevel != null) {
      profile.educationLevel = _selectedEducationLevel;
    }
    if (_selectedZodiac != null) {
      profile.zodiac = _selectedZodiac;
    }

    final user = FirebaseAuth.instance.currentUser;
    if (user != null) {
      try {
        await provider.saveUserProfile(
          user.uid,
          profile,
          checkUsernameUniqueness: usernameChanged || _currentPage == 0,
          previousUsername: _originalUsername,
        );
        if (trimmedUsername.isNotEmpty) {
          _originalUsername = trimmedUsername;
        }
      } on UsernameAlreadyTakenException catch (e) {
        if (mounted) {
          setState(() => _isSaving = false);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(e.message),
              backgroundColor: Colors.redAccent,
            ),
          );
        }
        return;
      } catch (e) {
        if (mounted) {
          setState(() => _isSaving = false);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Could not save profile: $e'),
              backgroundColor: Colors.redAccent,
            ),
          );
        }
        return;
      }
    }

    if (!mounted) return;
    setState(() {
      _isSaving = false;
    });

    // Animate to next page if not the last
    if (_currentPage < 6) {
      _pageController.nextPage(
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeInOut,
      );
    } else {
      if (!mounted) return;
      final newCompletion = profile.completionPercentage;
      if (newCompletion < 40) {
        final lp = context.read<LanguageProvider>();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              lp
                  .getString('profile_completion_alert')
                  .replaceAll('{n}', newCompletion.toString()),
            ),
            backgroundColor: _primaryColor,
          ),
        );
      }
    }
  }

  Future<void> _pickAndUploadImages() async {
    // Prevent app locking when launching system image picker
    try {
      // Import of landing_screen.dart will be added at top, or we can use relative path
      // ignore: avoid_redundant_argument_values
      LandingScreen.ignoreNextLock = true;
    } catch (_) {}
    final List<XFile> images = await _picker.pickMultiImage(
      maxWidth: 1600,
      maxHeight: 1600,
      imageQuality: 85,
    );
    if (images.isEmpty) return;

    if (!mounted) return;
    final List<String> photos = List<String>.from(widget.profile.photos);
    int remainingSlots = 6 - photos.length;
    if (remainingSlots <= 0) {
      final lp = context.read<LanguageProvider>();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(lp.getString('max_6_photos_wizard')),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final List<XFile> toUpload = images.take(remainingSlots).toList();

    setState(() {
      _isUploading = true;
      _uploadProgress = 0.0;
    });

    int completed = 0;
    int successCount = 0;
    try {
      for (var image in toUpload) {
        try {
          debugPrint('Uploading image to: $_uploadUrl');
          var request = http.MultipartRequest('POST', Uri.parse(_uploadUrl));
          request.files.add(
            await http.MultipartFile.fromPath('image', image.path),
          );

          var response = await request.send().timeout(
            const Duration(seconds: 45),
          );
          var responseData = await response.stream
              .bytesToString()
              .timeout(const Duration(seconds: 30));
          debugPrint(
            'Upload response [${response.statusCode}]: $responseData',
          );

          if (response.statusCode == 200) {
            var jsonResponse = json.decode(responseData);

            if (jsonResponse['status'] == 'success') {
              String imageUrl = jsonResponse['url'];
              successCount++;
              if (mounted) {
                setState(() {
                  photos.add(imageUrl);
                  widget.profile.photos = photos;
                });
              }
            } else {
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      'Server Error: ${jsonResponse['message'] ?? 'Unknown error'}',
                    ),
                    backgroundColor: Colors.red,
                  ),
                );
              }
            }
          } else {
            String errorMessage = 'HTTP Error: ${response.statusCode}';
            try {
              final errorJson = json.decode(responseData);
              if (errorJson is Map && errorJson['message'] != null) {
                errorMessage = 'HTTP ${response.statusCode}: ${errorJson['message']}';
              }
            } catch (_) {
              // Non-JSON response body (e.g. HTML 404/500 page)
            }
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(errorMessage),
                  backgroundColor: Colors.red,
                ),
              );
            }
          }
        } catch (e) {
          debugPrint('Upload error: $e');
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Upload failed: $e'),
                backgroundColor: Colors.red,
              ),
            );
          }
        } finally {
          completed++;
          if (mounted) {
            setState(() {
              _uploadProgress = completed / toUpload.length;
            });
          }
        }
      }

      if (!mounted) return;
      if (successCount > 0) {
        final provider = context.read<ProfileProvider>();
        final user = FirebaseAuth.instance.currentUser;
        if (user != null) {
          await provider
              .saveUserProfile(user.uid, widget.profile)
              .timeout(const Duration(seconds: 20));
        }
      }
    } catch (e) {
      debugPrint('Error saving uploaded photos: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to save uploaded photos: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isUploading = false;
        });
      }
    }
  }

  Widget _buildTextInput({
    required String label,
    required TextEditingController controller,
    String? hint,
    int maxLines = 1,
    required IconData icon,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            color: Colors.black.withValues(alpha: 0.8),
            fontSize: 14,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: controller,
          maxLines: maxLines,
          style: const TextStyle(color: Colors.black87, fontSize: 16),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(color: Colors.black.withValues(alpha: 0.35)),
            filled: true,
            fillColor: Colors.white,
            prefixIcon: Icon(
              icon,
              color: Colors.black.withValues(alpha: 0.4),
              size: 20,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide(
                color: Colors.black.withValues(alpha: 0.1),
                width: 1.5,
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide(color: _primaryColor, width: 1.5),
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 16,
            ),
          ),
        ),
      ],
    );
  }

  List<String> _withAskMe(List<String> items) {
    if (items.contains(_askMeOption)) return items;
    return [...items, _askMeOption];
  }

  Widget _buildChoiceChips({
    required String label,
    required String? value,
    required List<String> items,
    required Function(String) onChanged,
  }) {
    final chipItems = _withAskMe(items);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            color: Colors.black.withValues(alpha: 0.85),
            fontSize: 14,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: chipItems.map((item) {
            final isSelected = value == item;
            return GestureDetector(
              onTap: () => onChanged(item),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                decoration: BoxDecoration(
                  gradient: isSelected
                      ? LinearGradient(
                          colors: [_primaryColor, const Color(0xFFFF1A60)],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        )
                      : null,
                  color: isSelected ? null : Colors.white,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: isSelected
                        ? _primaryColor
                        : Colors.black.withValues(alpha: 0.12),
                    width: 1.5,
                  ),
                  boxShadow: isSelected
                      ? [
                          BoxShadow(
                            color: _primaryColor.withValues(alpha: 0.35),
                            blurRadius: 8,
                            offset: const Offset(0, 3),
                          ),
                        ]
                      : [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.04),
                            blurRadius: 4,
                            offset: const Offset(0, 2),
                          ),
                        ],
                ),
                child: Text(
                  item,
                  style: TextStyle(
                    color: isSelected
                        ? Colors.white
                        : Colors.black.withValues(alpha: 0.8),
                    fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }

  Widget _buildSelectableTextField({
    required String label,
    required String? value,
    required List<String> options,
    required Function(String) onChanged,
    String? hint,
  }) {
    final optionItems = _withAskMe(options);
    final normalizedValue = value?.trim();
    final hasCustomValue = normalizedValue != null &&
        normalizedValue.isNotEmpty &&
        !optionItems.contains(normalizedValue);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildChoiceChips(
          label: label,
          value: optionItems.contains(normalizedValue)
              ? normalizedValue
              : null,
          items: optionItems,
          onChanged: onChanged,
        ),
        const SizedBox(height: 12),
        TextFormField(
          initialValue: hasCustomValue ? normalizedValue : null,
          style: const TextStyle(color: Colors.black87, fontSize: 16),
          decoration: InputDecoration(
            hintText: hint ?? context.read<LanguageProvider>().getString('or_type_own'),
            hintStyle: TextStyle(color: Colors.black.withValues(alpha: 0.35)),
            prefixIcon: Icon(
              Iconsax.edit_2,
              color: _primaryColor.withValues(alpha: 0.65),
              size: 18,
            ),
            filled: true,
            fillColor: Colors.white,
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide(
                color: Colors.black.withValues(alpha: 0.12),
                width: 1.5,
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16),
              borderSide: BorderSide(color: _primaryColor, width: 1.5),
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 14,
            ),
          ),
          onChanged: onChanged,
        ),
      ],
    );
  }

  Widget _buildCustomSelectGrid({
    required String label,
    required String? value,
    required List<_SelectCardItem> items,
    required Function(String) onChanged,
    int crossAxisCount = 2,
    double childAspectRatio = 2.2,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            color: Colors.black.withValues(alpha: 0.8),
            fontSize: 14,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 12),
        if (crossAxisCount == 1)
          Column(
            children: items.map((item) {
              final isSelected = value == item.label;
              return Padding(
                padding: const EdgeInsets.only(bottom: 8.0),
                child: GestureDetector(
                  onTap: () => onChanged(item.label),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    height: 56,
                    decoration: BoxDecoration(
                      color: isSelected
                          ? _primaryColor.withValues(alpha: 0.12)
                          : Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: isSelected
                            ? _primaryColor
                            : Colors.black.withValues(alpha: 0.12),
                        width: 1.5,
                      ),
                      boxShadow: isSelected
                          ? [
                              BoxShadow(
                                color: _primaryColor.withValues(alpha: 0.25),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                            ]
                          : [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.04),
                                blurRadius: 4,
                                offset: const Offset(0, 2),
                              ),
                            ],
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? _primaryColor.withValues(alpha: 0.2)
                                : Colors.black.withValues(alpha: 0.05),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            item.icon,
                            color: isSelected
                                ? _primaryColor
                                : Colors.black.withValues(alpha: 0.6),
                            size: 16,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            item.label,
                            style: TextStyle(
                              color: isSelected
                                  ? Colors.black87
                                  : Colors.black.withValues(alpha: 0.7),
                              fontWeight: isSelected
                                  ? FontWeight.bold
                                  : FontWeight.w500,
                              fontSize: 14,
                            ),
                          ),
                        ),
                        if (isSelected)
                          Icon(
                            Iconsax.tick_circle,
                            color: _primaryColor,
                            size: 18,
                          ),
                      ],
                    ),
                  ),
                ),
              );
            }).toList(),
          )
        else
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: crossAxisCount,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
              childAspectRatio: childAspectRatio,
            ),
            itemCount: items.length,
            itemBuilder: (context, index) {
              final item = items[index];
              final isSelected = value == item.label;

              return GestureDetector(
                onTap: () => onChanged(item.label),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? _primaryColor.withValues(alpha: 0.12)
                        : Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: isSelected
                          ? _primaryColor
                          : Colors.black.withValues(alpha: 0.12),
                      width: 1.5,
                    ),
                    boxShadow: isSelected
                        ? [
                            BoxShadow(
                              color: _primaryColor.withValues(alpha: 0.25),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ]
                        : [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.04),
                              blurRadius: 4,
                              offset: const Offset(0, 2),
                            ),
                          ],
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: isSelected
                              ? _primaryColor.withValues(alpha: 0.2)
                              : Colors.black.withValues(alpha: 0.05),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          item.icon,
                          color: isSelected
                              ? _primaryColor
                              : Colors.black.withValues(alpha: 0.6),
                          size: 14,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          item.label,
                          style: TextStyle(
                            color: isSelected
                                ? Colors.black87
                                : Colors.black.withValues(alpha: 0.7),
                            fontWeight: isSelected
                                ? FontWeight.bold
                                : FontWeight.w500,
                            fontSize: 12,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (isSelected)
                        Icon(
                          Iconsax.tick_circle,
                          color: _primaryColor,
                          size: 14,
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _buildDatePicker({
    required String label,
    required DateTime? value,
    required Function(DateTime) onChanged,
  }) {
    final languageProvider = context.read<LanguageProvider>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            color: Colors.black.withValues(alpha: 0.8),
            fontSize: 14,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 8),
        InkWell(
          onTap: () async {
            final date = await showDatePicker(
              context: context,
              initialDate: value ?? DateTime(2000),
              firstDate: DateTime(1900),
              lastDate: DateTime.now(),
              builder: (context, child) {
                return Theme(
                  data: Theme.of(context).copyWith(
                    colorScheme: ColorScheme.light(
                      primary: _primaryColor,
                      onPrimary: Colors.white,
                      surface: Colors.white,
                      onSurface: Colors.black87,
                    ),
                    dialogTheme: const DialogThemeData(
                      backgroundColor: Colors.white,
                    ),
                  ),
                  child: child!,
                );
              },
            );
            if (date != null) {
              onChanged(date);
            }
          },
          borderRadius: BorderRadius.circular(16),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.04),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: Colors.black.withValues(alpha: 0.1),
                width: 1.5,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Icon(
                      Iconsax.calendar,
                      color: Colors.black.withValues(alpha: 0.4),
                      size: 20,
                    ),
                    const SizedBox(width: 12),
                    Text(
                      value != null
                          ? '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}'
                          : languageProvider.getString('select_date'),
                      style: TextStyle(
                        color: value != null
                            ? Colors.black87
                            : Colors.black.withValues(alpha: 0.35),
                        fontSize: 16,
                      ),
                    ),
                  ],
                ),
                Icon(
                  Iconsax.arrow_down_1,
                  color: Colors.black.withValues(alpha: 0.4),
                  size: 16,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPhotoUploadGrid() {
    final lp = context.read<LanguageProvider>();
    final photos = widget.profile.photos;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          lp.getString('upload_photos'),
          style: const TextStyle(
            color: Colors.black87,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          lp.getString('upload_photos_wizard_desc'),
          style: TextStyle(
            color: Colors.black.withValues(alpha: 0.5),
            fontSize: 13,
          ),
        ),
        const SizedBox(height: 16),
        if (_isUploading)
          Column(
            children: [
              LinearProgressIndicator(
                value: _uploadProgress,
                color: _primaryColor,
                backgroundColor: Colors.black.withValues(alpha: 0.1),
              ),
              const SizedBox(height: 8),
              Text(
                lp.getString('uploading_photos_progress'),
                style: TextStyle(
                  color: Colors.black.withValues(alpha: 0.5),
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 16),
            ],
          ),
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 3,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
            childAspectRatio: 0.8,
          ),
          itemCount: 6,
          itemBuilder: (context, index) {
            final hasPhoto = index < photos.length;

            if (hasPhoto) {
              final photoUrl = photos[index];
              return Stack(
                children: [
                  Positioned.fill(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: Image.network(
                        photoUrl,
                        fit: BoxFit.cover,
                        errorBuilder: (context, error, stackTrace) => Container(
                          color: Colors.black.withValues(alpha: 0.05),
                          child: const Icon(
                            Iconsax.image,
                            color: Colors.black26,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 6,
                    right: 6,
                    child: GestureDetector(
                      onTap: () async {
                        final updatedPhotos = List<String>.from(
                          widget.profile.photos,
                        );
                        updatedPhotos.removeAt(index);
                        setState(() {
                          widget.profile.photos = updatedPhotos;
                        });
                        final provider = context.read<ProfileProvider>();
                        final user = FirebaseAuth.instance.currentUser;
                        if (user != null) {
                          await provider.saveUserProfile(
                            user.uid,
                            widget.profile,
                          );
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: const BoxDecoration(
                          color: Colors.black54,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Iconsax.close_circle,
                          color: Colors.white,
                          size: 16,
                        ),
                      ),
                    ),
                  ),
                ],
              );
            } else {
              return GestureDetector(
                onTap: _isUploading ? null : _pickAndUploadImages,
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.03),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: Colors.black.withValues(alpha: 0.12),
                      width: 1.5,
                    ),
                  ),
                  child: Center(
                    child: Icon(
                      Iconsax.add,
                      color: _primaryColor.withValues(alpha: 0.8),
                      size: 28,
                    ),
                  ),
                ),
              );
            }
          },
        ),
      ],
    );
  }

  Widget _buildProgressHeader(LanguageProvider lp) {
    final double progress = (_currentPage + 1) / 7.0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 20, 24, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    lp.getString('setup_profile'),
                    style: const TextStyle(
                      color: Colors.black87,
                      fontSize: 22,
                      fontWeight: FontWeight.w900,
                      letterSpacing: -0.5,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    lp
                        .getString('step_n_of_total')
                        .replaceAll('{step}', (_currentPage + 1).toString())
                        .replaceAll('{total}', '7'),
                    style: TextStyle(
                      color: Colors.black.withValues(alpha: 0.5),
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: _primaryColor.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: _primaryColor.withValues(alpha: 0.3),
                        width: 1,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Iconsax.star5,
                          color: Color(0xFFFF9F43),
                          size: 14,
                        ),
                        const SizedBox(width: 6),
                    Text(
                      lp
                          .getString('score_n')
                          .replaceAll('{n}', widget.completion.toString()),
                      style: const TextStyle(
                        color: Colors.black87,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  GestureDetector(
                    onTap: _handleLogout,
                    child: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.04),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.black.withValues(alpha: 0.1),
                        ),
                      ),
                      child: const Icon(
                        Iconsax.logout,
                        color: Colors.black87,
                        size: 16,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          // Sleek neon progress bar
          Stack(
            children: [
              Container(
                height: 6,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                height: 6,
                width: MediaQuery.of(context).size.width * 0.88 * progress,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(3),
                  gradient: const LinearGradient(
                    colors: [Color(0xFFFF4D85), Color(0xFFFF9F43)],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: const Color(0xFFFF4D85).withValues(alpha: 0.4),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildWizardFooter() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 10, 24, 20),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          // Back button
          if (_currentPage > 0)
            GestureDetector(
              onTap: () {
                _pageController.previousPage(
                  duration: const Duration(milliseconds: 400),
                  curve: Curves.easeInOut,
                );
              },
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.04),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Colors.black.withValues(alpha: 0.1),
                  ),
                ),
                child: const Icon(
                  Iconsax.arrow_left_2,
                  color: Colors.black87,
                  size: 20,
                ),
              ),
            )
          else
            const SizedBox(width: 52),

          // Page indicators
          Row(
            children: List.generate(7, (index) {
              final isActive = index == _currentPage;
              return AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                margin: const EdgeInsets.symmetric(horizontal: 3),
                height: 6,
                width: isActive ? 16 : 6,
                decoration: BoxDecoration(
                  color: isActive
                      ? _primaryColor
                      : Colors.black.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(3),
                ),
              );
            }),
          ),

          // Next / Finish button
          GestureDetector(
            onTap: _isSaving ? null : _saveAndNext,
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [_primaryColor, const Color(0xFFFF9F43)],
                ),
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: _primaryColor.withValues(alpha: 0.4),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: _isSaving
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2,
                      ),
                    )
                  : Icon(
                      _currentPage == 6
                          ? Iconsax.tick_circle
                          : Iconsax.arrow_right_3,
                      color: Colors.white,
                      size: 20,
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWizardPage({
    required String title,
    required String subtitle,
    required List<Widget> children,
  }) {
    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: Colors.black87,
              fontSize: 24,
              fontWeight: FontWeight.w900,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            subtitle,
            style: TextStyle(
              color: Colors.black.withValues(alpha: 0.5),
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 32),
          ...children,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final languageProvider = context.watch<LanguageProvider>();

    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          // Background elegant gradient
          Positioned.fill(
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFFFAFAFA), Color(0xFFFDEAF2)],
                ),
              ),
            ),
          ),
          // Glows
          Positioned(
            top: -100,
            left: -50,
            child: Container(
              width: 280,
              height: 280,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _primaryColor.withValues(alpha: 0.1),
              ),
            ),
          ),
          Positioned(
            bottom: -120,
            right: -60,
            child: Container(
              width: 320,
              height: 320,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFFB388FF).withValues(alpha: 0.06),
              ),
            ),
          ),

          SafeArea(
            child: Column(
              children: [
                _buildProgressHeader(languageProvider),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 10,
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(30),
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                        child: Container(
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.04),
                            borderRadius: BorderRadius.circular(30),
                            border: Border.all(
                              color: Colors.black.withValues(alpha: 0.1),
                              width: 1.5,
                            ),
                          ),
                          child: PageView(
                            controller: _pageController,
                            physics: const NeverScrollableScrollPhysics(),
                            onPageChanged: (index) {
                              setState(() {
                                _currentPage = index;
                              });
                            },
                            children: [
                              // PAGE 1: Basics (Name & DOB)
                              _buildWizardPage(
                                title: languageProvider.getString('the_basics'),
                                subtitle: languageProvider.getString('the_basics_sub'),
                                children: [
                                  _buildTextInput(
                                    label: languageProvider.getString(
                                      'username_label',
                                    ),
                                    controller: _firstNameController,
                                    hint: languageProvider.getString('enter_first_name'),
                                    icon: Iconsax.user,
                                  ),
                                  UsernameAvailabilityIndicator(
                                    status: _usernameStatus,
                                  ),
                                  const SizedBox(height: 24),
                                  _buildDatePicker(
                                    label: languageProvider.getString(
                                      'dob_label',
                                    ),
                                    value: _selectedDob,
                                    onChanged: (date) {
                                      setState(() {
                                        _selectedDob = date;
                                      });
                                    },
                                  ),
                                ],
                              ),
                              // PAGE 2: Identity & Vibe
                              _buildWizardPage(
                                title: languageProvider.getString('identity_title'),
                                subtitle: languageProvider.getString('identity_sub'),
                                children: [
                                  _buildCustomSelectGrid(
                                    label: languageProvider.getString(
                                      'gender_label',
                                    ),
                                    value: _selectedGender,
                                    items: const [
                                      _SelectCardItem(
                                        label: 'Male',
                                        icon: Iconsax.man,
                                      ),
                                      _SelectCardItem(
                                        label: 'Female',
                                        icon: Iconsax.woman,
                                      ),
                                      _SelectCardItem(
                                        label: 'Non-Binary',
                                        icon: Iconsax.profile_2user,
                                      ),
                                      _SelectCardItem(
                                        label: 'Other',
                                        icon: Iconsax.more,
                                      ),
                                    ],
                                    onChanged: (val) {
                                      setState(() {
                                        _selectedGender = val;
                                      });
                                    },
                                  ),
                                  const SizedBox(height: 24),
                                  _buildCustomSelectGrid(
                                    label: languageProvider.getString(
                                      'interested_in_label',
                                    ),
                                    value: _selectedInterestedIn,
                                    items: const [
                                      _SelectCardItem(
                                        label: 'Men',
                                        icon: Iconsax.man,
                                      ),
                                      _SelectCardItem(
                                        label: 'Women',
                                        icon: Iconsax.woman,
                                      ),
                                      _SelectCardItem(
                                        label: 'Everyone',
                                        icon: Iconsax.people,
                                      ),
                                    ],
                                    onChanged: (val) {
                                      setState(() {
                                        _selectedInterestedIn = val;
                                      });
                                    },
                                  ),
                                ],
                              ),
                              // PAGE 3: Status & Goals
                              _buildWizardPage(
                                title: languageProvider.getString('goals_status_title'),
                                subtitle: languageProvider.getString('goals_status_sub'),
                                children: [
                                  _buildCustomSelectGrid(
                                    label: languageProvider.getString(
                                      'relationship_status_label',
                                    ),
                                    value: _selectedRelationshipStatus,
                                    items: const [
                                      _SelectCardItem(
                                        label: 'Single',
                                        icon: Iconsax.user,
                                      ),
                                      _SelectCardItem(
                                        label: 'Married',
                                        icon: Iconsax.heart5,
                                      ),
                                      _SelectCardItem(
                                        label: 'Divorced',
                                        icon: Iconsax.user_remove,
                                      ),
                                      _SelectCardItem(
                                        label: 'Widowed',
                                        icon: Iconsax.star,
                                      ),
                                      _SelectCardItem(
                                        label: 'Separated',
                                        icon: Iconsax.slash,
                                      ),
                                    ],
                                    onChanged: (val) {
                                      setState(() {
                                        _selectedRelationshipStatus = val;
                                      });
                                    },
                                  ),
                                  const SizedBox(height: 24),
                                  _buildCustomSelectGrid(
                                    label: languageProvider.getString('looking_for'),
                                    value: _selectedLookingFor,
                                    items: const [
                                      _SelectCardItem(
                                        label: 'Marriage',
                                        icon: Iconsax.heart5,
                                      ),
                                      _SelectCardItem(
                                        label: 'Long Term Relationship',
                                        icon: Iconsax.clock,
                                      ),
                                      _SelectCardItem(
                                        label: 'Short Term Relationship',
                                        icon: Iconsax.timer,
                                      ),
                                      _SelectCardItem(
                                        label: 'Casual',
                                        icon: Iconsax.flash,
                                      ),
                                      _SelectCardItem(
                                        label: 'Short Term Fun',
                                        icon: Iconsax.emoji_happy,
                                      ),
                                      _SelectCardItem(
                                        label: 'New Friends',
                                        icon: Iconsax.people,
                                      ),
                                      _SelectCardItem(
                                        label: 'Coffee Date',
                                        icon: Iconsax.cup,
                                      ),
                                      _SelectCardItem(
                                        label: 'Learn Cultures',
                                        icon: Iconsax.global,
                                      ),
                                      _SelectCardItem(
                                        label: 'Travel the World',
                                        icon: Iconsax.card,
                                      ),
                                      _SelectCardItem(
                                        label: 'Figuring Out',
                                        icon: Iconsax.info_circle,
                                      ),
                                    ],
                                    onChanged: (val) {
                                      setState(() {
                                        _selectedLookingFor = val;
                                      });
                                    },
                                    crossAxisCount: 1,
                                  ),
                                ],
                              ),
                              // PAGE 4: Habits & Lifestyle
                              _buildWizardPage(
                                title: languageProvider.getString('habits_lifestyle_title'),
                                subtitle: languageProvider.getString('habits_lifestyle_sub'),
                                children: [
                                  _buildCustomSelectGrid(
                                    label: languageProvider.getString(
                                      'smoking_label',
                                    ),
                                    value: _selectedSmoking,
                                    items: const [
                                      _SelectCardItem(
                                        label: 'Yes',
                                        icon: Iconsax.activity,
                                      ),
                                      _SelectCardItem(
                                        label: 'No',
                                        icon: Iconsax.close_circle,
                                      ),
                                      _SelectCardItem(
                                        label: 'Occasionally',
                                        icon: Iconsax.timer,
                                      ),
                                    ],
                                    onChanged: (val) {
                                      setState(() {
                                        _selectedSmoking = val;
                                      });
                                    },
                                    crossAxisCount: 3,
                                  ),
                                  const SizedBox(height: 24),
                                  _buildCustomSelectGrid(
                                    label: languageProvider.getString(
                                      'drinking_label',
                                    ),
                                    value: _selectedDrinking,
                                    items: const [
                                      _SelectCardItem(
                                        label: 'Yes',
                                        icon: Iconsax.cup,
                                      ),
                                      _SelectCardItem(
                                        label: 'No',
                                        icon: Iconsax.close_circle,
                                      ),
                                      _SelectCardItem(
                                        label: 'Socially',
                                        icon: Iconsax.people,
                                      ),
                                    ],
                                    onChanged: (val) {
                                      setState(() {
                                        _selectedDrinking = val;
                                      });
                                    },
                                    crossAxisCount: 3,
                                  ),
                                  const SizedBox(height: 24),
                                  _buildCustomSelectGrid(
                                    label: languageProvider.getString(
                                      'want_kids_label',
                                    ),
                                    value: _selectedWantKids,
                                    items: const [
                                      _SelectCardItem(
                                        label: 'Yes',
                                        icon: Iconsax.emoji_happy,
                                      ),
                                      _SelectCardItem(
                                        label: 'No',
                                        icon: Iconsax.close_circle,
                                      ),
                                      _SelectCardItem(
                                        label: 'Maybe',
                                        icon: Iconsax.info_circle,
                                      ),
                                      _SelectCardItem(
                                        label: 'Already have',
                                        icon: Iconsax.star,
                                      ),
                                    ],
                                    onChanged: (val) {
                                      setState(() {
                                        _selectedWantKids = val;
                                      });
                                    },
                                  ),
                                ],
                              ),
                              // PAGE 5: Details & Star Sign
                              _buildWizardPage(
                                title: languageProvider.getString('personality_vibe_title'),
                                subtitle: languageProvider.getString('personality_vibe_sub'),
                                children: [
                                  _buildCustomSelectGrid(
                                    label: languageProvider.getString(
                                      'body_type_label',
                                    ),
                                    value: _selectedBodyType,
                                    items: const [
                                      _SelectCardItem(
                                        label: 'Slim',
                                        icon: Iconsax.profile,
                                      ),
                                      _SelectCardItem(
                                        label: 'Athletic',
                                        icon: Iconsax.activity,
                                      ),
                                      _SelectCardItem(
                                        label: 'Average',
                                        icon: Iconsax.user,
                                      ),
                                      _SelectCardItem(
                                        label: 'Curvy',
                                        icon: Iconsax.profile_2user,
                                      ),
                                      _SelectCardItem(
                                        label: 'A few extra pounds',
                                        icon: Iconsax.profile_add,
                                      ),
                                      _SelectCardItem(
                                        label: 'Prefer not to say',
                                        icon: Iconsax.close_circle,
                                      ),
                                    ],
                                    onChanged: (val) {
                                      setState(() {
                                        _selectedBodyType = val;
                                      });
                                    },
                                    crossAxisCount: 1,
                                  ),
                                  const SizedBox(height: 24),
                                  _buildCustomSelectGrid(
                                    label: languageProvider.getString(
                                      'education_level_label',
                                    ),
                                    value: _selectedEducationLevel,
                                    items: const [
                                      _SelectCardItem(
                                        label: 'High School',
                                        icon: Iconsax.teacher,
                                      ),
                                      _SelectCardItem(
                                        label: 'In College',
                                        icon: Iconsax.book,
                                      ),
                                      _SelectCardItem(
                                        label: 'Undergraduate',
                                        icon: Iconsax.award,
                                      ),
                                      _SelectCardItem(
                                        label: 'Postgraduate',
                                        icon: Iconsax.briefcase,
                                      ),
                                      _SelectCardItem(
                                        label: 'Other',
                                        icon: Iconsax.more,
                                      ),
                                    ],
                                    onChanged: (val) {
                                      setState(() {
                                        _selectedEducationLevel = val;
                                      });
                                    },
                                    crossAxisCount: 1,
                                  ),
                                  const SizedBox(height: 24),
                                  _buildCustomSelectGrid(
                                    label: languageProvider.getString(
                                      'zodiac_label',
                                    ),
                                    value: _selectedZodiac,
                                    items: const [
                                      _SelectCardItem(
                                        label: 'Aries',
                                        icon: Iconsax.star,
                                      ),
                                      _SelectCardItem(
                                        label: 'Taurus',
                                        icon: Iconsax.star,
                                      ),
                                      _SelectCardItem(
                                        label: 'Gemini',
                                        icon: Iconsax.star,
                                      ),
                                      _SelectCardItem(
                                        label: 'Cancer',
                                        icon: Iconsax.star,
                                      ),
                                      _SelectCardItem(
                                        label: 'Leo',
                                        icon: Iconsax.star,
                                      ),
                                      _SelectCardItem(
                                        label: 'Virgo',
                                        icon: Iconsax.star,
                                      ),
                                      _SelectCardItem(
                                        label: 'Libra',
                                        icon: Iconsax.star,
                                      ),
                                      _SelectCardItem(
                                        label: 'Scorpio',
                                        icon: Iconsax.star,
                                      ),
                                      _SelectCardItem(
                                        label: 'Sagittarius',
                                        icon: Iconsax.star,
                                      ),
                                      _SelectCardItem(
                                        label: 'Capricorn',
                                        icon: Iconsax.star,
                                      ),
                                      _SelectCardItem(
                                        label: 'Aquarius',
                                        icon: Iconsax.star,
                                      ),
                                      _SelectCardItem(
                                        label: 'Pisces',
                                        icon: Iconsax.star,
                                      ),
                                    ],
                                    onChanged: (val) {
                                      setState(() {
                                        _selectedZodiac = val;
                                      });
                                    },
                                    childAspectRatio: 2.4,
                                  ),
                                ],
                              ),
                              // PAGE 6: Bio & Location
                              _buildWizardPage(
                                title: languageProvider.getString('tell_us_more_title'),
                                subtitle: languageProvider.getString('tell_us_more_sub'),
                                children: [
                                  _buildCountrySelector(),
                                  const SizedBox(height: 24),
                                  _buildSelectableTextField(
                                    label: languageProvider.getString(
                                      'height_label',
                                    ),
                                    value: _selectedHeight,
                                    options: const [
                                      '150 cm',
                                      '155 cm',
                                      '160 cm',
                                      '165 cm',
                                      '170 cm',
                                      '175 cm',
                                      '180 cm',
                                      '185 cm',
                                    ],
                                    hint: languageProvider.getString(
                                      'height_hint',
                                    ),
                                    onChanged: (val) {
                                      setState(() {
                                        _selectedHeight = val;
                                      });
                                    },
                                  ),
                                  const SizedBox(height: 24),
                                  _buildSelectableTextField(
                                    label: languageProvider.getString(
                                      'occupation_label',
                                    ),
                                    value: _selectedOccupation,
                                    options: const [
                                      'Student',
                                      'Entrepreneur',
                                      'Teacher',
                                      'Nurse',
                                      'Engineer',
                                      'Designer',
                                      'Developer',
                                      'Manager',
                                    ],
                                    onChanged: (val) {
                                      setState(() {
                                        _selectedOccupation = val;
                                      });
                                    },
                                  ),
                                  const SizedBox(height: 24),
                                  _buildTextInput(
                                    label: languageProvider.getString(
                                      'bio_about_label',
                                    ),
                                    controller: _bioController,
                                    hint: languageProvider.getString('bio_hint'),
                                    maxLines: 4,
                                    icon: Iconsax.note_2,
                                  ),
                                ],
                              ),
                              // PAGE 7: Photo upload
                              _buildWizardPage(
                                title: languageProvider.getString('photos_title'),
                                subtitle: languageProvider.getString('photos_sub'),
                                children: [_buildPhotoUploadGrid()],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                _buildWizardFooter(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SelectCardItem {
  final String label;
  final IconData icon;
  const _SelectCardItem({required this.label, required this.icon});
}
