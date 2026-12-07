import 'package:flutter/material.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

void showSafeReaderToast(
  BuildContext context,
  String message, {
  bool isError = false,
}) {
  if (!context.mounted) return;
  final toaster = ShadToaster.maybeOf(context);
  if (toaster != null) {
    if (isError) {
      toaster.show(
        ShadToast.destructive(
          description: Text(message),
        ),
      );
    } else {
      toaster.show(
        ShadToast(
          description: Text(message),
        ),
      );
    }
    return;
  }
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger != null) {
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(message),
      ),
    );
  }
}
