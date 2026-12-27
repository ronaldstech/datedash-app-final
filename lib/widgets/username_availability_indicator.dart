import 'package:flutter/material.dart';
import 'package:iconsax/iconsax.dart';

enum UsernameCheckStatus { idle, checking, available, taken, error }

class UsernameAvailabilityIndicator extends StatelessWidget {
  final UsernameCheckStatus status;

  const UsernameAvailabilityIndicator({super.key, required this.status});

  @override
  Widget build(BuildContext context) {
    if (status == UsernameCheckStatus.idle) {
      return const SizedBox.shrink();
    }

    late final Widget icon;
    late final String text;
    late final Color color;

    switch (status) {
      case UsernameCheckStatus.checking:
        color = Colors.grey;
        icon = const SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.grey),
        );
        text = 'Checking username availability...';
        break;
      case UsernameCheckStatus.available:
        color = Colors.green;
        icon = const Icon(Iconsax.tick_circle, size: 16, color: Colors.green);
        text = 'Username is available';
        break;
      case UsernameCheckStatus.taken:
        color = Colors.redAccent;
        icon = const Icon(
          Iconsax.close_circle,
          size: 16,
          color: Colors.redAccent,
        );
        text = 'Username is already taken';
        break;
      case UsernameCheckStatus.error:
        color = Colors.orange;
        icon = const Icon(
          Iconsax.warning_2,
          size: 16,
          color: Colors.orange,
        );
        text = 'Could not check availability';
        break;
      case UsernameCheckStatus.idle:
        return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            icon,
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                text,
                style: TextStyle(
                  color: color,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
