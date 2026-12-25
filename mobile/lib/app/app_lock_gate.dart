import 'dart:async';

import 'package:flutter/material.dart';
import 'package:manhwamaniacs/core/platform/app_lock.dart';

/// Above the skin and its navigator, so dialogs, sheets and the reader are behind the lock too.
///
/// While locked the app stays mounted (narration and downloads go on) but is not painted, takes no
/// touch, has no semantics and can hold no focus.
class AppLockGate extends StatelessWidget {
  const AppLockGate({super.key, required this.lock, required this.child});
  final AppLock lock;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!lock.supported) return child;
    return ListenableBuilder(
      listenable: lock,
      child: child,
      builder: (context, child) => Directionality(
        textDirection: TextDirection.ltr,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Offstage(offstage: lock.locked, child: ExcludeFocus(excluding: lock.locked, child: child!)),
            if (lock.locked) _LockPage(lock),
          ],
        ),
      ),
    );
  }
}

class _LockPage extends StatefulWidget {
  const _LockPage(this.lock);
  final AppLock lock;

  @override
  State<_LockPage> createState() => _LockPageState();
}

class _LockPageState extends State<_LockPage> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.lock.askOnce();
    });
  }

  @override
  Widget build(BuildContext context) => FocusScope(
        child: Material(
          color: Colors.black,
          child: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('ManhwaManiacs', textAlign: TextAlign.center, style: TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 32),
                    OutlinedButton(
                      autofocus: true,
                      style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Colors.white54), minimumSize: const Size(160, 48)),
                      onPressed: () => unawaited(widget.lock.unlock()),
                      child: const Text('Unlock', style: TextStyle(fontSize: 17)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
}
