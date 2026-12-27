import 'package:flutter/material.dart';
import 'package:iconsax/iconsax.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import '../providers/language_provider.dart';

class NotificationSettingsScreen extends StatefulWidget {
  const NotificationSettingsScreen({super.key});

  @override
  State<NotificationSettingsScreen> createState() => _NotificationSettingsScreenState();
}

class _NotificationSettingsScreenState extends State<NotificationSettingsScreen> {
  bool _masterEnabled = true;
  bool _soundEnabled = true;
  bool _vibrateEnabled = true;
  bool _matchesEnabled = true;
  bool _messagesEnabled = true;
  bool _likesEnabled = true;
  bool _callsEnabled = true;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadPreferences();
  }

  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _masterEnabled = prefs.getBool('notif_master') ?? true;
      _soundEnabled = prefs.getBool('notif_sound') ?? true;
      _vibrateEnabled = prefs.getBool('notif_vibrate') ?? true;
      _matchesEnabled = prefs.getBool('notif_matches') ?? true;
      _messagesEnabled = prefs.getBool('notif_messages') ?? true;
      _likesEnabled = prefs.getBool('notif_likes') ?? true;
      _callsEnabled = prefs.getBool('notif_calls') ?? true;
      _loading = false;
    });
  }

  Future<void> _updatePref(String key, bool val) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(key, val);
  }

  Future<void> _setMasterNotifications(bool enabled) async {
    if (enabled) {
      final settings = await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );
      final granted = settings.authorizationStatus == AuthorizationStatus.authorized ||
          settings.authorizationStatus == AuthorizationStatus.provisional;
      if (!granted) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Notification permission was not granted.')),
          );
        }
        return;
      }
    }
    if (!mounted) return;
    setState(() => _masterEnabled = enabled);
    await _updatePref('notif_master', enabled);
  }

  @override
  Widget build(BuildContext context) {
    final languageProvider = context.watch<LanguageProvider>();
    
    const Color primaryPink = Color(0xFFFF4D85);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          languageProvider.getString('notifications'),
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
        elevation: 0,
        backgroundColor: Colors.transparent,
        leading: IconButton(
          icon: const Icon(Iconsax.arrow_left_2),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: primaryPink))
          : ListView(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              children: [
                _buildSectionHeader(languageProvider.getString('notif_master_control')),
                _buildSwitchTile(
                  icon: Iconsax.notification_status,
                  title: languageProvider.getString('notif_allow'),
                  subtitle: languageProvider.getString('notif_allow_sub'),
                  value: _masterEnabled,
                  onChanged: _setMasterNotifications,
                  activeThumbColor: primaryPink,
                ),
                const SizedBox(height: 10),
                AnimatedOpacity(
                  opacity: _masterEnabled ? 1.0 : 0.4,
                  duration: const Duration(milliseconds: 200),
                  child: AbsorbPointer(
                    absorbing: !_masterEnabled,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildSectionHeader(languageProvider.getString('notif_alert_preferences')),
                        _buildSwitchTile(
                          icon: Iconsax.volume_high,
                          title: languageProvider.getString('notif_sound'),
                          subtitle: languageProvider.getString('notif_sound_sub'),
                          value: _soundEnabled,
                          onChanged: (val) {
                            setState(() => _soundEnabled = val);
                            _updatePref('notif_sound', val);
                          },
                          activeThumbColor: primaryPink,
                        ),
                        _buildSwitchTile(
                          icon: Iconsax.repeate_one,
                          title: languageProvider.getString('notif_vibrate'),
                          subtitle: languageProvider.getString('notif_vibrate_sub'),
                          value: _vibrateEnabled,
                          onChanged: (val) {
                            setState(() => _vibrateEnabled = val);
                            _updatePref('notif_vibrate', val);
                          },
                          activeThumbColor: primaryPink,
                        ),
                        const SizedBox(height: 10),
                        _buildSectionHeader(languageProvider.getString('notif_types_section')),
                        _buildSwitchTile(
                          icon: Iconsax.heart,
                          title: languageProvider.getString('notif_matches'),
                          subtitle: languageProvider.getString('notif_matches_sub'),
                          value: _matchesEnabled,
                          onChanged: (val) {
                            setState(() => _matchesEnabled = val);
                            _updatePref('notif_matches', val);
                          },
                          activeThumbColor: primaryPink,
                        ),
                        _buildSwitchTile(
                          icon: Iconsax.message,
                          title: languageProvider.getString('notif_messages'),
                          subtitle: languageProvider.getString('notif_messages_sub'),
                          value: _messagesEnabled,
                          onChanged: (val) {
                            setState(() => _messagesEnabled = val);
                            _updatePref('notif_messages', val);
                          },
                          activeThumbColor: primaryPink,
                        ),
                        _buildSwitchTile(
                          icon: Iconsax.like_1,
                          title: languageProvider.getString('notif_likes'),
                          subtitle: languageProvider.getString('notif_likes_sub'),
                          value: _likesEnabled,
                          onChanged: (val) {
                            setState(() => _likesEnabled = val);
                            _updatePref('notif_likes', val);
                          },
                          activeThumbColor: primaryPink,
                        ),
                        _buildSwitchTile(
                          icon: Iconsax.call,
                          title: languageProvider.getString('notif_calls'),
                          subtitle: languageProvider.getString('notif_calls_sub'),
                          value: _callsEnabled,
                          onChanged: (val) {
                            setState(() => _callsEnabled = val);
                            _updatePref('notif_calls', val);
                          },
                          activeThumbColor: primaryPink,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 12, bottom: 12, top: 10),
      child: Text(
        title.toUpperCase(),
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w800,
          color: Color(0xFFFF4D85),
          letterSpacing: 1.2,
        ),
      ),
    );
  }

  Widget _buildSwitchTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
    required Color activeThumbColor,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha:
                Theme.of(context).brightness == Brightness.light ? 0.03 : 0.2),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: SwitchListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        secondary: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: activeThumbColor.withValues(alpha: 0.1),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, color: activeThumbColor, size: 22),
        ),
        title: Text(
          title,
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
        ),
        subtitle: Text(
          subtitle,
          style: TextStyle(
            color: Theme.of(context).hintColor,
            fontSize: 12,
          ),
        ),
        value: value,
        activeThumbColor: activeThumbColor,
        onChanged: onChanged,
      ),
    );
  }
}
